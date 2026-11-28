package com.arthurrios.finova.ui.fx

import com.arthurrios.finova.domain.fx.FxMath
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

/** Foreign amounts and the % badge use the phone's separators, matching iOS. */
class FxLocaleFormatTest {
    private val us = Locale.US
    private val br = Locale.forLanguageTag("pt-BR")

    /** Java puts a no-break space between symbol and digits; it reads as a space. */
    private fun amount(minor: Long, currency: String, locale: Locale) =
        FxFormat.amount(minor, currency, locale).replace(' ', ' ')

    @Test fun foreignAmountInBrazilUsesBrazilianSeparators() {
        assertEquals("US$ 5.000,00", amount(500_000, "USD", br))
    }

    @Test fun foreignAmountInTheUSUsesUSSeparators() {
        assertEquals("$5,000.00", amount(500_000, "USD", us))
        assertEquals("€4,500.00", amount(450_000, "EUR", us))
    }

    @Test fun currencyWithoutCentsKeepsNoDecimals() {
        assertEquals("¥1,500", amount(1_500, "JPY", us))
    }

    @Test fun badgeUsesTheLocaleDecimalMark() {
        assertEquals("+8.0%", FxMath.formatChange(80, us))
        assertEquals("+8,0%", FxMath.formatChange(80, br))
        assertEquals("−2,3%", FxMath.formatChange(-23, br))
        assertEquals("0,0%", FxMath.formatChange(0, br))
    }

    /** TalkBack reads the same number as the badge shows. */
    @Test fun talkBackNumberMatchesTheBadge() {
        assertEquals("2.3", FxMath.changeMagnitude(-23, us))
        assertEquals("2,3", FxMath.changeMagnitude(-23, br))
    }
}
