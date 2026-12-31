package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.model.TransactionCategory
import java.time.YearMonth

/**
 * The month rules of a wallet currency's allocations for ONE category: what a create, edit or delete
 * changes, and only that (no database here). Port of iOS `WalletAllocationPlan.swift`, the same rules.
 *
 * Rows are not one per month, as on the main account. A repeating row holds from its month on, until
 * the next such row; amount 0 ends it. A row that does not repeat is for its own month only and wins
 * over the repeating one there; amount 0 leaves that month without a plan.
 * A SERIES is a stretch of months a repeating plan covers, from its first month to the month before
 * the row that ends it. A new amount "from this month on" stays in the same series.
 *
 * Immutable: every change returns the new plan. A row with id 0 is new.
 */
data class WalletAllocationPlan(val rows: List<Row>) {
    data class Row(val id: Long, val month: YearMonth, val isRecurring: Boolean, val amount: Long, val rule: String? = null)

    /** The series that covers a month. [end] is the first month it no longer covers (null = no end). */
    data class Series(val start: YearMonth, val end: YearMonth?) {
        fun covers(month: YearMonth) = month >= start && (end == null || month < end)
    }

    // ---- Reading -------------------------------------------------------------------------------

    /** The month's allocation, 0 when it has none. */
    fun amount(month: YearMonth): Long =
        winner(rows.filter { it.month == month && !it.isRecurring })?.amount ?: repeating(month)

    /** What the repeating plan gives the month, whatever the month's own row says. */
    fun repeating(month: YearMonth): Long {
        val started = rows.filter { it.isRecurring && it.month <= month }
        val last = started.maxOfOrNull { it.month } ?: return 0
        return winner(started.filter { it.month == last })?.amount ?: 0
    }

    /** The series that covers the month. Null when only the month itself is planned, or nothing is. */
    fun series(month: YearMonth): Series? {
        if (repeating(month) <= 0) return null
        val starts = rows.filter { it.isRecurring }.map { it.month }.distinct().sorted()
        val start = starts.filter { it <= month }.takeLastWhile { repeating(it) > 0 }.first()
        val end = starts.firstOrNull { it > month && repeating(it) == 0L }
        return if (end == start.plusMonths(1)) null else Series(start, end)
    }

    /** The month's own row as a main-account one, when a repeat with a rule made it. */
    fun repeatRow(month: YearMonth): AllocationRow? =
        winner(rows.filter { it.month == month && !it.isRecurring })?.let(::ownRow)?.takeIf { it.repeat != null }

    /** The rows for one month only, as `AllocationRepeats` reads them. */
    fun ownRows(): List<AllocationRow> = rows.filter { !it.isRecurring }.map(::ownRow)

    private fun ownRow(row: Row) = AllocationRow(row.id, row.month, TransactionCategory.Miscellaneous, row.amount, repeatRule = row.rule)

    /** Is the month part of a repeat, of either kind? */
    fun repeats(month: YearMonth): Boolean = series(month) != null || repeatRow(month) != null

    /** The series' months with an allocation from [month] on, at most [limit] months ahead. */
    fun seriesMonths(month: YearMonth, limit: Long): List<YearMonth> {
        repeatRow(month)?.let { return Allocations.laterSeriesMonths(ownRows(), it.id) }
        val series = series(month) ?: return emptyList()
        return (0..limit).map(month::plusMonths).filter { series.covers(it) && amount(it) > 0 }
    }

    /** Months after [month] that already have an allocation, which a new repeating one would meet. */
    fun conflicts(month: YearMonth, through: YearMonth?, limit: Long): List<YearMonth> =
        (1..limit).map(month::plusMonths).filter { (through == null || it <= through) && amount(it) > 0 }

    // ---- Changing ------------------------------------------------------------------------------

    fun createOnce(amount: Long, month: YearMonth) = put(amount, month, isRecurring = false)

    /**
     * A repeating allocation from [month] through [through] (null = always). A month that already has
     * an allocation keeps it, unless [overwrite].
     */
    fun createRepeating(amount: Long, month: YearMonth, through: YearMonth?, overwrite: Boolean): WalletAllocationPlan {
        fun inRange(m: YearMonth) = m >= month && (through == null || m <= through)
        var plan = this
        if (overwrite) {
            plan = plan.without { inRange(it.month) && !(it.month == month && it.isRecurring) }.put(amount, month, true)
        } else {
            // Fill the gaps only: a month left out of a running series, and the months after one ended.
            plan = plan.without { inRange(it.month) && !it.isRecurring && amount(it.month) == 0L && repeating(it.month) == 0L }
            val gaps = (plan.rows.map { it.month } + month).toSet().filter { inRange(it) && amount(it) == 0L }
            for (m in gaps) {
                if (repeating(m) > 0) plan = plan.put(amount, m, false)
                else if (m == month || plan.rows.any { it.month == m && it.isRecurring }) plan = plan.put(amount, m, true)
            }
        }
        return if (through == null) plan else plan.restore(through, this)
    }

