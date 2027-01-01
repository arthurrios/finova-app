package com.arthurrios.finova.data

import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.allocation.AllocationRepeats
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.domain.wallet.PlanRepeat
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.budgets.WalletBudgetsSource
import kotlinx.coroutines.flow.first
import java.time.LocalDate
import java.time.YearMonth

/**
 * Saves what the split form says: the total for all wallets and the part of each account, all or
 * nothing. Main's part goes to the main budget tables, the others to the currency ones under their
 * plan's key. Each row keeps its own repeat, and only what changed is written.
 */
class AllWalletsPlanWriter(
    private val wallets: WalletService,
    private val finance: FinanceRepository,
    private val allocations: AllocationRepository,
    private val transaction: suspend (suspend () -> Unit) -> Unit,
    /** Main's limit stops following the income in these months. */
    private val optOutMain: (Collection<YearMonth>) -> Unit = {},
    private val today: () -> LocalDate = LocalDate::now,
) {
    /** [amounts] by plan key ([AllWallets.MAIN] and [PlanKey.ALL] too), in each plan's money. 0 takes it away. */
    data class Change(
        val month: YearMonth,
        /** Null: the month's limit. */
        val category: TransactionCategory?,
        val amounts: Map<String, Long>,
        val repeat: PlanRepeat,
        /** What the form opened with: an amount that is the same and repeats the same is not written. */
        val before: Map<String, Long>,
        val repeatBefore: PlanRepeat?,
    )

    suspend fun save(changes: List<Change>) {
        if (changes.isEmpty()) return
        // First, so an income that comes in meanwhile doesn't write over the new limit.
        for (c in changes) if (c.category == null && (c.amounts[AllWallets.MAIN] ?: 0) != (c.before[AllWallets.MAIN] ?: 0)) optOutMain(months(c.month, c.repeat))
        transaction {
            for (change in changes) {
                val repeat = if (change.month < YearMonth.from(today())) PlanRepeat.Once else change.repeat
                for ((key, amount) in change.amounts) {
                    val had = change.before[key] ?: 0
                    if (change.category == null) {
                        if (amount == had && (amount == 0L || repeat == change.repeatBefore)) continue
                        if (key == AllWallets.MAIN) mainLimit(change.month, amount, repeat) else limit(key, change.month, amount, repeat)
                    } else {
                        if (amount == had && (amount == 0L || repeat == repeatOf(key, change.category, change.month))) continue
                        if (key == AllWallets.MAIN) mainAllocation(change.category, change.month, amount, repeat)
                        else allocation(key, change.category, change.month, amount, repeat)
                    }
                }
            }
        }
        // Told again once it is all in the database: what was said in the middle read the old rows.
        wallets.markChanged()
    }

    /** The repeat an amount has in [month]. Null when it has none there. */
    suspend fun repeatOf(key: String, category: TransactionCategory, month: YearMonth): PlanRepeat? {
        if (key == AllWallets.MAIN) {
            val rows = allocations.all.first()
            val row = mainRow(rows, category, month) ?: return null
            return PlanRepeat.of(row, Allocations.isPartOfSeries(rows, row.id), month)
        }
        val plan = wallets.allocationPlan(key, category.key)
        if (plan.amount(month) <= 0) return null
        return PlanRepeat.of(plan.repeatRow(month), plan.repeats(month), month)
    }

    private fun mainRow(rows: List<AllocationRow>, category: TransactionCategory, month: YearMonth) =
        Allocations.live(rows).firstOrNull { it.month == month && it.category == category }

    // ---- The month's limit ---------------------------------------------------------------------

    private fun months(month: YearMonth, repeat: PlanRepeat): List<YearMonth> =
        if (repeat == PlanRepeat.Once || month < YearMonth.from(today())) listOf(month)
        else generateSequence(month) { it.plusMonths(1) }.takeWhile { it <= maxOf(month, YearMonth.from(today()).plusMonths(MONTHS_AHEAD)) }.toList()

    private suspend fun mainLimit(month: YearMonth, amount: Long, repeat: PlanRepeat) {
        val months = months(month, repeat)
        if (amount > 0) {
            if (months.size == 1) finance.setBudget(Budget(month, amount)) else finance.setBudgets(months, amount)
        } else {
            val last = if (repeat == PlanRepeat.Once) month else null
            for (row in finance.budgets.first()) if (row.month >= month && (last == null || row.month <= last)) finance.deleteBudget(row.month)
        }
    }

    /** A plan's amount holds until the next one, so "only this month" writes the old one again in the month after. */
    private suspend fun limit(key: String, month: YearMonth, amount: Long, repeat: PlanRepeat) {
        val next = month.plusMonths(1)
        val rows = wallets.budgetRows(key)
        if (repeat == PlanRepeat.Once) {
            val after = wallets.budgetAmount(key, next) ?: 0
            WalletBudgetsSource(key, wallets, today).optOut(listOf(month))
            wallets.setBudget(key, month, amount)
            if (rows.none { it.month == next }) wallets.setBudget(key, next, after)
        } else {
            WalletBudgetsSource(key, wallets, today).apply {
                if (key != PlanKey.ALL && currentFollow().isEnabled) disableFollow()
                optOut(currentFollow().linkedMonths.filter { it >= month } + month)
            }
            for (row in rows) if (row.month > month) wallets.deleteBudget(key, row.month)
            if (amount > 0 || rows.any { it.month < month && it.amount > 0 }) wallets.setBudget(key, month, amount) else wallets.deleteBudget(key, month)
        }
    }

    // ---- A category ----------------------------------------------------------------------------

    /** The amount for one time: a weekly repeat falls on a month several times. */
    private fun perTime(amount: Long, repeat: PlanRepeat.From, month: YearMonth): Long {
        if (repeat.pattern.unit != RepeatPattern.Unit.Week) return amount
        val times = AllocationRepeats.count(com.arthurrios.finova.domain.series.RepeatRule("", repeat.pattern, repeat.start), month)
        return amount / times.coerceAtLeast(1)
    }

    private suspend fun mainAllocation(category: TransactionCategory, month: YearMonth, amount: Long, repeat: PlanRepeat) {
        val rows = allocations.all.first()
        val row = mainRow(rows, category, month)
        val now = row?.let { PlanRepeat.of(it, Allocations.isPartOfSeries(rows, it.id), month) }
        when {
            amount <= 0 -> if (row != null) allocations.delete(row.id, if (repeat == PlanRepeat.Once) AllocationEditScope.ThisOnly else AllocationEditScope.ThisAndLater)
            repeat is PlanRepeat.Once ->
                if (row == null) allocations.create(category, amount, month, repeating = false, endMonth = null, today = today())
                else allocations.edit(row.id, if (row.repeat == null) amount else amount / (row.amount / AllocationRepeats.perTime(row)).coerceAtLeast(1), AllocationEditScope.ThisOnly)
            repeat is PlanRepeat.From && row != null && now == repeat -> allocations.edit(row.id, perTime(amount, repeat, month), AllocationEditScope.ThisAndLater)
            repeat is PlanRepeat.From ->
                // A month that has an amount is "changed": a new plain repeat would leave it as it is.
                allocations.saveRepeat(AllocationRepeatRequest(category, month, perTime(amount, repeat, month), repeat.pattern, repeat.start, editing = row?.id), today())
        }
    }

    private suspend fun allocation(planKey: String, category: TransactionCategory, month: YearMonth, amount: Long, repeat: PlanRepeat) {
        val plan = wallets.allocationPlan(planKey, category.key)
        val has = plan.amount(month) > 0
        val row = plan.repeatRow(month)
        val now = if (has) PlanRepeat.of(row, plan.repeats(month), month) else null
        when {
            amount <= 0 -> if (has) wallets.deleteAllocation(planKey, month, category.key, if (repeat == PlanRepeat.Once) AllocationEditScope.ThisOnly else AllocationEditScope.ThisAndLater)
            repeat is PlanRepeat.Once ->
                if (!has) wallets.createAllocation(planKey, month, category.key, amount, repeating = false)
                else wallets.editAllocation(
                    planKey, month, category.key,
                    if (row == null) amount else amount / (row.amount / AllocationRepeats.perTime(row)).coerceAtLeast(1), AllocationEditScope.ThisOnly,
                )
            repeat is PlanRepeat.From && now == repeat -> wallets.editAllocation(planKey, month, category.key, perTime(amount, repeat, month), AllocationEditScope.ThisAndLater)
            repeat is PlanRepeat.From -> wallets.saveRepeat(
                planKey,
                AllocationRepeatRequest(
                    category, month, perTime(amount, repeat, month), repeat.pattern, repeat.start,
                    editing = if (now is PlanRepeat.From) 1 else null,
                ),
            )
        }
    }

    companion object {
        /** How far ahead "Every month" writes Main's limit, as repeating allocations go. */
        const val MONTHS_AHEAD = 36L
    }
}
