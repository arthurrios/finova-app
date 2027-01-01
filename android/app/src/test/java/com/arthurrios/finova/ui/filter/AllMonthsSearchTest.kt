package com.arthurrios.finova.ui.filter

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.toRowUi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import java.time.LocalDate

/** The same case as on iPhone (AllMonthsSearchTests.swift) and on the web. */
class AllMonthsSearchTest {
    private val today = LocalDate.of(2027, 1, 10)

    private fun row(
        id: Long, title: String, date: String, series: String = "row:$id", isIncome: Boolean = false,
        category: TransactionCategory = TransactionCategory.Market, statement: Int? = null,
    ) = TransactionRowUi(
        id = id, title = title, date = LocalDate.parse(date), amount = 1_000, isIncome = isIncome, icon = 0,
        category = category, statementTransactionCount = statement, series = series,
    )

    private val rows = listOf(
        row(1, "Café São João", "2025-03-02"),
        row(2, "Rent", "2026-12-05", "rent"),
        row(3, "Rent", "2027-01-10", "rent"),
        row(4, "Rent", "2027-02-05", "rent"),
        row(5, "Rent", "2027-03-05", "rent"),
        row(6, "Visa", "2027-01-20", "card:1", statement = 3),
        row(7, "Rent a car", "2027-02-09"),
        row(8, "Rent a car", "2027-04-09"),
        row(9, "Visa", "2027-02-20", "card:1", statement = 1),
    )
    private val index = SearchIndex(rows) { if (it.statementTransactionCount != null) "${it.title} Statement" else it.title }

    private fun find(text: String, filters: TransactionFilters = TransactionFilters()) =
        index.search(text, filters, today).let { r -> r.next.map { it.id } to r.done.map { it.id } }

    @Test fun findsEveryMonthAndOnlyTheNextOfARepeat() {
        assertEquals(listOf(4L, 7L, 8L) to listOf(3L, 2L), find(" rent"))
        assertEquals(listOf(6L) to emptyList<Long>(), find("visa"))
        assertEquals(listOf(6L) to emptyList<Long>(), find("STATEMENT"))
    }

    @Test fun ignoresCaseAndAccentsAndLooksOnlyAtTheTitle() {
        assertEquals(emptyList<Long>() to listOf(1L), find("cafe sao"))
        assertEquals(emptyList<Long>() to emptyList<Long>(), find("market"))
        assertEquals(emptyList<Long>() to emptyList<Long>(), find("  "))
    }

    @Test fun filtersApplyButTheDayRangeDoesNot() {
        assertEquals(listOf(4L, 7L, 8L) to listOf(3L, 2L), find("rent", TransactionFilters(startDay = 1, endDay = 6, useGlobalFilter = false)))
        assertEquals(emptyList<Long>() to emptyList<Long>(), find("rent", TransactionFilters(types = setOf(true))))
    }

    @Test fun partsWithoutRowsHaveNoHeading() {
        assertEquals(listOf(R.string.search_part_next, R.string.search_part_done), index.search("rent", TransactionFilters(), today).parts.map { it.heading })
        assertEquals(listOf(R.string.search_part_done), index.search("cafe", TransactionFilters(), today).parts.map { it.heading })
        assertEquals(emptyList<RowPart>(), index.search("nothing", TransactionFilters(), today).parts)
    }

    @Test fun aRepeatAndACardsStatementsAreOneSeriesEach() {
        fun transaction(id: Long, parent: Long? = null, card: Long? = null) = Transaction(
            id = id, title = "T", category = TransactionCategory.Market, type = TransactionType.Expense, amount = 1, date = today,
            budgetMonth = java.time.YearMonth.from(today), parentTransactionId = parent, creditCardId = card, isCreditCardStatement = card != null,
        ).toRowUi().series
        assertEquals(transaction(1), transaction(2, parent = 1))
        assertEquals(transaction(-1, card = 7), transaction(-2, card = 7))
        assertNotEquals(transaction(1), transaction(3))
        assertNotEquals(transaction(7), transaction(-1, card = 7))
    }

    @Test fun rowsOfOneDayKeepTheirOrder() {
        val same = SearchIndex(listOf(row(9, "A", "2027-01-01"), row(5, "A", "2027-01-01"), row(7, "A", "2027-01-02")))
        assertEquals(listOf(7L, 9L, 5L), same.search("a", TransactionFilters(), today).done.map { it.id })
    }
}
