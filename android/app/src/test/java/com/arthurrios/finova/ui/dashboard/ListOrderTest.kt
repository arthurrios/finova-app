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

    @Test fun theGapIsBetweenWhatComesAndTheRest() {
        fun past(order: ListOrder, list: List<TransactionRowUi> = rows) = pastStart(monthRows(list, order, today), order, today)
        assertEquals(3, past(ListOrder.ComingUp))
        assertEquals(null, past(ListOrder.ByDate))
        assertEquals("nothing to come", null, past(ListOrder.ComingUp, rows.filter { it.date <= today }))
        assertEquals("all to come", null, past(ListOrder.ComingUp, rows.filter { it.date > today }))
        assertEquals(null, past(ListOrder.ComingUp, emptyList()))
    }

    @Test fun theButtonIsThereOnlyWhenTheOrdersDiffer() {
        assertTrue(hasListOrders(rows, today))
        assertFalse(hasListOrders(listOf(january(2, 20), january(1, 15)), today))
        assertFalse(hasListOrders(emptyList(), today))
    }
}
