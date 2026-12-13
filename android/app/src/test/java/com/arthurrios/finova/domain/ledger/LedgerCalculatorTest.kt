package com.arthurrios.finova.domain.ledger

import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

class LedgerCalculatorTest {

    private val today = LocalDate.of(2026, 9, 15)
    private val aug = YearMonth.of(2026, 8)
    private val sep = YearMonth.of(2026, 9)
    private val oct = YearMonth.of(2026, 10)

    private fun tx(
        amount: Long,
        date: LocalDate,
        type: TransactionType = TransactionType.Expense,
        budgetMonth: YearMonth = YearMonth.from(date),
        card: Long? = null,
        settled: Boolean = false,
        statement: Boolean = false,
        installmentParent: Boolean = false,
    ) = Transaction(
        title = "t",
        category = TransactionCategory.Market,
        type = type,
        amount = amount,
        date = date,
        budgetMonth = budgetMonth,
        creditCardId = card,
        settledByTransactionId = if (settled) 99 else null,
        isCreditCardStatement = statement,
        hasInstallments = installmentParent,
    )

    private fun summaries(rows: List<Transaction>, offset: Long = 0, budgets: List<Budget> = emptyList()) =
        LedgerCalculator.monthlySummaries(rows, budgets, offset, listOf(aug, sep, oct), today)

    @Test
    fun dailyBalancesMatchBalanceOnForEveryDayInOnePass() {
        val rows = listOf(
            tx(1_000_00, LocalDate.of(2026, 8, 20), type = TransactionType.Income),
            tx(200_00, LocalDate.of(2026, 9, 3)),
            tx(50_00, LocalDate.of(2026, 9, 3)),
            tx(500_00, LocalDate.of(2026, 9, 10), type = TransactionType.Income),
            tx(80_00, LocalDate.of(2026, 9, 12), card = 1), // a card purchase is not cash
            tx(30_00, LocalDate.of(2026, 9, 14), settled = true), // paid early: left out
            tx(300_00, LocalDate.of(2026, 9, 30), card = 1, statement = true), // the statement is
            tx(70_00, LocalDate.of(2026, 10, 1)), // next month: not in September
        )
        val daily = LedgerCalculator.dailyBalances(rows, 100_00, sep)
        assertEquals(30, daily.size)
        for (day in 1..30) {
            assertEquals("day $day", LedgerCalculator.balanceOn(rows, 100_00, sep.atDay(day)), daily[day - 1])
        }
        assertEquals(1_100_00L, daily[0])
        assertEquals(850_00L, daily[2])
        assertEquals(1_350_00L, daily[9])
        assertEquals(1_050_00L, daily[29])
    }

    @Test
    fun aStatementPaymentLeavesTheBalanceButIsNotBudgetSpending() {
        // The purchase is the spending. The payment only moves the money that pays for it.
        val rows = listOf(
            tx(300_00, LocalDate.of(2026, 9, 5), card = 1),
            tx(300_00, LocalDate.of(2026, 9, 8)).copy(category = TransactionCategory.CreditCard, isStatementPayment = true),
        )
        val s = summaries(rows, offset = 1_000_00)[1]
        assertEquals(300_00, s.usedValue)
        assertEquals(700_00, s.finalBalance)
    }

    @Test
    fun finalBalancesChainAcrossMonthsFromTheOffset() {
        val rows = listOf(
            tx(500_00, LocalDate.of(2026, 8, 5), TransactionType.Income),
            tx(200_00, LocalDate.of(2026, 8, 10)),
            tx(100_00, LocalDate.of(2026, 9, 3)),
            tx(50_00, LocalDate.of(2026, 10, 20)),
        )
        val (a, s, o) = summaries(rows, offset = 1_000_00)
        assertEquals(1_000_00, a.previousBalance)
        assertEquals(1_300_00, a.finalBalance)
        assertEquals(1_300_00, s.previousBalance)
        assertEquals(1_200_00, s.finalBalance)
        assertEquals(1_150_00, o.finalBalance)
    }

    @Test
    fun currentBalanceCountsOnlyUpToTodayInTheCurrentMonth() {
        val rows = listOf(
            tx(100_00, LocalDate.of(2026, 9, 15)),
            tx(40_00, LocalDate.of(2026, 9, 16)),
            tx(30_00, LocalDate.of(2026, 8, 31)),
        )
        val (a, s, o) = summaries(rows, offset = 1_000_00)
        assertEquals("past month shows its final", a.finalBalance, a.currentBalance)
        assertEquals(1_000_00 - 30_00 - 100_00, s.currentBalance)
        assertEquals(1_000_00 - 30_00 - 140_00, s.finalBalance)
        assertEquals("future month shows the previous final", s.finalBalance, o.currentBalance)
    }

