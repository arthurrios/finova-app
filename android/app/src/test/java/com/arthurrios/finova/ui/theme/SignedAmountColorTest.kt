package com.arthurrios.finova.ui.theme

import org.junit.Assert.assertEquals
import org.junit.Test

/** Arthur's rule (2026-12-10): where a positive amount is green, a negative one is red. Zero is neutral. */
class SignedAmountColorTest {
    @Test
    fun positiveIsGreen() {
        assertEquals(FinovaColors.MainGreen, FinovaColors.signedAmount(1))
        assertEquals(FinovaColors.MainGreen, FinovaColors.signedAmount(123_456))
    }

    @Test
    fun negativeIsRedNotGreyOrBlack() {
        assertEquals(FinovaColors.MainRed, FinovaColors.signedAmount(-1))
        assertEquals(FinovaColors.MainRed, FinovaColors.signedAmount(-123_456))
    }

    @Test
    fun zeroIsNeutral() {
        assertEquals(FinovaColors.Gray700, FinovaColors.signedAmount(0))
        assertEquals(FinovaColors.Gray500, FinovaColors.signedAmount(0, neutral = FinovaColors.Gray500))
    }
}
