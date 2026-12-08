package com.arthurrios.finova.domain.importer.pdf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

/** Spec steps 1-2, test 4: the header reader and the line parser on synthetic lines. All values made up. */
class StatementLineParserTest {
    private val today = LocalDate.of(2026, 8, 3)

    /** A line from words laid left to right: 5 pt per character, 4 pt between words. */
    private fun line(text: String, y: Double, x: Double = 40.0, page: Int = 0, height: Double = 8.0): StatementLine {
        var cursor = x
        val words = text.split(" ").filter { it.isNotEmpty() }.map { word ->
            PdfWord(word, cursor, y, word.length * 5.0, height).also { cursor += word.length * 5.0 + 4 }
        }
        return StatementLine(page, y, words)
    }

    private fun lines(vararg texts: String) = texts.mapIndexed { i, text -> line(text, 60.0 + i * 14) }

    private val extrato = StatementDocumentInfo(kind = StatementKind.Extrato, bank = "unknown", periodEnd = LocalDate.of(2026, 7, 31))

    @Test fun datedRowsWithSignedAmountsAndABalance() {
        val result = StatementLineParser.parse(
            lines(
                "Banco Fake extrato",
                "Saldo anterior 100,00",
                "15/07 MERCADO FAKE -12,50 87,50",
                "16/07/2026 SALARIO FAKE +3.000,00",
                "17/07 TARIFA FAKE 5,00 D",
                "18/07 DEVOLUCAO FAKE R$ 7,25",
            ),
            extrato, today,
        )
        assertEquals(listOf(-1250L, 300000L, -500L, 725L), result.rows.map { it.signedCents })
        assertEquals(listOf("MERCADO FAKE", "SALARIO FAKE", "TARIFA FAKE", "DEVOLUCAO FAKE"), result.rows.map { it.description })
        assertEquals(8750L, result.rows[0].balanceCents)
        assertNull(result.rows[1].balanceCents)
        assertEquals(LocalDate.of(2026, 7, 15), result.rows[0].date)
        // The header part ("Saldo anterior 100,00") is neither a row nor unread.
        assertTrue(result.unreadLines.isEmpty())
    }

    @Test fun nubankDayHeadersSectionsAndUndatedRows() {
        val result = StatementLineParser.parse(
            lines(
                "Saldo inicial 500,00",
                "15 JUL 2026 Total de entradas + 1.000,00",
                "Transferência recebida Pessoa Fake 1.000,00",
                "Total de saídas - 60,00",
                "Compra no débito Padaria Fake 50,00",
                "Rendimento líquido Fake 10,00",
                "Saldo do dia 1.440,00",
                "16 JUL 2026 Total de saídas - 20,00",
                "Pix enviado Loja Fake 20,00",
            ),
            extrato, today,
        )
        assertEquals(listOf(100000L, -5000L, -1000L, -2000L), result.rows.map { it.signedCents })
        assertEquals(
            listOf(LocalDate.of(2026, 7, 15), LocalDate.of(2026, 7, 15), LocalDate.of(2026, 7, 15), LocalDate.of(2026, 7, 16)),
            result.rows.map { it.date },
        )
        // "rendimento" is real money: a row, not a skip.
        assertEquals("Rendimento líquido Fake", result.rows[2].description)
        assertTrue(result.unreadLines.isEmpty())
    }

    @Test fun aContinuationLineJoinsTheRowAbove() {
        val rows = listOf(
            line("18/07 PIX ENVIADO 20,00", 60.0),
            // Under the description (which starts after "18/07 ": 40 + 25 + 4).
            line("PESSOA FAKE LTDA", 70.0, x = 69.0),
            line("19/07 TED FAKE 30,00", 90.0),
            // Too far below, and not under the description: ignored.
            line("NOTA DE RODAPE", 200.0, x = 69.0),
            line("OUTRA COLUNA", 104.0, x = 300.0),
        )
        val result = StatementLineParser.parse(rows, extrato, today)
        assertEquals(listOf("PIX ENVIADO PESSOA FAKE LTDA", "TED FAKE"), result.rows.map { it.description })
        assertEquals("18/07 PIX ENVIADO 20,00 PESSOA FAKE LTDA", result.rows[0].raw)
    }

    @Test fun skipLinesAreNeitherRowsNorUnread() {
        val result = StatementLineParser.parse(
            lines(
                "15/07 MERCADO FAKE -12,50",
                "Saldo do dia 87,50",
                "Subtotal 12,50",
                "Continua na próxima página 1,00",
                "Pagamento mínimo 30,00",
                "Limite disponível 900,00",
                "linha estranha 4,00",
            ),
            extrato, today,
        )
        assertEquals(2, result.rows.size)
        assertTrue(result.unreadLines.isEmpty())
    }

