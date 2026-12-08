package com.arthurrios.finova.domain.importer

import org.junit.After
import org.junit.Assert.assertEquals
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
}
