package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.fx.FxMath
import com.arthurrios.finova.domain.model.BusinessDayRule
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.LocalDate
import java.time.YearMonth

/**
 * A wallet is a separate balance in another currency (docs/usd-wallet-plan.md). Port of
 * WalletModels.swift. Its money lives in its own tables, never in `transactions`, so no reader of
 * the main balance can see it by mistake.
 */
data class Wallet(
    val uuid: String,
    val name: String,
    /** ISO 4217, never the main (app) currency. */
    val currency: String,
    /** What the user already held when the wallet was created, in the wallet's minor units. */
    val openingBalanceMinor: Long,
    val openingDate: LocalDate,
    val sortOrder: Int = 0,
    val isArchived: Boolean = false,
    /** This account's conversion costs (defaults for its transfers; each transfer can override). */
    val costs: WalletCosts = WalletCosts.None,
    val isDeleted: Boolean = false,
    val createdAt: Long = 0,
)

enum class WalletEntryKind(val key: String, val sign: Int) {
    TransferIn("transfer_in", 1),
    TransferOut("transfer_out", -1),
    Income("income", 1),
    Expense("expense", -1),

    /** A signed correction ("I actually have US$ 12,30 more"). Not income, not spending. */
    Adjustment("adjustment", 1);

    companion object {
        fun fromKey(key: String?): WalletEntryKind? = entries.firstOrNull { it.key == key }
    }
}

enum class WalletSeriesKind(val key: String) {
    Recurring("recurring"),
    Installments("installments");

    companion object {
        fun fromKey(key: String?): WalletSeriesKind? = entries.firstOrNull { it.key == key }
    }
}

/** Where one entry sits in a repeat or installment series. */
data class WalletSeriesInfo(
    /** The uuid of the series' first entry. */
    val uuid: String,
    val kind: WalletSeriesKind,
    /** The month this row was scheduled for: its identity inside the series. */
    val period: YearMonth,
    val installmentNumber: Int? = null,
    val totalInstallments: Int? = null,
    /** Installments: the full purchase amount. */
    val originalAmountMinor: Long? = null,
    /** Repeat only: the last month the series runs to, set when a delete stops it. Null = runs on. */
    val endPeriod: YearMonth? = null,
)

data class WalletEntry(
    val uuid: String,
    val walletUuid: String,
    val kind: WalletEntryKind,
    /** Positive, in the wallet's currency (an [WalletEntryKind.Adjustment] may be negative). */
    val amountMinor: Long,
    val date: LocalDate,
    val title: String? = null,
    val category: String? = null,
    /** Set on both legs of a transfer. */
    val transferUuid: String? = null,
    /**
     * Main currency per 1 wallet unit × 1,000,000. Transfers: implied from the two amounts. Income:
     * the rate on the day received (history and the ≈ total only; no budget reads it).
     */
    val rateMicros: Long? = null,
    /** The other leg's money (transfers) or the value in the main currency on the day received. */
    val counterCurrency: String? = null,
    val counterAmountMinor: Long? = null,
    /**
     * Transfers: the market rate and the costs used for this one transfer. Display only. An income:
     * set only when the user typed its final value ("Enter final value"); [rateMicros] is then the
     * rate that value implies, and this keeps the rate the app had used.
     */
    val marketRateMicros: Long? = null,
    val costs: WalletCosts? = null,
    val feeMainMinor: Long? = null,
    val iofMainMinor: Long? = null,
    /** A part of a split income: the income's `transactions.id` and the part in the income's currency. */
    val splitOfTransactionId: Long? = null,
    val splitSourceMinor: Long? = null,
    /** Repeat or installments. Null on a one-off entry. */
    val series: WalletSeriesInfo? = null,
    /** The rule that moved [date] off a weekend, and the date the user picked. Null = exact date. */
    val businessDayRule: BusinessDayRule? = null,
    val unadjustedDate: LocalDate? = null,
    /** Paid by a card in the wallet's currency (Q1 = 4A). Stored, no screen uses it yet (as iOS). */
    val creditCardUuid: String? = null,
    val statementUuid: String? = null,
    val isDeleted: Boolean = false,
    /** Insertion order, for a stable sort among rows of one day (the iOS `id`). */
    val createdAt: Long = 0,
    /** Family groups: who added it. Read only, the store sets it on a write. */
    val createdByUid: String? = null,
    /** Set on a row of one of the wallet's cards (`WalletCards`): it is no row of `wallet_entries`. */
    val card: CardEntry? = null,
) {
    /** The value in the main currency was typed by the user, so no rate replaces it. */
    val hasFinalValue: Boolean
        get() = kind == WalletEntryKind.Income && transferUuid == null && marketRateMicros != null && counterAmountMinor != null

    /** A new amount keeps the rate of a typed final value, so that value grows or shrinks with it. */
    fun withAmount(newMinor: Long): WalletEntry {
        val value = counterAmountMinor
        if (transferUuid != null || marketRateMicros == null || value == null || amountMinor <= 0 || newMinor == amountMinor) {
            return copy(amountMinor = newMinor)
        }
        return copy(amountMinor = newMinor, counterAmountMinor = Math.round(value.toDouble() * newMinor / amountMinor))
    }

    val signedAmount: Long get() = if (kind == WalletEntryKind.Adjustment) amountMinor else kind.sign * amountMinor

    /**
     * The month the entry counts in: a series row in the month it was scheduled for (a business-day
     * shift can move its date into the next month), a card purchase in its budget month, any other row
     * in its date's month.
     */
    val monthAnchor: YearMonth get() = card?.month ?: series?.period ?: YearMonth.from(date)

    val isTransfer: Boolean get() = transferUuid != null
}

