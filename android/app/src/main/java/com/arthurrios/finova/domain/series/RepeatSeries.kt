package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.domain.time.SeriesMonths
import java.time.LocalDate
import java.time.YearMonth
import java.time.temporal.ChronoUnit
import java.util.UUID
import kotlin.math.abs

/** The new repeat for a transaction that already repeats. */
data class RepeatChange(
    val pattern: RepeatPattern,
    /** First rows of other series that become part of this one (a salary kept as two series). */
    val joining: Set<Long> = emptySet(),
)

/** Another series that looks like the same money on another day. */
data class JoinableSeries(val headId: Long, val day: Int, val count: Int)

/** The repeat has no day at all (it ends before its first one). */
class RepeatHasNoDates : Exception("No date fits this repeat")

/**
 * What a change of a repeat writes. New rows have a negative id until they are saved; a parent id
 * may be one of those, and a new first row has its own id as parent.
 */
data class RepeatPlan(
    val inserts: List<Transaction> = emptyList(),
    val updates: List<Transaction> = emptyList(),
    /** Rows the repeat no longer has. They leave it before they are deleted (see [SeriesDeletion.detach]). */
    val removeIds: Set<Long> = emptySet(),
)

/**
 * Makes, tops up, edits, changes and deletes the rows of a repeat that carries a [RepeatRule].
 * Port of iOS `RepeatSeries.swift`, as pure functions: rows in, a plan out.
 */
