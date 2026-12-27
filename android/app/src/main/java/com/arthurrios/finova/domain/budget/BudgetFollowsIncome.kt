package com.arthurrios.finova.domain.budget

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import java.time.YearMonth

/**
 * "Budget follows income": when on, a month's budget is that month's income × a percent. Port of
 * the pure rules in BudgetFollowsIncomeService.swift.
 *
 * Rules (Arthur, 2026-11-26):
 * - One switch and one percent (default 100).
 * - It applies from the month it was turned on; past months only if the user picked that.
 * - A single month can opt out: it then keeps a fixed budget, typed as before.
 * - A current or future month with no income gets a budget of 0; a PAST month with no income
 *   keeps its old budget.
 * - Turning it off leaves the rows as they are (they become fixed budgets).
 * - One month can follow on its own, with the switch off or before its start month (Arthur,
 *   2026-12-26): saving a month with "Use this amount" links it to 100% of its income.
 * - Months saved from income before links existed are linked once, without a new save: their budget
 *   equals their income to the cent ([monthsSavedFromIncome]). Not for a user who turned the switch off.
 * - A linked month whose budget was changed elsewhere (typed on another device, a restore) is
 *   unlinked, never written over ([monthsChangedElsewhere]).
 *
 * The budgets it sets are ordinary budget rows, so every reader sees them with no change.
 */
object BudgetFollowsIncome {

    data class Settings(
        val isEnabled: Boolean = false,
        /** Whole percent of income, e.g. 80 for 80%. */
        val percent: Int = 100,
        /** First month it applies to. Null means this month. */
        val startMonth: YearMonth? = null,
        /** Months that keep a fixed budget while the switch is on. */
        val optedOutMonths: Set<YearMonth> = emptySet(),
        /** Months linked to their income one by one (at 100%), whatever the switch says. */
        val linkedMonths: Set<YearMonth> = emptySet(),
    ) {
        /** Whether the switch itself covers this month. */
        fun switchCovers(month: YearMonth, currentMonth: YearMonth): Boolean =
            isEnabled && month >= (startMonth ?: currentMonth) && month !in optedOutMonths

        /** The percent of income this month's budget gets. */
        fun percentFor(month: YearMonth): Int = if (month in linkedMonths) 100 else percent

        /** The month keeps the amount the user typed, or stays empty after a delete. */
        fun fixed(months: Collection<YearMonth>): Settings = copy(
            linkedMonths = linkedMonths - months.toSet(),
            optedOutMonths = if (isEnabled) optedOutMonths + months else optedOutMonths,
        )

        fun linked(month: YearMonth): Settings = copy(linkedMonths = linkedMonths + month, optedOutMonths = optedOutMonths - month)

        /** Back to what the switch says for the month. */
        fun rejoined(month: YearMonth): Settings = copy(linkedMonths = linkedMonths - month, optedOutMonths = optedOutMonths - month)
    }

    val PERCENT_RANGE = 1..200
    val PERCENT_PRESETS = listOf(50, 60, 70, 80, 90, 100)

    /** `income × percent`, rounded half up to whole minor units. */
    fun budget(income: Long, percent: Int): Long =
        if (income <= 0 || percent <= 0) 0 else (income * percent + 50) / 100

    /**
     * Money that came in during a month. Card rows are left out (a card refund is not money
     * received), and so are rows that only balance another row: both sides of a statement payment,
     * cancellation refunds and early payments. Early-paid installments are already settled. A
     * foreign-currency income counts with its app-currency amount.
     */
    fun isCountedIncome(tx: Transaction): Boolean =
        tx.type == TransactionType.Income && tx.creditCardId == null && !tx.isCreditCardStatement &&
            tx.statementPaymentId == null && !tx.isStatementPayment && !tx.isCancellationRefund &&
            !tx.isEarlyPayment && !tx.isSettledEarly

