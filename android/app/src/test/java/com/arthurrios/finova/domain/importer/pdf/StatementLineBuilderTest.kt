package com.arthurrios.finova.domain.importer.pdf

import org.junit.Assert.assertEquals
import org.junit.Test

/** Spec test 3: words into lines; a repeated footer and "1 de 3" are dropped. Made-up values. */
class StatementLineBuilderTest {
    private fun page(index: Int, body: List<SyntheticPdf.Run>) = body +
        SyntheticPdf.Run(40f, 800f, "Banco Fake S.A. - rodape repetido 123") +
        SyntheticPdf.Run(500f, 815f, "${index + 1} de 3")

    @Test fun wordsBecomeLinesAndRepeatedFootersGo() {
        val data = SyntheticPdf.build(
            listOf(
                page(0, listOf(SyntheticPdf.Run(40f, 100f, "15/07 MERCADO FAKE"), SyntheticPdf.Run(400f, 101f, "-12,50"), SyntheticPdf.Run(40f, 120f, "16/07 PADARIA FAKE -3,00"))),
                page(1, listOf(SyntheticPdf.Run(40f, 100f, "17/07 LOJA FAKE 9,99"))),
                page(2, listOf(SyntheticPdf.Run(40f, 100f, "18/07 BANCA FAKE 1,00"))),
            ),
        )
        val lines = StatementLineBuilder.build(PdfTextExtractor.extract(data))
        assertEquals(
            listOf("15/07 MERCADO FAKE -12,50", "16/07 PADARIA FAKE -3,00", "17/07 LOJA FAKE 9,99", "18/07 BANCA FAKE 1,00"),
            lines.map { it.text },
        )
        assertEquals(listOf(0, 0, 1, 2), lines.map { it.page })
        assertEquals(40.0, lines[0].x, 1.0)
    }

    @Test fun aFooterOnOnePageOnlyStays() {
        val data = SyntheticPdf.build(listOf(listOf(SyntheticPdf.Run(40f, 100f, "15/07 MERCADO FAKE -12,50"), SyntheticPdf.Run(40f, 800f, "Nota de rodape fake"))))
        assertEquals(2, StatementLineBuilder.build(PdfTextExtractor.extract(data)).size)
    }
}
