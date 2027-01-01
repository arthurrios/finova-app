package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.ledger.MonthList
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.time.SeriesMonths
import java.time.LocalDate
import java.time.YearMonth

/**
 * The main account month by month, as its own dashboard card shows it, for [AllWallets] to add up.
 * [rows]: the ledger rows, statements included.
 */
class MainMonths(
    private val rows: List<Transaction> = emptyList(),
    private val offset: Long = 0,
    private val budgets: List<Budget> = emptyList(),
    private val allocations: List<AllocationRow> = emptyList(),
    private val statements: List<CreditCardStatement> = emptyList(),
    private val today: LocalDate,
) {
    private val current = YearMonth.from(today)
    private val stored = rows.filterNot { it.isCreditCardStatement }
    private val ids = stored.map { it.id }.toSet()
    private val limits = budgets.associate { it.month to it.amount }
    private val made = mutableMapOf<YearMonth, AllWallets.MainMonth>()
    private val commitments by lazy {
        Allocations.balanceCommitments(
            allocations, stored, statements, Allocations.statementsDue(rows), current, current.plusMonths(SeriesMonths.carouselOffsets.last.toLong()),
        )
    }
    // Every row: a split income keeps its whole amount, and the legs are still in.
    private val listed by lazy { MonthList.listed(rows).groupBy { YearMonth.from(it.date) } }

    fun balance(day: LocalDate): Long = LedgerCalculator.balanceOn(rows, offset, day)
    fun dailyBalances(month: YearMonth): List<Long> = LedgerCalculator.dailyBalances(rows, offset, month)

    fun month(month: YearMonth): AllWallets.MainMonth = made.getOrPut(month) {
        AllWallets.MainMonth(
            used = LedgerCalculator.monthlySummaries(rows, budgets, offset, listOf(month), today).single().usedValue,
            limit = limits[month],
            allocations = Allocations.withUsage(allocations, stored, month),
            offPlan = Allocations.unallocatedSpending(allocations, stored, month),
            commitment = commitments[month],
            deferredCardSpending = Allocations.deferredCardSpending(stored, statements, month),
        )
    }

    /** A month's list, or every month's (null). */
    fun rows(month: YearMonth?): List<Transaction> =
        (if (month == null) listed.values.flatten() else listed[month].orEmpty()).sortedWith(compareByDescending<Transaction> { it.date }.thenByDescending { it.id })

    fun exists(id: Long): Boolean = id in ids
}
