package com.arthurrios.finova.domain.ledger

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Arthur's rule (2026-12-12): a card purchase shows once, on its purchase day, at full value. */
class MonthListTest {

    private val card = 7L
    private val dec = YearMonth.of(2026, 12)

    private fun row(
        id: Long,
        title: String,
        amount: Long,
        date: LocalDate,
        type: TransactionType = TransactionType.Expense,
        card: Long? = null,
        parent: Long? = null,
        number: Int? = null,
        total: Int? = null,
        original: Long? = null,
        hasInstallments: Boolean = false,
        statementRow: Boolean = false,
        statementPayment: Boolean = false,
        paymentOf: Long? = null,
        settledBy: Long? = null,
    ) = Transaction(
        id = id, title = title, category = TransactionCategory.Market, type = type, amount = amount, date = date,
        budgetMonth = YearMonth.from(date), parentTransactionId = parent, installmentNumber = number,
        totalInstallments = total, originalAmount = original, hasInstallments = hasInstallments, creditCardId = card,
        isCreditCardStatement = statementRow, isStatementPayment = statementPayment, statementPaymentId = paymentOf,
        settledByTransactionId = settledBy,
    )

    /** A 10x card purchase made 20 Oct 2026: parent plus ten installments on the bills' due days (the 5th). */
    private fun keylab(): List<Transaction> {
        val parent = row(100, "KeyLab 61", 0, LocalDate.of(2026, 10, 20), hasInstallments = true, total = 10, original = 10_000)
        val kids = (1..10).map { n ->
            row(100L + n, "KeyLab 61", 1_000, LocalDate.of(2026, 11, 5).plusMonths(n - 1L), card = card, parent = 100, number = n, total = 10, original = 10_000)
        }
        return listOf(parent) + kids
    }

    @Test
    fun `an installment purchase is one row on its purchase day with the full value`() {
        val listed = MonthList.listed(keylab())
        assertEquals(1, listed.size)
        val only = listed.single()
        assertEquals(LocalDate.of(2026, 10, 20), only.date)
        assertEquals(10_000, only.amount)
        assertEquals(10, only.totalInstallments)
        assertNull(only.installmentNumber)
        assertEquals(TransactionMode.Installments, only.mode)
        // Installment 1's id: a tap opens and deletes the same series as before.
        assertEquals(101, only.id)
    }

    @Test
    fun `no installment of the purchase is listed in a later month`() {
        val listed = MonthList.listed(keylab())
        assertTrue(listed.none { YearMonth.from(it.date) >= YearMonth.of(2026, 11) })
    }

    @Test
    fun `an imported series with no parent left still shows once`() {
        val orphans = keylab().drop(1).drop(6) // installments 7…10 only, parent gone
        val listed = MonthList.listed(orphans)
        assertEquals(1, listed.size)
        assertEquals(LocalDate.of(2027, 5, 5), listed.single().date)
        assertEquals(10_000, listed.single().amount)
    }

    @Test
    fun `a paid-early first installment does not dim the whole purchase`() {
        val rows = keylab().map { if (it.id == 101L) it.copy(settledByTransactionId = 999) else it }
        assertFalse(MonthList.listed(rows).single().isSettledEarly)
    }

    @Test
    fun `december lists purchases on their day, one bill row and the payment, never payment received`() {
        val purchase = row(1, "Market", 25_000, LocalDate.of(2026, 12, 9), card = card)
        val bill = row(-7001, "BTG", 40_000, LocalDate.of(2026, 12, 5), card = card, total = 3, statementRow = true)
        val debit = row(2, "Statement payment — BTG (Dec/26)", 278_192, LocalDate.of(2026, 12, 5), statementPayment = true)
        val credit = row(3, "Payment received — Dec/26", 278_192, LocalDate.of(2026, 12, 5), type = TransactionType.Income, card = card, paymentOf = 2)
        val salary = row(4, "Salary", 900_000, LocalDate.of(2026, 12, 1), type = TransactionType.Income)
        val recurringParent = row(5, "Rent", 200_000, LocalDate.of(2026, 1, 10)).copy(isRecurring = true)

        val listed = MonthList.listed(listOf(purchase, bill, debit, credit, salary, recurringParent) + keylab())
            .filter { YearMonth.from(it.date) == dec }

        assertEquals(setOf(1L, -7001L, 2L, 4L), listed.map { it.id }.toSet())
    }

    @Test
    fun `the balance is unchanged - purchases never count, bill and payment count once`() {
        val purchase = row(1, "Market", 25_000, LocalDate.of(2026, 12, 9), card = card)
        val bill = row(-7001, "BTG", 40_000, LocalDate.of(2026, 12, 5), card = card, statementRow = true)
        val debit = row(2, "Statement payment", 10_000, LocalDate.of(2026, 12, 5), statementPayment = true)
        val credit = row(3, "Payment received", 10_000, LocalDate.of(2026, 12, 5), type = TransactionType.Income, card = card, paymentOf = 2)
        val rows = listOf(purchase, bill, debit, credit) + keylab()
        // Same rows in, same figure out: MonthList is display only.
        assertEquals(-50_000, LedgerCalculator.balanceOn(rows, 0, LocalDate.of(2026, 12, 31)))
    }

    @Test
    fun `installments without a card still show every month`() {
        val parent = row(200, "Course", 0, LocalDate.of(2026, 12, 3), hasInstallments = true, total = 3, original = 3_000)
        val kids = (1..3).map { n -> row(200L + n, "Course", 1_000, LocalDate.of(2026, 12, 3).plusMonths(n - 1L), parent = 200, number = n, total = 3) }
        val listed = MonthList.listed(listOf(parent) + kids)
        assertEquals(listOf(201L, 202L, 203L), listed.map { it.id })
    }
}
