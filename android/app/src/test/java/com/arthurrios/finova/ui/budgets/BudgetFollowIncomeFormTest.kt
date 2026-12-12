package com.arthurrios.finova.ui.budgets

import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/**
 * The Budgets form with "budget follows income" on and off (Arthur, 2026-12-11). Port of iOS
 * BudgetFollowIncomeFormTests. On: no amount is typed, Add saves income × percent, and a month
 * with no income is never saved as 0. Off: the typed amount is required, as before.
 */
class BudgetFollowIncomeFormTest {
    private val dec = YearMonth.of(2026, 12)

    // The Add button, both switch states

    @Test fun switchOnNeedsNoTypedAmount() {
        assertEquals(BudgetForm.Add.FollowingIncome(dec), BudgetForm.add(true, dec, typedAmount = 0, followAmount = 80_000))
    }

    @Test fun switchOnWithNoIncomeSavesNothing() {
        assertEquals(BudgetForm.Add.NoIncome, BudgetForm.add(true, dec, typedAmount = 12_345, followAmount = 0))
    }

    @Test fun switchOffStillNeedsATypedAmount() {
        assertEquals(BudgetForm.Add.NeedAmount, BudgetForm.add(false, dec, typedAmount = 0, followAmount = 80_000))
        assertEquals(BudgetForm.Add.Typed(dec, 12_345), BudgetForm.add(false, dec, typedAmount = 12_345, followAmount = 80_000))
    }

    @Test fun bothStatesNeedAMonth() {
        assertEquals(BudgetForm.Add.NeedMonth, BudgetForm.add(true, null, 0, 80_000))
        assertEquals(BudgetForm.Add.NeedMonth, BudgetForm.add(false, null, 12_345, 0))
    }

    // The plan

    @Test fun eachMonthGetsItsIncomeTimesPercentAndMonthsWithNoIncomeAreLeftOut() {
        val plan = BudgetFollowsIncome.addPlan(
            listOf(dec, dec.plusMonths(1), dec.plusMonths(2)), 80,
            mapOf(dec to 100_000L, dec.plusMonths(2) to 50_000L), emptyMap(),
        )
        assertEquals(mapOf(dec to 80_000L, dec.plusMonths(2) to 40_000L), plan.amounts)
        assertTrue(plan.conflicts.isEmpty())
        assertTrue(plan.firstMonthHasIncome)
    }

    @Test fun onlyADifferentExistingBudgetIsAConflict() {
        val plan = BudgetFollowsIncome.addPlan(
            listOf(dec, dec.plusMonths(1)), 100,
            mapOf(dec to 10_000L, dec.plusMonths(1) to 20_000L),
            mapOf(dec to 10_000L, dec.plusMonths(1) to 5_000L),
        )
        assertEquals(listOf(dec.plusMonths(1)), plan.conflicts)
    }

    @Test fun aPickedMonthWithNoIncomeIsFlagged() {
        val plan = BudgetFollowsIncome.addPlan(listOf(dec, dec.plusMonths(1)), 100, mapOf(dec.plusMonths(1) to 1L), emptyMap())
        assertFalse(plan.firstMonthHasIncome)
    }

    // The save, on a wallet currency (the same source the main screen uses)

    private val today = LocalDate.of(2026, 12, 10)
    private var counter = 0L
    private val service = WalletService(InMemoryWalletStore(), { "BRL" }, today = { today }, now = { ++counter })
    private val source = WalletBudgetsSource("USD", service, today = { today })

    private suspend fun budget(month: YearMonth) = service.budgetRows("USD").singleOrNull { it.month == month }?.amount

    @Test fun replacingAFixedMonthWritesTheComputedAmountAndItFollowsIncomeAgain() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        service.addEntry(w.uuid, WalletEntryKind.Income, 100_000, today.withDayOfMonth(5), "Client", null)
        source.enableFollow(percent = 80, includePastMonths = false)
        source.optOut(listOf(dec))
        source.setBudget(dec, 1_000)

        val plan = BudgetFollowsIncome.addPlan(
            listOf(dec, dec.plusMonths(1)), 80, service.availableByMonth("USD"),
            service.budgetRows("USD").associate { it.month to it.amount },
        )
        assertEquals(listOf(dec), plan.conflicts)

        assertEquals(listOf(dec), source.saveFollowingIncome(plan, replaceExisting = true, currentMonth = dec))
        assertEquals(80_000L, budget(dec))
        assertFalse(dec in source.currentFollow().optedOutMonths)
        assertNull("no income next month: no budget of 0 written", budget(dec.plusMonths(1)))
    }

    @Test fun keepingLeavesTheFixedMonthAlone() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        service.addEntry(w.uuid, WalletEntryKind.Income, 100_000, today.withDayOfMonth(5), "Client", null)
        source.enableFollow(percent = 80, includePastMonths = false)
        source.optOut(listOf(dec))
        source.setBudget(dec, 1_000)

        val plan = BudgetFollowsIncome.addPlan(
            listOf(dec), 80, service.availableByMonth("USD"), service.budgetRows("USD").associate { it.month to it.amount },
        )
        assertEquals(emptyList<YearMonth>(), source.saveFollowingIncome(plan, replaceExisting = false, currentMonth = dec))
        assertEquals(1_000L, budget(dec))
        assertTrue(dec in source.currentFollow().optedOutMonths)
    }
}
