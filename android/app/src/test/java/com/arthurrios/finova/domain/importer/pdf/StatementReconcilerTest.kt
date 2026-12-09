package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.CardBillPayment
import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.RowWarning
import com.arthurrios.finova.domain.importer.pdf.ReconciliationResult.CheckKind
import com.arthurrios.finova.domain.importer.pdf.ReconciliationResult.Status
import com.arthurrios.finova.domain.model.TransactionCategory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

/** PDF import step 3: the reconciler, the balance-break badge and the bill-payment rule. All values made up. */
class StatementReconcilerTest {

    private fun row(day: Int, cents: Long, balance: Long? = null, text: String = "LOJA TESTE") =
        StatementRow(LocalDate.of(2026, 7, day), text, cents, balance, text, 0, 0.0)

    private fun extrato(open: Long? = null, close: Long? = null, totalIn: Long? = null, out: Long? = null, interest: Long? = null) =
        StatementDocumentInfo(
            kind = StatementKind.Extrato, openingBalanceCents = open, closingBalanceCents = close,
            totalInCents = totalIn, totalOutCents = out, interestCents = interest,
        )

    // ---- Extrato

    @Test fun extratoMatchesWhenEveryPrintedFigureAgrees() {
        val result = StatementReconciler.reconcile(
            listOf(row(3, 50_000), row(4, -12_345), row(5, -2_713)),
            extrato(open = 100_000, close = 134_942, totalIn = 50_000, out = 15_058),
        )
        assertEquals(Status.Match, result.status)
        assertEquals(listOf(CheckKind.ClosingBalance, CheckKind.TotalOut, CheckKind.TotalIn), result.checks.map { it.kind })
        assertEquals(134_942L, result.shown!!.printedCents)
        assertEquals(0L, result.differenceCents)
    }

    @Test fun headerInterestBecomesOneIncomeRow() {
        val rows = listOf(row(3, 50_000), row(4, -12_345))
        val info = extrato(open = 100_000, close = 137_656, totalIn = 50_000, out = 12_345, interest = 1).copy(periodEnd = LocalDate.of(2026, 7, 31))

        val without = StatementReconciler.reconcile(rows, info)
        assertEquals(Status.Mismatch, without.status)
        assertEquals(CheckKind.ClosingBalance, without.shown!!.kind)
        assertEquals(-1L, without.differenceCents)

        val withRow = PdfImportEngine.withInterestRow(rows, info)
        assertEquals(3, withRow.size)
        assertEquals(1L, withRow.last().signedCents)
        assertEquals(LocalDate.of(2026, 7, 31), withRow.last().date)
        assertEquals("Rendimento", withRow.last().description)
        // The balance counts it; "Total de entradas" lists movements only, so it leaves it out.
        assertEquals(Status.Match, StatementReconciler.reconcile(withRow, info, headerRows = setOf(2)).status)
        assertEquals(CheckKind.TotalIn, StatementReconciler.reconcile(withRow, info).shown!!.kind)
    }

    @Test fun interestIsNotAddedTwiceOrWhenZero() {
        val info = extrato(interest = 1).copy(periodEnd = LocalDate.of(2026, 7, 31))
        assertEquals(2, PdfImportEngine.withInterestRow(listOf(row(3, 50_000), row(4, 1, text = "RENDIMENTO")), info).size)
        assertEquals(1, PdfImportEngine.withInterestRow(listOf(row(3, 50_000)), info.copy(interestCents = 0)).size)
        assertEquals(1, PdfImportEngine.withInterestRow(listOf(row(3, -500)), StatementDocumentInfo(kind = StatementKind.Fatura, interestCents = 1)).size)
    }

    @Test fun aBillPaymentRowStillCountsInTheExtratoTotals() {
        val rows = listOf(row(3, 50_000), row(10, -27_100, text = "PAGAMENTO DE FATURA"), row(12, -1_234))
        assertEquals(Status.Match, StatementReconciler.reconcile(rows, extrato(open = 10_000, close = 31_666, totalIn = 50_000, out = 28_334)).status)
    }

    @Test fun theFirstFailingCheckIsShown() {
        val result = StatementReconciler.reconcile(listOf(row(3, 50_000), row(4, -12_345)), extrato(open = 100_000, close = 137_655, totalIn = 50_000, out = 12_000))
        assertEquals(Status.Mismatch, result.status)
        assertEquals(CheckKind.TotalOut, result.shown!!.kind)
        assertEquals(12_345L, result.shown!!.computedCents)
        assertEquals(345L, result.differenceCents)
    }

    @Test fun noPrintedTotalIsNoTotal() {
        val result = StatementReconciler.reconcile(listOf(row(3, -1_234)), extrato())
        assertEquals(Status.NoTotal, result.status)
        assertNull(result.shown)
    }

    // ---- Fatura

    @Test fun faturaWithPreviousBillCountsThePaymentReceived() {
        val info = StatementDocumentInfo(kind = StatementKind.Fatura, previousDueCents = 41_000, totalDueCents = 15_058)
        val rows = listOf(row(2, 41_000, text = "PAGAMENTO RECEBIDO"), row(5, -12_345), row(8, -2_713))
        assertEquals(Status.Match, StatementReconciler.reconcile(rows, info, setOf(0)).status)
    }

