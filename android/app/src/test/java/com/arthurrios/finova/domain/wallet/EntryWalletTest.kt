package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.model.CreditCard
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The wallet field of a new transaction (rules.md, section 8). */
class EntryWalletTest {
    private fun wallet(id: String, currency: String) = Wallet(id, id, currency, 0, java.time.LocalDate.of(2027, 1, 1))
    private val options = EntryWallet.options(
        "BRL", listOf(wallet("nu", "BRL"), wallet("wise", "USD"), wallet("itau", "BRL")),
    )
    private fun card(id: Long, isDefault: Boolean = false) = CreditCard(id = id, name = "c$id", lastFourDigits = "1234", closingDay = 1, dueDay = 10, isDefault = isDefault)
    private val cards = listOf(card(1, isDefault = true), card(2), card(3, isDefault = false))
    private val owners = mapOf(1L to AllWallets.MAIN, 2L to "nu", 3L to "nu")
    private fun start(open: String?, view: Set<String>? = null, last: String? = null) = EntryWallet.start(options, open, view, last)

    @Test fun mainComesFirstThenByCurrency() {
        assertEquals(listOf(AllWallets.MAIN, "nu", "itau", "wise"), options.map { it.id })
    }

    @Test fun itStartsWithTheWalletOnScreen() {
        assertEquals(AllWallets.MAIN, start(null, last = "nu"))
        assertEquals("wise", start("wise", last = "nu"))
        assertEquals("an archived one", AllWallets.MAIN, start("gone", last = "nu"))
    }

    @Test fun inAllWalletsAndInAViewItStartsWithTheLastOneUsed() {
        assertEquals("nu", start(AllWallets.ACCOUNT_ID, last = "nu"))
        assertEquals(AllWallets.MAIN, start(AllWallets.ACCOUNT_ID))
        assertEquals(AllWallets.MAIN, start(AllWallets.ACCOUNT_ID, last = "gone"))
        val view = PlanKey.view("v")
        assertEquals("itau", start(view, setOf("nu", "itau"), "itau"))
        assertEquals("the view's first", "nu", start(view, setOf("itau", "nu"), "wise"))
        assertEquals(AllWallets.MAIN, start(view, setOf("itau", AllWallets.MAIN), "wise"))
    }

    @Test fun theAmountKeepsItsNumber() {
        assertEquals(5025, EntryWallet.sameNumber(5025, "BRL", "USD"))
        assertEquals(50, EntryWallet.sameNumber(5025, "BRL", "JPY"))
        assertEquals(5000, EntryWallet.sameNumber(50, "JPY", "BRL"))
    }

    @Test fun creditCardPicksACardOfThatWalletOrNone() {
        assertEquals(1L, EntryWallet(AllWallets.MAIN).payWithCard(true, cards, owners).cardId)
        assertEquals(2L, EntryWallet("nu").payWithCard(true, cards, owners).cardId)
        val none = EntryWallet("itau").payWithCard(true, cards, owners)
        assertTrue(none.paysWithCard)
        assertNull(none.cardId)
    }

    @Test fun theCardDecidesTheWalletAndAnotherWalletTakesItAway() {
        val picked = EntryWallet("itau").pickCard(2, owners)
        assertEquals("nu", picked.walletId)
        val moved = picked.pickWallet("itau", owners, isExpense = true)
        assertEquals(EntryWallet("itau", removedCard = 2), moved)
        assertFalse(moved.paysWithCard)
        assertEquals("the same wallet keeps it", picked, picked.pickWallet("nu", owners, isExpense = true))
        assertNull("nothing to tell about a card an income never had", picked.pickWallet("itau", owners, isExpense = false).removedCard)
    }

    @Test fun theChosenWalletsCardsComeFirst() {
        assertEquals(listOf(2L, 3L, 1L), EntryWallet.sorted(cards, owners, "nu").map { it.id })
    }
}