    /** Counted income per budget month. */
    fun incomeByMonth(rows: List<Transaction>): Map<YearMonth, Long> =
        rows.filter(::isCountedIncome).groupBy { it.budgetMonth }.mapValues { (_, list) -> list.sumOf { it.amount } }

    /**
     * Money available per month: counted income, minus reais sent to wallets (Q4 = (b),
     * docs/usd-wallet-plan.md §5). A negative month shows 0 and carries into the next. Reais received
     * from a wallet are already income rows. With no wallet this equals [incomeByMonth].
     */
    fun availableByMonth(rows: List<Transaction>): Map<YearMonth, Long> =
        com.arthurrios.finova.domain.wallet.WalletMath.netAvailable(
            incomeByMonth(rows), com.arthurrios.finova.domain.wallet.WalletMath.mainTransfersOutByMonth(rows),
        )

    /**
     * The budget each following month must have, only where the stored value differs. Covers every
     * month from the start through the later of this month and the last month with income.
     */
    fun targets(
        rows: List<Transaction>,
        settings: Settings,
        existing: Map<YearMonth, Long>,
        currentMonth: YearMonth,
    ): Map<YearMonth, Long> {
        if (!settings.isEnabled && settings.linkedMonths.isEmpty()) return emptyMap()
        val byMonth = availableByMonth(rows)
        val last = maxOf(currentMonth, byMonth.keys.maxOrNull() ?: currentMonth)
        val start = settings.startMonth ?: currentMonth
        val out = linkedMapOf<YearMonth, Long>()
        val covered = if (settings.isEnabled) BudgetRange.months(start, last).filter { it !in settings.optedOutMonths } else emptyList()
        for (month in (settings.linkedMonths + covered).sorted()) {
            val income = byMonth[month] ?: 0
            if (month < currentMonth && income <= 0) continue
            val target = budget(income, settings.percentFor(month))
            if (existing[month] != target) out[month] = target
        }
        return out
    }

    /**
     * Whether [month]'s budget is set from income right now. It matches the months [targets]
     * writes: a past month with no income keeps its old budget, and so does a month after both this
     * month and the last month with income. Neither counts as following.
     */
    fun follows(month: YearMonth, settings: Settings, incomeByMonth: Map<YearMonth, Long>, currentMonth: YearMonth): Boolean {
        if (month !in settings.linkedMonths && !settings.switchCovers(month, currentMonth)) return false
        if (month < currentMonth) return (incomeByMonth[month] ?: 0) > 0
        val lastMonth = maxOf(currentMonth, incomeByMonth.keys.maxOrNull() ?: currentMonth)
        return month <= lastMonth
    }

    /**
     * The months whose budget is their income to the cent, saved before links existed. Turned off
     * after being used ([enabled] always sets the start month): the user chose fixed budgets, so
     * nothing starts to follow again on its own. An opted-out month was typed by hand: it stays fixed.
     */
    fun monthsSavedFromIncome(
        existing: Map<YearMonth, Long>, income: Map<YearMonth, Long>, settings: Settings, currentMonth: YearMonth,
    ): Set<YearMonth> {
        if (!settings.isEnabled && settings.startMonth != null) return emptySet()
        return existing.filter { (month, amount) ->
            amount > 0 && income[month] == amount && !settings.switchCovers(month, currentMonth) && month !in settings.optedOutMonths
        }.keys.toSet()
    }

    /**
     * Linked months that hold neither what the last recompute left ([lastAmounts]) nor their income:
     * something else set them, so that amount stays.
     */
    fun monthsChangedElsewhere(
        settings: Settings, lastAmounts: Map<YearMonth, Long>, existing: Map<YearMonth, Long>, income: Map<YearMonth, Long>,
    ): Set<YearMonth> = settings.linkedMonths.filter { month ->
        val left = lastAmounts[month] ?: return@filter false
        existing[month] != left && existing[month] != budget(income[month] ?: 0, settings.percentFor(month))
    }.toSet()

