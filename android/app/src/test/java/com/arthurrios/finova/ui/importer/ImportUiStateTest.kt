package com.arthurrios.finova.ui.importer

import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.DateFieldParser
import com.arthurrios.finova.domain.importer.ImportOverrides
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Step 0 UI decisions on the import state, without Compose. All data fake. */
class ImportUiStateTest {
    private lateinit var originalYear: () -> Int

    @Before fun pinYear() {
        originalYear = DateFieldParser.currentYear
        DateFieldParser.currentYear = { 2026 }
    }

    @After fun restoreYear() {
        DateFieldParser.currentYear = originalYear
    }

    private val plan = CsvImportEngine.makePlan(
        CsvImportEngine.Input(
            "extrato.csv",
            "Data;Descrição;Valor;Saldo\n13/07/2026;MERCADO FAKE;-10,00;990,00\n14/07/2026;SALARIO FAKE;500,00;1.490,00\n15/07/2026;LOJA FAKE;-30,00;1.460,00\n"
                .toByteArray(Charsets.UTF_8),
            emptySet(), emptyList(),
        ),
    )

    // ---- B14 ----

    @Test fun b14_aRestoredScreenWithNoPlanGoesBackToHistory() {
        assertTrue(ImportUiState().hasNothingToShow)
        assertFalse(ImportUiState(plan = plan).hasNothingToShow)
        assertFalse(ImportUiState(applying = 3 to 10).hasNothingToShow)
    }

    // ---- B21 ----

    @Test fun b21_reviewRowShowsTheChosenType() {
        val expense = plan.rows.first { (it.parsed?.signedCents ?: 0) < 0 }
        val state = ImportUiState(plan = plan)
        assertEquals(TransactionType.Expense, state.type(expense))
        val flipped = state.copy(overrides = ImportOverrides().update(expense.fingerprint) { it.copy(type = TransactionType.Income) })
        assertEquals(TransactionType.Income, flipped.type(expense))
        // The written row and the shown row agree.
        assertEquals(TransactionType.Income, flipped.resolved!!.rows.first { it.fingerprint == expense.fingerprint }.transaction.type)
    }
}
