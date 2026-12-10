package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.pdf.SyntheticPdf.Run
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate

/**
 * Bank detection and the C6, Caixa and Banco do Brasil extrato layouts (2026-12-09). The PDFs are
 * built in code with the banks' public layout (column headers, sign columns, customer-service
 * numbers) and made-up names and values. No bank PDF is in the repository.
 */
class BankDetectionTest {
    private val today = LocalDate.of(2026, 12, 9)

    private fun plan(data: ByteArray, bankChoice: String? = null): ImportPlan =
        PdfImportEngine.makePlan(CsvImportEngine.Input("statement.pdf", data, emptySet(), emptyList(), bankChoice = bankChoice), null, today)

    private fun rows(plan: ImportPlan) = plan.pdfParse!!.statementRows

    /** C6: a period line with amounts, a month heading, a two-line column header, two date columns and a type column. */
    private fun c6() = SyntheticPdf.build(
        listOf(
            listOf(
                Run(400f, 50f, "Extrato da conta"),
                Run(400f, 62f, "Agência: 1 • Conta: 12345678"),
                Run(42f, 116f, "Período do extrato"),
                Run(42f, 128f, "09/11/2026 a 09/12/2026"), Run(300f, 128f, "R$ 1.000,00"), Run(450f, 128f, "R$ 500,00"),
                Run(36f, 158f, "Novembro 2026 ( 09/11/2026 - 30/11/2026 ) Entradas: R$ 150,00 • Saídas: R$ 21,11"),
                Run(36f, 182f, "Data"), Run(110f, 182f, "Data"),
                Run(36f, 192f, "da transação"), Run(110f, 192f, "contábil"), Run(190f, 192f, "Tipo"),
                Run(280f, 192f, "Descrição"), Run(520f, 192f, "Valor"),
                Run(36f, 212f, "22/11"), Run(110f, 212f, "23/11"), Run(190f, 212f, "Outros gastos"),
                Run(280f, 212f, "SEGURO FAKE"), Run(500f, 212f, "-R$ 13,22"),
                Run(36f, 230f, "Saldo do dia 23/11/26"), Run(500f, 230f, "R$ 486,78"),
                Run(36f, 250f, "26/11"), Run(110f, 250f, "26/11"), Run(190f, 250f, "Entrada PIX"),
                Run(280f, 250f, "Pix recebido de FULANO FAKE"), Run(500f, 250f, "R$ 150,00"),
                Run(36f, 270f, "02/12"), Run(110f, 270f, "01/12"), Run(190f, 270f, "Outros gastos"),
                Run(280f, 270f, "IOF FAKE"), Run(500f, 270f, "-R$ 7,89"),
                Run(30f, 740f, "No app do C6 Bank"), Run(200f, 740f, "0800 660 6060"),
            ),
        ),
    )

    @Test fun c6IsDetectedAndOnlyItsRowsAreRead() {
        val plan = plan(c6())
        assertEquals("c6", plan.document?.bank)
        val read = rows(plan)
        assertEquals(listOf("SEGURO FAKE", "Pix recebido de FULANO FAKE", "IOF FAKE"), read.map { it.description })
        assertEquals(listOf(-1322L, 15000L, -789L), read.map { it.signedCents })
        assertEquals(listOf(LocalDate.of(2026, 11, 22), LocalDate.of(2026, 11, 26), LocalDate.of(2026, 12, 2)), read.map { it.date })
    }

    /** Caixa: D/C in their own column, a document number before the title, "SALDO DIA" lines, "Mês: Dezembro/2025". */
    private fun caixa() = SyntheticPdf.build(
        listOf(
            listOf(
                Run(32f, 55f, "Extrato por período"),
                Run(32f, 80f, "Cliente: FULANO FAKE"),
                Run(32f, 100f, "Conta: 1234 | 5678 | 000000001111-2"),
                Run(32f, 140f, "Mês: Dezembro/2025"),
                Run(32f, 160f, "Período: 1 - 31"),
                Run(30f, 213f, "Data Lig ."), Run(103f, 213f, "Nr. Doc."), Run(166f, 213f, "Histórico"),
                Run(430f, 213f, "Valor"), Run(505f, 213f, "Saldo"),
                Run(30f, 233f, "01/12/2025"), Run(103f, 233f, "100001"), Run(166f, 233f, "TARIFA FAKE"),
                Run(439f, 233f, "11,70"), Run(480f, 233f, "D"), Run(505f, 233f, "457,33"), Run(560f, 233f, "D"),
                Run(30f, 253f, "01/12/2025"), Run(103f, 253f, "100002"), Run(166f, 253f, "SALDO DIA"),
                Run(439f, 253f, "4.114,41"), Run(480f, 253f, "C"), Run(505f, 253f, "457,33"), Run(560f, 253f, "D"),
                Run(30f, 273f, "10/12/2025"), Run(103f, 273f, "100003"), Run(166f, 273f, "PIX BANCO DO BRASIL FAKE"),
                Run(439f, 273f, "946,90"), Run(492f, 273f, "C"), Run(505f, 273f, "489,57"), Run(560f, 273f, "C"),
                Run(32f, 769f, "SAC CAIXA: 0800 726 0101"),
            ),
        ),
    )

