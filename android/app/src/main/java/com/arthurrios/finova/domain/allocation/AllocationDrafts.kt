package com.arthurrios.finova.domain.allocation

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.series.SeriesRules
import java.time.LocalDate
import java.time.YearMonth

/** A new allocation filled in from a repeating or installment expense: same amount, same repeat. */
data class AllocationDraft(
    val transactionId: Long,
    val title: String,
    val category: TransactionCategory,
    val month: YearMonth,
    /** The month's amount. For a weekly repeat, the amount for one time. */
    val perTime: Long,
    val pattern: RepeatPattern,
    val start: LocalDate,
    /** What the transaction takes from the month. */
    val spent: Long,
)

/** Allocations made from repeating and installment expenses. Pure, the same rules as iOS `AllocationDraft`. */
object AllocationDrafts {
    private fun counts(row: Transaction) = row.type == TransactionType.Expense && row.amount > 0 && !row.isSettledEarly &&
        !row.isCreditCardStatement && !row.isStatementPayment && !row.isWalletTransfer &&
        // The first row of a repeat with a rule looks like a single one.
        (row.mode != TransactionMode.Normal || row.repeat != null)

    private fun key(row: Transaction) = row.repeat?.group ?: SeriesRules.seriesId(row).toString()

    private fun monthly(date: LocalDate, last: YearMonth?) =
        RepeatPattern(days = listOf(RepeatDay.day(date.dayOfMonth)), until = last?.atEndOfMonth())

    /**
     * The allocation for a new repeat that starts on [date]. Past months get none: it starts with the
     * repeat's first day in this month or later, so "every 2 months" keeps its months.
     */
    fun repeating(category: TransactionCategory, amount: Long, pattern: RepeatPattern, date: LocalDate, today: LocalDate): AllocationRepeatRequest? {
        val from = maxOf(YearMonth.from(date), YearMonth.from(today)).atDay(1)
        val first = RepeatRule("draft", pattern, date).occurrences(from, from.plusYears(4)).firstOrNull()?.landing ?: return null
        // By month, all its days are one amount.
        val times = if (pattern.unit == RepeatPattern.Unit.Week) 1 else pattern.days.size
        return AllocationRepeatRequest(category, YearMonth.from(first), amount * times, AllocationRepeats.withoutDays(pattern, date), first)
    }

    /** The same for [count] installments, the first on [date]. The first one is the largest, and its amount counts for all. */
    fun installments(category: TransactionCategory, total: Long, count: Int, date: LocalDate, today: LocalDate): AllocationRepeatRequest? =
        if (count < 1) null
        else repeating(category, total / count + total % count, monthly(date, YearMonth.from(date).plusMonths(count - 1L)), date, today)

    /**
     * The expenses of [month] that repeat or are installments and whose category has no allocation there:
     * one entry per repeat or purchase, the largest first.
     */
    fun missing(allocations: List<AllocationRow>, rows: List<Transaction>, month: YearMonth, today: LocalDate): List<AllocationDraft> {
        val covered = Allocations.live(allocations).filter { it.month == month }.map { it.category }.toSet() + TransactionCategory.CreditCard
        return rows.filter { it.budgetMonth == month && counts(it) && it.category !in covered }
            .groupBy { key(it) to it.category }.values
            .mapNotNull { existing(it, rows, month, today) }
            .sortedWith(compareByDescending<AllocationDraft> { it.spent }.thenBy { it.title })
    }

    /** From one repeat's rows in [month]. Null when the repeat has no day there (a row moved by itself). */
    private fun existing(inMonth: List<Transaction>, rows: List<Transaction>, month: YearMonth, today: LocalDate): AllocationDraft? {
        val row = inMonth.minWith(compareBy({ it.unadjusted }, { it.id }))
        val spent = inMonth.sumOf { it.amount }
        val rule = row.repeat
        val pattern = rule?.pattern ?: run {
            val last = rows.filter { it.repeat == null && SeriesRules.seriesId(it) == SeriesRules.seriesId(row) }.maxOf { it.budgetMonth }
            // A series that goes on has rows years ahead. One without was stopped.
            val ends = row.mode == TransactionMode.Installments || last < YearMonth.from(today).plusMonths(12)
            monthly(row.unadjusted, last.takeIf { ends })
        }
        val first = if (pattern.unit == RepeatPattern.Unit.Week) row.unadjusted else month.atDay(1)
        if (AllocationRepeats.count(RepeatRule("draft", pattern, first), month) == 0) return null
        // Weeks: different amounts share one that still covers them all.
        val amount = if (pattern.unit == RepeatPattern.Unit.Week) (spent + inMonth.size - 1) / inMonth.size else spent
        return AllocationDraft(row.id, row.title, row.category, month, amount, AllocationRepeats.withoutDays(pattern, rule?.from ?: row.unadjusted), first, spent)
    }

    /** Off-plan categories less those whose whole spending is in [drafts], which have rows of their own. */
    fun withoutCovered(offPlan: List<UnallocatedSpending>, drafts: List<AllocationDraft>): List<UnallocatedSpending> {
        val spent = drafts.groupBy { it.category }.mapValues { (_, list) -> list.sumOf { it.spent } }
        return offPlan.filter { it.spent > (spent[it.category] ?: 0) }
    }

    /** Has the category no allocation in [month]? */
    fun isFree(allocations: List<AllocationRow>, category: TransactionCategory, month: YearMonth): Boolean =
        category != TransactionCategory.CreditCard && Allocations.live(allocations).none { it.category == category && it.month == month }
}
