package com.arthurrios.finova.domain.importer

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Step 0 (docs/pdf-import-plan.md §9): the workbook reader bugs. All data fake. */
class Step0WorkbookTest {
    private lateinit var originalYear: () -> Int

    @Before fun pinYear() {
        originalYear = DateFieldParser.currentYear
        DateFieldParser.currentYear = { 2026 }
    }

    @After fun restoreYear() {
        DateFieldParser.currentYear = originalYear
    }

    private fun plan(data: ByteArray, filename: String = "extrato.xlsx"): ImportPlan =
        CsvImportEngine.makePlan(CsvImportEngine.Input(filename = filename, data = data, alreadyImported = emptySet(), existing = emptyList()))

    // ---- B16 ----

    /** 46218 is 15/07/2026. Midnight, a timed value, and one that would round to 24:00 all read as the day. */
    @Test fun b16_workbookDateCellsRenderDateOnly() {
        val rows = XlsxReader.read(
            Xlsx.build(
                listOf(
                    listOf(t("Data"), t("Descrição"), t("Valor")),
                    listOf(Cell.Serial(46218.0), t("MERCADO FAKE"), n(-10.0)),
                    listOf(Cell.Serial(46219.5), t("PADARIA FAKE"), n(-20.0)),
                    listOf(Cell.Serial(46220.99999), t("LOJA FAKE"), n(-30.0)),
                ),
            ),
        )
        assertEquals(listOf("15/07/2026", "16/07/2026", "17/07/2026"), rows.drop(1).map { it.cells[0] })

        val xls = Biff8().bof().xfs().number(0, 0, 46219.5, xf = 1).number(1, 0, 46218.0, xf = 1).eof().bytes()
        assertEquals(listOf("16/07/2026", "15/07/2026"), Biff.rows(xls).map { it.cells[0] })
    }

    // ---- B15 ----

    /** Sheet 2's cells never land on sheet 1, and a one-row cover sheet is passed over. */
    @Test fun b15_xlsReadsOnlyTheFirstSheetWithData() {
        val stream = Biff8().bof().xfs().eof() // workbook globals
            .bof().label(0, 0, "Capa").eof() // a cover sheet
            .bof().label(0, 0, "Data").label(0, 1, "Valor").label(1, 0, "15/07/2026").number(1, 1, -5.0).eof()
            .bof().label(0, 0, "OUTRA").label(5, 3, "X").label(6, 3, "Y").eof()
            .bytes()
        val rows = Biff.rows(stream)
        assertEquals(listOf(listOf("Data", "Valor"), listOf("15/07/2026", "-5")), rows.map { it.cells })
    }

    /** A description made by a formula keeps its text (the STRING record after FORMULA). */
    @Test fun b15_xlsFormulaTextResultIsRead() {
        val stream = Biff8().bof().xfs()
            .label(0, 0, "Data").label(0, 1, "Descrição").label(0, 2, "Valor")
            .label(1, 0, "15/07/2026").formulaText(1, 1, "MERCADO FAKE").number(1, 2, -12.5)
            .eof().bytes()
        assertEquals(listOf("15/07/2026", "MERCADO FAKE", "-12.5"), Biff.rows(stream)[1].cells)
    }

    // ---- B17 ----

    /** In the 1904 system serial 44756 is 15/07/2026 (1462 days fewer than the 1900 serial 46218). */
    @Test fun b17_the1904DateSystemIsRead() {
        val rows = XlsxReader.read(
            Xlsx.build(listOf(listOf(t("Data"), t("Valor")), listOf(Cell.Serial(44756.0), n(-1.0))), date1904 = true),
        )
        assertEquals("15/07/2026", rows[1].cells[0])

        val xls = Biff8().bof().dateMode1904().xfs().number(0, 0, 44756.0, xf = 1).number(1, 0, 1.0).eof().bytes()
        assertEquals("15/07/2026", Biff.rows(xls)[0].cells[0])
        // Without DATEMODE the same day is the 1900 serial.
        val plain = Biff8().bof().xfs().number(0, 0, 46218.0, xf = 1).number(1, 0, 1.0).eof().bytes()
        assertEquals("15/07/2026", Biff.rows(plain)[0].cells[0])
    }

