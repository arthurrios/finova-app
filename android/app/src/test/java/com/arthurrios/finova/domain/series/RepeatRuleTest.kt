package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

/** The same cases and texts as iOS `RepeatRuleTests`: both apps read and write the same rows. */
class RepeatRuleTest {
    private fun d(n: Int): LocalDate = LocalDate.of(n / 10_000, n / 100 % 100, n % 100)
    private val month = RepeatPattern.Unit.Month
    private val week = RepeatPattern.Unit.Week

    private fun rule(unit: RepeatPattern.Unit, every: Int, days: List<RepeatDay>, from: Int, until: Int? = null, lane: String = "") =
        RepeatRule("g", RepeatPattern(unit, every, days, until?.let(::d)), d(from), lane)

    private fun days(rule: RepeatRule, from: Int, to: Int) = rule.occurrences(d(from), d(to)).map { RepeatRule.number(it.day).toInt() }
    private fun day(n: Int) = RepeatDay.day(n)

    @Test fun theTextGoesThereAndBack() {
        val all = listOf(
            rule(month, 1, listOf(day(15), RepeatDay.LastWorkday), 20270115, lane = "W"),
            rule(month, 2, listOf(day(5)), 20270205, 20281231, "5"),
            rule(week, 2, emptyList(), 20270108, 20270630, "0"),
        )
        for (one in all) assertEquals(one, RepeatRule.parse(one.text))
        assertEquals("1|g|m1|15,W|20270115||W", all[0].text)
        assertEquals("1|g|w2||20270108|20270630|0", all[2].text)
    }

    @Test fun aRuleOfANewerVersionIsNotGuessed() {
        for (text in listOf(
            "2|g|m1|15|20270115||15", "1|g|y1|15|20270115||15", "1|g|m1|15,X|20270115||15",
            "1|g|m0|15|20270115||15", "1|g|m1||20270115||15", "", "1|g|m1|15|20270115|soon|15", null,
        )) assertNull(text, RepeatRule.parse(text))
    }

    @Test fun twoDaysAMonthClampInShortMonths() {
        assertEquals(
            listOf(20270115, 20270131, 20270215, 20270228, 20270315, 20270331, 20270415, 20270430),
            days(rule(month, 1, listOf(day(15), day(31)), 20270115), 20270101, 20270430),
        )
    }

    @Test fun everyTwoMonths() {
        val two = rule(month, 2, listOf(day(10)), 20270210)
        assertEquals(listOf(20270210, 20270410, 20270610, 20270810, 20271010, 20271210), days(two, 20270101, 20271231))
        assertEquals(listOf(20270610, 20270810), days(two, 20270501, 20270831))
        assertEquals(listOf(20261101, 20270401, 20270901), days(rule(month, 5, listOf(day(1)), 20261101), 20261101, 20271231))
    }

    @Test fun weeksNeverPutTwoRowsOfALaneInOneMonth() {
        for (every in 1..6) {
            val list = rule(week, every, emptyList(), 20270101).occurrences(d(20270101), d(20291231))
            assertEquals(list.size, list.map { it.slot to it.lane }.toSet().size)
        }
        assertEquals(listOf(20270108, 20270122, 20270205, 20270219), days(rule(week, 2, emptyList(), 20270108), 20270101, 20270228))
    }

    @Test fun theEndDateIsTheLastDay() {
        assertEquals(listOf(20270110, 20270210, 20270310), days(rule(month, 1, listOf(day(10)), 20270110, 20270310), 20270101, 20271231))
        assertEquals(2, days(rule(month, 1, listOf(day(10)), 20270110, 20270309), 20270101, 20271231).size)
    }

    @Test fun theLastWorkdayIsNeverOnAWeekend() {
        assertEquals(d(20270129), RepeatRule.lastWorkday(d(20270131)))
        assertEquals(d(20270226), RepeatRule.lastWorkday(d(20270228)))
        assertEquals(d(20270331), RepeatRule.lastWorkday(d(20270331)))
        val last = listOf(RepeatDay.LastWorkday)
        assertEquals(listOf(20270131), days(rule(month, 1, last, 20270101, 20270129), 20270101, 20271231))
        assertEquals(listOf(20270228), days(rule(month, 1, last, 20270130), 20270101, 20270228))
    }

    @Test fun onlyThePlainMonthlyRepeatNeedsNoRule() {
        val date = d(20270115)
        assertTrue(RepeatPattern(days = listOf(day(15))).isPlainMonthly(date))
        assertFalse(RepeatPattern(days = listOf(day(16))).isPlainMonthly(date))
        assertFalse(RepeatPattern(days = listOf(day(15), day(27))).isPlainMonthly(date))
        assertFalse(RepeatPattern(every = 2, days = listOf(day(15))).isPlainMonthly(date))
        assertFalse(RepeatPattern(days = listOf(day(15)), until = d(20271231)).isPlainMonthly(date))
        assertFalse(RepeatPattern(week).isPlainMonthly(date))
    }

    /** Two days of one repeat on one date are sent with other times, or the iPhone's clean-up removes one. */
    @Test fun eachDayOfARepeatIsSentWithItsOwnTime() {
        fun seconds(lane: String) = RepeatRule.wireSeconds("1|g|m1|15,W|20270115||$lane")
        assertEquals(15L, seconds("15"))
        assertEquals(32L, seconds("W"))
        assertEquals(0L, RepeatRule.wireSeconds(null))
        assertEquals(2L, RepeatRule.wireSeconds("1|g|w1||20270115||2"))
    }

    @Test fun theUuidOfARowIsTheIphones() {
        assertEquals(DeterministicIdentity.v5("txrepeat|G|W|20270131"), DeterministicIdentity.repeatInstance("G", "W", "20270131"))
    }
}
