package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.UnallocatedSummary
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.history.BudgetForecast
import com.arthurrios.finova.domain.history.BudgetForecastMonth
import com.arthurrios.finova.domain.history.BudgetHistory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.YearMonth

/** Port of FinovaTests/AllCurrenciesBudgetTests.swift, same numbers. */
class AllCurrenciesBudgetTest {
    private val current = YearMonth.of(2026, 12)
    private fun m(offset: Int) = current.plusMonths(offset.toLong())

    private fun history(totals: Map<Int, Pair<Long?, Long>>, window: Int = 13): BudgetHistory = BudgetHistory.of(
        months = (window - 1 downTo 0).map { m(-it) }, current = current, allocations = emptyList(), spentByCategory = emptyMap(),
        monthTotals = totals.entries.associate { (o, v) -> m(o) to BudgetHistory.MonthTotal(v.first, v.second) },
    )

    private fun forecast(months: Map<Int, Pair<Long, Long>>) = BudgetForecast(months.keys.sorted().map { o ->
        val (budget, scheduled) = months.getValue(o)
        BudgetForecastMonth.of(
            m(o), emptyList(), UnallocatedSummary(m(o), budget, 0, scheduled), emptyList(),
            closingBalance = null, deferredCardSpending = 0, statementsDue = 0,
        )
    })

    private fun item(code: String, h: BudgetHistory, f: BudgetForecast = BudgetForecast.Empty) = CurrencyBudgetHistory(code, h, f)

    private val rates = RateBook("BRL", current, today = mapOf("USD" to 5_000_000L), closes = mapOf("USD" to mapOf(m(-1) to 5_200_000L)))

    @Test fun mainFirstThenOthersAToZ() {
        val s = AllCurrenciesBudgetSummary.of(
            listOf(item("USD", history(mapOf(0 to (1L to 1L)))), item("EUR", history(mapOf(0 to (1L to 1L)))), item("BRL", history(mapOf(0 to (1L to 1L))))),
            RateBook("BRL", current, today = mapOf("USD" to 1L, "EUR" to 1L)), "BRL",
        )
        assertEquals(listOf("BRL", "EUR", "USD"), s.currencies)
        assertEquals(listOf("BRL", "EUR", "USD"), s.month(current)!!.segments.map { it.currency })
    }

    @Test fun whatNoWalletHasOfTheTotalIsItsOwnSegment() {
        val histories = listOf(item("BRL", history(mapOf(0 to (100_000L to 20_000L)))), item("USD", history(mapOf(0 to (10_000L to 1_000L)))))
        val s = AllCurrenciesBudgetSummary.of(histories, rates, "BRL", mapOf(current to 200_000L, m(-1) to 30_000L))
        val month = s.month(current)!!
        assertEquals(50_000L, month.segment(PlanKey.ALL)!!.budgetMain)
        assertEquals(200_000L, month.totalBudget)
        assertEquals(25_000L, month.totalUsed)
        assertEquals(30_000L, s.month(m(-1))!!.totalBudget)
        assertEquals(PlanKey.ALL, s.currencies.last())
        // Parts above the total: nothing is left.
        val over = AllCurrenciesBudgetSummary.of(histories, rates, "BRL", mapOf(current to 120_000L)).month(current)!!
        assertNull(over.segment(PlanKey.ALL))
        assertEquals(150_000L, over.totalBudget)
    }

    @Test fun mainCurrencyWalletsAreTheirOwnSegmentAtOneToOne() {
        val key = BudgetKey.mainWallets("BRL")
        val s = AllCurrenciesBudgetSummary.of(
            listOf(
                item("USD", history(mapOf(0 to (100_000L to 10_000L)))),
                CurrencyBudgetHistory("BRL", history(mapOf(0 to (200_000L to 50_000L))), BudgetForecast.Empty, key),
                item("BRL", history(mapOf(0 to (1_000_000L to 500_000L)))),
            ),
            rates, "BRL",
        )
        assertEquals(listOf("BRL", key, "USD"), s.currencies)
        val month = s.month(current)!!
        val seg = month.segment(key)!!
        assertEquals("BRL", seg.currency)
        assertEquals(RateBook.Source.SameCurrency, seg.rate.source)
        assertEquals(50_000L, seg.usedMain)
        assertEquals(500_000L, month.segment("BRL")!!.usedMain)
        assertEquals(500_000L + 50_000 + 50_000, month.totalUsed)
        assertEquals(200_000L, month.ownFigures(key)!!.budget)
        assertEquals("BRL", BudgetKey.currency(key))
        assertEquals("USD", BudgetKey.currency("USD"))
    }