    @Test fun faturaWithoutPreviousBillLeavesThePaymentOut() {
        val info = StatementDocumentInfo(kind = StatementKind.Fatura, totalDueCents = 14_558)
        val rows = listOf(row(2, 41_000, text = "PAGAMENTO RECEBIDO"), row(5, -12_345), row(8, -2_713), row(9, 500, text = "ESTORNO LOJA"))
        assertEquals(Status.Match, StatementReconciler.reconcile(rows, info, setOf(0)).status)
        assertEquals("without knowing the payment row, the formula cannot leave it out", Status.Mismatch, StatementReconciler.reconcile(rows, info).status)
    }

    @Test fun datedFaturaPaymentsAreBillPayments() {
        assertTrue(CardBillPayment.isFaturaPaymentText("pagamento em 12 set"))
        assertTrue(CardBillPayment.isFaturaPaymentText("pagamento em 3 de out"))
        assertTrue(CardBillPayment.isFaturaPaymentText("pagamento recebido"))
        assertFalse(CardBillPayment.isFaturaPaymentText("pagamento em loja teste"))
        assertFalse(CardBillPayment.isFaturaPaymentText("estorno loja teste"))
    }

    @Test fun aFaturaBillPaymentKeepsTheUsersOwnCategory() {
        val history = com.arthurrios.finova.domain.importer.CategorySuggestion(TransactionCategory.Miscellaneous, com.arthurrios.finova.domain.importer.CategorySource.History, 0.95)
        assertEquals(history, CardBillPayment.faturaCategory(history))
        val fallback = history.copy(source = com.arthurrios.finova.domain.importer.CategorySource.Fallback)
        assertEquals(TransactionCategory.CreditCard, CardBillPayment.faturaCategory(fallback).category)
        assertEquals(TransactionCategory.CreditCard, CardBillPayment.faturaCategory(null).category)
    }

    // ---- Running balance

    @Test fun aBreakMarksOnlyTheRowWhereTheBalanceStopsFollowing() {
        val rows = listOf(row(3, -1_000, 9_000), row(4, -2_000, 7_000), row(5, -500, 6_000), row(6, -1_000, 5_000))
        assertEquals(listOf(2), StatementReconciler.balanceBreaks(rows, 10_000))
    }

    @Test fun newestFirstListsAreReadInTheirOwnOrder() {
        val rows = listOf(row(6, -1_000, 5_000), row(5, -1_000, 6_000), row(4, -2_000, 7_000), row(3, -1_000, 9_000))
        assertEquals(emptyList<Int>(), StatementReconciler.balanceBreaks(rows, null))
    }

    @Test fun aLayoutThatNeverFollowsMarksNothing() {
        val rows = listOf(row(3, -1_000, 1), row(4, -2_000, 2), row(5, -500, 3))
        assertEquals(emptyList<Int>(), StatementReconciler.balanceBreaks(rows, 10_000))
    }

    // ---- Engine

    @Test fun theEngineImportsInterestAndMarksTheBreakRow() {
        val data = SyntheticPdf.build(
            listOf(
                SyntheticPdf.lines(
                    "Banco Fake extrato",
                    "Conta: 1234-5",
                    "Periodo 01/07/2026 a 31/07/2026",
                    "Saldo inicial 123,45",
                    "Rendimento +0,03",
                    "Saldo final do periodo 88,98",
                    "15/07 MERCADO FAKE -21,37 102,08",
                    "16/07 POSTO FAKE -13,13 87,96",
                ),
            ),
        )
        val plan = PdfImportEngine.makePlan(CsvImportEngine.Input("statement.pdf", data, emptySet(), emptyList()), null, LocalDate.of(2026, 8, 3))
        assertEquals(3L, plan.document!!.interestCents)
        assertEquals(3, plan.rows.size)
        val interest = plan.rows[2]
        assertEquals(3L, interest.parsed!!.signedCents)
        assertEquals("ticked by default", Disposition.Insert, interest.disposition)
        assertEquals(TransactionCategory.Investments, interest.categorySuggestion!!.category)

        val result = plan.reconciliation!!
        assertEquals("123,45 − 34,50 + 0,03 = 88,98", Status.Match, result.status)
        assertEquals(listOf(1), result.balanceBreaks)
        assertFalse(RowWarning.BalanceBreak in plan.rows[0].warnings)
        assertTrue(RowWarning.BalanceBreak in plan.rows[1].warnings)
    }

    @Test fun aDatedFaturaPaymentIsLeftOutOfTheImport() {
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("Fatura fake", "Vencimento 10/10/2026", "12 SET Pagamento em 12 SET -41,00", "15 SET Loja Fake 99,90")))
        val plan = PdfImportEngine.makePlan(CsvImportEngine.Input("fatura.pdf", data, emptySet(), emptyList()), null, LocalDate.of(2026, 10, 1))
        assertEquals(Disposition.StatementPayment, plan.rows[0].disposition)
        assertEquals(Disposition.Insert, plan.rows[1].disposition)
        assertEquals("one plain title, whatever the bank prints", "Card bill payment", plan.rows[0].parsed!!.title.title)
        assertEquals("Loja Fake", plan.rows[1].parsed!!.title.title)
        assertEquals("filed like an extrato's bill payment", TransactionCategory.CreditCard, plan.rows[0].categorySuggestion!!.category)
        assertTrue(plan.rows[1].categorySuggestion!!.category != TransactionCategory.CreditCard)
    }
}
