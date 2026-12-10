package com.arthurrios.finova.domain.time

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.YearMonth

/** The month a finished import opens on, and the warning for older statements. */
class SeriesMonthsCarouselIndexTest {
    private val today = YearMonth.of(2026, 12)

    @Test fun todayIsAtTodayIndex() = assertEquals(SeriesMonths.todayIndex(), SeriesMonths.carouselIndex(today, today))

    @Test fun twelveMonthsBackIsTheFirstCard() = assertEquals(0, SeriesMonths.carouselIndex(YearMonth.of(2025, 12), today))

    @Test fun thirteenMonthsBackHasNoCard() = assertNull(SeriesMonths.carouselIndex(YearMonth.of(2025, 11), today))

    @Test fun aStatementFrom2023HasNoCard() = assertNull(SeriesMonths.carouselIndex(YearMonth.of(2023, 5), today))

    @Test fun lastCardIsTwoYearsAhead() {
        assertEquals(36, SeriesMonths.carouselIndex(YearMonth.of(2028, 12), today))
        assertNull(SeriesMonths.carouselIndex(YearMonth.of(2029, 1), today))
    }
}
