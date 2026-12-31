package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.fx.ForeignAmount
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** The same cases as iOS `RepeatSeriesTests`, on an in-memory list that takes the plans. */
class RepeatSeriesTest {
    private fun d(n: Int): LocalDate = LocalDate.of(n / 10_000, n / 100 % 100, n % 100)
    private fun n(day: LocalDate) = RepeatRule.number(day).toInt()
    private val now = d(20270120)
    private val twoDays = RepeatPattern(days = listOf(RepeatDay.day(15), RepeatDay.LastWorkday))

    private var stored = listOf<Transaction>()
    private var deleted = listOf<Transaction>()
    private var nextId = 1L

    private fun planner(today: LocalDate = now) = RepeatSeries(today, foreignEdit = { _, new -> new })

    private fun draft(day: Int, amount: Long = 1_000, title: String = "Salary", rule: BusinessDayRule = BusinessDayRule.Exact, foreign: ForeignAmount? = null) =
        TransactionDraft(title, TransactionCategory.Salary, TransactionType.Income, amount, d(day), rule, foreign = foreign)

    /** What `FinanceRepository.save` and `remove` do. */
    private fun save(plan: RepeatPlan): Int {
        val ids = mutableMapOf<Long, Long>()
        fun parent(row: Transaction) = row.parentTransactionId?.let { if (it < 0) ids.getValue(it) else it }
        for (row in plan.inserts) {
            ids[row.id] = nextId++
            stored = stored + row.copy(id = ids.getValue(row.id), parentTransactionId = parent(row))
        }
        val updates = plan.updates.map { it.copy(parentTransactionId = parent(it)) }.associateBy { it.id }
        assertTrue(updates.keys.none { it in plan.removeIds })
        stored = stored.map { updates[it.id] ?: it }
        remove(SeriesDeletion(plan.removeIds, detach = plan.removeIds))
        oneRowPerSeriesAndMonth()
        return plan.inserts.size
    }

    private fun remove(what: SeriesDeletion) {
        stored = stored.map { row ->
            var r = row
            what.newParents[r.id]?.let { r = r.copy(parentTransactionId = it) }
            what.rules[r.id]?.let { r = r.copy(repeatRule = it) }
            if (r.id in what.detach) r = r.copy(parentTransactionId = r.id, repeatRule = null)
            r
        }
        deleted = deleted + stored.filter { it.id in what.deleteIds }
        stored = stored.filter { it.id !in what.deleteIds }
    }

    private fun oneRowPerSeriesAndMonth() {
        assertEquals(stored.size, stored.map { SeriesRules.seriesId(it) to it.slot }.toSet().size)
        assertTrue(stored.all { it.budgetMonth == it.slot })
        // Every parent is a live row of its own series.
        assertTrue(stored.all { r -> stored.any { it.id == r.parentTransactionId } })
    }

    private fun create(day: Int, pattern: RepeatPattern, foreign: ForeignAmount? = null) = save(planner().create(draft(day, foreign = foreign), pattern))
    private fun topUp(today: Int) = save(planner(d(today)).topUp(stored, deleted))
    private fun row(day: Int) = stored.single { it.unadjusted == d(day) }
    private fun days(through: Int = 20991231) = stored.map { n(it.unadjusted) }.filter { it <= through }.sorted()
    private fun amounts(vararg days: Int) = days.map { row(it).amount }

    private fun edit(
        day: Int, amount: Long, option: SeriesEditOption, to: Int = day, change: RepeatChange? = null, title: String = "Salary",
    ) {
        val gone = deleted.mapNotNull { t -> t.parentTransactionId?.let { it to t.slot } }.groupBy({ it.first }, { it.second }).mapValues { it.value.toSet() }
        val target = row(day)
        save(planner().edit(target, draft(to, amount, title, target.businessDayRule, target.foreign), option, change, stored, gone))
    }

    private fun delete(day: Int, option: SeriesDeleteOption) = remove(SeriesRules.deletion(row(day), option, stored))

