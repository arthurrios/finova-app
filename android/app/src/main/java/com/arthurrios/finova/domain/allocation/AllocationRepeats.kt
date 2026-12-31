package com.arthurrios.finova.domain.allocation

import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatHasNoDates
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.time.SeriesMonths
import java.time.LocalDate
import java.time.YearMonth
import java.util.UUID

/** What the allocation sheet asks for when it sets a repeat. */
data class AllocationRepeatRequest(
    val category: TransactionCategory,
    /** The opened month. */
    val month: YearMonth,
    /** The month's amount. For a weekly repeat, the amount for one time. */
    val perTime: Long,
    val pattern: RepeatPattern,
    /** The first date of a weekly repeat. Months always count from day 1. */
    val start: LocalDate,
    /** The allocation whose repeat changes. Null: a new allocation. */
    val editing: Long? = null,
    /** False is "Keep existing": only empty months of the pattern are filled. */
    val overwrite: Boolean = true,
)

/** What a repeat does to months that already had something, to show before it is saved. */
data class AllocationRepeatPreview(
    /** Months whose allocation gets another value. */
    val replaced: List<YearMonth> = emptyList(),
    /** Months between the repeat's own that lose their allocation. */
    val erased: List<YearMonth> = emptyList(),
    /** Months between the repeat's own that take the value of their transactions. */
    val fromTransactions: List<YearMonth> = emptyList(),
) {
    val isEmpty: Boolean get() = replaced.isEmpty() && erased.isEmpty() && fromTransactions.isEmpty()
}

/** Row changes. [updates] hold the whole new row. */
data class AllocationRepeatPlan(
    val inserts: List<AllocationRow> = emptyList(),
    val updates: List<AllocationRow> = emptyList(),
    /** They lose their rule and are then deleted: the repeat may use the month again. */
    val removeIds: Set<Long> = emptySet(),
    /** Deleted with their rule kept, so their own repeat does not make them again. */
    val tombstoneIds: Set<Long> = emptySet(),
    val preview: AllocationRepeatPreview = AllocationRepeatPreview(),
)

/**
 * Allocations that repeat with a [RepeatRule], the same text as on transactions, whose
 * last part (the lane) holds the amount for one time here, in cents.
 *
 * There is one row per month and category. A repeat by month has no day (Arthur 2026-12-31): it is
 * stored with day 1, and its amount is the month's. A weekly one counts from a date, and a month's amount
 * is the amount for one time multiplied by how many times the rule falls in it. The rows have no parent and `is_recurring = 0`: the rule's group
 * ties them together, and older versions of the app see plain one-month allocations.
 *
 * Setting a repeat also overrides the category's months ahead (Arthur 2026-12-31): the allocations
 * follow the transactions. A month between the repeat's own keeps an allocation only when it has
 * expenses in the category, for their total. Past months never change.
 *
 * Pure: one category's rows in (deleted ones too), a plan out. The iPhone has the same rules.
 */
