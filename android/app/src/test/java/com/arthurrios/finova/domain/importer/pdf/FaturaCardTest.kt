package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.FaturaApplyPlanner
import com.arthurrios.finova.domain.importer.FaturaCardChoice
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** PDF import step 4 (plan §6.1, §6.1b, §6.2b): card sections, the card a fatura goes on, same-card duplicates. All values made up. */
class FaturaCardTest {

    private val today = LocalDate.of(2026, 10, 1)

    /** A main card, an adicional and a virtual card. */
    private fun threeSectionFatura(wrongVirtual: Boolean = false, subtotals: Boolean = true): ByteArray {
        val lines = mutableListOf(
            "BANCO TESTE - Fatura do cartão",
            "Cartão •••• 1111",
            "Vencimento 10/10/2026",
            "Cartão final 1111 - TITULAR TESTE",
            "15 SET LOJA TESTE 21,47",
            "16 SET PADARIA TESTE 13,13",
        )
        if (subtotals) lines += "Total do cartão final 1111 34,60"
        lines += listOf("Cartão adicional final 2222 - FAMILIA TESTE", "15 SET LOJA TESTE 21,47")
        if (subtotals) lines += "Total do cartão final 2222 21,47"
        lines += listOf("Cartão virtual final 3333", "17 SET STREAMING TESTE 28,77", "18 SET ESTORNO STREAMING TESTE 7,30")
        if (subtotals) lines += "Total do cartão final 3333 " + if (wrongVirtual) "31,47" else "21,47"
        return SyntheticPdf.build(listOf(SyntheticPdf.lines(*lines.toTypedArray())))
    }

    private fun plan(data: ByteArray, existing: List<Transaction> = emptyList(), cards: List<CreditCard> = emptyList(), choice: FaturaCardChoice = FaturaCardChoice.Automatic): ImportPlan =
        PdfImportEngine.makePlan(CsvImportEngine.Input("fatura.pdf", data, emptySet(), existing, cards = cards, cardChoice = choice), null, today)

    private fun card(id: Long, last4: String, isDefault: Boolean = false, deleted: Boolean = false) =
        CreditCard(id = id, name = "Cartão Teste $id", lastFourDigits = last4, closingDay = 3, dueDay = 10, isDefault = isDefault, isDeleted = deleted)

    private fun ledgerRow(id: Long, title: String, cents: Long, day: Int, cardId: Long?): Transaction {
        val date = LocalDate.of(2026, 9, day)
        return Transaction(id = id, title = title, category = TransactionCategory.Miscellaneous, type = TransactionType.Expense, amount = cents, date = date, budgetMonth = YearMonth.from(date), creditCardId = cardId)
    }

    // ---- Sections (§6.1b)

    @Test fun everyRowKnowsItsCardSection() {
        val plan = plan(threeSectionFatura())
        assertEquals(listOf("1111", "2222", "3333"), plan.cardSections.map { it.last4 })
        assertEquals(5, plan.rows.size)
        assertEquals(listOf("1111", "1111", "2222", "3333", "3333"), plan.rows.map { plan.rowCardLast4[it.id] })
        assertEquals("Cartão virtual final 3333", plan.cardSections[2].label)
    }

    @Test fun eachSectionSubtotalIsCheckedAlone() {
        val good = plan(threeSectionFatura()).reconciliation!!
        assertEquals(listOf("1111", "2222", "3333"), good.sectionChecks.map { it.last4 })
        assertTrue(good.sectionChecks.all { it.matches })

        val bad = plan(threeSectionFatura(wrongVirtual = true)).reconciliation!!
        assertEquals(listOf("3333"), bad.sectionChecks.filter { !it.matches }.map { it.last4 })
        assertEquals(2_147L, bad.sectionChecks.last().computedCents)
        assertEquals(3_147L, bad.sectionChecks.last().printedCents)
    }

    @Test fun noSubtotalsMeansNoSectionChecks() {
        val plan = plan(threeSectionFatura(subtotals = false))
        assertEquals(3, plan.cardSections.size)
        assertTrue(plan.reconciliation!!.sectionChecks.isEmpty())
    }

    @Test fun theSamePurchaseOnTwoCardsIsTwoRows() {
        val plan = plan(threeSectionFatura())
        assertNotEquals(plan.rows[0].fingerprint, plan.rows[2].fingerprint)
        assertEquals(Disposition.Insert, plan.rows[2].disposition)
    }

    // ---- Which card (§6.1)

    @Test fun thePrintedMainCardWins() {
        val plan = plan(threeSectionFatura(), cards = listOf(card(7, "2222"), card(8, "1111")))
        assertEquals(8L, plan.faturaCard!!.cardId)
        assertEquals("1111", plan.faturaCard!!.matchedLast4)
    }