    @Test fun aFaturaRollsTheYearBackAndKeepsUndatedAmountsUnread() {
        val fatura = StatementDocumentInfo(kind = StatementKind.Fatura, bank = "unknown", dueDate = LocalDate.of(2027, 1, 10))
        val result = StatementLineParser.parse(
            lines(
                "Fatura fake vencimento 10/01/2027",
                "Total a pagar 89,90",
                "28 DEZ •••• 1234 Loja Fake 99,90",
                "Lançamentos no cartão final 1234 89,90",
                "05 JAN Estorno Loja Fake 10,00",
                "06 JAN Pagamento recebido 500,00",
            ),
            fatura, today,
        )
        assertEquals(listOf(LocalDate.of(2026, 12, 28), LocalDate.of(2027, 1, 5), LocalDate.of(2027, 1, 6)), result.rows.map { it.date })
        // As the user sees it: a charge is money out, a credit money in.
        assertEquals(listOf(-9990L, 1000L, 50000L), result.rows.map { it.signedCents })
        assertEquals("Loja Fake", result.rows[0].description)
        assertEquals(listOf("Lançamentos no cartão final 1234 89,90"), result.unreadLines)
    }

    @Test fun theHeaderReaderFindsKindBankPeriodAndTotals() {
        val info = StatementHeaderReader.read(
            lines(
                "Nubank",
                "Extrato Conta: 9876-5",
                "01 DE JULHO DE 2026 a 31 DE JULHO DE 2026",
                "Saldo inicial R$ 500,00",
                "Total de entradas + 1.000,00",
                "Total de saídas - 60,00",
                "Saldo final do período R$ 1.440,00",
                "15 JUL 2026 Total de entradas + 1.000,00",
            ),
        )
        assertEquals(StatementKind.Extrato, info.kind)
        assertEquals("nubank", info.bank)
        assertEquals("8765", info.accountLast4)
        assertEquals(LocalDate.of(2026, 7, 1), info.periodStart)
        assertEquals(LocalDate.of(2026, 7, 31), info.periodEnd)
        assertEquals(50000L, info.openingBalanceCents)
        assertEquals(144000L, info.closingBalanceCents)
        assertEquals(100000L, info.totalInCents)
        assertEquals(6000L, info.totalOutCents)

        val fatura = StatementHeaderReader.read(
            lines("Banco Inter", "Fatura do cartão •••• 4321", "Data de vencimento: 10 JAN 2027", "Total a pagar R$ 1.234,56", "28 DEZ Loja Fake 99,90"),
        )
        assertEquals(StatementKind.Fatura, fatura.kind)
        assertEquals("inter", fatura.bank)
        assertEquals("4321", fatura.accountLast4)
        assertEquals(LocalDate.of(2027, 1, 10), fatura.dueDate)
        assertEquals(123456L, fatura.totalDueCents)
    }

    /** Revision 3: a sign word far left of the number ends the description; it is not a minus. */
    @Test fun aHyphenEndingTheDescriptionIsNotAMinus() {
        val words = listOf(
            PdfWord("15/07", 40.0, 60.0, 25.0, 8.0),
            PdfWord("EMPRESA", 69.0, 60.0, 35.0, 8.0),
            PdfWord("FAKE", 108.0, 60.0, 20.0, 8.0),
            PdfWord("LTDA.", 132.0, 60.0, 25.0, 8.0),
            PdfWord("-", 161.0, 60.0, 4.0, 8.0),
            PdfWord("1.000,00", 400.0, 60.0, 40.0, 8.0),
        )
        val result = StatementLineParser.parse(listOf(StatementLine(0, 60.0, words)), extrato, today)
        assertEquals(listOf(100000L), result.rows.map { it.signedCents })
        assertEquals("EMPRESA FAKE LTDA. -", result.rows[0].description)
    }

    /** Revision 3: a total line with two amounts is a table; "fatura anterior" is read. */
    @Test fun aTotalLineNeedsExactlyOneAmount() {
        val info = StatementHeaderReader.read(
            lines(
                "Fatura fake vencimento 10/01/2027",
                "Total a pagar 100,00 1.100,00",
                "Total a pagar R$ 1.234,56",
                "Fatura anterior 900,00",
                "28 DEZ Loja Fake 99,90",
            ),
        )
        assertEquals(123456L, info.totalDueCents)
        assertEquals(90000L, info.previousDueCents)
    }
}
