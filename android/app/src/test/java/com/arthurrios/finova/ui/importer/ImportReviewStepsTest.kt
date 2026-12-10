package com.arthurrios.finova.ui.importer

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.DateFieldParser
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.ImportOverrides
import com.arthurrios.finova.domain.model.CreditCard
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The review is steps: (file), transactions, cards, final review. A bank CSV has no file step. The
 * cards step puts rows on a card; the final step says where each row goes. Port of iOS
 * ImportReviewStepsTests. All data fake.
 */
class ImportReviewStepsTest {
    private lateinit var originalYear: () -> Int

    @Before fun pinYear() {
        originalYear = DateFieldParser.currentYear
        DateFieldParser.currentYear = { 2026 }
    }

    @After fun restoreYear() {
        DateFieldParser.currentYear = originalYear
    }

    private val csv = """
        Data;Descrição;Valor;Saldo
        15/11/2026;PAGAMENTO DE FATURA;-512,34;487,66
        16/11/2026;PADARIA TESTE;-12,34;475,32
        17/11/2026;MERCADO TESTE;-27,13;448,19
        18/11/2026;SALARIO TESTE;1.000,00;1.448,19
    """.trimIndent() + "\n"

    private fun card(id: Long, name: String) =
        CreditCard(id = id, name = name, lastFourDigits = "${1000 + id}", closingDay = 3, dueDay = 10)

    private fun state(cards: List<CreditCard>): ImportUiState {
        val plan = CsvImportEngine.makePlan(CsvImportEngine.Input("extrato.csv", csv.toByteArray(Charsets.UTF_8), emptySet(), emptyList()))
        return ImportUiState(plan = plan).withCards(cards).let { it.copy(step = it.steps.first()) }
    }

    @Test fun aBankCsvHasThreeStepsAndBackStopsAtTheFirst() {
        val s = state(emptyList())
        assertEquals(listOf(ReviewStep.Transactions, ReviewStep.Cards, ReviewStep.Final), s.steps)
        assertEquals(1, s.stepNumber)
        assertTrue(s.isFirstStep)
        assertNull(s.back())
        val last = s.next().next()
        assertTrue(last.isFinalStep)
        assertEquals(3, last.stepNumber)
        assertEquals("no step after the last", ReviewStep.Final, last.next().step)
        assertEquals(ReviewStep.Cards, last.back()?.step)
    }

    @Test fun theCardsStepListsExpensesAndBillPaymentsButNotIncome() {
        val s = state(listOf(card(7, "Nubank"))).goTo(ReviewStep.Cards)
        val expenses = s.sections.first { it.kind == ReviewSection.CardAssign }
        assertEquals(listOf(-1234L, -2713L), expenses.rows.map { it.parsed?.signedCents })
        val payments = s.sections.first { it.kind == ReviewSection.BillPaymentAssign }
        assertEquals(1, payments.rows.size)
        assertEquals(Disposition.StatementPayment, payments.rows.single().disposition)
    }

    @Test fun tappingARowPutsItOnThePickedCardAndTappingAgainTakesItOff() {
        var s = state(listOf(card(7, "Nubank"), card(9, "Inter")))
        assertEquals("the first card is picked to start", 7L, s.activeCardId)
        s = s.goTo(ReviewStep.Cards)
        val padaria = s.plan!!.rows.first { it.parsed?.signedCents == -1234L }

        s = s.copy(activeCardId = 9).withCardToggled(padaria)
        assertEquals(9L, s.cardId(padaria))
        assertEquals(1, s.activeCardCount)
        assertEquals(9L, s.plan!!.resolve(s.overrides).rows.first { it.fingerprint == padaria.fingerprint }.cardId)

        s = s.withCardToggled(padaria)
        assertNull(s.cardId(padaria))
        assertEquals(0, s.activeCardCount)
    }

    @Test fun withNoCardATapChangesNothing() {
        val s = state(emptyList()).goTo(ReviewStep.Cards)
        assertNull(s.activeCardId)
        val padaria = s.plan!!.rows.first { it.parsed?.signedCents == -1234L }
        assertEquals(s, s.withCardToggled(padaria))
    }

    @Test fun aNewCardIsKeptAsThePickWhenTheListChanges() {
        val s = state(listOf(card(7, "Nubank"))).copy(activeCardId = 7)
        assertEquals(7L, s.withCards(listOf(card(7, "Nubank"), card(9, "Inter"))).activeCardId)
        assertEquals("a deleted pick falls back to the first", 9L, s.withCards(listOf(card(9, "Inter"))).activeCardId)
    }

    @Test fun theFinalStepGroupsRowsByWhereTheyGo() {
        var s = state(listOf(card(7, "Nubank")))
        val padaria = s.plan!!.rows.first { it.parsed?.signedCents == -1234L }
        val payment = s.plan!!.rows.first { it.disposition == Disposition.StatementPayment }
        s = s.goTo(ReviewStep.Cards).withCardToggled(padaria).withCardToggled(payment)

        val lines = s.summaryLines
        assertEquals(SummaryLine.Kind.Account, lines.first().kind)
        assertEquals("salary in, market out", 100_000L - 2_713, lines.first().amount)
        assertEquals(ReviewStep.Transactions, lines.first().step)
        assertTrue(lines.any { it.kind == SummaryLine.Kind.Card && it.cardId == 7L && it.amount == -1_234L && it.step == ReviewStep.Cards })
        assertTrue(lines.any { it.kind == SummaryLine.Kind.BillPaid && it.cardId == 7L })
        assertTrue(s.canApply)
        assertEquals(ReviewStep.Cards, s.goTo(ReviewStep.Final).goTo(lines[1].step).step)
    }

    /** "+N outras parcelas": an "n/m" row on a card writes its other installments too. */
    @Test fun aCardLineCountsTheOtherInstallments() {
        val plan = CsvImportEngine.makePlan(
            CsvImportEngine.Input(
                "extrato.csv",
                (csv + "19/11/2026;LOJA TESTE 3/10;-100,00;1.348,19\n").toByteArray(Charsets.UTF_8),
                emptySet(), emptyList(),
            ),
        )
        var s = ImportUiState(plan = plan).withCards(listOf(card(7, "Nubank")))
        val loja = plan.rows.last()
        assertNull("an extrato row with no card makes no installments", s.installment(loja))
        s = s.withCardToggled(loja)
        assertEquals(3 to 10, s.installment(loja))
        assertEquals(9, s.summaryLines.single { it.kind == SummaryLine.Kind.Card }.otherInstallments)
    }

    /** Only bill payments tied to a card: nothing to write as rows, but the import still does something. */
    @Test fun onlyATiedBillPaymentCanStillBeApplied() {
        var s = state(listOf(card(7, "Nubank")))
        var overrides = ImportOverrides()
        for (row in s.plan!!.rows.filter { it.disposition != Disposition.StatementPayment }) overrides = overrides.update(row.fingerprint) { it.copy(isIncluded = false) }
        s = s.copy(overrides = overrides)
        assertTrue(s.resolved!!.rows.isEmpty())
        assertTrue(!s.canApply)
        s = s.withCardToggled(s.plan!!.rows.first { it.disposition == Disposition.StatementPayment })
        assertTrue(s.canApply)
    }
}
