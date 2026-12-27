package com.arthurrios.finova.domain.history

import com.arthurrios.finova.domain.history.BudgetHistory.InvestmentMove
import com.arthurrios.finova.domain.history.BudgetHistory.MonthTotal
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletBudgetHistory
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.history.BudgetHistoryUiState
import com.arthurrios.finova.ui.history.SavingsScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Saved in two: money in investments and what the budget had left (iOS, 2026-12-26). */
class InvestmentSavingsTest {
    private val months = (0 until 6).map { YearMonth.of(2026, 5).plusMonths(it.toLong()) }

    /** Budget, used, invested and rescued per month, the last month open. */
    private fun investing(vararg rows: List<Long>) = BudgetHistory.of(
        months.take(rows.size), months[rows.size - 1], emptyList(), emptyMap(),
        rows.withIndex().associate { (i, r) -> months[i] to MonthTotal(r[0], r[1], r[2], r[3]) },
    )

    @Test fun investmentsAreCountedOverTheMonthsSavedCounts() {
        // The open month's 70 and the month with no budget never count.
        val h = investing(listOf(100, 90, 30, 0), listOf(0, 50, 50, 0), listOf(100, 120, 40, 25), listOf(100, 80, 70, 0))
        assertEquals(InvestmentMove(70, 25), h.investmentMove(null, null))
        assertEquals(15L, h.investmentMove(months[2], months[2]).net)
    }

    @Test fun theWhyCardAddsUpToSavedWithInvestments() {
        val why = investing(listOf(100, 90, 30, 0), listOf(100, 120, 40, 25), listOf(100, 80, 70, 0))
            .contributors(BudgetHistoryFilter.WholeMonth, null, null)!!
        // Left over 10 - 20, investments 30 + 40 - 25.
        assertEquals(35L, why.total)
        assertEquals(SavingsContributors.Item(SavingsContributors.Part.Investments, 45), why.savers.first())
        assertEquals(35L, (why.savers + why.overspenders).sumOf { it.net } + why.others)
    }

    @Test fun noInvestmentsLeavesTheWhyCardAsItWas() {
        val why = investing(listOf(100, 90, 0, 0), listOf(100, 80, 0, 0)).contributors(BudgetHistoryFilter.WholeMonth, null, null)!!
        assertEquals(10L, why.total)
        assertFalse(why.savers.any { it.part == SavingsContributors.Part.Investments })
    }

    @Test fun aRescueCountsOnlyAsFarAsTheBudgetHoldsIt() {
        assertEquals(145L, BudgetHistory.rescueInBudget(445, 445, 145))
        assertEquals(0L, BudgetHistory.rescueInBudget(300, 445, 145))
        assertEquals(0L, BudgetHistory.rescueInBudget(200, 445, 145))
        assertEquals(50L, BudgetHistory.rescueInBudget(350, 445, 145))
        assertEquals(145L, BudgetHistory.rescueInBudget(900, 445, 145))
        assertEquals(0L, BudgetHistory.rescueInBudget(null, 445, 145))
    }

    @Test fun savedSplitsInTwoAndAlwaysAddsUp() {
        val h = investing(listOf(1_000, 900, 0, 0), listOf(1_500, 1_800, 700, 500), listOf(1_000, 600, 600, 0))
        val state = BudgetHistoryUiState().withHistory(h, firstLoad = true).copy(selected = months[1])
        assertEquals(-200L, state.savedSplit?.leftOver)
        assertEquals(200L, state.savedSplit?.investments?.net)
        assertEquals(0L, state.savedSplit?.total)
        assertEquals(0L, state.contributors?.total)

        val only = state.copy(savingsScope = SavingsScope.Only)
        assertEquals(-100L, only.savedSplit?.total)
        assertNull("nothing moved: Saved stays one figure", only.copy(selected = months[0]).savedSplit)
        // The open month counts only what is dated up to today: an investment dated later is not in.
        assertNull(only.copy(selected = months[2], today = months[2].atDay(1)).savedSplit)
    }

    private val today = LocalDate.of(2026, 12, 10)
    private val past = YearMonth.of(2026, 11)

    @Test fun theReaderSplitsInvestmentsFromWhatWasLeft() {
        fun row(amount: Long, category: TransactionCategory, type: TransactionType) =
            Transaction(title = "x", category = category, type = type, amount = amount, date = past.atDay(5), budgetMonth = past)
        val rows = listOf(
            row(300_000, TransactionCategory.Salary, TransactionType.Income),
            row(145_000, TransactionCategory.Investments, TransactionType.Income),
            row(115_000, TransactionCategory.Investments, TransactionType.Expense),
            row(310_000, TransactionCategory.Groceries, TransactionType.Expense),
        )
        val h = BudgetHistoryReader.read(rows, listOf(Budget(past, 445_000)), 0, emptyList(), today)
        assertEquals(InvestmentMove(115_000, 145_000), h.investments[past])
        // Earned 3.000, lived on 3.100: 100 short, however the money moved.
        val left = h.wholeMonth.savings(past, past).net
        assertEquals(20_000L, left)
        assertEquals(-10_000L, left + h.investmentMove(past, past).net)
    }

    @Test fun aWalletSplitsItsInvestmentsToo() = runBlocking {
        var counter = 0L
        val service = WalletService(InMemoryWalletStore(), { "BRL" }, today = { today }, now = { ++counter })
        val w = service.createWallet("Higlobe", "USD", 0)
        val investments = TransactionCategory.Investments.key
        service.addEntry(w.uuid, WalletEntryKind.Income, 100_000, past.atDay(3), "Pay", TransactionCategory.Salary.key)
        service.addEntry(w.uuid, WalletEntryKind.Income, 20_000, past.atDay(4), "Rescue", investments)
        service.addEntry(w.uuid, WalletEntryKind.Expense, 50_000, past.atDay(5), "ETF", investments)
        service.setBudget("USD", past, 120_000)
        assertEquals(InvestmentMove(50_000, 20_000), WalletBudgetHistory("USD", service).history(today).investments[past])
    }
}
