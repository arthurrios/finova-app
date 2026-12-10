package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.FaturaCardChoice
import com.arthurrios.finova.domain.importer.ImportOverrides
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** PDF import step 4 (plan §6.1, §6.2b): the paid-bill note, "In Finova, not on the bank bill", the card re-plan. All values made up. */
class FaturaBillComparisonTest {

    private val today = LocalDate.of(2026, 10, 1)

    private fun fatura(): ByteArray = SyntheticPdf.build(listOf(SyntheticPdf.lines(
        "BANCO TESTE - Fatura do cartão",
        "Cartão •••• 1111",
        "Vencimento 10/10/2026",
        "Total desta fatura 134,58",
        "15 SET LOJA TESTE 21,47",
        "16 SET PADARIA TESTE 13,13",
        "17 SET MOVEIS TESTE 3/10 99,98",
    )))

    private fun card(id: Long, last4: String) =
        CreditCard(id = id, name = "Cartão Teste $id", lastFourDigits = last4, closingDay = 3, dueDay = 10)

    private fun input(existing: List<Transaction>, cards: List<CreditCard>, choice: FaturaCardChoice = FaturaCardChoice.Automatic) =
        CsvImportEngine.Input("fatura.pdf", fatura(), emptySet(), existing, cards = cards, cardChoice = choice)

    private fun plan(existing: List<Transaction> = emptyList(), cards: List<CreditCard> = emptyList()): ImportPlan =
        PdfImportEngine.makePlan(input(existing, cards), null, today)

    private fun onStatement(id: Long, title: String, cents: Long, day: Int, n: Int? = null, m: Int? = null, payment: Boolean = false): Transaction {
        val date = LocalDate.of(2026, 9, day)
        return Transaction(
            id = id, title = title, category = TransactionCategory.Miscellaneous, type = TransactionType.Expense, amount = cents,
            date = date, budgetMonth = YearMonth.from(date), parentTransactionId = if (n != null) 500 else null,
            installmentNumber = n, totalInstallments = m, creditCardId = 8, statementId = 70, isStatementPayment = payment,
        )
    }

    private fun statement(total: Long, paid: Boolean, paidAmount: Long? = null) = CreditCardStatement(
        id = 70, creditCardId = 8, closingDate = LocalDate.of(2026, 10, 3), dueDate = LocalDate.of(2026, 10, 10),
        totalAmount = total, isPaid = paid, paidAmount = paidAmount,
    )

    @Test fun rowsTheBillDoesNotListAreShownAndCoveredOnesAreNot() {
        val ledger = listOf(
            onStatement(41, "Padaria Teste", 1_313, 16),
            onStatement(42, "Moveis Teste", 9_998, 17, 3, 10),
            onStatement(43, "Farmacia Teste", 4_712, 18),
            onStatement(44, "Pagamento de fatura", 30_011, 5, payment = true),
        )
        val plan = plan(ledger, listOf(card(8, "1111")))
        assertEquals(listOf(43L), FaturaBillComparison.notOnBill(plan, ledger).map { it.id })
    }

    @Test fun anInstallmentChildWithAnotherCountIsNotCovered() {
        val ledger = listOf(onStatement(42, "Moveis Teste", 12_345, 17, 3, 12))
        assertEquals(listOf(42L), FaturaBillComparison.notOnBill(plan(ledger, listOf(card(8, "1111"))), ledger).map { it.id })
    }

    @Test fun aNotPaidBillHasNoNote() {
        val plan = plan()
        assertNull(FaturaBillComparison.paidNote(statement(0, false), plan.resolve(ImportOverrides()).rows, emptyList(), plan.document?.totalDueCents))
    }

    @Test fun aPaidBillShowsTheNewTotalAndWhatStaysOpen() {
        val plan = plan()
        val note = FaturaBillComparison.paidNote(statement(5_000, true, 5_000), plan.resolve(ImportOverrides()).rows, emptyList(), plan.document?.totalDueCents)!!
        assertEquals(5_000L + 2_147 + 1_313 + 9_998, note.totalAfterCents)
        assertEquals(2_147L + 1_313 + 9_998, note.stillOpenCents)
        assertFalse(note.matchesPaid)
    }

    @Test fun paidAmountEqualToThePdfTotalMatches() {
        val plan = plan()
        val note = FaturaBillComparison.paidNote(statement(0, true, 13_458), plan.resolve(ImportOverrides()).rows, emptyList(), 13_458)!!
        assertTrue(note.matchesPaid)
        assertEquals(0L, note.stillOpenCents)
    }

