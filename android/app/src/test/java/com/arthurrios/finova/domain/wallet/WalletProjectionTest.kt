package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.CategorySpendHistory
import com.arthurrios.finova.domain.model.TransactionCategory
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** What a wallet's budget side takes off its balance (iOS `WalletBudgetHistoryTests`). */
class WalletProjectionTest {
    private val today = LocalDate.of(2026, 12, 10)
    private val month = YearMonth.from(today)
    private var counter = 0L
    private val service = WalletService(InMemoryWalletStore(), { "BRL" }, today = { today }, now = { ++counter })
    private val history = WalletBudgetHistory("USD", service)

    @Test fun aMonthAheadCarriesThePlansBeforeIt() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 500_000)
        service.createAllocation("USD", month, "market", 30_000, repeating = true)
        service.addEntry(w.uuid, WalletEntryKind.Expense, 12_000, today, null, "market")
        val read = history.commitments(today, month.plusMonths(2))
        assertEquals(listOf(18_000L, 48_000L, 78_000L), read.values.map { it.reservedPlan })
        assertEquals(listOf(month to 18_000L, month.plusMonths(1) to 30_000L), read.getValue(month.plusMonths(1)).planByMonth)
        assertEquals(0L, read.getValue(month).outstandingCard)
        assertNull("a closed month keeps its own figures", history.commitments(today, month.minusMonths(1))[month.minusMonths(1)])
        // The history screen's months ahead read the same figures.
        assertEquals(488_000L - 48_000, history.forecast(today).month(month.plusMonths(1))!!.projection!!.projected)
    }

    @Test fun theBalanceIsEveryWalletOfTheCurrency() = runBlocking {
        val a = service.createWallet("Higlobe", "USD", 100_000)
        service.createWallet("Wise", "USD", 50_000)
        service.createWallet("Euro", "EUR", 7_000)
        service.addEntry(a.uuid, WalletEntryKind.Expense, 10_000, month.plusMonths(1).atDay(5), null, "travel")
        assertEquals(150_000L, history.closingBalance(month))
        assertEquals(140_000L, history.closingBalance(month.plusMonths(1)))
        assertNull(WalletBudgetHistory("GBP", service).closingBalance(month))
    }

    @Test fun closedMonthsSayHowMuchOfThePlanWasUsed() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 500_000)
        service.createAllocation("USD", month.minusMonths(4), "market", 10_000, repeating = true)
        (1L..4L).forEach { service.addEntry(w.uuid, WalletEntryKind.Expense, 8_000, month.minusMonths(it).atDay(3), null, "market") }
        service.addEntry(w.uuid, WalletEntryKind.Expense, 99_000, today, null, "market")
        val market = history.spendHistories(month, today).getValue(TransactionCategory.Market)
        assertEquals(CategorySpendHistory.Verdict.Consistent(0.8, 0.8, 4), market.verdict)
    }
}
