package com.arthurrios.finova.ui.format

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate
import java.util.Locale

class LocaleDatesTest {
    private val us = Locale.US
    private val br = Locale.forLanguageTag("pt-BR")
    private val day = LocalDate.of(2026, 12, 20)

    @Test fun fullDateFollowsTheLocale() {
        assertEquals("12/20/2026", day.format(LocaleDates.numericDate(us)))
        assertEquals("20/12/2026", day.format(LocaleDates.numericDate(br)))
    }

    @Test fun dayMonthFollowsTheLocale() {
        assertEquals("12/20", day.format(LocaleDates.numericDayMonth(us)))
        assertEquals("20/12", day.format(LocaleDates.numericDayMonth(br)))
    }

    /** pt-BR must not change: every day of 2026 matches the old fixed "dd/MM/yyyy". */
    @Test fun portugueseMatchesTheOldFixedFormatEveryDay() {
        val old = java.time.format.DateTimeFormatter.ofPattern("dd/MM/yyyy")
        var d = LocalDate.of(2026, 1, 1)
        while (d.year == 2026) {
            assertEquals(d.format(old), d.format(LocaleDates.numericDate(br)))
            d = d.plusDays(1)
        }
    }

    /** 1 Feb shows month-first in the US, so day and month can't be mixed up silently. */
    @Test fun dayAndMonthAreNotSwapped() {
        val firstFeb = LocalDate.of(2026, 2, 1)
        assertEquals("02/01/2026", firstFeb.format(LocaleDates.numericDate(us)))
        assertEquals("01/02/2026", firstFeb.format(LocaleDates.numericDate(br)))
    }
}
