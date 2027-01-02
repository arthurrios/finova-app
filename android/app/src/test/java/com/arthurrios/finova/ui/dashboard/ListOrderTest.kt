package com.arthurrios.finova.ui.dashboard

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Rules: all-wallets/rules.md, section 5, "Order, and the day in each row". */
class ListOrderTest {
    private val today = LocalDate.of(2027, 1, 15)

    private fun row(id: Long, date: LocalDate) = TransactionRowUi(id = id, title = "$id", date = date, amount = 1, isIncome = false, icon = 0)

    private fun january(id: Long, day: Int) = row(id, LocalDate.of(2027, 1, day))

    /** Newest first, as the lists come: two rows on the 20th and two today. */
    private val rows = listOf(january(7, 25), january(6, 20), january(5, 20), january(4, 15), january(3, 15), january(2, 14), january(1, 2))

    private fun ids(order: ListOrder, list: List<TransactionRowUi> = rows) = monthRows(list, order, today).map { it.id }

    @Test fun comingUpStartsWithTheSoonestThenGoesBackFromToday() {
        assertEquals(listOf(5L, 6L, 7L, 4L, 3L, 2L, 1L), ids(ListOrder.ComingUp))
    }

    @Test fun byDateIsTheListAsItWas() {
        assertEquals(rows.map { it.id }, ids(ListOrder.ByDate))
    }

    @Test fun aPastMonthIsTheSameInBothAndAFutureOneStartsAtItsFirstDay() {
        val december = listOf(row(2, LocalDate.of(2026, 12, 30)), row(1, LocalDate.of(2026, 12, 1)))
        assertEquals(listOf(2L, 1L), ids(ListOrder.ComingUp, december))
        val february = listOf(row(4, LocalDate.of(2027, 2, 20)), row(3, LocalDate.of(2027, 2, 1)))
        assertEquals(listOf(3L, 4L), ids(ListOrder.ComingUp, february))
    }

    @Test fun theButtonIsThereOnlyWhenTheOrdersDiffer() {
        assertTrue(hasListOrders(rows, today))
        assertFalse(hasListOrders(listOf(january(2, 20), january(1, 15)), today))
        assertFalse(hasListOrders(emptyList(), today))
    }

    @Test fun eachRowSaysWhen() {
        fun day(offset: Long) = RowDay.of(today.plusDays(offset), today)
        assertEquals(RowDay.Date, day(-2))
        assertEquals(RowDay.Yesterday, day(-1))
        assertEquals(RowDay.Today, day(0))
        assertEquals(RowDay.Tomorrow, day(1))
        assertEquals(RowDay.InDays(2), day(2))
        assertEquals(RowDay.InDays(6), day(6))
        assertEquals(RowDay.Date, day(7))
        // Over the end of the year too.
        assertEquals(RowDay.Yesterday, RowDay.of(LocalDate.of(2026, 12, 31), LocalDate.of(2027, 1, 1)))
    }
}
