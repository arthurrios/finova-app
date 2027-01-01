package com.arthurrios.finova.ui.budgetstab

import com.arthurrios.finova.domain.wallet.AllCurrenciesBudgetSummary
import com.arthurrios.finova.domain.wallet.WalletView
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.YearMonth

/** The person's own views on the Budgets tab: where they stand in the menu, and what is on the chart. */
class BudgetsTabViewsTest {
    private val whole = AllCurrenciesBudgetSummary("BRL", YearMonth.of(2027, 1), listOf("BRL", "USD", "wallet:n"), emptyList())
    private val banks = ViewBudgets(WalletView("v", "Banks", setOf("main", "n")), listOf("BRL", "wallet:n"), whole.copy(currencies = listOf("BRL", "wallet:n")))
    private val currencies = listOf("BRL", "USD", "wallet:n").map(BudgetItem::Currency)
    private val state = BudgetsTabUiState(items = listOf(BudgetItem.All) + currencies + BudgetItem.View("view:v"), allSummary = whole, views = listOf(banks))

    @Test fun `a view holds its budgets, and the others come after`() {
        assertEquals(
            listOf(BudgetItem.All to 0, BudgetItem.View("view:v") to 1, currencies[0] to 2, currencies[2] to 2, currencies[1] to 1), state.rows,
        )
        assertEquals(listOf(currencies[0] to 0), BudgetsTabUiState(items = currencies.take(1)).rows)
    }

    @Test fun `a view shows its own sums, and one that is gone shows everything`() {
        assertEquals(banks.summary, state.summaryOf(BudgetItem.View("view:v")))
        assertEquals(whole, state.summaryOf(BudgetItem.View("view:gone")))
        assertEquals(whole, state.summaryOf(BudgetItem.All))
    }

    @Test fun `the last item is kept by its text`() {
        for (item in listOf(BudgetItem.All, BudgetItem.View("view:v"), BudgetItem.Currency("USD"))) assertEquals(item, BudgetItem.of(item.storageValue))
    }
}
