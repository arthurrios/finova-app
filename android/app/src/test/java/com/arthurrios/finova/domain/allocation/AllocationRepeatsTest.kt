package com.arthurrios.finova.domain.allocation

import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatHasNoDates
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Repeating allocations with a rule, and how they override the months ahead. */
class AllocationRepeatsTest {
    private val today = LocalDate.of(2027, 1, 20)
    private val category = TransactionCategory.Market
    private val repeats = AllocationRepeats(today) { "G" }

    /** Month 1 is January 2027, the current month. */
    private fun m(i: Int): YearMonth = YearMonth.of(2026, 12).plusMonths(i.toLong())
    private fun monthly(every: Int, vararg days: Int = intArrayOf(1), until: YearMonth? = null) =
        RepeatPattern(every = every, days = days.map(RepeatDay::day), until = until?.atEndOfMonth())
    private fun row(id: Long, month: Int, amount: Long, rule: String? = null, recurring: Boolean = false, parent: Long? = null, deleted: Boolean = false) =
        AllocationRow(id, m(month), category, amount, recurring, parent, deleted, repeatRule = rule)
    private fun request(pattern: RepeatPattern, month: Int = 1, perTime: Long = 100, editing: Long? = null, overwrite: Boolean = true) =
        AllocationRepeatRequest(category, m(month), perTime, pattern, m(month).atDay(1), editing, overwrite)

    /** The rows after a plan, as the database would hold them. */
    private fun apply(rows: List<AllocationRow>, plan: AllocationRepeatPlan): List<AllocationRow> {
        val updates = plan.updates.associateBy { it.id }
        var next = (rows.maxOfOrNull { it.id } ?: 0) + 1
        return rows.map {
            val row = updates[it.id] ?: it
            when (it.id) {
                in plan.removeIds -> row.copy(isDeleted = true, repeatRule = null)
                in plan.tombstoneIds -> row.copy(isDeleted = true)
                else -> row
            }
        } + plan.inserts.map { it.copy(id = next++) }
    }
    private fun amounts(rows: List<AllocationRow>, months: IntRange) =
        months.map { i -> Allocations.live(rows).filter { it.month == m(i) }.sumOf { it.amount } }

    /** What the plain series would add at the next start, half a year later. */
    private fun grown(rows: List<AllocationRow>) =
        Allocations.seriesParents(rows).flatMap { Allocations.missingSeriesMonths(rows, it.id, null, YearMonth.from(today).plusMonths(6)) }

    @Test fun everyTwoMonthsMakesThreeYearsOfRows() {
        val plan = repeats.set(request(monthly(2)), emptyList()) { 0 }
        assertEquals(19, plan.inserts.size)
        assertEquals(listOf(100L, 0, 100, 0, 100), amounts(apply(emptyList(), plan), 1..5))
        assertTrue(plan.preview.isEmpty)
        assertEquals("1|G|m2|1|20270101||100", plan.inserts.first().repeatRule)
        assertTrue(plan.inserts.all { !it.isRecurring && it.parentId == null })
    }

    @Test fun onlyWeeksMultiplyTheAmount() {
        val twice = repeats.set(request(RepeatPattern(days = listOf(RepeatDay.day(15), RepeatDay.LastWorkday), until = m(2).atEndOfMonth())), emptyList()) { 0 }
        assertEquals(listOf(100L, 100), twice.inserts.map { it.amount })
        // By month there is no day, and the end is the end of its month.
        assertEquals("1|G|m1|1|20270101|20270228|100", twice.inserts.first().repeatRule)
        val weekly = AllocationRepeatRequest(category, m(1), 100, RepeatPattern(RepeatPattern.Unit.Week, 2, until = LocalDate.of(2027, 3, 31)), LocalDate.of(2027, 1, 1))
        // Jan 1, 15, 29; Feb 12, 26; Mar 12, 26.
        assertEquals(listOf(300L, 200, 200), repeats.set(weekly, emptyList()) { 0 }.inserts.map { it.amount })
    }

    @Test(expected = RepeatHasNoDates::class) fun aRepeatThatEndsBeforeItStartsIsRefused() {
        repeats.set(request(monthly(1, until = m(0))), emptyList()) { 0 }
    }

