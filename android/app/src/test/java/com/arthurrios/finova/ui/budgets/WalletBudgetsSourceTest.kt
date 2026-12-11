package com.arthurrios.finova.ui.budgets

import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** A wallet currency on the main Budgets screen: the same writes and follows-income rule as iOS WalletBudgetsStore. */
class WalletBudgetsSourceTest {
    private val today = LocalDate.of(2026, 12, 10)
    private val december = YearMonth.of(2026, 12)
    private var counter = 0L
    private val store = InMemoryWalletStore()
    private val service = WalletService(store, { "BRL" }, today = { today }, now = { ++counter })
    private val source = WalletBudgetsSource("USD", service, today = { today })

    @Test fun budgetsAreTheCurrencysOwn() = runBlocking {
        source.setBudget(december, 60_000)
        source.setBudgets(listOf(december.plusMonths(1), december.plusMonths(2)), 70_000)
        assertEquals("USD", source.currencyCode)
        assertEquals(listOf(70_000L, 70_000L, 60_000L), source.budgets.first().map { it.amount })
        source.deleteBudget(december)
        assertEquals(2, source.budgets.first().size)
        assertEquals(0, service.budgetRows("EUR").size)
    }

    @Test fun followingIncomeWritesThePercentOfTheMonthsMoneyIn() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        service.addEntry(w.uuid, WalletEntryKind.Income, 100_000, today.withDayOfMonth(5), "Client", null)
        source.enableFollow(percent = 80, includePastMonths = false)
        assertTrue(source.currentFollow().isEnabled)
        assertEquals(80_000L, service.budgetRows("USD").single { it.month == december }.amount)
        assertEquals(100_000L, source.incomeOf(december).first())

        // A month typed by hand stays fixed; rejoining writes it from income again.
        source.optOut(listOf(december))
        source.setBudget(december, 50_000)
        source.setFollowPercent(90)
        assertEquals(50_000L, service.budgetRows("USD").single { it.month == december }.amount)
        source.optIn(december)
        assertEquals(90_000L, service.budgetRows("USD").single { it.month == december }.amount)

        source.disableFollow()
        assertFalse(source.currentFollow().isEnabled)
    }
}