    @Test
    fun rowsBucketByDateNotByBudgetMonth() {
        // A weekend shift pushed this bill into October while it still counts against September.
        val shifted = tx(100_00, LocalDate.of(2026, 10, 1), budgetMonth = sep)
        val (_, s, o) = summaries(listOf(shifted))
        assertEquals(0, s.expense)
        assertEquals(100_00, o.expense)
        assertEquals(100_00, o.usedValue)
    }

    @Test
    fun installmentParentOfZeroChangesNothing() {
        val (_, s, _) = summaries(listOf(tx(0, LocalDate.of(2026, 9, 1), installmentParent = true)))
        assertEquals(0, s.expense)
        assertEquals(0, s.finalBalance)
    }

    @Test
    fun cardPurchasesCountAsUsedButOnlyTheStatementMovesTheBalance() {
        val purchase = tx(80_00, LocalDate.of(2026, 9, 5), card = 1)
        val statement = tx(80_00, LocalDate.of(2026, 10, 10), card = 1, statement = true)
        val (_, s, o) = summaries(listOf(purchase, statement))
        assertEquals(80_00, s.usedValue)
        assertEquals(0, s.expense)
        assertEquals(0, o.usedValue)
        assertEquals(80_00, o.expense)
        assertEquals(-80_00, o.finalBalance)
    }

    @Test
    fun earlyPaidInstallmentsAreLeftOut() {
        val (_, s, _) = summaries(listOf(tx(60_00, LocalDate.of(2026, 9, 2), settled = true)))
        assertEquals(0, s.expense)
        assertEquals(0, s.usedValue)
    }

    @Test
    fun transactionsBeforeTheFirstMonthStillCount() {
        val old = tx(250_00, LocalDate.of(2024, 1, 10), TransactionType.Income)
        val (a, _, _) = summaries(listOf(old), offset = 100_00)
        assertEquals(350_00, a.previousBalance)
    }

    @Test
    fun budgetLimitComesFromTheMonthsBudget() {
        val (a, s, _) = summaries(emptyList(), budgets = listOf(Budget(sep, 3_000_00)))
        assertNull(a.budgetLimit)
        assertEquals(3_000_00L, s.budgetLimit)
    }

    @Test
    fun balanceOnADayCountsTheWholeHistoryUpToThatDay() {
        val rows = listOf(
            tx(100_00, LocalDate.of(2025, 1, 1), TransactionType.Income),
            tx(30_00, LocalDate.of(2026, 9, 10)),
            tx(20_00, LocalDate.of(2026, 9, 11)),
        )
        assertEquals(70_00 + 10_00, LedgerCalculator.balanceOn(rows, 10_00, LocalDate.of(2026, 9, 10)))
        assertEquals(50_00 + 10_00, LedgerCalculator.balanceOn(rows, 10_00, LocalDate.of(2026, 9, 11)))
    }

    @Test
    fun aFixedBalanceStartLeavesOutTheCashRowsBeforeIt() {
        // An iPhone whose offset was set against a fixed start (iOS BalanceHistoryStart): rows
        // before the start month do not count. Before this, Android counted them and showed
        // -$211,017.37 where the iPhone showed R$13,063.00.
        val rows = listOf(
            tx(900_00, LocalDate.of(2026, 7, 31)), // before the start: left out
            tx(5_00, LocalDate.of(2026, 7, 10), card = 1), // a card purchase is never cash
            tx(1_000_00, LocalDate.of(2026, 8, 1), type = TransactionType.Income),
            tx(200_00, LocalDate.of(2026, 9, 3)),
        )
        val offset = 50_00L
        val effective = offset - LedgerCalculator.netBefore(rows, aug)
        assertEquals(offset + 1_000_00 - 200_00, LedgerCalculator.balanceOn(rows, effective, LocalDate.of(2026, 9, 10)))
        assertEquals(offset + 1_000_00, summaries(rows, effective)[0].finalBalance)
        assertEquals("no start: every row counts", 0L, LedgerCalculator.netBefore(rows, null))
    }
}