    fun edit(amount: Long, month: YearMonth, scope: AllocationEditScope, through: YearMonth? = null): WalletAllocationPlan {
        // A month of its own. One that sits on a repeating row (a one-month series) too.
        val series = series(month) ?: return put(amount, month, false)
        return when (scope) {
            AllocationEditScope.ThisOnly -> put(amount, month, false)
            AllocationEditScope.ThisAndLater -> change(amount, month, series::covers)
            AllocationEditScope.Through ->
                if (through == null) change(amount, month, series::covers)
                else change(amount, month) { series.covers(it) && it <= through }.restore(through, this)
            AllocationEditScope.All -> change(amount, series.start, series::covers)
        }
    }

    fun delete(month: YearMonth, scope: AllocationEditScope): WalletAllocationPlan {
        val series = series(month)
            ?: return if (repeating(month) > 0) without { it.month == month } else without { it.month == month && !it.isRecurring }
        return when (scope) {
            AllocationEditScope.ThisOnly -> put(0, month, false)
            AllocationEditScope.ThisAndLater -> {
                // The months before stay, so the series needs a row that ends it here.
                val endsHere = series.start < month
                val kept = without { it.month >= month && series.covers(it.month) && !(endsHere && it.month == month && it.isRecurring) }
                if (endsHere) kept.put(0, month, true) else kept
            }
            AllocationEditScope.All, AllocationEditScope.Through -> without { series.covers(it.month) }
        }
    }

    /**
     * Takes the repeating plan off [from] through [through], for a repeat with a rule (its rows are for
     * their own month only). The months after an end get back what they had, unless the plan is [own]:
     * the series whose repeat changes, which ends here.
     */
    fun withoutRepeating(from: YearMonth, through: YearMonth?, own: Series?): WalletAllocationPlan {
        fun dropped(m: YearMonth) = m >= from && (through == null || m <= through || own?.covers(m) == true)
        var plan = without { it.isRecurring && dropped(it.month) }
        if (plan.repeating(from) > 0) plan = plan.put(0, from, true)
        if (through == null) return plan
        val after = through.plusMonths(1)
        val wanted = if (own?.covers(after) == true) 0 else repeating(after)
        return if (plan.repeating(after) == wanted) plan else plan.put(wanted, after, true)
    }

    // ---- Helpers -------------------------------------------------------------------------------

    /** Two rows for one month and kind (older builds added a row for every change): the newest counts. */
    private fun winner(rows: List<Row>): Row? = rows.maxByOrNull { if (it.id == 0L) Long.MAX_VALUE else it.id }

    private fun without(remove: (Row) -> Boolean) = copy(rows = rows.filterNot(remove))

    /** Sets a month's row in place, so other devices get an edit and not a delete plus a new row. */
    private fun put(amount: Long, month: YearMonth, isRecurring: Boolean): WalletAllocationPlan {
        fun inSlot(row: Row) = row.month == month && row.isRecurring == isRecurring
        return if (rows.any(::inSlot)) copy(rows = rows.map { if (inSlot(it)) it.copy(amount = amount) else it })
        else copy(rows = rows + Row(0, month, isRecurring, amount))
    }

    /** The new amount in every month of the range. A month deleted from the series stays deleted. */
    private fun change(amount: Long, month: YearMonth, inRange: (YearMonth) -> Boolean) = copy(
        rows = rows.map { if (it.month >= month && inRange(it.month) && it.amount > 0) it.copy(amount = amount) else it },
    ).put(amount, month, true)

    /** A change that stops at [last]: the repeating plan of the months after it is what it was. */
    private fun restore(last: YearMonth, old: WalletAllocationPlan): WalletAllocationPlan {
        val after = last.plusMonths(1)
        if (rows.any { it.month == after && it.isRecurring } || repeating(after) == old.repeating(after)) return this
        return put(old.repeating(after), after, true)
    }
}