    // ---- B2 ----

    /** Debit rows have no last cell; credit rows have four. Nothing vanishes and no sign flips. */
    @Test fun b2_raggedWorkbookRowsArePaddedNotDropped() {
        val data = Xlsx.build(
            listOf(
                listOf(t("Data"), t("Descrição"), t("Débito"), t("Crédito")),
                listOf(t("01/07/2026"), t("MERCADO FAKE"), n(10.0)),
                listOf(t("02/07/2026"), t("PADARIA FAKE"), n(20.0)),
                listOf(t("03/07/2026"), t("SALARIO FAKE"), null, n(500.0)),
                listOf(t("04/07/2026"), t("LOJA FAKE"), n(30.0)),
                listOf(t("05/07/2026"), t("FARMACIA FAKE"), n(40.0)),
                listOf(t("06/07/2026"), t("REEMBOLSO FAKE"), null, n(15.0)),
            ),
        )
        val result = plan(data)
        assertEquals(6, result.rows.size)
        assertTrue(result.failedRows.isEmpty())
        assertEquals(SignConvention.SeparateDebitCredit, result.schema.signConvention)
        assertEquals(listOf(-1_000L, -2_000L, 50_000L, -3_000L, -4_000L, 1_500L), result.rows.map { it.parsed?.signedCents })
    }

    // ---- B1 ----

    private fun statement(amounts: List<Cell>) = listOf(listOf(t("Data"), t("Descrição"), t("Valor"))) +
        amounts.mapIndexed { i, amount -> listOf(t("%02d/07/2026".format(i + 1)), t("LOJA FAKE ${i + 1}"), amount) }

    @Test fun b1_xlsxTextAmountsAreReadInTheBanksFormat() {
        val result = plan(Xlsx.build(statement(listOf(t("-120,50"), t("1.234,56"), t("-7,00")))))
        assertEquals(listOf(-12_050L, 123_456L, -700L), result.rows.map { it.parsed?.signedCents })
        assertEquals(NumberFormatSpec.PtBR, result.schema.numberFormat)
    }

    @Test fun b1_xlsxNumberAmountsStayEnUS() {
        val result = plan(Xlsx.build(statement(listOf(n(-50.5), n(-12.5), n(5000.0)))))
        assertEquals(listOf(-5_050L, -1_250L, 500_000L), result.rows.map { it.parsed?.signedCents })
        assertEquals(NumberFormatSpec.EnUS, result.schema.numberFormat)
    }

    @Test fun b1_xlsxMixedColumnRendersNumbersInTheTextFormat() {
        val result = plan(Xlsx.build(statement(listOf(t("-120,50"), n(-50.5), t("1.234,56"), n(80.0)))))
        assertEquals(listOf(-12_050L, -5_050L, 123_456L, 8_000L), result.rows.map { it.parsed?.signedCents })
    }

    @Test fun b1_xlsTextAndMixedAmounts() {
        fun xls(build: Biff8.() -> Unit): ByteArray {
            val b = Biff8().bof().xfs().label(0, 0, "Data").label(0, 1, "Descrição").label(0, 2, "Valor")
            b.build()
            return b.eof().bytes()
        }
        val text = xls {
            label(1, 0, "01/07/2026"); label(1, 1, "LOJA FAKE A"); label(1, 2, "-120,50")
            label(2, 0, "02/07/2026"); label(2, 1, "LOJA FAKE B"); label(2, 2, "1.234,56")
            label(3, 0, "03/07/2026"); label(3, 1, "LOJA FAKE C"); number(3, 2, -50.5)
        }
        val rows = Biff.rows(text)
        assertEquals(setOf(2), rows[3].numberCells)
        assertTrue(rows[1].numberCells.isEmpty())
        val result = CsvImportEngine.makePlan(CsvImportEngine.Input("extrato.xls", wrapInOle2(text), emptySet(), emptyList()))
        assertEquals(listOf(-12_050L, 123_456L, -5_050L), result.rows.map { it.parsed?.signedCents })
    }

    /** The XLS fixture's compound document with its Workbook stream swapped for [stream]. */
    private fun wrapInOle2(stream: ByteArray): ByteArray = Ole2Writer.single("Workbook", stream)
}