/** One side of a transfer: the main balance or a wallet. */
sealed interface WalletTransferSide {
    data object Main : WalletTransferSide
    data class Of(val walletUuid: String) : WalletTransferSide
}

/**
 * What one wallet's provider charges on a conversion. Units match the 1.7.0 FX fields exactly:
 * [spreadMicros] is app currency per 1 wallet unit × 1,000,000 (R$ 0,05 → 50_000); [feeBps] and
 * [iofBps] are basis points (0,38% → 38). [fixedFeeMinor] is in [fixedFeeCurrency].
 */
data class WalletCosts(
    val spreadMicros: Long = 0,
    val feeBps: Long = 0,
    /** Empty (null) until the user sets it. No legal rate is assumed. */
    val iofBps: Long? = null,
    val fixedFeeMinor: Long = 0,
    val fixedFeeCurrency: String? = null,
) {
    /** The same costs without spread, fee % and IOF (a transfer in one currency converts nothing). */
    fun withoutConversionCosts() = WalletCosts(fixedFeeMinor = fixedFeeMinor, fixedFeeCurrency = fixedFeeCurrency)

    companion object {
        val None = WalletCosts()

        /** The 1.7.0 defaults saved for this currency (provider difference + fee). IOF stays empty. */
        fun defaults(currency: String, diffMicros: Long, feeBps: Long) =
            WalletCosts(spreadMicros = diffMicros, feeBps = feeBps, iofBps = null, fixedFeeMinor = 0, fixedFeeCurrency = currency)
    }
}

/** The result of applying [WalletCosts] to one conversion. Fee and IOF are in the main currency. */
data class WalletCostBreakdown(
    val marketRateMicros: Long,
    /** The rate the provider really uses: market + spread when buying, market − spread when selling. */
    val providerRateMicros: Long,
    val feeMainMinor: Long,
    val iofMainMinor: Long,
    val fixedFeeMinor: Long,
    val fixedFeeCurrency: String?,
    /** What arrives on the receiving side, in its currency. */
    val netReceivedMinor: Long,
)

object WalletCostMath {
    /**
     * Main → wallet (buying): fee, IOF and a main-currency fixed fee come off the reais first, the
     * rest converts at market + spread, and a wallet-currency fixed fee comes off the result.
     * Wallet → main (selling): a wallet-currency fixed fee comes off first, the rest converts at
     * market − spread, then fee, IOF and a main-currency fixed fee come off the reais.
     */
    fun quote(
        sentMinor: Long,
        mainToWallet: Boolean,
        marketRateMicros: Long,
        costs: WalletCosts,
        walletCurrency: String,
        mainCurrency: String,
    ): WalletCostBreakdown {
        // Same currency on both sides: 1 = 1, and only a fixed fee can apply.
        val same = walletCurrency.uppercase() == mainCurrency.uppercase()
        val marketRateMicros = if (same) FxMath.MICROS_PER_UNIT else marketRateMicros
        val costs = if (same) costs.withoutConversionCosts() else costs
        val mainDigits = FxCurrency.digits(mainCurrency)
        val walletDigits = FxCurrency.digits(walletCurrency)
        val fixedCurrency = costs.fixedFeeCurrency ?: walletCurrency
        val fixedInMain = if (fixedCurrency == mainCurrency) costs.fixedFeeMinor else 0
        val fixedInWallet = if (fixedCurrency == mainCurrency) 0 else costs.fixedFeeMinor
        val spread = maxOf(0, costs.spreadMicros)
        fun bps(amount: Long, rate: Long?): Long =
            FxMath.roundHalfEven(BigDecimal.valueOf(amount).multiply(BigDecimal.valueOf(maxOf(0, rate ?: 0))).divide(BigDecimal(10_000)))
        if (mainToWallet) {
            val providerRate = marketRateMicros + spread
            val fee = bps(sentMinor, costs.feeBps)
            val iof = bps(sentMinor, costs.iofBps)
            val converting = maxOf(0, sentMinor - fee - iof - fixedInMain)
            val value = BigDecimal.valueOf(converting)
                .multiply(BigDecimal.valueOf(FxMath.MICROS_PER_UNIT))
                .movePointRight(walletDigits)
                .divide(BigDecimal.valueOf(maxOf(providerRate, 1)), 12, RoundingMode.HALF_EVEN)
                .movePointLeft(mainDigits)
            val net = maxOf(0, FxMath.roundHalfEven(value) - fixedInWallet)
            return WalletCostBreakdown(marketRateMicros, providerRate, fee, iof, costs.fixedFeeMinor, fixedCurrency, net)
        }
        val providerRate = FxMath.effectiveRateMicros(marketRateMicros, spread)
        val converting = maxOf(0, sentMinor - fixedInWallet)
        val gross = FxMath.convert(converting, providerRate, walletDigits, mainDigits)
        val fee = bps(gross, costs.feeBps)
        val iof = bps(gross, costs.iofBps)
        return WalletCostBreakdown(
            marketRateMicros, providerRate, fee, iof, costs.fixedFeeMinor, fixedCurrency,
            maxOf(0, gross - fee - iof - fixedInMain),
        )
    }
}

/** Errors a wallet write can raise (the iOS `WalletError`). */
class WalletException(val reason: Reason) : Exception(reason.name) {
    /** [Reason.SameCurrencyAsMain] is no longer raised (2.0 allows a wallet in the main currency). */
    enum class Reason { SameCurrencyAsMain, InvalidAmount, InvalidSides, NotFound, WriteFailed }
}