    @Test fun caixaIsDetectedAndItsSignColumnRead() {
        val plan = plan(caixa())
        assertEquals("caixa", plan.document?.bank)
        assertEquals(LocalDate.of(2025, 12, 1), plan.document?.periodStart)
        assertEquals(LocalDate.of(2025, 12, 31), plan.document?.periodEnd)
        val read = rows(plan)
        assertEquals(listOf("TARIFA FAKE", "PIX BANCO DO BRASIL FAKE"), read.map { it.description })
        assertEquals(listOf(-1170L, 94690L), read.map { it.signedCents })
        assertEquals(listOf(-45733L, 48957L), read.map { it.balanceCents })
    }

    /** Banco do Brasil: (+)/(-) signs, a title above and a detail below the date line, the header on every page. */
    private fun bbPage(rows: List<Run>) = listOf(
        Run(30f, 40f, "Extrato de Conta Corrente", 8f),
        Run(30f, 52f, "Cliente: FULANO FAKE", 8f),
        Run(30f, 64f, "Período: 01 a 31/05/2023", 8f), Run(230f, 64f, "Agência: 0000-1   Conta: 11111-2", 8f),
        Run(30f, 110f, "Dia", 8f), Run(99f, 110f, "Lote", 8f), Run(148f, 110f, "Documento", 8f),
        Run(265f, 110f, "Histórico", 8f), Run(550f, 110f, "Valor", 8f),
    ) + rows

    private fun bb() = SyntheticPdf.build(
        listOf(
            bbPage(
                listOf(
                    Run(30f, 125f, "28/04/2023", 8f), Run(265f, 125f, "Saldo Anterior", 8f), Run(540f, 125f, "428,98", 8f), Run(566f, 125f, "(+)", 8f),
                    Run(265f, 139f, "Pix - Enviado", 8f),
                    Run(30f, 147f, "02/05/2023", 8f), Run(99f, 147f, "09689", 8f), Run(148f, 147f, "98812", 8f),
                    Run(531f, 147f, "556,87", 8f), Run(565f, 147f, "(-)", 8f),
                    Run(265f, 155f, "02/05 14:51 Fulano Fake", 8f),
                    Run(30f, 175f, "02/05/2023", 8f), Run(99f, 175f, "50766", 8f), Run(148f, 175f, "979926657", 8f),
                    Run(265f, 175f, "Cobrança de Juros", 8f), Run(540f, 175f, "71,22", 8f), Run(565f, 175f, "(-)", 8f),
                    Run(30f, 195f, "02/05/2023", 8f), Run(99f, 195f, "39523", 8f), Run(265f, 195f, "Saldo do dia", 8f),
                    Run(531f, 195f, "199,11", 8f), Run(565f, 195f, "(-)", 8f),
                ),
            ),
            bbPage(
                listOf(
                    Run(265f, 125f, "Pagamento de Boleto", 8f),
                    Run(30f, 133f, "16/05/2023", 8f), Run(99f, 133f, "09689", 8f), Run(148f, 133f, "18820", 8f),
                    Run(265f, 133f, "BANCO C6 S.A.", 8f), Run(540f, 133f, "21,06", 8f), Run(565f, 133f, "(-)", 8f),
                    Run(30f, 155f, "17/05/2023", 8f), Run(99f, 155f, "65287", 8f), Run(148f, 155f, "5669521", 8f),
                    Run(265f, 155f, "ITAU UNIBANCO FAKE", 8f), Run(531f, 155f, "4.660,80", 8f), Run(565f, 155f, "(+)", 8f),
                    Run(30f, 175f, "31/05/2023", 8f), Run(265f, 175f, "S A L D O", 8f), Run(540f, 175f, "0,01", 8f), Run(565f, 175f, "(+)", 8f),
                    Run(30f, 210f, "Aplicações Financeiras", 8f),
                    Run(30f, 222f, "Fundo Fake", 8f), Run(531f, 222f, "71.587,71", 8f),
                ),
            ),
        ),
    )