    /** Arthur's case: every 2 months, with one-off allocations between and on the months. */
    @Test fun aRepeatOverridesTheMonthsAhead() {
        val rows = listOf(row(1, 0, 70), row(2, 2, 70), row(3, 3, 70), row(4, 4, 70), row(5, 5, 100))
        val plan = repeats.set(request(monthly(2)), rows) { if (it == m(4)) 45 else 0 }
        assertEquals(AllocationRepeatPreview(replaced = listOf(m(3)), erased = listOf(m(2)), fromTransactions = listOf(m(4))), plan.preview)
        val after = apply(rows, plan)
        // The past month (0) is untouched. Month 4 has expenses of its own.
        assertEquals(listOf(70L, 100, 0, 100, 45, 100, 0), amounts(after, 0..6))
        assertNull(after.first { it.id == 4L }.repeatRule)
    }

    @Test fun anInBetweenMonthWithExpensesGetsAnAllocation() {
        val plan = repeats.set(request(monthly(2)), emptyList()) { if (it == m(2)) 45 else 0 }
        assertEquals(listOf(m(2)), plan.preview.fromTransactions)
        assertEquals(listOf(100L, 45, 100), amounts(apply(emptyList(), plan), 1..3))
    }

    @Test fun keepExistingOnlyFillsEmptyMonths() {
        val rows = listOf(row(1, 2, 70), row(2, 3, 70))
        val plan = repeats.set(request(monthly(2), overwrite = false), rows) { 45 }
        assertTrue(plan.preview.isEmpty)
        assertEquals(listOf(100L, 70, 70, 0, 100), amounts(apply(rows, plan), 1..5))
    }

    @Test fun monthsAfterTheEndStay() {
        val rows = listOf(row(1, 2, 70), row(2, 6, 70))
        val after = apply(rows, repeats.set(request(monthly(2, until = m(4))), rows) { 0 })
        assertEquals(listOf(100L, 0, 100, 0, 0, 70), amounts(after, 1..6))
    }

    @Test fun anotherSeriesThatLosesMonthsDoesNotGrowBack() {
        val old = listOf(row(1, -1, 50, recurring = true)) + (0..37).map { row(it + 2L, it, 50, parent = 1) }
        val after = apply(old, repeats.set(request(monthly(2)), old) { 0 })
        assertEquals(emptyList<AllocationRow>(), grown(after))
        assertEquals(listOf(50L, 50, 100, 0, 100, 0), amounts(after, -1..4))
        // With an end, the months after it stay as single ones.
        val short = apply(old, repeats.set(request(monthly(2, until = m(3))), old) { 0 })
        assertEquals(listOf(100L, 0, 100, 50, 50), amounts(short, 1..5))
        assertEquals(emptyList<AllocationRow>(), grown(short))
        assertTrue(Allocations.live(short).filter { it.month > m(3) }.all { it.parentId == null })
    }

    @Test fun anotherRuleThatLosesItsMonthsEnds() {
        val rule = RepeatRule("OTHER", monthly(1), m(0).atDay(1), "50").text
        val old = (0..37).map { row(it + 1L, it, 50, rule) }
        val after = apply(old, repeats.set(request(monthly(2)), old) { 0 })
        assertEquals(m(0).atEndOfMonth(), after.first { it.id == 1L }.repeat!!.pattern.until)
        assertTrue(AllocationRepeats(today.plusMonths(3)).topUp(after).all { it.repeat!!.group == "G" })
    }

    @Test fun changingTheRepeatKeepsTheMonthsBefore() {
        val first = apply(emptyList(), AllocationRepeats(LocalDate.of(2026, 11, 5)) { "G" }.set(request(monthly(1, until = m(30)), month = -1), emptyList()) { 0 })
        val opened = first.first { it.month == m(1) }
        val after = apply(first, repeats.set(request(monthly(3), perTime = 90, editing = opened.id), first) { 0 })
        assertEquals(listOf(100L, 100, 90, 0, 0, 90), amounts(after, -1..4))
        // One repeat still: the same group, and the earlier rows end before the change.
        assertEquals(setOf("G"), Allocations.live(after).map { it.repeat!!.group }.toSet())
        assertEquals(m(0).atEndOfMonth(), after.first { it.month == m(0) }.repeat!!.pattern.until)
        assertEquals("90", after.first { it.month == m(4) && !it.isDeleted }.repeat!!.lane)
    }

    @Test fun aPlainSeriesCanGetARule() {
        val old = listOf(row(1, -1, 50, recurring = true)) + (0..37).map { row(it + 2L, it, 50, parent = 1) }
        val after = apply(old, repeats.set(request(monthly(2), perTime = 80, editing = 3), old) { 0 })
        assertEquals(listOf(50L, 50, 80, 0, 80), amounts(after, -1..3))
        val live = Allocations.live(after)
        assertTrue(live.none { it.isRecurring || it.parentId != null })
        assertEquals(setOf("G"), live.map { it.repeat!!.group }.toSet())
    }