    /** What a recompute remembers between runs, next to the settings. */
    data class LinkMemory(
        /** The budget each linked month had after the last recompute. */
        val amounts: Map<YearMonth, Long> = emptyMap(),
        /** Whether the older months were already looked at ([monthsSavedFromIncome]). */
        val didLinkOlderMonths: Boolean = false,
    )

    data class Recompute(val settings: Settings, val targets: Map<YearMonth, Long>, val memory: LinkMemory)

    /**
     * One recompute: links older months once, lets go of months changed elsewhere, then finds what to
     * write. The one look waits until there are budgets and income, so an empty first launch does not
     * use it up.
     */
    fun recompute(
        rows: List<Transaction>, settings: Settings, memory: LinkMemory, existing: Map<YearMonth, Long>, currentMonth: YearMonth,
    ): Recompute {
        val income = availableByMonth(rows)
        val looksBack = !memory.didLinkOlderMonths && existing.isNotEmpty() && income.isNotEmpty()
        var s = settings
        if (looksBack) s = s.copy(linkedMonths = s.linkedMonths + monthsSavedFromIncome(existing, income, s, currentMonth))
        val changed = monthsChangedElsewhere(s, memory.amounts, existing, income)
        if (changed.isNotEmpty()) s = s.fixed(changed)
        val targets = targets(rows, s, existing, currentMonth)
        val amounts = (existing + targets).filterKeys { it in s.linkedMonths }
        return Recompute(s, targets, LinkMemory(amounts, memory.didLinkOlderMonths || looksBack))
    }

    /**
     * What one "Add" writes while the switch is on (Arthur, 2026-12-11): the amount is not typed,
     * each month gets its income × percent. Port of iOS BudgetsViewModel.followIncomeSave.
     */
    data class AddPlan(
        /** Month → income × percent, only for months with income: nothing is saved as 0. */
        val amounts: Map<YearMonth, Long>,
        /** Months in [amounts] that already hold a different budget: the user picks replace or keep. */
        val conflicts: List<YearMonth>,
        /** False when the picked (first) month has no income: nothing is saved. */
        val firstMonthHasIncome: Boolean,
    )

    /** A month that already holds this same amount is no conflict. */
    fun addPlan(
        months: List<YearMonth>,
        percent: Int,
        incomeByMonth: Map<YearMonth, Long>,
        existing: Map<YearMonth, Long>,
    ): AddPlan {
        val amounts = linkedMapOf<YearMonth, Long>()
        for (month in months) {
            val amount = budget(incomeByMonth[month] ?: 0, percent)
            if (amount > 0) amounts[month] = amount
        }
        val conflicts = amounts.keys.sorted().filter { month -> existing[month]?.let { it != amounts[month] } ?: false }
        return AddPlan(amounts, conflicts, firstMonthHasIncome = months.firstOrNull()?.let { it in amounts } ?: false)
    }

    /** Turning it on: from this month, or from the first month with income when past months count. */
    fun enabled(settings: Settings, percent: Int, includePastMonths: Boolean, rows: List<Transaction>, currentMonth: YearMonth): Settings {
        val first = incomeByMonth(rows).keys.minOrNull()
        val start = if (includePastMonths) minOf(currentMonth, first ?: currentMonth) else currentMonth
        return settings.copy(
            isEnabled = true,
            percent = percent,
            startMonth = start,
            // Months typed by hand before keep their opt-out only from here on.
            optedOutMonths = settings.optedOutMonths.filter { it >= start }.toSet(),
        ).withoutCoveredLinks(currentMonth)
    }
    /** The switch, with its percent, takes over the linked months it covers. */
    fun Settings.withoutCoveredLinks(currentMonth: YearMonth): Settings =
        copy(linkedMonths = linkedMonths.filterNot { switchCovers(it, currentMonth) }.toSet())
}
