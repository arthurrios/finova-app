package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.ImportError
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.SignConvention
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

/** Spec steps 1-2, tests 2 (plan side) and 5: rows to a plan, and the content fingerprint. All values made up. */
class PdfImportEngineTest {
    private val today = LocalDate.of(2026, 8, 3)

    private fun extrato(vararg rows: String, extraHeader: String = "Gerado em 01/08/2026") = SyntheticPdf.build(
        listOf(
            SyntheticPdf.lines(
                "Banco Fake extrato",
                "Conta: 1234-5",
                extraHeader,
                "Periodo 01/07/2026 a 31/07/2026",
                *rows,
            ),
        ),
    )

    private fun plan(data: ByteArray, alreadyImported: Set<String> = emptySet(), password: String? = null): ImportPlan =
        PdfImportEngine.makePlan(CsvImportEngine.Input("statement.pdf", data, alreadyImported, emptyList()), password, today)

    @Test fun rowsBecomeAFixedFiveCellPlan() {
        val plan = plan(extrato("15/07 MERCADO FAKE -12,50 87,50", "16/07 SALARIO FAKE +3.000,00"))
        assertEquals("pdf-text", plan.source.encoding)
        assertEquals(SignConvention.NegativeIsExpense, plan.schema.signConvention)
        assertEquals(listOf("15/07/2026", "MERCADO FAKE", "-12,50", "87,50", "15/07 MERCADO FAKE -12,50 87,50"), plan.rows[0].rawCells)
        assertEquals(listOf(-1250L, 300000L), plan.rows.map { it.parsed!!.signedCents })
        assertTrue(plan.rows.all { it.disposition is Disposition.Insert })
        assertEquals(StatementKind.Extrato, plan.document!!.kind)
        assertEquals("2345", plan.document!!.accountLast4)
        val resolved = plan.resolve(com.arthurrios.finova.domain.importer.ImportOverrides())
        assertEquals(listOf(TransactionType.Expense, TransactionType.Income), resolved.rows.map { it.transaction.type })
    }

    @Test fun aFaturaChargeIsAnExpense() {
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("Fatura fake", "Vencimento 10/01/2027", "28 DEZ Loja Fake 99,90", "05 JAN Estorno Loja Fake 10,00")))
        val plan = plan(data)
        assertEquals(SignConvention.PositiveIsExpense, plan.schema.signConvention)
        assertEquals(listOf("99,90", "-10,00"), plan.rows.map { it.rawCells[2] })
        assertEquals(listOf(-9990L, 1000L), plan.rows.map { it.parsed!!.signedCents })
        assertEquals(LocalDate.of(2026, 12, 28), plan.rows[0].parsed!!.date)
    }

    @Test fun theSameRowsInAnotherFileHaveTheSameFingerprints() {
        val a = plan(extrato("15/07 MERCADO FAKE -12,50", "16/07 PADARIA FAKE -8,00"))
        val b = plan(extrato("15/07 MERCADO FAKE -12,50", "16/07 PADARIA FAKE -8,00", extraHeader = "Gerado em 02/08/2026"))
        assertNotEquals(a.source.sha256, b.source.sha256)
        assertEquals(a.rows.map { it.fingerprint }, b.rows.map { it.fingerprint })
    }

    @Test fun twoEqualRowsOnOneDayAreTwoRows() {
        val plan = plan(extrato("15/07 CAFE FAKE -8,00", "15/07 CAFE FAKE -8,00"))
        assertEquals(2, plan.rows.size)
        assertNotEquals(plan.rows[0].fingerprint, plan.rows[1].fingerprint)
        assertEquals(
            DeterministicIdentityCheck.v5("pdfimport|unknown|2345|2026-07-15|-800|cafe fake|2"),
            plan.rows[1].fingerprint,
        )
    }

    @Test fun anOverlappingSecondExtratoKnowsTheSharedRows() {
        val june = plan(extrato("15/07 MERCADO FAKE -12,50", "16/07 PADARIA FAKE -8,00"))
        val july = plan(extrato("16/07 PADARIA FAKE -8,00", "20/07 FARMACIA FAKE -30,00"), alreadyImported = june.rows.map { it.fingerprint }.toSet())
        assertEquals(Disposition.AlreadyImported, july.rows[0].disposition)
        assertEquals(Disposition.Insert, july.rows[1].disposition)
    }

    @Test fun theCsvEntryPointRoutesPdfsAndAskForThePassword() {
        val locked = SyntheticPdf.build(listOf(SyntheticPdf.lines("15/07 MERCADO FAKE -12,50")), userPassword = "s3gredo-fake")
        assertThrows(ImportError.PdfPasswordRequired::class.java) {
            CsvImportEngine.makePlan(CsvImportEngine.Input("statement.pdf", locked, emptySet(), emptyList()))
        }
        val open = CsvImportEngine.makePlan(CsvImportEngine.Input("statement.pdf", extrato("15/07 MERCADO FAKE -12,50"), emptySet(), emptyList()))
        assertEquals(1, open.rows.size)
        // A PDF plan has nothing to map again.
        assertTrue(open === CsvImportEngine.replan(CsvImportEngine.Input("statement.pdf", ByteArray(0), emptySet(), emptyList()), open.schema, open))
    }

    @Test fun thePasswordIsNotInThePlan() {
        val secret = "s3gredo-fake"
        val locked = SyntheticPdf.build(listOf(SyntheticPdf.lines("Conta: 1234-5", "15/07 MERCADO FAKE -12,50")), userPassword = secret)
        assertThrows(ImportError.PdfPasswordWrong::class.java) { plan(locked, password = "outra-fake") }
        val plan = plan(locked, password = secret)
        assertEquals(1, plan.rows.size)
        assertFalse(plan.toString().contains(secret))
        assertFalse(plan.rows.any { row -> row.rawCells.any { it.contains(secret) } })
    }

    @Test fun aPdfWithNoTransactionsSaysSo() {
        assertThrows(ImportError.PdfNoTransactions::class.java) { plan(SyntheticPdf.build(listOf(SyntheticPdf.lines("Banco Fake", "Nada aqui")))) }
    }
}

private object DeterministicIdentityCheck {
    fun v5(name: String) = com.arthurrios.finova.domain.importer.DeterministicIdentity.v5(name)
}