class AllocationRepeats(
    today: LocalDate,
    private val newGroup: () -> String = { UUID.randomUUID().toString().uppercase() },
) {
    private val thisMonth = YearMonth.from(today)

    /** @param spent the category's expenses in a month, as the allocation shows them ("used"). */
    fun set(request: AllocationRepeatRequest, rows: List<AllocationRow>, spent: (YearMonth) -> Long): AllocationRepeatPlan {
        val live = Allocations.live(rows)
        val target = request.editing?.let { id -> live.firstOrNull { it.id == id } ?: return AllocationRepeatPlan() }
        val first = if (request.pattern.unit == RepeatPattern.Unit.Week) request.start else request.month.atDay(1)
        val pattern = withoutDays(request.pattern, first)
        val rule = RepeatRule(target?.repeat?.group ?: newGroup(), pattern, first, request.perTime.toString())
        val cutoff = maxOf(request.month, thisMonth)
        val horizon = cutoff.plusMonths(SeriesMonths.HORIZON_MONTHS)
        val last = pattern.until?.let { minOf(YearMonth.from(it), horizon) } ?: horizon
        // A new repeat opened on a past month also fills the empty months from there.
        val counts = months(if (target == null) request.month else cutoff, last).associateWith { count(rule, it) }.filterValues { it > 0 }
        if (counts.isEmpty()) throw RepeatHasNoDates()

        val ownIds = target?.let { members(it, rows).map { row -> row.id }.toSet() }.orEmpty()
        val own = rows.filter { it.id in ownIds }
        val ownLive = own.filterNot { it.isDeleted }.map { it.month }.toSet()
        // A month the user deleted from this repeat stays deleted. After its last row the repeat had ended.
        val gone = own.filter { it.isDeleted && it.month !in ownLive && ownLive.any { month -> month > it.month } }.map { it.month }.toSet()

        val inserts = mutableListOf<AllocationRow>()
        val updates = linkedMapOf<Long, AllocationRow>()
        val removed = mutableSetOf<Long>()
        val replaced = mutableListOf<YearMonth>()
        val erased = mutableListOf<YearMonth>()
        val fromTransactions = mutableListOf<YearMonth>()

        fun put(month: YearMonth, amount: Long, text: String?) {
            val here = live.filter { it.month == month }.sortedByDescending { it.id in ownIds }
            val new = (here.firstOrNull() ?: AllocationRow(month = month, category = request.category, amount = amount))
                .copy(amount = amount, isRecurring = false, parentId = null, repeatRule = text)
            if (here.isEmpty()) inserts += new else updates[new.id] = new
            removed += here.drop(1).map { it.id }
        }

        for (month in months(minOf(cutoff, counts.keys.first()), last)) {
            val times = counts[month]
            val here = live.filter { it.month == month }
            if (month < cutoff || !request.overwrite) {
                if (times != null && here.isEmpty()) put(month, request.perTime * times, rule.text)
                continue
            }
            if (month in gone && here.isEmpty()) continue
            val before = here.sumOf { it.amount }
            if (times != null) {
                put(month, request.perTime * times, rule.text)
                if (here.isNotEmpty() && before != request.perTime * times) replaced += month
                continue
            }
            val used = spent(month)
            if (used > 0) {
                put(month, used, null)
                if (before != used) fromTransactions += month
            } else if (here.isNotEmpty()) {
                removed += here.map { it.id }
                erased += month
            }
        }
        // A repeat that now ends earlier loses its later months.
        val dropped = own.filter { !it.isDeleted && it.month > last && it.month >= cutoff }
        removed += dropped.map { it.id }
        erased += dropped.map { it.month }.distinct().sorted()

        // The repeat's earlier months, and those the user deleted, keep how it was, up to here.
        if (target != null) {
            val before = own.minOf { it.month }
            for (row in own) if (row.id !in updates && row.id !in removed) {
                val old = row.repeat ?: RepeatRule(rule.group, RepeatPattern(days = listOf(RepeatDay.day(1))), before.atDay(1))
                updates[row.id] = row.copy(isRecurring = false, parentId = null, repeatRule = ended(old, cutoff).text)
            }
        }
        val touched = removed + updates.keys
        endOthers(live.filter { it.id !in ownIds }, touched, cutoff).forEach { updates[it.id] = it }

        // A removed row of another repeat that goes on later counts as a month the user deleted.
        val left = live.filter { it.id !in touched && it.month >= cutoff }.mapNotNull { it.repeat?.group }.toSet()
        val keepsRule = live.filter { it.id in removed && it.id !in ownIds && it.repeat?.group in left }.map { it.id }.toSet()
        return AllocationRepeatPlan(
            inserts, updates.values.toList(), removed - keepsRule, keepsRule,
            AllocationRepeatPreview(replaced, erased, fromTransactions),
        )
    }

    /**
     * Clears every month after [month] for a plain "every month" series, which has no rule. The rows
     * that make the series come after this.
     */
    fun clearLater(month: YearMonth, rows: List<AllocationRow>): AllocationRepeatPlan {
        val live = Allocations.live(rows)
        val cutoff = maxOf(month, thisMonth)
        val removed = live.filter { it.month > month && it.month >= cutoff }.map { it.id }.toSet()
        return AllocationRepeatPlan(updates = endOthers(live, removed, cutoff), removeIds = removed)
    }

    /** Another repeat of the category that lost months must not make them again. */
    private fun endOthers(others: List<AllocationRow>, touched: Set<Long>, cutoff: YearMonth): List<AllocationRow> {
        val hit = others.filter { it.id in touched }
        val rest = others.filter { it.id !in touched }
        val out = mutableListOf<AllocationRow>()
        for (group in hit.mapNotNull { it.repeat?.group }.toSet()) {
            val left = rest.filter { it.repeat?.group == group }
            if (left.any { it.month >= cutoff }) continue
            out += left.map { it.copy(repeatRule = ended(it.repeat!!, cutoff).text) }
        }
        val series = hit.filter { it.repeatRule == null && (it.isRecurring || it.parentId != null) }.map { it.seriesId }.toSet()
        for (row in rest) if (row.repeatRule == null && row.seriesId in series) {
            // The first row stops repeating; months after the new repeat's end stay as single ones.
            if (row.month >= cutoff) out += row.copy(isRecurring = false, parentId = null)
            else if (row.parentId == null) out += row.copy(isRecurring = false)
        }
        return out
    }

    /**
     * The months that came inside the horizon. Only after a repeat's last row, deleted or not, so a
     * month the user removed never comes back, and never where the category already has an allocation.
     */
    fun topUp(rows: List<AllocationRow>): List<AllocationRow> {
        val live = Allocations.live(rows)
        val taken = live.map { it.category.key to it.month }.toMutableSet()
        val made = mutableListOf<AllocationRow>()
        for ((group, alive) in live.filter { it.repeat != null }.groupBy { it.repeat!!.group }) {
            val newest = alive.maxWith(compareBy({ it.month }, { it.id }))
            val lastRow = rows.filter { it.repeat?.group == group }.maxOf { it.month }
            val rule = newest.repeat!!
            // Not the newest row's own amount: the user may have changed only that month.
            val ahead = stored(rule) ?: perTime(newest)
            for (month in months(lastRow.plusMonths(1), thisMonth.plusMonths(SeriesMonths.HORIZON_MONTHS))) {
                val times = count(rule, month)
                if (times == 0 || !taken.add(newest.category.key to month)) continue
                made += AllocationRow(month = month, category = newest.category, amount = ahead * times, repeatRule = rule.text)
            }
        }
        return made
    }

    companion object {
        private fun months(from: YearMonth, through: YearMonth): List<YearMonth> =
            generateSequence(from) { it.plusMonths(1) }.takeWhile { it <= through }.toList()

        /** How many times the rule falls in [month]. By month it is once, however many days an older rule has. */
        fun count(rule: RepeatRule, month: YearMonth): Int {
            val days = rule.occurrences(month.atDay(1), month.atEndOfMonth()).size
            return if (rule.pattern.unit == RepeatPattern.Unit.Week) days else minOf(days, 1)
        }

        /** The amount in the rule. The first test build kept the amount per day, for rules with several days. */
        private fun stored(rule: RepeatRule): Long? {
            val amount = rule.lane.toLongOrNull()?.takeIf { it > 0 } ?: return null
            return if (rule.pattern.unit == RepeatPattern.Unit.Week) amount else amount * rule.pattern.days.size
        }

        /**
         * A repeat by month as allocations keep it: day 1, through the end of its last month. [from] is where
         * it starts: with days of its own, it ends with the month of the last one that still fits.
         */
        fun withoutDays(pattern: RepeatPattern, from: LocalDate): RepeatPattern {
            if (pattern.unit == RepeatPattern.Unit.Week) return pattern
            val first = listOf(RepeatDay.day(1))
            val last = pattern.until?.let { until ->
                val day = if (pattern.days == first) null else RepeatRule("days", pattern, from).occurrences(from, until).lastOrNull()?.day
                YearMonth.from(day ?: until).atEndOfMonth()
            }
            return pattern.copy(days = first, until = last)
        }

        /** 1 for a row with no rule. */
        fun times(row: AllocationRow): Int = row.repeat?.let { count(it, row.month) }?.coerceAtLeast(1) ?: 1

        /** The amount for one time in this month. An edit of one month changes it and not the rule's. */
        fun perTime(row: AllocationRow): Long = row.amount / times(row)

        /**
         * [row] with a new amount per time. The same amount leaves the month's as it is, cents included.
         * An edit "from here on" or of all months also gives it to the rule, for the months still to be made.
         */
        fun withPerTime(row: AllocationRow, perTime: Long, scope: AllocationEditScope): AllocationRow {
            val amount = if (perTime(row) == perTime) row.amount else perTime * times(row)
            val ahead = scope == AllocationEditScope.ThisAndLater || scope == AllocationEditScope.All
            val rule = row.repeat?.takeIf { ahead }?.let { it.copy(pattern = withoutDays(it.pattern, it.from), lane = perTime.toString()).text } ?: row.repeatRule
            return row.copy(amount = amount, repeatRule = rule)
        }

        /** Every month, no end: the repeat allocations always had. A new one needs no rule. */
        fun isPlain(pattern: RepeatPattern): Boolean =
            pattern.unit == RepeatPattern.Unit.Month && pattern.every == 1 && pattern.until == null

        /** [rule] with its last day before [month]. */
        fun ended(rule: RepeatRule, month: YearMonth): RepeatRule {
            val last = month.atDay(1).minusDays(1)
            return rule.copy(pattern = rule.pattern.copy(until = rule.pattern.until?.let { minOf(it, last) } ?: last))
        }

        /** Every row of [target]'s repeat, deleted ones too. */
        fun members(target: AllocationRow, rows: List<AllocationRow>): List<AllocationRow> {
            val group = target.repeat?.group ?: return rows.filter {
                it.id == target.id || (it.repeatRule == null && it.seriesId == target.seriesId)
            }
            return rows.filter { it.repeat?.group == group }
        }

        /** The repeat to show for a row: its own, or "every month". */
        fun shownPattern(row: AllocationRow): RepeatPattern =
            row.repeat?.let { withoutDays(it.pattern, it.from) } ?: RepeatPattern(days = listOf(RepeatDay.day(1)))

        /** The first date of the repeat in the row's month. A weekly change starts from it. */
        fun shownStart(row: AllocationRow): LocalDate =
            row.repeat?.occurrences(row.month.atDay(1), row.month.atEndOfMonth())?.firstOrNull()?.day ?: row.month.atDay(1)
    }
}