    /** A plain monthly series, as every version of the app made it. Returns its first row's id. */
    private fun plain(from: Int, months: Int, amount: Long = 1_000): Long {
        val head = nextId
        for (i in 0 until months) {
            val day = d(from).plusMonths(i.toLong())
            stored = stored + Transaction(
                id = nextId++, title = "Salary", category = TransactionCategory.Salary, type = TransactionType.Income, amount = amount,
                date = day, budgetMonth = YearMonth.from(day), isRecurring = i == 0, parentTransactionId = head, unadjustedDate = day,
                seriesPeriod = YearMonth.from(day),
            )
        }
        return head
    }

    // ---- Create and top-up ----

    @Test fun aSalaryWithTwoDaysAMonth() {
        create(20270115, twoDays)
        assertEquals(listOf(20270115, 20270131, 20270215, 20270228, 20270315, 20270331), days(20270331))
        assertEquals(20270129, n(row(20270131).date))
        assertTrue(stored.all { !it.isRecurring && it.mode == TransactionMode.Recurring })
        assertEquals(2, stored.map { it.parentTransactionId }.toSet().size)
    }

    @Test fun theCleaningLadyEveryTwoMonths() {
        create(20270210, RepeatPattern(every = 2, days = listOf(RepeatDay.day(10))))
        assertEquals(listOf(20270210, 20270410, 20270610, 20270810), days(20270831))
    }

    @Test fun everyTwoWeeksUntilADay() {
        create(20270108, RepeatPattern(RepeatPattern.Unit.Week, 2, until = d(20270305)))
        assertEquals(listOf(20270108, 20270122, 20270205, 20270219, 20270305), days())
        assertEquals(0, topUp(20300101))
    }

    @Test fun everyWeekGoesOn() {
        create(20270108, RepeatPattern(RepeatPattern.Unit.Week, 1))
        assertEquals(0, topUp(20270120))
        assertTrue(topUp(20270320) in 8..10)
        assertEquals(0, topUp(20270320))
    }

    @Test fun twoDaysThatLandOnOneDateBothStay() {
        create(20270130, RepeatPattern(days = listOf(RepeatDay.day(30), RepeatDay.day(31))))
        val february = stored.filter { n(it.unadjusted) == 20270228 }
        assertEquals(2, february.size)
        assertEquals(2, february.map { RepeatRule.wireSeconds(it.repeatRule) }.toSet().size)
    }

    @Test fun aRepeatWithNoDateIsRefused() {
        assertThrows(RepeatHasNoDates::class.java) {
            planner().create(draft(20270120), RepeatPattern(days = listOf(RepeatDay.day(15)), until = d(20270131)))
        }
    }

    @Test fun laterMonthsAreAddedAndNothingTwice() {
        create(20270115, twoDays)
        assertEquals(0, topUp(20270120))
        assertEquals(4, topUp(20270320))
        assertEquals(0, topUp(20270320))
    }

    @Test fun aRemovedMonthIsNotMadeAgain() {
        create(20270115, twoDays)
        delete(20270315, SeriesDeleteOption.ThisOnly)
        topUp(20270620)
        assertEquals(listOf(20270115, 20270131, 20270215, 20270228, 20270331, 20270415, 20270430), days(20270430))
    }

    // ---- Edit values ----

    @Test fun editOnlyThisDayKeepsTheOtherDay() {
        create(20270115, twoDays)
        edit(20270215, 2_000, SeriesEditOption.ThisDayAndLater)
        assertEquals(listOf(1_000L, 2_000L, 2_000L, 1_000L, 1_000L, 1_000L), amounts(20270115, 20270215, 20270315, 20270131, 20270228, 20270331))
    }

    @Test fun editFromHereOnReachesEveryDay() {
        create(20270115, twoDays)
        edit(20270228, 2_000, SeriesEditOption.ThisAndLater)
        assertEquals(listOf(1_000L, 1_000L, 2_000L, 2_000L, 2_000L), amounts(20270131, 20270215, 20270228, 20270315, 20270331))
    }

    @Test fun editAllReachesThePastToo() {
        create(20270115, twoDays)
        edit(20270228, 2_000, SeriesEditOption.All)
        assertTrue(stored.all { it.amount == 2_000L })
    }

    @Test fun editOnlyThisOne() {
        create(20270115, twoDays)
        edit(20270215, 2_000, SeriesEditOption.ThisOnly)
        assertEquals(listOf(20270215), stored.filter { it.amount == 2_000L }.map { n(it.unadjusted) })
    }

