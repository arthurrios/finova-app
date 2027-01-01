package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.allocation.BalanceCommitment
import com.arthurrios.finova.domain.allocation.CategorySpendHistory
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.allocation.UnallocatedSpending
import com.arthurrios.finova.domain.allocation.UnallocatedSummary
import com.arthurrios.finova.domain.history.BudgetForecast
import com.arthurrios.finova.domain.history.BudgetForecastMonth
import com.arthurrios.finova.domain.history.BudgetHistory
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth
import java.time.temporal.ChronoUnit

/**
 * The budget history of one wallet currency. Port of WalletBudgetHistory.swift. Returns the same
 * [BudgetHistory] / [BudgetForecast] as the main ledger's reader, so the history screen shows it
 * unchanged, in that currency. Every figure comes from [WalletService] (the wallet budget card's
 * own numbers). Only `expense` entries are spending, so a transfer is never counted.
 */
class WalletBudgetHistory(
    private val currency: String,
    private val wallets: WalletService,
    /** Wallets not counted: one of the person's own views ([WalletView]) shows only some. */
    private val leavingOut: Set<String> = emptySet(),
) {
    private val shown: ((Wallet) -> Boolean)? = if (leavingOut.isEmpty()) null else { wallet -> wallet.uuid !in leavingOut }

    /** A plan counts in a month when an open wallet shown follows it, as in [AllWallets]. */
    private fun isShown(plans: WalletPlans, month: YearMonth) = shown == null || plans.followers(currency, month).any { !it.isArchived && shown.invoke(it) }

    private fun followers(plans: WalletPlans, month: YearMonth) = plans.followers(currency, month).filter { shown == null || shown.invoke(it) }.map { it.uuid }

    private fun lines(plans: WalletPlans, month: YearMonth) = if (isShown(plans, month)) plans.lines(currency, month, shown) else emptyList()

    private fun budget(plans: WalletPlans, month: YearMonth): Long? = if (isShown(plans, month)) plans.limit(currency, month) else null

    /** The wallet entries behind the rows [expenses] returned, by the row's (negative) id. */
    var entryUuids: Map<Long, String> = emptyMap()
        private set

    suspend fun history(today: LocalDate, includeWholeMonth: Boolean = true): BudgetHistory {
        val current = YearMonth.from(today)
        val firstPlanned = plannedMonths().filter { it <= current }.minOrNull()
        val span = firstPlanned?.let { ChronoUnit.MONTHS.between(it, current).toInt() + 1 } ?: 0
        val count = span.coerceAtLeast(BudgetHistory.MINIMUM_WINDOW_MONTHS).coerceAtMost(BudgetHistory.MAXIMUM_WINDOW_MONTHS)
        val months = (count - 1 downTo 0).map { current.minusMonths(it.toLong()) }

        val allocations = mutableListOf<AllocationRow>()
        val spent = mutableMapOf<TransactionCategory, MutableMap<YearMonth, Long>>()
        val totals = mutableMapOf<YearMonth, BudgetHistory.MonthTotal>()
        val plans = wallets.plans()
        val rescues = if (!includeWholeMonth) emptyMap() else plans.entries(currency, shown)
            .filter { !it.isDeleted && it.kind == WalletEntryKind.Income && it.category == TransactionCategory.Investments.key }
            .groupBy { it.monthAnchor }.mapValues { (_, list) -> list.sumOf { it.amountMinor } }
        val available = if (rescues.isEmpty()) emptyMap() else wallets.availableByMonth(currency, shown)
        for (month in months) {
            for (line in lines(plans, month)) {
                val category = WalletMath.category(line.categoryKey, isIncome = false)
                if (line.allocated > 0) allocations += AllocationRow(month = month, category = category, amount = line.allocated)
                if (line.used > 0) {
                    val byMonth = spent.getOrPut(category) { mutableMapOf() }
                    byMonth[month] = (byMonth[month] ?: 0) + line.used
                }
            }
            if (includeWholeMonth) {
                val budget = budget(plans, month)
                totals[month] = BudgetHistory.MonthTotal(
                    budget, plans.used(currency, month, shown),
                    invested = spent[TransactionCategory.Investments]?.get(month) ?: 0L,
                    rescued = BudgetHistory.rescueInBudget(budget, available[month] ?: 0L, rescues[month] ?: 0L),
                )
            }
        }
        return BudgetHistory.of(months, current, allocations, spent, totals)
    }

    /** The currency's `expense` entries as read-only rows. Each has its own negative id. */
    suspend fun expenses(): List<Transaction> {
        val ids = mutableMapOf<Long, String>()
        val rows = wallets.currencyEntries(currency, shown).filter { it.kind == WalletEntryKind.Expense }.mapIndexed { index, entry ->
            val id = -(index + 1L)
            ids[id] = entry.uuid
            val category = WalletMath.category(entry.category, isIncome = false)
            Transaction(
                id = id, title = entry.title?.takeIf { it.isNotBlank() } ?: category.key, category = category,
                type = TransactionType.Expense, amount = entry.amountMinor, date = entry.date, budgetMonth = entry.monthAnchor,
            )
        }
        entryUuids = ids
        return rows
    }

    /**
     * The next months, from the same figures the wallet's budget card shows. The balance is every wallet of the currency
     * at the month's last day, future entries included.
     */
    suspend fun forecast(today: LocalDate): BudgetForecast {
        val current = YearMonth.from(today)
        val commitments = commitments(today, current.plusMonths(BudgetForecast.MONTHS_AHEAD.toLong()))
        val plans = wallets.plans()
        return BudgetForecast((1..BudgetForecast.MONTHS_AHEAD).map { offset ->
            val month = current.plusMonths(offset.toLong())
            val lines = lines(plans, month)
            val allocations = lines.filter { it.allocated > 0 }.map {
                BudgetAllocation(0, month, WalletMath.category(it.categoryKey, false), it.allocated, true, null, it.used)
            }
            val outside = lines.filter { it.allocated == 0L && it.used > 0 }.map { UnallocatedSpending(WalletMath.category(it.categoryKey, false), it.used) }
            val summary = UnallocatedSummary(
                month, budget(plans, month) ?: 0, allocations.sumOf { it.allocated }, outside.sumOf { it.spent },
            )
            BudgetForecastMonth.of(
                month, allocations, summary, outside, closingBalance(month),
                deferredCardSpending = commitments[month]?.outstandingCard ?: 0,
                statementsDue = plans.cards.bills(followers(plans, month), month),
                reservedPlan = commitments[month]?.reservedPlan,
            )
        })
    }

    // ---- The card's projection -----------------------------------------------------------------

    /**
     * What the currency's plan takes off its balance, for every month from the current one through
     * [through]: like the main account, a month ahead carries the plans of the months before it.
     * The wallets' own cards count as in the main account. No entry for a closed month.
     */
    suspend fun commitments(today: LocalDate, through: YearMonth): Map<YearMonth, BalanceCommitment> {
        val plans = wallets.plans()
        val followers = followers(plans, YearMonth.from(today))
        val plan = Allocations.PlanSoFar()
        val out = linkedMapOf<YearMonth, BalanceCommitment>()
        var month = YearMonth.from(today)
        while (month <= through) {
            plan.add(month, lines(plans, month).filter { it.allocated > 0 }.map {
                BudgetAllocation(0, month, WalletMath.category(it.categoryKey, false), it.allocated, true, null, it.used)
            }, plans.cards.bills(followers, month))
            out[month] = plan.commitment(plans.cards.owed(followers, month))
            month = month.plusMonths(1)
        }
        return out
    }

    /**
     * The balance at the end of [month] of every wallet of the currency. The budget is the
     * currency's, so its projection starts from all of the currency's money, not from one wallet's.
     */
    suspend fun closingBalance(month: YearMonth): Long? {
        val uuids = followers(wallets.plans(), month)
        return if (uuids.isEmpty()) null else uuids.sumOf { wallets.balance(it, month.atEndOfMonth()) }
    }

    /** Used / allocated per category over the closed months before [month], as the main account's explainer reads them. */
    suspend fun spendHistories(month: YearMonth, today: LocalDate): Map<TransactionCategory, CategorySpendHistory> {
        val current = YearMonth.from(today)
        val rows = wallets.allocationRows(currency)
        val entries = wallets.currencyEntries(currency)
        val ratios = mutableMapOf<TransactionCategory, MutableMap<YearMonth, Double>>()
        (1..CategorySpendHistory.SAMPLE_WINDOW).map { current.minusMonths(it.toLong()) }.filter { it < month }.forEach { closed ->
            WalletMath.categoryLines(closed, rows, entries).filter { it.allocated > 0 }
                .forEach { ratios.getOrPut(WalletMath.category(it.categoryKey, false)) { mutableMapOf() }[closed] = it.used.toDouble() / it.allocated }
        }
        return ratios.mapValues { CategorySpendHistory(it.value) }
    }

    /** Months with a budget or an allocation set, and the month follows-income starts. */
    private suspend fun plannedMonths(): List<YearMonth> {
        val budgets = wallets.budgetRows(currency).filter { it.amount > 0 }.map { it.month }
        val allocations = wallets.allocationRows(currency).filter { it.amount > 0 }.map { it.month }
        val follows = wallets.followSettings(currency)
        val start = if (follows.isEnabled) listOfNotNull(follows.startMonth) else emptyList()
        return budgets + allocations + start
    }
}
