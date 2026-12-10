package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** The main budget follows its own income + reais received from wallets − reais sent to them (Q4 = b). */
class MainFollowsIncomeWalletTest {
    @Test fun mainFollowsIncomeCountsReaisMovedBetweenWallets() = runBlocking {
        val today = LocalDate.of(2026, 3, 15)
        val month = YearMonth.from(today)
        val store = InMemoryWalletStore()
        val wallets = WalletService(store, { "BRL" }, today = { today })
        val w = wallets.createWallet("Higlobe", "USD", 0)
        store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = com.arthurrios.finova.domain.model.TransactionType.Income, amount = 1_000_000,
                date = month.atDay(1), budgetMonth = month,
            )
        )
        wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, month.atDay(6))
        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 10_000, 56_500, month.atDay(9))

        val settings = BudgetFollowsIncome.Settings(isEnabled = true, percent = 100, startMonth = month)
        val targets = BudgetFollowsIncome.targets(store.main, settings, emptyMap(), month)
        assertEquals(1_000_000L - 560_000 + 56_500, targets[month])
    }

    @Test fun aNegativeMonthCarriesIntoTheNext() = runBlocking {
        val today = LocalDate.of(2026, 3, 15)
        val month = YearMonth.from(today)
        val store = InMemoryWalletStore()
        val wallets = WalletService(store, { "BRL" }, today = { today })
        val w = wallets.createWallet("Higlobe", "USD", 0)
        wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 300_000, 50_000, month.atDay(6))
        store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = com.arthurrios.finova.domain.model.TransactionType.Income, amount = 1_000_000,
                date = month.plusMonths(1).atDay(1), budgetMonth = month.plusMonths(1),
            )
        )
        val targets = BudgetFollowsIncome.targets(store.main, BudgetFollowsIncome.Settings(true, 100, month), emptyMap(), month)
        assertEquals(0L, targets[month])
        assertEquals(700_000L, targets[month.plusMonths(1)])
    }
}
