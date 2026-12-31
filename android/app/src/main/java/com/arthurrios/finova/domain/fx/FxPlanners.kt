package com.arthurrios.finova.domain.fx

import com.arthurrios.finova.domain.model.Transaction
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * One rate as the provider answered it. [date] is the provider's own day ("yyyy-MM-dd"), which can
 * be earlier than the day asked for (weekends, holidays, before the day's publication).
 */
data class FxQuote(
    val base: String,
    val quote: String,
    val date: String,
    val rateMicros: Long,
    val source: FxSource = FxSource.Ecb,
    /** When the market quoted it, epoch seconds. Null for ECB reference rates (one per day). */
    val quotedAt: Long? = null,
)

enum class FxSource(val key: String) {
    /** Live market rate: AwesomeAPI's mid price, (bid + ask) / 2. */
    Market("market"),

    /** European Central Bank daily reference rate (Frankfurter), the fallback. */
    Ecb("ecb");

    companion object {
        fun fromKey(key: String?): FxSource? = entries.firstOrNull { it.key == key }
    }
}

/** Calendar days as "yyyy-MM-dd" in the phone's time zone. Payday and "today" are local days. */
object FxDay {
    fun of(epochSeconds: Long, zone: ZoneId = ZoneId.systemDefault()): String =
        Instant.ofEpochSecond(epochSeconds).atZone(zone).toLocalDate().toString()

    /** Local midnight of a "yyyy-MM-dd" day, as epoch seconds. */
    fun epoch(day: String, zone: ZoneId = ZoneId.systemDefault()): Long? =
        runCatching { LocalDate.parse(day).atStartOfDay(zone).toEpochSecond() }.getOrNull()
}

/** The lock rule (docs/fx-salary-plan.md §3), as a pure function. */
object FxLockRule {
    sealed interface Decision {
        /** Payday has not come yet: keep following the live rate. */
        data object Live : Decision

        /** No rate could be had (offline, or none dated payday yet). Stay live and try again later. */
        data object Wait : Decision

        /** Freeze with this rate, forever. */
        data class Lock(val quote: FxQuote) : Decision
    }

    /**
     * @param payday the row's date ("yyyy-MM-dd", local).
     * @param answer on payday, a fresh live rate dated that day; after payday, that day's closing
     *   rate. Null before payday or when there is none yet.
     */
    fun decide(payday: String, today: String, answer: FxQuote?): Decision = when {
        payday > today -> Decision.Live
        answer == null -> Decision.Wait
        else -> Decision.Lock(answer)
    }
}

/** Minor-unit digits of a currency (BRL 2, JPY 0). */
object FxCurrency {
    fun digits(code: String): Int =
        runCatching { java.util.Currency.getInstance(code).defaultFractionDigits }.getOrDefault(2).coerceAtLeast(0)

    /** Currencies offered first in the picker. */
    val common = listOf("USD", "EUR", "GBP")

    /** Frankfurter's ECB set (the fallback must cover every offered pair). Built in, so the picker works offline. */
    val all = listOf(
        "AUD", "BGN", "BRL", "CAD", "CHF", "CNY", "CZK", "DKK", "EUR", "GBP", "HKD", "HUF", "IDR",
        "ILS", "INR", "ISK", "JPY", "KRW", "MXN", "MYR", "NOK", "NZD", "PHP", "PLN", "RON", "SEK",
        "SGD", "THB", "TRY", "USD", "ZAR",
    )

    /** Whether the app currency is one the provider can convert into. */
    fun isAvailable(appCurrency: String): Boolean = appCurrency in all
}

object FxConversion {
    fun convert(
        fxAmount: Long,
        currency: String,
        rateMicros: Long,
        appCurrency: String,
        feeBps: Long? = null,
        spreadMicros: Long? = null,
    ): Long = FxMath.convert(
        fxAmount = fxAmount,
        rateMicros = rateMicros,
        fxDigits = FxCurrency.digits(currency),
        baseDigits = FxCurrency.digits(appCurrency),
        feeBps = feeBps ?: 0,
        spreadMicros = spreadMicros ?: 0,
    )

    /** A row's amount at [rateMicros], with its own difference and fee. */
    fun convert(fx: ForeignAmount, rateMicros: Long, appCurrency: String): Long =
        convert(fx.amount, fx.currency, rateMicros, appCurrency, fx.feeBps, fx.spreadMicros)
}

/** What the lock/refresh pass decides for one row. Pure: no database, no network. */
object FxRowPlanner {
    data class Change(
        val id: Long,
        val foreign: ForeignAmount?,
        val amount: Long,
        /** True when this change only follows a new live rate (drives the "rate updated" hint). */
        val isLiveMove: Boolean,
    )

    fun plan(
        id: Long,
        date: LocalDate,
        amount: Long,
        fx: ForeignAmount,
        appCurrency: String,
        today: String,
        latest: FxQuote?,
        historical: FxQuote?,
        now: Long,
    ): Change? {
        // A row in this device's own app currency is left as it is. The app currency is a setting of
        // this device only (on Android it follows the phone's language until the user picks one), and
        // this pass runs on its own at every resume: turning the row into an ordinary one here wrote the
        // dollar amount as reais and erased the conversion, and sync sent that to every device
        // (2026-12-12: a device whose app currency was USD rewrote 101 dollar incomes in a real account).
        if (fx.currency == appCurrency) return null
        if (fx.isLocked) return null // Frozen forever.

        return when (val decision = FxLockRule.decide(date.toString(), today, historical)) {
            is FxLockRule.Decision.Lock -> {
                val quote = decision.quote
                val locked = fx.copy(
                    rateMicros = quote.rateMicros,
                    // A market quote keeps its exact time; an ECB rate is a whole day.
                    rateDate = quote.quotedAt ?: FxDay.epoch(quote.date),
                    rateSource = quote.source.key,
                    lockedAt = now,
                )
                Change(id, locked, FxConversion.convert(fx, quote.rateMicros, appCurrency), isLiveMove = false)
            }
            else -> {
                val live = latest ?: return null // Offline: keep the last known amount.
                val converted = FxConversion.convert(fx, live.rateMicros, appCurrency)
                if (converted == amount) null else Change(id, fx, converted, isLiveMove = true)
            }
        }
    }
}

/** Editing a foreign income (docs/fx-salary-plan.md §3). Pure. Port of `FxEditPlanner`. */
object FxEditPlanner {
    data class Result(val foreign: ForeignAmount?, val amount: Long)

    /**
     * @param old the row's conversion before the edit (null for an ordinary row or a new one).
     * @param currency the currency picked in the form (the app currency means "no conversion").
     * @param typedAmount the amount typed, in [currency]'s minor units.
     * @param liveRateMicros newest cached rate for [currency], or a rate typed by hand.
     * @param oldAmount the row's app-currency amount before the edit, kept to the cent when the user
     *   typed the final value and the foreign amount did not change.
     * @return null when a foreign currency has no rate at all (the form must ask for one).
     */
    fun apply(
        old: ForeignAmount?,
        oldDate: LocalDate,
        newDate: LocalDate,
        currency: String,
        typedAmount: Long,
        appCurrency: String,
        liveRateMicros: Long?,
        liveRateDate: Long?,
        feeBps: Long? = null,
        spreadMicros: Long? = null,
        oldAmount: Long? = null,
    ): Result? {
        val fee = feeBps?.takeIf { it > 0 }
        val spread = spreadMicros?.takeIf { it > 0 }
        // Set back to the app currency: an ordinary row; the amount is what was typed.
        if (currency == appCurrency) return Result(null, typedAmount)

        if (old != null && old.currency == currency && old.isLocked) {
            val locked = old.rateMicros
            // A final value the user typed stays on another day too: the money is known, the day is
            // not what sets it. A rate the app locked belongs to its day.
            if ((oldDate == newDate || old.isReceivedAmount) && locked != null) {
                if (old.isReceivedAmount && typedAmount == old.amount && oldAmount != null) return Result(old, oldAmount)
                // New foreign amount × the LOCKED rate. An "amount received" row's rate already
                // holds every fee and difference, so nothing comes off again.
                val keptFee = if (old.isReceivedAmount) null else fee
                val keptSpread = if (old.isReceivedAmount) null else spread
                val kept = old.copy(amount = typedAmount, feeBps = keptFee, spreadMicros = keptSpread)
                return Result(kept, FxConversion.convert(typedAmount, currency, locked, appCurrency, keptFee, keptSpread))
            }
            // Moved to another day: unlock. The next pass locks it again with that day's rate (past)
            // or keeps it live (future). The entry rate stays: only a new currency resets it.
            val live = liveRateMicros ?: old.rateMicros ?: return null
            val unlocked = ForeignAmount(
                currency = currency, amount = typedAmount,
                entryRateMicros = old.entryRateMicros, entryRateDate = old.entryRateDate,
                feeBps = fee, spreadMicros = spread,
            )
            return Result(unlocked, FxConversion.convert(typedAmount, currency, live, appCurrency, fee, spread))
        }

        val live = liveRateMicros ?: return null
        val keepsEntry = old?.currency == currency
        val foreign = ForeignAmount(
            currency = currency, amount = typedAmount,
            entryRateMicros = if (keepsEntry) old?.entryRateMicros ?: live else live,
            entryRateDate = if (keepsEntry) old?.entryRateDate ?: liveRateDate else liveRateDate,
            feeBps = fee, spreadMicros = spread,
        )
        return Result(foreign, FxConversion.convert(typedAmount, currency, live, appCurrency, fee, spread))
    }

    /**
     * "Enter final value": allowed at any time (Arthur, 2026-12-31), before payday too. Stores the
     * implied rate and locks the row, so no rate move or payday lock replaces what the user typed.
     * The badge then compares the entry rate with it, so it includes the bank's spread, IOF and fees.
     *
     * [splitPartsMinor]: the income's parts sent to wallets, in the income's currency. With parts, the
     * typed amount is what arrived for the share that STAYED in the main account (the only money the
     * bank converted), never for the whole income. The foreign amount and the parts stay as they are.
     * The whole row is priced at the share's implied rate, and `amount` is chosen so that
     * `amount − the parts' main legs` is exactly the typed amount (the legs are priced from
     * `amount / foreign amount`, see `WalletService.splitIncome`). When every unit went to wallets, the typed amount
     * is the value of the whole income, and the parts follow it. Port of iOS `received`.
     */
    fun received(
        old: ForeignAmount, typedAmount: Long, appCurrency: String, splitPartsMinor: List<Long> = emptyList(),
        now: Long = System.currentTimeMillis() / 1000,
    ): Result? {
        val fxDigits = FxCurrency.digits(old.currency)
        val baseDigits = FxCurrency.digits(appCurrency)
        var parts = splitPartsMinor.filter { it > 0 }
        var share = old.amount - parts.sum()
        if (share == 0L) {
            parts = emptyList()
            share = old.amount
        }
        if (typedAmount <= 0 || share <= 0) return null
        val implied = FxMath.impliedRateMicros(typedAmount, share, fxDigits, baseDigits) ?: return null
        val updated = old.copy(rateMicros = implied, isReceivedAmount = true, lockedAt = old.lockedAt ?: now)
        if (parts.isEmpty()) return Result(updated, typedAmount)

        // The legs depend on the row's rate, and the rate on `amount`: settle both (a few rounds at most).
        var amount = FxConversion.convert(old.amount, old.currency, implied, appCurrency)
        repeat(8) {
            val rowRate = FxMath.impliedRateMicros(amount, old.amount, fxDigits, baseDigits) ?: return null
            val next = typedAmount + parts.sumOf { FxConversion.convert(it, old.currency, rowRate, appCurrency) }
            if (next == amount) return Result(updated, amount)
            amount = next
        }
        return Result(updated, amount)
    }

    /**
     * Takes a typed final value back: the row follows the exchange rate again. The next pass locks it
     * when its payday came. Null when the row has no typed value, or no rate is known.
     */
    fun followRateAgain(old: ForeignAmount, appCurrency: String, liveRateMicros: Long?): Result? {
        if (!old.isReceivedAmount) return null
        val live = liveRateMicros ?: old.rateMicros ?: return null
        val foreign = old.unlockedCopy()
        return Result(foreign, FxConversion.convert(foreign, live, appCurrency))
    }

    /**
     * Another device that did not know the typed value yet may re-price the row to its live rate.
     * Fields merge one by one, so the row can end up with the typed rate and the other `amount`. The
     * typed rate gives the value back. Null when the two agree (within 0.5%, or one rate step).
     */
    fun repairMovedReceived(foreign: ForeignAmount, amount: Long, appCurrency: String): Result? {
        val rate = foreign.rateMicros ?: return null
        if (!foreign.isReceivedAmount || !foreign.isLocked || foreign.currency == appCurrency) return null
        if (rate <= 0 || foreign.amount <= 0) return null
        val shown = FxMath.impliedRateMicros(
            amount, foreign.amount, FxCurrency.digits(foreign.currency), FxCurrency.digits(appCurrency),
        ) ?: 0L
        val gap = kotlin.math.abs(shown - rate)
        if (gap <= 1 || gap * 200 <= rate) return null
        return Result(foreign, FxConversion.convert(foreign.amount, foreign.currency, rate, appCurrency))
    }

    /**
     * Repair for 2.0 tester builds: "Enter amount received" on a split income divided the typed
     * amount by the WHOLE foreign amount, so the row holds `amount` = the typed amount and
     * `rateMicros` = typed / whole. Such a row is read again as the share's amount received. A
     * repaired row looks the same in the numbers, so the rate decides: a wrong row's rate is near
     * `entry × share / whole`, a right one near the entry rate. Port of iOS `repairReceivedOnSplit`.
     */
    fun repairReceivedOnSplit(foreign: ForeignAmount, amount: Long, splitPartsMinor: List<Long>, appCurrency: String): Result? {
        val parts = splitPartsMinor.filter { it > 0 }
        val share = foreign.amount - parts.sum()
        val rate = foreign.rateMicros ?: return null
        val entry = foreign.entryRateMicros ?: return null
        if (!foreign.isReceivedAmount || !foreign.isLocked || foreign.currency == appCurrency) return null
        if (parts.isEmpty() || share <= 0 || foreign.amount <= 0 || entry <= 0) return null
        val whole = FxMath.impliedRateMicros(amount, foreign.amount, FxCurrency.digits(foreign.currency), FxCurrency.digits(appCurrency))
        if (rate != whole) return null
        val scaled = entry.toDouble() * share / foreign.amount
        if (kotlin.math.abs(rate - scaled) >= kotlin.math.abs((rate - entry).toDouble())) return null
        return received(foreign, amount, appCurrency, parts)
    }

    /**
     * The foreign half of a series edit, for one row of the series. Port of iOS `applyForeignEdit`:
     * a locked month keeps its money whatever the edit says; set back to the app currency it is an
     * ordinary row; otherwise the row takes the new money, unlocked, keeping the series' entry rate
     * when the currency did not change, at the newest cached rate (or the typed amount offline).
     *
     * @param before the row before the edit.
     * @param edited the row with the edit's other fields applied.
     * @param newForeign the form's conversion (null = app currency).
     */
    fun seriesRow(
        before: Transaction,
        edited: Transaction,
        newForeign: ForeignAmount?,
        appCurrency: String,
        latestRateMicros: (String) -> Long?,
    ): Transaction {
        val old = before.foreign
        if (old == null && newForeign == null) return edited
        if (old != null && old.isLocked) return edited.copy(foreign = old, amount = before.amount)
        if (newForeign == null) return edited.copy(foreign = null)
        var fx = newForeign.unlockedCopy()
        if (old != null && old.currency == newForeign.currency) {
            fx = fx.copy(
                entryRateMicros = old.entryRateMicros ?: newForeign.entryRateMicros,
                entryRateDate = old.entryRateDate ?: newForeign.entryRateDate,
            )
        }
        val amount = latestRateMicros(fx.currency)?.let { FxConversion.convert(fx, it, appCurrency) } ?: edited.amount
        return edited.copy(foreign = fx, amount = amount)
    }
}