    @Test fun aNewNameDoesNotCopyTheAmountToTheOtherDay() {
        create(20270115, twoDays)
        edit(20270228, 3_000, SeriesEditOption.ThisDayAndLater)
        edit(20270228, 3_000, SeriesEditOption.All, title = "Pay")
        assertTrue(stored.all { it.title == "Pay" })
        assertEquals(listOf(1_000L, 3_000L), amounts(20270315, 20270331))
    }

    @Test fun movingOneDayMovesOnlyThatDay() {
        create(20270115, twoDays)
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, to = 20270220)
        assertEquals(listOf(20270115, 20270131, 20270220, 20270228, 20270320, 20270331), days(20270331))
    }

    @Test fun aDollarSalaryKeepsItsOtherDay() {
        fun dollars(amount: Long, rate: Long) = ForeignAmount(currency = "USD", amount = amount, rateMicros = rate, lockedAt = 1)
        create(20270215, twoDays, dollars(500_000, 5_600_000))
        val target = row(20270315)
        save(planner().edit(target, draft(20270315, 3_360_000, foreign = dollars(600_000, 5_600_000)), SeriesEditOption.ThisDayAndLater, null, stored))
        // Another rate, the same dollars: the other day keeps its own dollars.
        save(
            planner().edit(
                row(20270315), draft(20270315, 3_000_000, foreign = dollars(600_000, 5_000_000)), SeriesEditOption.ThisAndLater,
                RepeatChange(twoDays), stored,
            ),
        )
        assertEquals(listOf(500_000L, 500_000L), listOf(20270228, 20270331).map { row(it).foreign?.amount })
    }

    // ---- Change the repeat ----

    @Test fun aPlainSeriesGetsTwoDays() {
        plain(20261115, 38)
        val kept = row(20270215).id
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(twoDays))
        assertEquals(listOf(20261115, 20261215, 20270115, 20270215, 20270228, 20270315, 20270331), days(20270331))
        assertEquals(kept, row(20270215).id)
        assertTrue(stored.none { it.isRecurring })
    }

    @Test fun aChangeNeverMovesADayThatPassed() {
        plain(20261110, 38)
        edit(20261110, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(RepeatPattern(days = listOf(RepeatDay.day(25)))))
        assertEquals(listOf(20261110, 20261210, 20270110, 20270125, 20270225, 20270325), days(20270331))
    }

    @Test fun thereAndBackAgain() {
        create(20270210, RepeatPattern(days = listOf(RepeatDay.day(10)), until = d(20280101)))
        edit(20270210, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(RepeatPattern(every = 2, days = listOf(RepeatDay.day(10)))))
        assertEquals(listOf(20270210, 20270410, 20270610), days(20270630))
        edit(20270210, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(RepeatPattern(days = listOf(RepeatDay.day(10)))))
        assertEquals(listOf(20270210, 20270310, 20270410, 20270510, 20270610), days(20270630))
        assertEquals(0, topUp(20270120))
    }

    @Test fun aMonthTheUserRemovedStaysRemovedAfterAChange() {
        plain(20270115, 37)
        delete(20270315, SeriesDeleteOption.ThisOnly)
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(twoDays))
        assertEquals(listOf(20270115, 20270215, 20270228, 20270331, 20270415, 20270430), days(20270430))
    }

    @Test fun allStillMeansAllAfterAChange() {
        plain(20261115, 38)
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(twoDays))
        edit(20270315, 5_000, SeriesEditOption.All)
        assertEquals(setOf(5_000L), stored.map { it.amount }.toSet())
    }

    @Test fun anEndDateRemovesTheMonthsAfterIt() {
        plain(20270115, 37)
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(RepeatPattern(days = listOf(RepeatDay.day(15)), until = d(20270430))))
        assertEquals(listOf(20270115, 20270215, 20270315, 20270415), days())
        assertEquals(0, topUp(20280101))
    }

    @Test fun twoSalarySeriesBecomeOne() {
        val middle = plain(20261115, 38, 1_000)
        val end = plain(20261127, 38, 1_500)
        assertEquals(listOf(JoinableSeries(end, 27, stored.count { it.parentTransactionId == end && it.unadjusted >= d(20270215) })),
            RepeatSeries.joinable(row(20270215), stored, now))
        val ids = stored.map { it.id }.toSet()
        edit(20270215, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(twoDays, setOf(end)))
        // Every row that was there still is: nothing was deleted and made again.
        assertTrue(stored.map { it.id }.containsAll(ids))
        assertEquals(
            listOf(20261115, 20261127, 20261215, 20261227, 20270115, 20270127, 20270215, 20270228, 20270315, 20270331), days(20270331),
        )
        assertEquals(listOf(1_000L, 1_500L, 1_000L, 1_500L), amounts(20270215, 20270228, 20270315, 20270331))
        assertEquals(middle, row(20261115).id)
        assertTrue(RepeatSeries.joinable(row(20270215), stored, now).isEmpty())
        edit(20270215, 2_000, SeriesEditOption.All)
        assertEquals(setOf(2_000L), stored.map { it.amount }.toSet())
    }

    // ---- Delete ----

    @Test fun deleteOnlyThisDay() {
        create(20270115, twoDays)
        delete(20270228, SeriesDeleteOption.ThisDayAndLater)
        assertEquals(listOf(20270115, 20270131, 20270215, 20270315, 20270415), days(20270430))
        assertTrue(topUp(20270320) > 0)
        assertEquals(listOf(20270115, 20270131, 20270215, 20270315, 20270415), days(20270430))
        // The day can come back.
        edit(20270315, 1_000, SeriesEditOption.ThisAndLater, change = RepeatChange(twoDays))
        assertEquals(listOf(20270115, 20270131, 20270215, 20270315, 20270331, 20270415, 20270430), days(20270430))
    }

    @Test fun deleteFromHereOnEndsTheRepeat() {
        create(20270115, twoDays)
        delete(20270215, SeriesDeleteOption.ThisAndLater)
        assertEquals(listOf(20270115, 20270131), days())
        assertEquals(0, topUp(20280101))
    }

    @Test fun deleteAll() {
        create(20270115, twoDays)
        delete(20270215, SeriesDeleteOption.All)
        assertTrue(stored.isEmpty())
        assertEquals(0, topUp(20270120))
    }

    @Test fun deletingTheFirstRowKeepsTheRest() {
        create(20270115, twoDays)
        delete(20270115, SeriesDeleteOption.ThisOnly)
        oneRowPerSeriesAndMonth()
        assertEquals(listOf(20270131, 20270215, 20270228), days(20270228))
        assertTrue(topUp(20270320) > 0)
    }

    /** Only a repeat with several days a month has "only this day". */
    @Test fun theOneDayChoice() {
        create(20270115, twoDays)
        assertEquals(RepeatDay.day(15), RepeatSeries.oneDay(row(20270215)))
        assertEquals(RepeatDay.LastWorkday, RepeatSeries.oneDay(row(20270228)))
        stored = emptyList()
        plain(20270115, 2)
        assertNull(RepeatSeries.oneDay(row(20270215)))
    }

    /** The old monthly top-up must not add months to a repeat that has its own rule. */
    @Test fun theOldTopUpLeavesRuledRowsAlone() {
        create(20270210, RepeatPattern(every = 2, days = listOf(RepeatDay.day(10))))
        assertTrue(SeriesRules.missingOccurrences(stored, emptySet(), d(20270620)).isEmpty())
    }

    /** With no fee and no difference, the same foreign money is not another amount. */
    @Test fun theSameForeignMoneyIsNotAnotherAmount() {
        val money = ForeignAmount("USD", 1_000)
        val old = SeriesRules.recurringParent(draft(20270115, amount = 5_000, foreign = money))
        assertEquals(false, RepeatSeries.amountDiffers(old, draft(20270115, amount = 5_100, foreign = money)))
        assertEquals(true, RepeatSeries.amountDiffers(old, draft(20270115, amount = 5_000, foreign = money.copy(feeBps = 20))))
        assertEquals(true, RepeatSeries.amountDiffers(old, draft(20270115, amount = 5_000, foreign = money.copy(amount = 1_001))))
    }
}