    @Test fun ratesPerMonth() {
        val s = AllCurrenciesBudgetSummary.of(
            listOf(
                item("BRL", history(mapOf(0 to (1_000_000L to 500_000L), -1 to (1_000_000L to 900_000L)))),
                item(
                    "USD", history(mapOf(0 to (100_000L to 10_000L), -1 to (100_000L to 50_000L), -2 to (100_000L to 20_000L))),
                    forecast(mapOf(1 to (100_000L to 20_000L))),
                ),
            ),
            rates, "BRL",
        )
        val now = s.month(current)!!.segment("USD")!!
        assertEquals(RateBook.Source.Today, now.rate.source)
        assertEquals(50_000L, now.usedMain)
        assertEquals(500_000L, now.budgetMain)
        val last = s.month(m(-1))!!.segment("USD")!!
        assertEquals(RateBook.Source.MonthClose, last.rate.source)
        assertEquals(260_000L, last.usedMain)
        val older = s.month(m(-2))!!.segment("USD")!!
        assertEquals(RateBook.Source.TodayForPast, older.rate.source)
        assertEquals(100_000L, older.usedMain)
        val ahead = s.month(m(1))!!
        assertTrue(ahead.isForecast)
        assertEquals(RateBook.Source.Today, ahead.segment("USD")!!.rate.source)
        assertEquals(100_000L, ahead.segment("USD")!!.usedMain)
        assertEquals(500_000L, ahead.segment("USD")!!.budgetMain)
        val main = s.month(current)!!.segment("BRL")!!
        assertEquals(RateBook.Source.SameCurrency, main.rate.source)
        assertEquals(500_000L, main.usedMain)
        assertTrue(s.month(current)!!.isApproximate)
    }

    @Test fun segmentsAreRoundedAndAddUpToTheBar() {
        val odd = RateBook("BRL", current, today = mapOf("USD" to 5_432_100L, "EUR" to 6_123_400L))
        val s = AllCurrenciesBudgetSummary.of(
            listOf(item("BRL", history(mapOf(0 to (333L to 111L)))), item("USD", history(mapOf(0 to (777L to 333L)))), item("EUR", history(mapOf(0 to (999L to 101L))))),
            odd, "BRL",
        )
        val month = s.month(current)!!
        assertEquals(month.segments.sumOf { it.usedMain }, month.totalUsed)
        assertEquals(month.segments.sumOf { it.budgetMain }, month.totalBudget)
        assertEquals(FxConversion.convert(333, "USD", 5_432_100, "BRL"), month.segment("USD")!!.usedMain)
    }

    @Test fun missingRateLeavesTheCurrencyOut() {
        val s = AllCurrenciesBudgetSummary.of(
            listOf(item("BRL", history(mapOf(0 to (100L to 50L)))), item("EUR", history(mapOf(0 to (100L to 50L))))),
            RateBook("BRL", current), "BRL",
        )
        val month = s.month(current)!!
        assertEquals(listOf("BRL"), month.segments.map { it.currency })
        assertEquals(listOf("EUR"), month.missing)
        assertEquals(50L, month.totalUsed)
        assertEquals(listOf("EUR"), s.missingRates)
        assertFalse(month.isApproximate)
    }

    @Test fun missingRateKeepsTheCurrencysOwnFigures() {
        val s = AllCurrenciesBudgetSummary.of(
            listOf(item("BRL", history(mapOf(0 to (100L to 50L)))), item("USD", history(mapOf(0 to (130_000L to 63_400L))))),
            RateBook("BRL", current), "BRL",
        )
        val month = s.month(current)!!
        assertNull(month.segment("USD"))
        assertEquals(AllCurrenciesMonth.OwnFigures("USD", 63_400, 130_000), month.ownFigures("USD"))
        assertEquals(AllCurrenciesMonth.OwnFigures("BRL", 50, 100), month.ownFigures("BRL"))
        assertNull(month.ownFigures("EUR"))
        assertEquals(50L, month.totalUsed)
    }

    @Test fun windowIsTheUnionAndEmptyCurrenciesAddNothing() {
        val s = AllCurrenciesBudgetSummary.of(
            listOf(item("BRL", history(mapOf(0 to (100L to 50L)), 13)), item("USD", history(mapOf(-20 to (100L to 10L)), 21))),
            rates, "BRL",
        )
        assertEquals(21, s.pastMonths.size)
        assertEquals(m(-20), s.pastMonths.first().month)
        assertEquals(listOf("USD"), s.month(m(-20))!!.segments.map { it.currency })
        assertEquals(listOf("BRL"), s.month(current)!!.segments.map { it.currency })
        assertTrue(s.month(m(-5))!!.segments.isEmpty())
    }

    @Test fun sumsEqualEachCurrencysOwnTotals() {
        val brl = history(mapOf(0 to (1_400_000L to 1_248_020L), -1 to (1_400_000L to 1_500_000L)))
        val usd = history(mapOf(0 to (100_000L to 29_790L), -1 to (100_000L to 80_000L)))
        val s = AllCurrenciesBudgetSummary.of(listOf(item("BRL", brl), item("USD", usd)), rates, "BRL")
        for (o in listOf(0, -1)) {
            val month = s.month(m(o))!!
            assertEquals(brl.wholeMonth.month(m(o))!!.spent, month.segment("BRL")!!.usedOriginal)
            assertEquals(usd.wholeMonth.month(m(o))!!.spent, month.segment("USD")!!.usedOriginal)
            assertEquals(usd.wholeMonth.month(m(o))!!.planned, month.segment("USD")!!.budgetOriginal)
        }
        assertEquals(30, s.month(current)!!.segment("USD")!!.percentUsed)
    }

    @Test fun closeDayIsTheMonthsLastDay() {
        assertEquals("2026-02-28", RateBook.closeDay(m(-10)))
        assertEquals("2026-12-31", RateBook.closeDay(current))
    }
}
