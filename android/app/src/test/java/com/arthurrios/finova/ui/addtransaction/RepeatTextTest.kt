package com.arthurrios.finova.ui.addtransaction

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate

/** Same cases as iOS `RepeatSeriesTests.testTheStartMovesToTheFirstPickedDay`. */
class RepeatTextTest {
    private fun first(days: List<RepeatDay>, from: String) = RepeatPattern(days = days).firstDate(LocalDate.parse(from)).toString()

    @Test
    fun theStartMovesToTheFirstPickedDay() {
        assertEquals("2027-01-27", first(listOf(RepeatDay.day(15), RepeatDay.day(27)), from = "2027-01-20"))
        assertEquals("2027-01-15", first(listOf(RepeatDay.day(15)), from = "2027-01-15"))
        assertEquals("2027-02-10", first(listOf(RepeatDay.day(10)), from = "2027-01-20"))
        assertEquals("2027-02-28", first(listOf(RepeatDay.day(31)), from = "2027-02-01"))
        assertEquals("2027-01-29", first(listOf(RepeatDay.LastWorkday), from = "2027-01-05"))
    }

    @Test
    fun theNextDatesMoveOffAWeekend() {
        val day = RepeatPattern(days = listOf(RepeatDay.day(16)))
        val from = LocalDate.parse("2027-01-10")
        assertEquals("2027-01-16", day.nextDates(from).first().toString())
        assertEquals("2027-01-18", day.nextDates(from, BusinessDayRule.NextBusinessDay).first().toString())
        assertEquals("2027-01-15", day.nextDates(from, BusinessDayRule.PreviousBusinessDay).first().toString())
    }
}
