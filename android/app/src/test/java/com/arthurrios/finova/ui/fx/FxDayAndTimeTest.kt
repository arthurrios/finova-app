package com.arthurrios.finova.ui.fx

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

/** The market-rate label names the day when the quote is not from today, as iOS dayAndTime. */
class FxDayAndTimeTest {
    private val zone = ZoneId.systemDefault()
    private val today = LocalDate.of(2026, 12, 10)
    private fun at(day: LocalDate) = day.atTime(8, 30).atZone(zone).toEpochSecond()

    @Test fun todayAndYesterdaySayTheirName() {
        val time = FxFormat.shortTime(at(today))
        assertEquals("hoje $time", FxFormat.dayAndTime(at(today), "hoje", "ontem", now = today))
        assertEquals("ontem $time", FxFormat.dayAndTime(at(today.minusDays(1)), "hoje", "ontem", now = today))
    }

    @Test fun anOlderQuoteShowsItsDate() {
        val old = at(LocalDate.of(2026, 12, 5))
        val label = FxFormat.dayAndTime(old, "hoje", "ontem", now = today)
        assertEquals(FxFormat.shortDate(old) + " " + FxFormat.shortTime(old), label)
        assertTrue(label.contains("5") && !label.startsWith("hoje"))
    }
}
