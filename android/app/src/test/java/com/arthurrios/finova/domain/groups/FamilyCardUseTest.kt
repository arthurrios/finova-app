package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth
import org.junit.Assert.assertEquals
import org.junit.Test

/** A limited person's page of a shared card: only their own purchases, month by month. */
class FamilyCardUseTest {
    private val now = YearMonth.of(2027, 1)
    private fun row(id: Long, month: YearMonth, amount: Long, by: String = "teen", card: Long? = 1, type: TransactionType = TransactionType.Expense, statement: Boolean = false, parent: Long? = null, installments: Boolean = false) =
        Transaction(
            id = id, title = "Row $id", amount = amount, type = type, category = TransactionCategory.fromKey("other"), date = month.atDay(5), budgetMonth = month,
            creditCardId = card, createdByUid = by, isCreditCardStatement = statement, parentTransactionId = parent, hasInstallments = installments,
        )

    @Test fun `only this person's purchases on this card, refunds off, months without one left out`() {
        val use = FamilyCardUse.make(
            listOf(
                row(1, now, 1000), row(2, now, 300, type = TransactionType.Income), row(3, now, 5000, by = "owner"), row(4, now, 700, card = 2),
                row(5, now, 9000, statement = true), row(6, now, 0, installments = true), row(7, now.plusMonths(2), 250, parent = 6, installments = true),
                row(8, now.minusMonths(1), 400),
            ), cardId = 1, person = "teen", now = now,
        )
        assertEquals(700L, use.current.total)
        assertEquals(setOf(1L, 2L), use.current.purchases.map { it.id }.toSet())
        assertEquals(listOf(now.plusMonths(2) to 250L), use.next.map { it.month to it.total })
    }

    @Test fun `no purchase, no months`() = assertEquals(FamilyCardUse(FamilyCardUse.Month(now, emptyList()), emptyList()), FamilyCardUse.make(emptyList(), 1, "teen", now))
}
