package com.arthurrios.finova.ui.budgets

import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome.LinkMemory
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome.Settings
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/**
 * A closed month's budget can be corrected, and a month saved with "Use this amount" keeps following
 * its income (Arthur, 2026-12-26). Port of iOS PastMonthBudgetEditTests.
 */
class PastMonthBudgetEditTest {
    private val now = YearMonth.of(2026, 12)
    private val past = now.minusMonths(1)
    private val older = now.minusMonths(2)
    private val looked = LinkMemory(didLinkOlderMonths = true)

    private fun income(amount: Long, month: YearMonth) = Transaction(
        title = "Salary", category = TransactionCategory.Salary, type = TransactionType.Income,
        amount = amount, date = month.atDay(5), budgetMonth = month,
    )

    private fun run(rows: List<Transaction>, s: Settings, existing: Map<YearMonth, Long>, memory: LinkMemory = looked) =
        BudgetFollowsIncome.recompute(rows, s, memory, existing, now)

    // The form

    @Test fun onlyAPastMonthUnlocksTheAmountWhileTheSwitchIsOn() {
        assertFalse(BudgetForm.locksAmount(true, past, now))
        assertTrue(BudgetForm.locksAmount(true, now, now))
        assertTrue(BudgetForm.locksAmount(true, now.plusMonths(1), now))
        assertTrue(BudgetForm.locksAmount(true, null, now))
        assertFalse(BudgetForm.locksAmount(false, now, now))
    }

    @Test fun onlyAnUnchangedSuggestionForTheSameMonthLinks() {
        assertTrue(BudgetForm.usesIncome(past, past, 500, 500))
        assertFalse("changed after", BudgetForm.usesIncome(past, past, 700, 500))
        assertFalse("another month picked after", BudgetForm.usesIncome(past, now, 500, 500))
        assertFalse("typed by hand", BudgetForm.usesIncome(null, past, 500, 500))
        assertFalse(BudgetForm.usesIncome(past, past, 0, 0))
    }

    // The switch and the links

    @Test fun aTypedPastMonthIsNotWrittenOverByTheSwitch() {
        val s = Settings(isEnabled = true, percent = 100, startMonth = older).fixed(listOf(past))
        assertFalse(past in run(listOf(income(600_000, past)), s, mapOf(past to 900_000L)).targets)
    }

    @Test fun aLinkedMonthFollowsLaterIncomeWithTheSwitchOff() {
        for (month in listOf(past, now, now.plusMonths(1))) {
            val s = Settings().linked(month)
            val result = run(listOf(income(500_000, month), income(120_000, month), income(9, older)), s, mapOf(month to 500_000L))
            assertEquals(mapOf(month to 620_000L), result.targets)
            assertEquals(mapOf(month to 620_000L), result.memory.amounts)
        }
    }

    @Test fun aLinkedMonthBeforeTheStartFollowsAtItsFullIncome() {
        val s = Settings(isEnabled = true, percent = 80, startMonth = now).linked(past)
        assertEquals(100, s.percentFor(past))
        assertEquals(600_000L, run(listOf(income(600_000, past)), s, mapOf(past to 500_000L)).targets[past])
        assertTrue(BudgetFollowsIncome.follows(past, s, mapOf(past to 1L), now))
    }

    @Test fun typingUnlinksAndTheSwitchTakesOverWhatItCovers() {
        assertTrue(Settings().linked(now).fixed(listOf(now)).linkedMonths.isEmpty())
        val on = BudgetFollowsIncome.enabled(Settings().linked(now).linked(past), 80, false, listOf(income(500_000, now)), now)
        assertEquals("only the month the switch does not cover stays linked", setOf(past), on.linkedMonths)
        assertEquals(400_000L, run(listOf(income(500_000, now)), on, emptyMap()).targets[now])
    }

    // Months saved before links existed

    @Test fun olderMonthsSavedFromIncomeAreLinkedOnceWithNoAmountChanged() {
        val rows = listOf(income(500_000, past), income(300_000, older))
        val existing = mapOf(past to 500_000L, older to 700_000L)
        val first = run(rows, Settings(), existing, LinkMemory())
        assertEquals("only the budget that equals its income", setOf(past), first.settings.linkedMonths)
        assertTrue(first.targets.isEmpty())
        assertTrue(first.memory.didLinkOlderMonths)

        val edited = run(listOf(income(650_000, past), income(300_000, older)), first.settings, existing, first.memory)
        assertEquals(mapOf(past to 650_000L), edited.targets)
    }

    @Test fun anEmptyFirstOpenDoesNotUseUpTheOneLook() {
        assertFalse(run(emptyList(), Settings(), emptyMap(), LinkMemory()).memory.didLinkOlderMonths)
    }

    @Test fun nothingIsLinkedForAUserWhoTurnedTheSwitchOff() {
        val off = Settings(isEnabled = false, startMonth = past)
        val result = run(listOf(income(500_000, past)), off, mapOf(past to 500_000L), LinkMemory())
        assertTrue(result.settings.linkedMonths.isEmpty())
        assertTrue(result.memory.didLinkOlderMonths)
    }

    @Test fun aMonthTypedByHandIsNotLinkedEvenIfItEqualsItsIncome() {
        val s = Settings(isEnabled = true, startMonth = past, optedOutMonths = setOf(now))
        val same = mapOf(older to 500L, now to 500L)
        assertEquals(setOf(older), BudgetFollowsIncome.monthsSavedFromIncome(same, same, s, now))
    }

    @Test fun anAmountTypedOnAnotherDeviceIsNotWrittenOver() {
        val memory = looked.copy(amounts = mapOf(past to 500_000L))
        val synced = run(listOf(income(500_000, past)), Settings().linked(past), mapOf(past to 900_000L), memory)
        assertTrue(synced.targets.isEmpty())
        assertTrue(synced.settings.linkedMonths.isEmpty())
        // With the switch on and covering it, the month stays fixed too.
        val on = Settings(isEnabled = true, startMonth = older, linkedMonths = setOf(past))
        val covered = run(listOf(income(500_000, past)), on, mapOf(past to 900_000L), memory)
        assertFalse(past in covered.targets)
        assertTrue(past in covered.settings.optedOutMonths)
    }

    // A wallet currency

    @Test fun aLinkedWalletMonthFollowsLaterIncomeWithTheSwitchOff() = runBlocking {
        val today = LocalDate.of(2026, 12, 10)
        var counter = 0L
        val service = WalletService(InMemoryWalletStore(), { "BRL" }, today = { today }, now = { ++counter })
        val source = WalletBudgetsSource("USD", service, today = { today })
        val w = service.createWallet("Higlobe", "USD", 0)
        suspend fun add(amount: Long) = service.addEntry(w.uuid, WalletEntryKind.Income, amount, past.atDay(5), "Client", null)
        suspend fun stored() = service.budgetRows("USD").single { it.month == past }.amount

        add(100_000)
        source.setBudget(past, 100_000)
        source.link(past)
        add(25_000)
        source.start()
        assertFalse(source.currentFollow().isEnabled)
        assertEquals(125_000L, stored())
        assertEquals(125_000L, service.budgetAmount("USD", past))

        source.optOut(listOf(past))
        source.setBudget(past, 70_000)
        add(5_000)
        source.start()
        assertEquals("typed by hand: it stays", 70_000L, stored())
    }
}