    @Test fun aMonthTheUserDeletedStaysDeleted() {
        val rows = apply(emptyList(), repeats.set(request(monthly(1, until = m(60))), emptyList()) { 0 })
            .map { if (it.month == m(3)) it.copy(isDeleted = true) else it }
        assertEquals(emptyList<AllocationRow>(), repeats.topUp(rows))
        val after = apply(rows, repeats.set(request(monthly(1), perTime = 30, editing = rows.first().id), rows) { 0 })
        assertEquals(listOf(30L, 30, 0, 30), amounts(after, 1..4))
    }

    @Test fun topUpUsesTheAmountPerTimeOfTheRule() {
        val rows = apply(emptyList(), repeats.set(request(monthly(2)), emptyList()) { 0 })
        // Only the last month got another amount.
        val edited = rows.map { if (it.month == rows.maxOf { r -> r.month }) AllocationRepeats.withPerTime(it, 999, AllocationEditScope.ThisOnly) else it }
        assertEquals(999, edited.maxBy { it.month }.amount)
        assertEquals(listOf(100L), AllocationRepeats(today.plusMonths(2)).topUp(edited).map { it.amount })
        val all = rows.map { AllocationRepeats.withPerTime(it, 130, AllocationEditScope.All) }
        assertEquals(listOf(130L), AllocationRepeats(today.plusMonths(2)).topUp(all).map { it.amount })
        // An older rule without the amount: the newest row's.
        val bare = rows.map { it.copy(repeatRule = it.repeat!!.copy(lane = "").text) }
        assertEquals(listOf(100L), AllocationRepeats(today.plusMonths(2)).topUp(bare).map { it.amount })
        // Never where the category already has one.
        val taken = rows + row(900, 39, 5)
        assertEquals(emptyList<AllocationRow>(), AllocationRepeats(today.plusMonths(2)).topUp(taken))
    }

    @Test fun scopesFollowTheRule() {
        val rows = apply(emptyList(), repeats.set(request(monthly(2)), emptyList()) { 0 })
        val third = rows.first { it.month == m(5) }
        assertTrue(Allocations.isPartOfSeries(rows, third.id))
        assertEquals(setOf(third.id), Allocations.editTargets(rows, third.id, AllocationEditScope.ThisOnly, null).toSet())
        assertEquals(17, Allocations.editTargets(rows, third.id, AllocationEditScope.ThisAndLater, null).size)
        assertEquals(19, Allocations.editTargets(rows, third.id, AllocationEditScope.All, null).size)
        val gone = Allocations.deletePlan(rows, third.id, AllocationEditScope.ThisAndLater)
        assertEquals(17, gone.remove.size)
        assertEquals(setOf(third.id), Allocations.deletePlan(rows, third.id, AllocationEditScope.ThisOnly).tombstone)
        val left = rows.map { r -> r.copy(isDeleted = r.id in gone.tombstone || r.id in gone.remove, repeatRule = if (r.id in gone.rules) gone.rules[r.id] else r.repeatRule) }
        assertEquals(listOf(100L, 0, 100, 0, 0), amounts(left, 1..5))
        assertEquals(emptyList<AllocationRow>(), AllocationRepeats(today.plusMonths(4)).topUp(left))
    }

    /** The first test build kept days on a month's rule, with the amount for one day in it. */
    @Test fun anOlderRuleWithSeveralDays() {
        val rule = RepeatRule("OLD", monthly(1, 5, 20), m(1).atDay(1), "100").text
        val rows = (1..37).map { row(it.toLong(), it, 200, rule) }
        assertEquals(200, AllocationRepeats.perTime(rows[0]))
        assertTrue(AllocationRepeats.isPlain(AllocationRepeats.shownPattern(rows[0])))
        assertEquals(listOf(200L), AllocationRepeats(today.plusMonths(1)).topUp(rows).map { it.amount })
        val once = AllocationRepeats.withPerTime(rows[0], 300, AllocationEditScope.ThisOnly)
        assertEquals(300L to rule, once.amount to once.repeatRule)
        val all = AllocationRepeats.withPerTime(rows[0], 300, AllocationEditScope.All)
        assertEquals(300L to "1|OLD|m1|1|20270101||300", all.amount to all.repeatRule)
        // Day 20 with an end on June 10: May is the last month.
        val ends = RepeatPattern(days = listOf(RepeatDay.day(20)), until = LocalDate.of(2027, 6, 10))
        assertEquals(LocalDate.of(2027, 5, 31), AllocationRepeats.withoutDays(ends, m(1).atDay(1)).until)
    }
}