    @Test fun bancoDoBrasilIsDetectedFromItsLayoutNotFromRowText() {
        val plan = plan(bb())
        // The rows name C6 and Itaú; only the frame counts.
        assertEquals("bb", plan.document?.bank)
        assertEquals(LocalDate.of(2023, 5, 1), plan.document?.periodStart)
        assertEquals(LocalDate.of(2023, 5, 31), plan.document?.periodEnd)
        val read = rows(plan)
        assertEquals(
            listOf("Pix - Enviado 02/05 14:51 Fulano Fake", "Cobrança de Juros", "Pagamento de Boleto BANCO C6 S.A.", "ITAU UNIBANCO FAKE"),
            read.map { it.description },
        )
        assertEquals(listOf(-55687L, -7122L, -2106L, 466080L), read.map { it.signedCents })
        assertEquals(LocalDate.of(2023, 5, 2), read[0].date)
    }

    @Test fun aBankNamedOnlyInTheRowsIsNotTheStatementsBank() {
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("Extrato fake", "Periodo 01/07/2026 a 31/07/2026", "15/07 PIX NUBANK FAKE -12,50", "16/07 BOLETO BRADESCO FAKE -9,90")))
        assertEquals(StatementBank.UNKNOWN, plan(data).document?.bank)
        assertNull(StatementBank.named(StatementBank.UNKNOWN))
    }

    @Test fun aPageNumberIsNotARow() {
        // "1/1" reads as a date; the footer after it still counts as the frame.
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("Extrato fake", "Periodo 01/07/2026 a 31/07/2026", "15/07 MERCADO FAKE -12,50", "1/1 Banco Santander fake")))
        assertEquals("santander", plan(data).document?.bank)
    }

    @Test fun thePickedBankWinsAndMovesTheFingerprints() {
        val detected = plan(c6())
        val picked = plan(c6(), bankChoice = "caixa")
        assertEquals("caixa", picked.document?.bank)
        assertEquals("c6", picked.pdfParse?.info?.bank)
        assertEquals(detected.rows.size, picked.rows.size)
        assertFalse(detected.rows.zip(picked.rows).any { (a, b) -> a.fingerprint == b.fingerprint })
        // Back to the detected bank: the same fingerprints as before.
        val back = PdfImportEngine.plan(picked.pdfParse!!, CsvImportEngine.Input("statement.pdf", ByteArray(0), emptySet(), emptyList(), bankChoice = "c6"))
        assertEquals(detected.rows.map { it.fingerprint }, back.rows.map { it.fingerprint })
        assertNotEquals(detected.rows.first().fingerprint, picked.rows.first().fingerprint)
    }

    @Test fun theReviewScreenLeadsWithTheBankRow() {
        // A PDF's review starts on the "Arquivo" step, which holds the bank row.
        val state = com.arthurrios.finova.ui.importer.ImportUiState(plan = plan(c6())).let { it.copy(step = it.steps.first()) }
        assertEquals(com.arthurrios.finova.ui.importer.ReviewStep.Bank, state.step)
        assertEquals(com.arthurrios.finova.ui.importer.ReviewSection.Bank, state.sections.first().kind)
        assertEquals("C6 Bank", state.bank?.name)
        val unknown = com.arthurrios.finova.ui.importer.ImportUiState(plan = plan(c6(), bankChoice = StatementBank.UNKNOWN), bankChoice = StatementBank.UNKNOWN, step = com.arthurrios.finova.ui.importer.ReviewStep.Bank)
        assertNull(unknown.bank)
        assertEquals(com.arthurrios.finova.ui.importer.ReviewSection.Bank, unknown.sections.first().kind)
    }

    @Test fun signColumnsAreRead() {
        fun words(vararg texts: Pair<Double, String>) = texts.map { (x, t) -> PdfWord(t, x, 0.0, t.length * 5.0, 9.0) }
        assertEquals(-55687L, StatementText.trailingAmounts(words(0.0 to "556,87", 40.0 to "(-)")).single().cents)
        assertEquals(466080L, StatementText.trailingAmounts(words(0.0 to "4.660,80", 45.0 to "(+)")).single().cents)
        val caixa = StatementText.trailingAmounts(words(0.0 to "946,90", 50.0 to "C", 70.0 to "60.587,46", 120.0 to "C"))
        assertEquals(listOf(94690L, 6058746L), caixa.map { it.cents })
    }
}
