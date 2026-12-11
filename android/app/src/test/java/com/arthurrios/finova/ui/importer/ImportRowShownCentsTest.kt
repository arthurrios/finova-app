package com.arthurrios.finova.ui.importer

import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.theme.FinovaColors
import org.junit.Assert.assertEquals
import org.junit.Test

/** A review row's sign and colour follow the resolved direction, so a flipped row is coloured as flipped. */
class ImportRowShownCentsTest {
    @Test
    fun flippedToIncomeIsPositiveAndGreen() {
        val cents = importRowShownCents(-4_200, TransactionType.Income)
        assertEquals(4_200L, cents)
        assertEquals(FinovaColors.MainGreen, FinovaColors.signedAmount(cents))
    }

    @Test
    fun flippedToExpenseIsNegativeAndRed() {
        val cents = importRowShownCents(4_200, TransactionType.Expense)
        assertEquals(-4_200L, cents)
        assertEquals(FinovaColors.MainRed, FinovaColors.signedAmount(cents))
    }

    @Test
    fun zeroStaysNeutral() {
        assertEquals(FinovaColors.Gray700, FinovaColors.signedAmount(importRowShownCents(0, TransactionType.Expense)))
    }
}