    @Test fun anySectionCanPickTheCard() {
        val plan = plan(threeSectionFatura(), cards = listOf(card(7, "3333")))
        assertEquals(7L, plan.faturaCard!!.cardId)
        assertEquals("3333", plan.faturaCard!!.matchedLast4)
    }

    @Test fun noMatchingCardMeansNoCard() {
        val plan = plan(threeSectionFatura(), cards = listOf(card(7, "9999"), card(8, "1111", deleted = true)))
        assertNotNull(plan.faturaCard)
        assertNull(plan.faturaCard!!.cardId)
    }

    @Test fun theUsersPickWins() {
        val cards = listOf(card(8, "1111"))
        assertEquals(9L, plan(threeSectionFatura(), cards = cards, choice = FaturaCardChoice.Card(9)).faturaCard!!.cardId)
        assertNull(plan(threeSectionFatura(), cards = cards, choice = FaturaCardChoice.None).faturaCard!!.cardId)
    }

    @Test fun noMatchAtReadTimeStaysAutomaticForApply() {
        // The user reads the file before creating the card: apply must still look for it.
        assertEquals(FaturaCardChoice.Automatic, plan(threeSectionFatura()).faturaCard!!.applyChoice)
        assertEquals(FaturaCardChoice.Card(8), plan(threeSectionFatura(), cards = listOf(card(8, "1111"))).faturaCard!!.applyChoice)
        assertEquals(FaturaCardChoice.None, plan(threeSectionFatura(), cards = listOf(card(8, "1111")), choice = FaturaCardChoice.None).faturaCard!!.applyChoice)
    }

    @Test fun aCardCreatedAfterReadingIsFoundAtApply() {
        val info = com.arthurrios.finova.domain.importer.FaturaInfo("1111", LocalDate.of(2026, 10, 10), null, plan(threeSectionFatura()).faturaCard!!.applyChoice)
        val writes = FaturaApplyPlanner.plan(emptyList(), info, listOf(card(8, "1111")), emptyList(), emptyList(), emptyMap(), com.arthurrios.finova.domain.model.BusinessDayRule.Exact)
        assertEquals(8L, writes.card?.id)
    }

    @Test fun severalCardsWithTheSameDigitsPickTheDefault() {
        assertEquals(5L, FaturaApplyPlanner.pickCard(listOf(card(3, "1111"), card(5, "1111", isDefault = true)), "1111")!!.id)
        assertEquals(4L, FaturaApplyPlanner.pickCard(listOf(card(6, "1111"), card(4, "1111")), "1111")!!.id)
    }

    // ---- Duplicates on the same card only (§6.2b)

    @Test fun aHandEnteredRowOnTheSameCardIsADuplicate() {
        val plan = plan(threeSectionFatura(), listOf(ledgerRow(41, "Padaria Teste", 1_313, 16, 8)), listOf(card(8, "1111")))
        assertEquals(Disposition.DuplicateExact(41), plan.rows[1].disposition)
    }

    @Test fun theSameAmountOnAnotherCardIsNotADuplicate() {
        val plan = plan(threeSectionFatura(), listOf(ledgerRow(41, "Padaria Teste", 1_313, 16, 99)), listOf(card(8, "1111")))
        assertEquals(Disposition.Insert, plan.rows[1].disposition)
    }

    @Test fun aHandEnteredRowTwoDaysOffWithAnotherTitleIsALikelyDuplicate() {
        val plan = plan(threeSectionFatura(), listOf(ledgerRow(42, "Padaria Teste Centro", 1_313, 14, 8)), listOf(card(8, "1111")))
        val d = plan.rows[1].disposition
        assertTrue("expected a likely duplicate, got $d", d is Disposition.DuplicateLikely && d.existingId == 42L)
    }

    @Test fun withNoCardOnlyRowsOnNoCardCount() {
        assertEquals(Disposition.Insert, plan(threeSectionFatura(), listOf(ledgerRow(41, "Padaria Teste", 1_313, 16, 8))).rows[1].disposition)
        assertEquals(Disposition.DuplicateExact(43), plan(threeSectionFatura(), listOf(ledgerRow(43, "Padaria Teste", 1_313, 16, null))).rows[1].disposition)
    }

    @Test fun anExtratoStillChecksEveryRow() {
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("Banco Fake extrato", "Conta: 1234-5", "Periodo 01/09/2026 a 30/09/2026", "16/09 PADARIA TESTE -13,13")))
        val plan = plan(data, listOf(ledgerRow(41, "Padaria Teste", 1_313, 16, 8)))
        assertNull(plan.faturaCard)
        assertEquals(Disposition.DuplicateExact(41), plan.rows[0].disposition)
    }
}
