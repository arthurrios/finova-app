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

    // ---- Installments on the review screen ----

    /** A fatura "3/10" charge gets the note; an extrato row with a marker does not. */
    @Test fun installmentNoteOnlyForAFaturaCharge() {
        val row = plan.rows.first { (it.parsed?.signedCents ?: 0) < 0 }
        val parsed = row.parsed!!
        val marked = row.copy(parsed = parsed.copy(title = parsed.title.copy(installmentHint = 3 to 10)))
        val extrato = ImportUiState(plan = plan.copy(rows = listOf(marked)))
        assertEquals(null, extrato.installment(marked))
        val fatura = ImportUiState(plan = plan.copy(rows = listOf(marked), document = com.arthurrios.finova.domain.importer.pdf.StatementDocumentInfo(kind = com.arthurrios.finova.domain.importer.pdf.StatementKind.Fatura)))
        assertEquals(3 to 10, fatura.installment(marked))
        val income = fatura.copy(overrides = ImportOverrides().update(marked.fingerprint) { it.copy(type = TransactionType.Income) })
        assertEquals("money in is never an installment", null, income.installment(marked))
        val skipped = fatura.copy(overrides = ImportOverrides().update(marked.fingerprint) { it.copy(isIncluded = false) })
        assertEquals("a skipped row writes nothing, so it has no note", null, skipped.installment(marked))
        val duplicate = fatura.copy(plan = fatura.plan!!.copy(rows = listOf(marked.copy(disposition = com.arthurrios.finova.domain.importer.Disposition.DuplicateExact(1L)))))
        assertEquals("a duplicate is not added, so it has no note", null, duplicate.installment(marked.copy(disposition = com.arthurrios.finova.domain.importer.Disposition.DuplicateExact(1L))))
    }

    // ---- Sign question ----

    /** No balance column: the sign is unproven and every row asks "money in or out?" until answered. */
    @Test fun answeringTheSignQuestionClearsItFromEveryRow() {
        val unproven = CsvImportEngine.makePlan(
            CsvImportEngine.Input(
                "fatura.csv",
                "Data;Descrição;Valor\n02/11/2026;PADARIA FAKE;-18,50\n05/11/2026;LOJA FAKE;-120,00\n20/11/2026;ESTORNO FAKE;35,00\n"
                    .toByteArray(Charsets.UTF_8),
                emptySet(), emptyList(),
            ),
        )
        val state = ImportUiState(plan = unproven)
        assertTrue(state.needsSignDecision)
        val first = unproven.undecidedRows.first()
        assertTrue(state.isUndecided(first))
        var overrides = ImportOverrides()
        for (row in unproven.undecidedRows) overrides = overrides.update(row.fingerprint) { it.copy(type = state.type(row), isIncluded = true) }
        val answered = state.copy(overrides = overrides)
        assertFalse(answered.needsSignDecision)
        assertFalse(answered.isUndecided(first))
    }
}
