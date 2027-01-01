package com.arthurrios.finova.domain.wallet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The split form: one line, and sliders limited by what the others took (rules 3 and 11). */
class SplitFormTest {
    private fun part(id: String, amount: Long = 0, currency: String = "BRL", rate: Long? = null) = SplitForm.Part(id, listOf(id), currency, rate, amount)
    private fun form(total: Long, vararg parts: SplitForm.Part, saved: WalletSplit = WalletSplit.None) = SplitForm.opening("BRL", total, parts.toList(), saved)
    private val three = arrayOf(part("main"), part("nu"), part("br"))

    @Test fun `each slider goes to what the others left`() {
        val f = form(200_000, *three).slidTo(0, 120_000).slidTo(1, 50_000)
        assertEquals(listOf(150_000L, 80_000L, 30_000L), (0..2).map(f::limit))
        assertEquals(30_000, f.notInAWallet)
        // Further than the limit stops on it, and the last stretch snaps to it.
        assertEquals(30_000, f.slidTo(2, 90_000).parts[2].amount)
        assertTrue(f.slidTo(2, 90_000).isFull(2))
    }

    @Test fun `it moves in round steps and stops exactly on the limit`() {
        assertEquals(1_000, form(200_000, *three).step)
        assertEquals(500, form(87_000, *three).step)
        assertEquals(100, form(5_000, *three).step)
        val f = form(200_050, *three)
        assertEquals(2_000, f.step)
        assertEquals(42_000, f.slidTo(0, 42_700).parts[0].amount)
        assertEquals(200_050, f.slidTo(0, 200_000).parts[0].amount)
    }

    @Test fun `typed above the limit uses the limit and offers a bigger total`() {
        val f = form(200_000, part("main", 120_000), part("nu", 30_000)).withPart(1, 120_000)
        assertEquals(80_000, f.parts[1].amount)
        assertEquals(SplitForm.Refusal(1, 120_000, 80_000), f.refusal)
        assertEquals(240_000, f.wantedTotal(f.refusal!!))
        val bigger = f.acceptingRefusal()
        assertEquals(240_000, bigger.typed)
        assertEquals(listOf(120_000L, 120_000L), bigger.parts.map { it.amount })
        assertNull(bigger.refusal)
    }

    @Test fun `a total under the parts becomes their sum, and no total adds them up`() {
        assertEquals(150_000, form(100_000, part("main", 120_000), part("nu", 30_000)).typed)
        val none = form(0, part("main"), part("nu")).withPart(0, 5_000).withPart(1, 7_000)
        assertFalse(none.hasTotal)
        assertEquals(12_000, none.total)
        assertEquals(12_000, none.withTotal(3_000).settled().typed)
    }

    @Test fun `another currency slides in the main one and never passes the limit`() {
        val f = form(100_000, part("main", 40_000), part("usd", currency = "USD", rate = 5_430_000))
        assertEquals(11_049, f.fits(1)) // 110.49 = 599.96
        val full = f.slidTo(1, 60_000)
        assertEquals(11_049, full.parts[1].amount)
        assertTrue(full.sum <= 100_000)
        assertEquals(1_842, f.slidTo(1, 10_000).parts[1].amount) // R$ 100 in dollars, rounded
    }

    @Test fun `without a rate there is only the field`() {
        val f = form(100_000, part("main"), part("eur", currency = "EUR"))
        assertFalse(f.canSlide(1))
        assertEquals(999_999, f.withPart(1, 999_999).parts[1].amount)
        assertEquals(0, f.withPart(1, 999_999).sum)
    }

    @Test fun `a ready-made split fills the parts again when the total changes, hand-made parts stay`() {
        val f = form(0, *three, saved = WalletSplit.Equal)
        assertEquals(WalletSplit.Equal, f.choice)
        val filled = f.withTotal(1).withTotal(100_000)
        assertEquals(listOf(33_334L, 33_333L, 33_333L), filled.parts.map { it.amount })
        val moved = filled.slidTo(0, 10_000)
        assertNull(moved.choice)
        assertEquals(moved.parts, moved.withTotal(200_000).parts)
    }

    @Test fun `an amount already split opens with the button it follows`() {
        assertEquals(WalletSplit.Equal, form(90_000, part("main", 30_000), part("nu", 30_000), part("br", 30_000)).choice)
        assertEquals(WalletSplit.One("nu"), form(90_000, part("main"), part("nu", 90_000)).choice)
        assertEquals(WalletSplit.None, form(90_000, part("main"), part("nu")).choice)
        assertNull(form(90_000, part("main", 10_000), part("nu", 50_000)).choice)
    }

    @Test fun `percentages move by whole percents and share 100`() {
        val f = form(100_000, *three).choosingPercent()
        assertEquals(listOf(34, 33, 33), (0..2).map(f::percent))
        val g = f.withPercent(2, 10).withPercent(0, 90)
        assertEquals(listOf(57, 33, 10), (0..2).map(g::percent))
        assertEquals(listOf(57_000L, 33_000L, 10_000L), g.parts.map { it.amount })
        assertEquals(40_000, g.slidTo(0, 40_200).parts[0].amount)
        // A person's own split opens with its percents.
        assertEquals(listOf(34, 33, 33), form(300_001, part("main", 100_001), part("nu", 100_000), part("br", 100_000)).copy(choice = null).choosingPercent().let { p -> (0..2).map(p::percent) })
        assertEquals(listOf(60, 20, 0), form(100_000, part("main", 60_000), part("nu", 20_000), part("br")).choosingPercent().let { p -> (0..2).map(p::percent) })
    }

    @Test fun `money between two wallets goes through the main currency`() {
        val rates = mapOf("USD" to 5_000_000L, "EUR" to 6_000_000L)
        assertEquals(1_200L, WalletMath.crossAmount(1_000, "EUR", "USD", "BRL", rates::get))
        assertEquals(1_000L, WalletMath.crossAmount(1_000, "GBP", "GBP", "BRL", rates::get))
        assertEquals(5_000L, WalletMath.crossAmount(1_000, "USD", "BRL", "BRL", rates::get))
        assertNull(WalletMath.crossAmount(1_000, "GBP", "USD", "BRL", rates::get))
    }
}
