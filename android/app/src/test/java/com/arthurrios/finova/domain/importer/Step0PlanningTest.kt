package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Step 0 (docs/pdf-import-plan.md §9): inference, planning and dedupe bugs. All data fake. */
class Step0PlanningTest {
    private lateinit var originalYear: () -> Int

    @Before fun pinYear() {
        originalYear = DateFieldParser.currentYear
        DateFieldParser.currentYear = { 2026 }
    }

    @After fun restoreYear() {
        DateFieldParser.currentYear = originalYear
    }

    private fun plan(text: String, existing: List<Transaction> = emptyList()): ImportPlan =
        CsvImportEngine.makePlan(CsvImportEngine.Input("extrato.csv", text.toByteArray(Charsets.UTF_8), emptySet(), existing))

    private fun ledger(id: Long, title: String, cents: Long, day: LocalDate) = Transaction(
        id = id, title = title, category = TransactionCategory.Miscellaneous,
        type = if (cents > 0) TransactionType.Income else TransactionType.Expense,
        amount = kotlin.math.abs(cents), date = day, budgetMonth = YearMonth.from(day),
    )

    // ---- B2 ----

    /** An unquoted `;` in a description makes a wider row: it is shown as failed, not dropped. */
    @Test fun b2_csvRowOfAnotherWidthIsAFailedRow() {
        val result = plan(
            """
            Data;Descrição;Valor
            01/07/2026;MERCADO FAKE;-10,00
            02/07/2026;PADARIA; FAKE;-20,00
            03/07/2026;LOJA FAKE;-30,00
            04/07/2026;FARMACIA FAKE;-40,00
            """.trimIndent(),
        )
        assertEquals(4, result.rows.size)
        val failed = result.failedRows.single()
        assertEquals(3, failed.id)
        assertEquals(Disposition.Failed(RowError.ShortRow(expected = 3, got = 4)), failed.disposition)
    }
}
