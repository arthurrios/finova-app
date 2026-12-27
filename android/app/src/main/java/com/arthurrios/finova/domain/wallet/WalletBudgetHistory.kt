package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRow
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
class WalletBudgetHistory(private val currency: String, private val wallets: WalletService) {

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
        val rescues = if (!includeWholeMonth) emptyMap() else wallets.currencyEntries(currency)
            .filter { !it.isDeleted && it.kind == WalletEntryKind.Income && it.category == TransactionCategory.Investments.key }
            .groupBy { it.monthAnchor }.mapValues { (_, list) -> list.sumOf { it.amountMinor } }
        val available = if (rescues.isEmpty()) emptyMap() else wallets.availableByMonth(currency)
        for (month in months) {
            for (line in wallets.categoryLines(currency, month)) {
                val category = WalletMath.category(line.categoryKey, isIncome = false)
                if (line.allocated > 0) allocations += AllocationRow(month = month, category = category, amount = line.allocated)
                if (line.used > 0) {
                    val byMonth = spent.getOrPut(category) { mutableMapOf() }
                    byMonth[month] = (byMonth[month] ?: 0) + line.used
                }
            }
            if (includeWholeMonth) {
                val budget = wallets.budgetAmount(currency, month)
                totals[month] = BudgetHistory.MonthTotal(
                    budget, wallets.usedTotal(currency, month),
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
        val rows = wallets.currencyEntries(currency).filter { it.kind == WalletEntryKind.Expense }.mapIndexed { index, entry ->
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
     * The next months, from the same figures the wallet's budget card shows. Wallets have no cards,
     * so nothing is deferred and no statement falls due. The balance is every wallet of the currency
     * at the month's last day, future entries included.
     */
    suspend fun forecast(today: LocalDate): BudgetForecast {
        val uuids = wallets.wallets(includeArchived = true).filter { it.currency == currency }.map { it.uuid }
        val current = YearMonth.from(today)
        return BudgetForecast((1..BudgetForecast.MONTHS_AHEAD).map { offset ->
            val month = current.plusMonths(offset.toLong())
            val lines = wallets.categoryLines(currency, month)
            val allocations = lines.filter { it.allocated > 0 }.map {
                BudgetAllocation(0, month, WalletMath.category(it.categoryKey, false), it.allocated, true, null, it.used)
            }
            val outside = lines.filter { it.allocated == 0L && it.used > 0 }.map { UnallocatedSpending(WalletMath.category(it.categoryKey, false), it.used) }
            val summary = UnallocatedSummary(
                month, wallets.budgetAmount(currency, month) ?: 0, allocations.sumOf { it.allocated }, outside.sumOf { it.spent },
            )
            val closing = if (uuids.isEmpty()) null else uuids.sumOf { wallets.balance(it, month.atEndOfMonth()) }
            BudgetForecastMonth.of(month, allocations, summary, outside, closing, deferredCardSpending = 0, statementsDue = 0)
        })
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