    @Test fun aChildAlreadyOnTheBillAddsNothing() {
        val ledger = listOf(onStatement(42, "Moveis Teste", 9_998, 17, 3, 10))
        val plan = plan(ledger, listOf(card(8, "1111")))
        val note = FaturaBillComparison.paidNote(statement(9_998, true, 9_998), plan.resolve(ImportOverrides()).rows, ledger, null)!!
        assertEquals(9_998L + 2_147 + 1_313, note.totalAfterCents)
    }

    @Test fun pickingAnotherCardRechecksDuplicatesWithoutReadingThePdf() {
        val ledger = listOf(onStatement(41, "Padaria Teste", 1_313, 16))
        val cards = listOf(card(8, "1111"), card(9, "2222"))
        val first = plan(ledger, cards)
        assertEquals(Disposition.DuplicateExact(41), first.rows[1].disposition)
        val parse = assertNotNullAndGet(first.pdfParse)

        val other = PdfImportEngine.plan(parse, CsvImportEngine.Input("fatura.pdf", ByteArray(0), emptySet(), ledger, cards = cards, cardChoice = FaturaCardChoice.Card(9)))
        assertEquals(9L, other.faturaCard?.cardId)
        assertEquals(Disposition.Insert, other.rows[1].disposition)

        val none = PdfImportEngine.plan(parse, CsvImportEngine.Input("fatura.pdf", ByteArray(0), emptySet(), ledger, cards = cards, cardChoice = FaturaCardChoice.None))
        assertNull(none.faturaCard?.cardId)
        assertEquals(FaturaCardChoice.None, none.faturaCard?.applyChoice)
    }

    @Test fun theStatementLookupNeverCreatesOne() {
        val c = card(8, "1111")
        assertNull(FaturaBillComparison.existingStatement(emptyList(), c, LocalDate.of(2026, 10, 10), BusinessDayRule.Exact))
        val s = statement(0, false)
        assertEquals(70L, FaturaBillComparison.existingStatement(listOf(s), c, LocalDate.of(2026, 10, 10), BusinessDayRule.Exact)?.id)
    }

    // ---- Review steps on a fatura ----

    /** Step 1 holds the bank and card rows; step 2 the rows, with "not on the bill" last. */
    @Test fun theFileStepHoldsBankAndCardAndTheRowsComeNext() {
        val ledger = listOf(onStatement(43, "Farmacia Teste", 4_712, 18))
        val cards = listOf(card(8, "1111"))
        val state = com.arthurrios.finova.ui.importer.ImportUiState(plan = plan(ledger, cards), statementRows = ledger)
            .withCards(cards).let { it.copy(step = it.steps.first()) }
        assertEquals(com.arthurrios.finova.ui.importer.ReviewStep.Bank, state.step)
        assertEquals(
            listOf(com.arthurrios.finova.ui.importer.ReviewSection.Bank, com.arthurrios.finova.ui.importer.ReviewSection.Card),
            state.sections.map { it.kind },
        )
        val rows = state.next()
        assertEquals(com.arthurrios.finova.ui.importer.ReviewStep.Transactions, rows.step)
        assertEquals(com.arthurrios.finova.ui.importer.ReviewSection.NotOnBill, rows.sections.last().kind)
        assertEquals(listOf(43L), rows.sections.last().ledgerRows.map { it.id })
    }

    /**
     * A fatura row is on its own card's bill already. Tapping it with that card picked must not move
     * it to a bill picked by purchase date. Another card still takes it, and back again returns it
     * to the file's bill.
     */
    @Test fun aFaturaRowStaysOnItsOwnBillWhenTappedWithItsOwnCard() {
        val cards = listOf(card(8, "1111"), card(9, "2222"))
        var state = com.arthurrios.finova.ui.importer.ImportUiState(plan = plan(emptyList(), cards)).withCards(cards)
        assertEquals(8L, state.chosenCard?.id)
        assertEquals(8L, state.activeCardId)
        val loja = state.plan!!.rows.first { state.title(it).lowercase().startsWith("loja") }
        assertEquals("on the file's card to start", 8L, state.cardId(loja))

        state = state.withCardToggled(loja)
        assertNull("never a per-row card for its own card", state.overrides.byFingerprint[loja.fingerprint]?.cardId)
        assertEquals(8L, state.cardId(loja))

        state = state.copy(activeCardId = 9).withCardToggled(loja)
        assertEquals(9L, state.cardId(loja))
        state = state.copy(activeCardId = 8).withCardToggled(loja)
        assertNull(state.overrides.byFingerprint[loja.fingerprint]?.cardId)
        assertEquals(8L, state.cardId(loja))
    }

    private fun <T> assertNotNullAndGet(value: T?): T { assertNotNull(value); return value!! }
}