class RepeatSeries(
    private val today: LocalDate,
    /** The app-currency amount of a foreign income at the newest saved rate, or null offline. */
    private val convertForeign: (com.arthurrios.finova.domain.fx.ForeignAmount) -> Long? = { null },
    /** The foreign half of an edit (`FxEditPlanner.seriesRow`): the stored row, the edited one → the row to save. */
    private val foreignEdit: (Transaction, Transaction) -> Transaction = { _, new -> new },
    private val newGroup: () -> String = { UUID.randomUUID().toString().uppercase() },
) {
    private fun lastDay(start: LocalDate): LocalDate =
        maxOf(YearMonth.from(today), YearMonth.from(start)).plusMonths(SeriesMonths.HORIZON_MONTHS).atEndOfMonth()

    private fun members(group: String, rows: List<Transaction>): List<Transaction> =
        rows.filter { it.repeat?.group == group }.sortedWith(compareBy({ it.unadjusted }, { it.repeat!!.lane }))

    // ---- Create --------------------------------------------------------------------------

    /** Every row of a new repeat, from its first day through the horizon or its end. */
    fun create(draft: TransactionDraft, pattern: RepeatPattern): RepeatPlan {
        val rule = RepeatRule(newGroup(), pattern, draft.date)
        val days = rule.occurrences(draft.date, lastDay(draft.date))
        if (days.isEmpty()) throw RepeatHasNoDates()
        val template = SeriesRules.recurringParent(draft)
        val made = NewRows()
        val heads = mutableMapOf<String, Long>()
        for (next in days) heads.getOrPutHead(next.lane, made.add(template, next, rule, heads[next.lane], draft.rule))
        return RepeatPlan(inserts = made.rows)
    }

    private fun MutableMap<String, Long>.getOrPutHead(lane: String, id: Long) { if (lane !in this) this[lane] = id }

    /**
     * The months that came inside the horizon since the last run. Only ever after the last row of a
     * day, so a row the user removed or moved is never made again. [deleted]: tombstones with a rule.
     */
    fun topUp(rows: List<Transaction>, deleted: List<Transaction>): RepeatPlan {
        val made = NewRows()
        val order = compareBy<Transaction>({ it.unadjusted }, { it.id })
        val gone = deleted.filter { it.repeat != null }.groupBy { it.repeat!!.group }
        for ((group, unsorted) in rows.filter { it.repeat != null }.groupBy { it.repeat!!.group }) {
            val alive = unsorted.sortedWith(order)
            val newest = alive.last()
            val all = alive.map { it to false } + gone[group].orEmpty().map { it to true }
            val rule = newest.repeat!!
            val weekly = rule.pattern.unit == RepeatPattern.Unit.Week
            val heads = mutableMapOf<String, Long>()
            for (lane in if (weekly) listOf(null) else rule.pattern.days.map { it.token }) {
                val own = if (lane == null) all else all.filter { it.first.repeat!!.lane == lane }
                // A deleted last row: an older version of the app ended this day of the repeat.
                val (last, isGone) = own.maxWithOrNull { a, b -> order.compare(a.first, b.first) } ?: continue
                if (isGone) continue
                for (next in rule.occurrences(last.unadjusted, lastDay(today))) {
                    if (next.day <= last.unadjusted) continue
                    if (lane != null && (next.lane != lane || next.slot <= last.slot)) continue
                    val sameLane = alive.lastOrNull { it.repeat!!.lane == next.lane && it.repeat!!.pattern.unit == rule.pattern.unit }
                    val template = if (lane == null) newest else sameLane ?: newest
                    val parent = sameLane?.parentTransactionId ?: heads[next.lane]
                    val id = made.add(template, next, rule, parent, if (next.isLastWorkday) BusinessDayRule.Exact else template.businessDayRule)
                    heads.getOrPutHead(next.lane, parent ?: id)
                }
            }
        }
        return RepeatPlan(inserts = made.rows)
    }

    // ---- Edit ----------------------------------------------------------------------------

    /**
     * An edit, and the new repeat when there is one. Values first, then days.
     *
     * [draft] holds what the form shows for the opened row. On other days of the repeat only the
     * values the user really changed are written, so each day keeps its own amount.
     * [deletedSlots]: the months the user removed, by first row. [hiddenIds]: first rows whose own month
     * the user deleted on Android (they stay stored, out of sight).
     */
    fun edit(
        target: Transaction,
        draft: TransactionDraft,
        option: SeriesEditOption,
        change: RepeatChange?,
        rows: List<Transaction>,
        deletedSlots: Map<Long, Set<YearMonth>> = emptyMap(),
        hiddenIds: Set<Long> = emptySet(),
    ): RepeatPlan {
        val moved = draft.date != target.unadjusted
        val rule = target.repeat
        var wanted = change
        // A new date on "from here on" is a new day for the repeat.
        if (wanted == null && moved && option != SeriesEditOption.ThisOnly && rule != null) {
            var pattern = rule.pattern
            val old = RepeatDay.parse(rule.lane)
            if (pattern.unit == RepeatPattern.Unit.Month && old != null) {
                pattern = pattern.copy(days = (pattern.days.filter { it != old } + RepeatDay.day(draft.date.dayOfMonth)).distinct().sorted())
            }
            wanted = RepeatChange(pattern)
        }

        val moveOne = moved && wanted == null
        val written = writeValues(target, rule, draft, option, moveOne, rows).associateBy { it.id }
        val plan = wanted?.let { applyChange(it, target.id, draft.date, draft.rule, moved, rows.map { r -> written[r.id] ?: r }, deletedSlots, hiddenIds) } ?: RepeatPlan()
        val changed = plan.updates.associateBy { it.id }
        return plan.copy(updates = written.values.filter { it.id !in changed && it.id !in plan.removeIds } + plan.updates)
    }

    private fun writeValues(
        target: Transaction, rule: RepeatRule?, draft: TransactionDraft, option: SeriesEditOption, moveOne: Boolean, rows: List<Transaction>,
    ): List<Transaction> {
        val head = SeriesRules.seriesId(target)
        val series = rule?.let { members(it.group, rows) } ?: rows.filter { it.id == head || it.parentTransactionId == head }
        return series.mapNotNull { row ->
            val sameDay = rule == null || rule.pattern.unit == RepeatPattern.Unit.Week || row.repeat!!.lane == rule.lane
            val inScope = when (option) {
                SeriesEditOption.ThisOnly -> row.id == target.id
                SeriesEditOption.ThisDayAndLater -> sameDay && row.unadjusted >= target.unadjusted
                SeriesEditOption.ThisAndLater -> row.unadjusted >= target.unadjusted
                SeriesEditOption.All -> true
            }
            if (!inScope) return@mapNotNull null
            val new = write(draft, row, if (sameDay) null else target)
            if (!moveOne) return@mapNotNull new
            // "Only this one" on another date: inside its own month, like every other single edit.
            val day = row.slot.atDay(minOf(draft.date.dayOfMonth, row.slot.lengthOfMonth()))
            place(new, day, if (row.repeat?.lane == RepeatDay.LastWorkday.token) draft.rule.takeIf { it != BusinessDayRule.PreviousBusinessDay } ?: BusinessDayRule.Exact else draft.rule)
        }
    }

    /** [base] null writes every value; otherwise only those that differ from that row. */
    private fun write(new: TransactionDraft, row: Transaction, base: Transaction?): Transaction {
        val amountChanged = base == null || amountDiffers(base, new)
        val rule = when {
            row.repeat?.lane == RepeatDay.LastWorkday.token -> BusinessDayRule.PreviousBusinessDay
            base == null || base.businessDayRule != new.rule -> new.rule
            else -> row.businessDayRule
        }
        val card = if (base == null || base.creditCardId != new.creditCardId) new.creditCardId else row.creditCardId
        val edited = row.copy(
            title = if (base == null || base.title != new.title) new.title else row.title,
            category = if (base == null || base.category.key != new.category.key) new.category else row.category,
            type = if (base == null || base.type != new.type) new.type else row.type,
            amount = if (amountChanged) new.amount else row.amount,
            budgetMonth = row.slot,
            seriesPeriod = row.slot,
            creditCardId = card,
            statementId = row.statementId.takeIf { card == row.creditCardId },
            businessDayRule = rule,
            unadjustedDate = row.unadjusted,
            date = if (rule == row.businessDayRule) row.date else BusinessDayAdjuster.adjust(row.unadjusted, rule),
        )
        return if (amountChanged && new.foreignTouched) foreignEdit(row, edited) else edited
    }

    private fun place(row: Transaction, day: LocalDate, rule: BusinessDayRule): Transaction {
        if (row.unadjusted == day && row.businessDayRule == rule) return row
        return row.copy(
            unadjustedDate = day,
            date = BusinessDayAdjuster.adjust(day, rule),
            budgetMonth = YearMonth.from(day),
            seriesPeriod = YearMonth.from(day),
            businessDayRule = rule,
            // A new day can fall in another billing cycle: the repository routes it again.
            statementId = row.statementId.takeIf { day == row.unadjusted },
        )
    }

    // ---- Change the repeat ---------------------------------------------------------------

    /**
     * Moves the rows from the opened one on (never a day that already passed) to the new days.
     *
     * Rows are kept and moved where they can be, so amounts and wallet parts stay on them. Extra
     * rows go, missing ones are made. Earlier rows keep the old days and stop there.
     */
    private fun applyChange(
        change: RepeatChange, targetId: Long, picked: LocalDate, formRule: BusinessDayRule, moved: Boolean, rows: List<Transaction>,
        deletedSlots: Map<Long, Set<YearMonth>>, hiddenIds: Set<Long>,
    ): RepeatPlan {
        val target = rows.first { it.id == targetId }
        val oldRule = target.repeat
        val head = SeriesRules.seriesId(target)
        val own = oldRule?.let { members(it.group, rows) } ?: rows.filter { it.id == head || it.parentTransactionId == head }
        val ownIds = own.map { it.id }.toSet()
        val old = own + joinedRows(change.joining, rows).filter { it.id !in ownIds }

        // A weekly repeat starts from the picked date; a monthly one takes its days from the pattern.
        val start = if (moved && change.pattern.unit == RepeatPattern.Unit.Week) picked else target.unadjusted
        val rule = RepeatRule(oldRule?.group ?: newGroup(), change.pattern, start)
        val cutoff = maxOf(minOf(target.unadjusted, start), today)
        // A hidden first row takes no new day.
        fun hidden(row: Transaction) = row.id in hiddenIds
        val later = old.filter { it.unadjusted >= cutoff }
        val pool = later.filterNot(::hidden).sortedBy { it.unadjusted }.toMutableList()
        val past = old.filter { it.unadjusted < cutoff }

        // A month the user deleted stays deleted. A month after the last row is not one of those: the
        // repeat ended there, and now it may go on.
        val newLanes = rule.pattern.days.map { it.token }.toSet()
        val gone = old.groupBy { SeriesRules.seriesId(it) }.mapNotNull { (parent, series) ->
            val live = series.filterNot(::hidden).map { it.slot }.toSet()
            val newest = live.maxOrNull() ?: return@mapNotNull null
            val holes = deletedSlots[parent].orEmpty().filter { it < newest && it !in live }.toSet()
            if (holes.isEmpty()) null else laneToken(series.first(), series) to holes
        }
        val days = rule.occurrences(cutoff, lastDay(start)).filter { next ->
            gone.none { (lane, slots) -> next.slot in slots && (lane == next.lane || lane !in newLanes) }
        }

        // Which row goes to which day: first the same day, then the nearest one in the month.
        val match = arrayOfNulls<Transaction>(days.size)
        fun take(index: Int, fits: (Transaction) -> Boolean) {
            if (match[index] != null) return
            val found = pool.indexOfFirst(fits)
            if (found >= 0) match[index] = pool.removeAt(found)
        }
        days.forEachIndexed { index, next -> take(index) { it.unadjusted == next.day } }
        days.flatMapIndexed { index, next ->
            pool.filter { it.slot == next.slot }.map { Triple(index, it.id, abs(ChronoUnit.DAYS.between(it.unadjusted, next.day))) }
        }.sortedWith(compareBy({ it.third }, { it.first }, { it.second })).forEach { (index, id, _) -> take(index) { it.id == id } }

        // Values for days that have no row yet: a row now on the same day of the month, else the opened one.
        val templates = mutableMapOf<String, Transaction>()
        days.forEachIndexed { index, next -> match[index]?.let { if (next.lane !in templates) templates[next.lane] = it } }

        val made = NewRows()
        val heads = mutableMapOf<String, Long>()
        val updates = mutableListOf<Transaction>()
        days.forEachIndexed { index, next ->
            val row = match[index]
            val id = if (row != null) {
                updates += place(row, next.day, if (next.isLastWorkday) BusinessDayRule.PreviousBusinessDay else plainRule(row, formRule))
                    .copy(isRecurring = false, parentTransactionId = heads[next.lane] ?: row.id, repeatRule = rule.copy(lane = next.lane).text)
                row.id
            } else {
                val template = templates[next.lane] ?: target
                made.add(template, next, rule, heads[next.lane], plainRule(template, formRule))
            }
            heads.getOrPutHead(next.lane, id)
        }

        // The old days end before the new ones start. They stay part of this repeat.
        val last = cutoff.minusDays(1)
        for (row in past) {
            val before = row.repeat
                ?: RepeatRule(rule.group, RepeatPattern(days = listOf(RepeatDay.day(anchorDay(row, past)))), row.unadjusted, laneToken(row, past))
            val ended = before.copy(group = rule.group, pattern = before.pattern.copy(until = before.pattern.until?.let { minOf(it, last) } ?: last))
            updates += row.copy(isRecurring = false, repeatRule = ended.text)
        }
        return RepeatPlan(made.rows, updates, (pool + later.filter(::hidden)).map { it.id }.toSet())
    }

    /**
     * The weekend rule of a row on a plain day. A last-workday row always holds "previous business
     * day"; when it moves to a plain day, it takes the rule the form shows.
     */
    private fun plainRule(row: Transaction, formRule: BusinessDayRule) =
        if (row.repeat?.lane == RepeatDay.LastWorkday.token) formRule else row.businessDayRule

    /** The day a row's series repeats on: the largest one, as short months clamp it. */
    private fun anchorDay(row: Transaction, rows: List<Transaction>): Int =
        rows.filter { SeriesRules.seriesId(it) == SeriesRules.seriesId(row) }.maxOfOrNull { it.unadjusted.dayOfMonth } ?: row.unadjusted.dayOfMonth

    private fun laneToken(row: Transaction, rows: List<Transaction>): String = row.repeat?.lane ?: anchorDay(row, rows).toString()

    /** Every row of the series that [heads] start, with the other days of their repeat. */
    private fun joinedRows(heads: Set<Long>, rows: List<Transaction>): List<Transaction> {
        if (heads.isEmpty()) return emptyList()
        val groups = rows.filter { it.id in heads }.mapNotNull { it.repeat?.group }.toSet()
        return rows.filter { it.id in heads || it.parentTransactionId in heads || it.repeat?.group in groups }
    }

    // ---- Write ---------------------------------------------------------------------------

    private inner class NewRows {
        val rows = mutableListOf<Transaction>()

        fun add(template: Transaction, next: RepeatRule.Occurrence, rule: RepeatRule, parent: Long?, baseRule: BusinessDayRule): Long {
            val id = -(rows.size + 1L)
            val weekendRule = if (next.isLastWorkday) BusinessDayRule.PreviousBusinessDay else baseRule
            // Income in another currency: the newest rate, never the lock of the row it copies.
            val foreign = template.foreign?.unlockedCopy()
            rows += Transaction(
                id = id,
                title = template.title,
                category = template.category,
                type = template.type,
                amount = foreign?.let(convertForeign) ?: template.amount,
                foreign = foreign,
                date = BusinessDayAdjuster.adjust(next.day, weekendRule),
                budgetMonth = next.slot,
                parentTransactionId = parent ?: id,
                creditCardId = template.creditCardId,
                businessDayRule = weekendRule,
                unadjustedDate = next.day,
                seriesPeriod = next.slot,
                repeatRule = rule.copy(lane = next.lane).text,
            )
            return id
        }
    }

    companion object {
        /**
         * Did the user type another amount? Money in another currency is compared in that currency:
         * its value in the app currency moves with the rate, with no edit at all.
         */
        fun amountDiffers(old: Transaction, new: TransactionDraft): Boolean = amountDiffers(old, new.amount, new.foreign)

        fun amountDiffers(old: Transaction, amount: Long, b: com.arthurrios.finova.domain.fx.ForeignAmount?): Boolean {
            val a = old.foreign
            if (a == null || b == null || a.currency != b.currency) return old.amount != amount || (a == null) != (b == null)
            return a.amount != b.amount || (a.feeBps ?: 0L) != (b.feeBps ?: 0L) || (a.spreadMicros ?: 0L) != (b.spreadMicros ?: 0L)
        }

        /** Did the user change anything but the repeat? */
        fun valuesChanged(new: TransactionDraft, old: Transaction): Boolean =
            new.title != old.title || new.category.key != old.category.key || new.type != old.type ||
                new.creditCardId != old.creditCardId || new.rule != old.businessDayRule || new.date != old.unadjusted || amountDiffers(old, new)

        /** The rule to show for a row: its own, or "every month on its series' day" for a plain series. */
        fun shownPattern(row: Transaction, rows: List<Transaction>): RepeatPattern =
            row.repeat?.pattern ?: RepeatPattern(
                days = listOf(
                    RepeatDay.day(rows.filter { SeriesRules.seriesId(it) == SeriesRules.seriesId(row) }.maxOfOrNull { it.unadjusted.dayOfMonth } ?: row.unadjusted.dayOfMonth),
                ),
            )

        /** The day a row stands for, in a repeat with several days a month. Null: "this and future" says the same. */
        fun oneDay(row: Transaction?): RepeatDay? =
            row?.repeat?.takeIf { it.pattern.unit == RepeatPattern.Unit.Month && it.pattern.days.size > 1 }?.let { RepeatDay.parse(it.lane) }

        /**
         * Other series that look like the same thing on another day: same name, category, type, card
         * and currency, with rows still to come. The user is asked before they join.
         */
        fun joinable(target: Transaction, rows: List<Transaction>, today: LocalDate): List<JoinableSeries> {
            val group = target.repeat?.group
            val own = SeriesRules.seriesId(target)
            return rows.filter { row ->
                row.parentTransactionId != null && row.parentTransactionId != own && row.mode == TransactionMode.Recurring &&
                    row.title.lowercase() == target.title.lowercase() && row.category.key == target.category.key &&
                    row.type == target.type && row.creditCardId == target.creditCardId &&
                    row.foreign?.currency == target.foreign?.currency && row.unadjusted >= maxOf(today, target.unadjusted)
            }.groupBy { it.parentTransactionId!! }.mapNotNull { (head, series) ->
                if (group != null && series.any { it.repeat?.group == group }) return@mapNotNull null
                val day = series.groupingBy { it.unadjusted.dayOfMonth }.eachCount().entries.maxWith(compareBy({ it.value }, { -it.key })).key
                JoinableSeries(head, day, series.size)
            }.sortedBy { it.headId }
        }

        /** What deleting [target], a row with a rule, does. */
        fun deletion(target: Transaction, option: SeriesDeleteOption, rows: List<Transaction>): SeriesDeletion {
            val rule = target.repeat ?: return SeriesDeletion(setOf(target.id))
            if (option == SeriesDeleteOption.ThisOnly) {
                // The first row: the next one takes its place, and the removed month is remembered there.
                val next = rows.filter { it.parentTransactionId == target.id && it.id != target.id }.minByOrNull { it.unadjusted }
                    ?: return SeriesDeletion(setOf(target.id))
                val moved = rows.filter { it.parentTransactionId == target.id }.associate { it.id to next.id }
                return SeriesDeletion(setOf(target.id), newParents = moved)
            }
            val series = rows.filter { it.repeat?.group == rule.group }
            val from = target.unadjusted
            val onlyThisDay = option == SeriesDeleteOption.ThisDayAndLater && rule.pattern.unit == RepeatPattern.Unit.Month
            val (doomed, left) = series.partition {
                option == SeriesDeleteOption.All || (it.unadjusted >= from && (!onlyThisDay || it.repeat!!.lane == rule.lane))
            }
            val last = from.minusDays(1)
            val rules = left.mapNotNull { row ->
                val old = row.repeat!!
                val until = old.pattern.until
                val ended = old.copy(pattern = old.pattern.copy(until = if (until == null) last else minOf(until, last)))
                val new = if (onlyThisDay) {
                    // The other days go on without this one.
                    if (until != null && until < from) return@mapNotNull null
                    val days = old.pattern.days.filter { it.token != rule.lane }
                    if (days.isEmpty()) ended else old.copy(pattern = old.pattern.copy(days = days))
                } else ended
                if (new == old) null else row.id to new.text
            }.toMap()
            val ids = doomed.map { it.id }.toSet()
            return SeriesDeletion(ids, clearExclusionsFor = ids, detach = ids, rules = rules)
        }
    }
}
