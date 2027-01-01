package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.fx.FxMath

/**
 * The form that splits an amount for all wallets: one total and a slider for each account, each
 * limited by what the others took (rules, section 3), and the ready-made splits (section 11). Pure:
 * every change returns the new form. Nothing is saved here.
 */
data class SplitForm(
    val main: String,
    /** What the person typed for all wallets, in the main currency. 0: only parts, whose sum is the total. */
    val typed: Long,
    val parts: List<Part>,
    /** The ready-made split the parts follow. Null: split by hand. */
    val choice: WalletSplit?,
    /** The split new amounts start with. */
    val saved: WalletSplit = WalletSplit.None,
    val refusal: Refusal? = null,
    /** Where the total is saved: [PlanKey.ALL] or a view's key. Null: there is none, only the parts are set. */
    val totalKey: String? = PlanKey.ALL,
) {
    data class Part(
        /** [AllWallets.MAIN] or a plan's key. */
        val key: String,
        /** The accounts that share it: wallet uuids, or [AllWallets.MAIN]. */
        val ids: List<String>,
        val currency: String,
        /** Main currency per unit. Null: no rate yet, so there is only the field. */
        val rateMicros: Long?,
        /** In its own currency. */
        val amount: Long,
        val used: Long = 0,
    )

    /** More was typed than fits: [wanted] and [fits] in the part's own currency. */
    data class Refusal(val index: Int, val wanted: Long, val fits: Long)

    private val accounts get() = parts.map { WalletSplit.Account(it.ids, it.currency, if (it.currency == main) FxMath.MICROS_PER_UNIT else it.rateMicros) }

    private fun toMain(part: Part, amount: Long): Long? =
        if (part.currency == main) amount else part.rateMicros?.let { FxConversion.convert(amount, part.currency, it, main) }

    /** A part in the main currency. 0 while its rate is unknown. */
    fun inMain(index: Int): Long = toMain(parts[index], parts[index].amount) ?: 0

    val sum: Long get() = parts.indices.sumOf(::inMain)
    val total: Long get() = maxOf(typed, sum)
    /** With a total the sliders show; without one the parts are typed and add up to it. */
    val hasTotal: Boolean get() = typed > 0
    val notInAWallet: Long get() = total - sum

    /** How far a slider goes, in the main currency: the total without the other parts. */
    fun limit(index: Int): Long = maxOf(0, total - (sum - inMain(index)))

    /** The same in the part's own money. */
    fun fits(index: Int): Long = parts[index].let { p -> if (p.currency == main) limit(index) else p.rateMicros?.let { WalletSplit.floorTo(limit(index), p.currency, it, main) } ?: 0 }

    /** The part took everything the others left. */
    fun isFull(index: Int): Boolean = parts[index].amount == fits(index)

    fun canSlide(index: Int): Boolean = hasTotal && (parts[index].currency == main || parts[index].rateMicros != null)

    val isPercent: Boolean get() = choice is WalletSplit.Percent

    fun percent(index: Int): Int = (choice as? WalletSplit.Percent)?.let { c -> parts[index].ids.sumOf { c.shares[it] ?: 0 } } ?: 0
    fun percentLimit(index: Int): Int = 100 - (parts.indices.sumOf(::percent) - percent(index))

    // ---- Changing ------------------------------------------------------------------------------

    private fun filled(choice: WalletSplit, typed: Long = this.typed): SplitForm {
        val amounts = WalletSplit.parts(choice, accounts, typed, main)
        return copy(typed = typed, choice = choice, refusal = null, parts = parts.mapIndexed { i, p -> p.copy(amount = amounts[i]) })
    }

    /** Another total: parts that follow a ready-made split are filled in again, hand-made ones stay. */
    fun withTotal(value: Long): SplitForm =
        if (value > 0 && choice != null && choice != WalletSplit.None) filled(choice, value) else copy(typed = value, refusal = null)

    /** A typed total is never lower than the parts. */
    fun settled(): SplitForm = if (typed in 1 until sum) copy(typed = sum) else this

    /** One of the four buttons. */
    fun choosing(next: WalletSplit): SplitForm {
        if (total <= 0) return copy(choice = next, refusal = null)
        val form = if (typed > 0) settled() else copy(typed = sum)
        return form.filled(next)
    }

    /** "By percentage" opens with the saved shares, else with the ones the parts have, else with equal ones. */
    fun choosingPercent(): SplitForm = choosing(
        when {
            saved is WalletSplit.Percent -> saved
            total > 0 && sum > 0 -> WalletSplit.Percent(parts.indices.associate { parts[it].ids.first() to (inMain(it) * 100 / total).toInt() }.toMutableMap().also { shares ->
                // All of it is in wallets: a percent lost by rounding goes to the first account.
                val left = 100 - shares.values.sum()
                if (notInAWallet == 0L && left > 0) parts.indices.firstOrNull { parts[it].amount > 0 }?.let { shares.merge(parts[it].ids.first(), left, Int::plus) }
            }.filterValues { it > 0 })
            else -> parts.flatMap { it.ids }.let { ids -> WalletSplit.Percent(ids.mapIndexed { i, id -> id to 100 / ids.size + if (i < 100 % ids.size) 1 else 0 }.toMap().filterValues { it > 0 }) }
        },
    )

    fun withPercent(index: Int, value: Int): SplitForm {
        val now = (choice as? WalletSplit.Percent)?.shares ?: return this
        val ids = parts[index].ids
        val next = (now - ids.toSet()) + (ids.first() to value.coerceIn(0, percentLimit(index)))
        return choosing(WalletSplit.Percent(next.filterValues { it > 0 }))
    }

    private fun put(index: Int, amount: Long) = parts.mapIndexed { i, p -> if (i == index) p.copy(amount = amount) else p }

    /** An exact amount, typed in the part's own money. Above what fits, what fits is used. */
    fun withPart(index: Int, value: Long): SplitForm {
        val asked = maxOf(0, value)
        if (!canSlide(index)) return copy(parts = put(index, asked), choice = null, refusal = null)
        // Its own share is out of the limit, so the limit doesn't depend on what it has now.
        val fits = fits(index)
        return copy(parts = put(index, minOf(asked, fits)), choice = null, refusal = if (asked > fits) Refusal(index, asked, fits) else null)
    }

    /** "Make the total X": room for what was typed. */
    fun wantedTotal(refusal: Refusal): Long = total - inMain(refusal.index) + (toMain(parts[refusal.index], refusal.wanted) ?: 0)
    fun acceptingRefusal(): SplitForm = refusal?.let { copy(typed = wantedTotal(it), parts = put(it.index, it.wanted), refusal = null) } ?: this

    /** About 1/200 of the total: 1, 2, 5 or 10 times a power of ten, at least one whole unit. */
    val step: Long
        get() {
            val unit = pow10(FxCurrency.digits(main))
            val share = total / 200.0
            var power = 1L
            while (power * 10 <= share) power *= 10
            return maxOf(unit, listOf(1, 2, 5, 10).map { it * power }.first { it >= share })
        }

    /** The slider: [value] in the main currency, in round steps that stop exactly on the limit. */
    fun slidTo(index: Int, value: Long): SplitForm {
        if (isPercent) return if (total <= 0) this else withPercent(index, Math.round(value * 100.0 / total).toInt())
        val limit = limit(index)
        var v = Math.round(value.toDouble() / step) * step
        if (v > limit || limit - v < step / 2.0) v = limit
        val part = parts[index]
        val amount = when {
            part.currency == main -> v
            v >= limit -> fits(index)
            else -> minOf(FxConversion.convert(v, part, main), fits(index))
        }
        return copy(parts = put(index, maxOf(0, amount)), choice = null, refusal = null)
    }

    fun nudged(index: Int, by: Int): SplitForm =
        if (isPercent) withPercent(index, percent(index) + by) else slidTo(index, (inMain(index) + by * step).coerceIn(0, limit(index)))

    /** "Split every amount like this" is on while the chosen split is the saved one. */
    val isForEvery: Boolean get() = choice != null && choice == saved

    /** What to save: the plan key of each part, and [totalKey] for the total. */
    val amounts: Map<String, Long> get() = parts.associate { it.key to it.amount } + listOfNotNull(totalKey?.let { it to typed })

    companion object {
        private fun pow10(n: Int): Long { var p = 1L; repeat(n) { p *= 10 }; return p }

        private fun FxConversion.convert(minor: Long, part: Part, main: String): Long {
            val rate = part.rateMicros ?: return 0
            return java.math.BigDecimal.valueOf(minor).movePointLeft(FxCurrency.digits(main)).movePointRight(6 + FxCurrency.digits(part.currency))
                .divide(java.math.BigDecimal.valueOf(rate), 0, java.math.RoundingMode.HALF_UP).toLong()
        }

        /**
         * The form as it opens. Parts above the typed total open with the total at their sum. An amount
         * with no total and no part yet follows the saved split from the start.
         */
        fun opening(main: String, typed: Long, parts: List<Part>, saved: WalletSplit, totalKey: String? = PlanKey.ALL): SplitForm {
            val now = WalletSplit.current(saved, parts.flatMap { it.ids })
            val form = SplitForm(main, typed, parts, null, now, totalKey = totalKey).settled()
            if (form.total == 0L) return form.copy(choice = now)
            return form.copy(choice = form.followed())
        }
    }

    /** The ready-made split the parts are now: the saved one first. */
    private fun followed(): WalletSplit? {
        val amounts = parts.map { it.amount }
        val one = parts.filter { it.amount > 0 }.singleOrNull()?.ids?.first()?.let(WalletSplit::One)
        return listOfNotNull(saved, WalletSplit.None, one, WalletSplit.Equal).firstOrNull { WalletSplit.follows(it, accounts, total, amounts, main) }
    }
}
