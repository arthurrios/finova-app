package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.navigation.Routes
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** A row of a wallet's card opens on the main ledger's own screens. */
class CardRowIdTest {
    @Test fun `a purchase opens its details, a statement its statement, and an entry the wallet's screen`() {
        assertEquals(Routes.details(12), Routes.walletEntry("card:12"))
        assertEquals("wallet/entry/abc", Routes.walletEntry("abc"))
        val day = LocalDate.of(2027, 1, 10)
        val row = Transaction(
            id = 5, title = "Dinner", category = TransactionCategory.Market, type = TransactionType.Expense, amount = 100, date = day,
            budgetMonth = YearMonth.from(day), creditCardId = 3, statementId = 41,
        )
        val statement = CreditCardStatement(id = 41, creditCardId = 3, closingDate = day.plusDays(10), dueDate = day.plusDays(18),)
        val bill = StatementBook.statementRows(listOf(CreditCard(id = 3, name = "Visa", lastFourDigits = "1", closingDay = 20, dueDay = 28)), listOf(statement), listOf(row)).single()
        assertEquals(Routes.statement(41), Routes.walletEntry(WalletCards.UUID_PREFIX + bill.id))
    }
}
