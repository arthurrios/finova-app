package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** B8: a failed apply removes what it wrote, so Apply again cannot double rows. */
class ImportApplyLoopTest {
    private fun rows(count: Int) = (1..count).map { i ->
        val day = LocalDate.of(2026, 7, 1 + i % 28)
        ImportableRow(
            Transaction(title = "Loja Fake $i", category = TransactionCategory.Miscellaneous, type = TransactionType.Expense, amount = 100L * i, date = day, budgetMonth = YearMonth.from(day)),
            fingerprint = "fp$i", sourceLine = i,
        )
    }

    /** A fake ledger: a chunk can be told to fail once. */
    private class Ledger(var failOnChunk: Int? = null) {
        val written = mutableListOf<String>()
        private val batch = mutableListOf<String>()
        private var chunk = 0
        suspend fun write(rows: List<ImportableRow>) {
            chunk++
            if (chunk == failOnChunk) { failOnChunk = null; throw IllegalStateException("disk full (fake)") }
            written += rows.map { it.fingerprint }; batch += rows.map { it.fingerprint }
        }
        suspend fun undo() { written.removeAll(batch.toSet()); batch.clear() }
        fun newBatch() { chunk = 0; batch.clear() }
    }

    @Test fun b8_failureInChunkTwoUndoesChunkOneAndARetryHasNoDoubles() = runBlocking {
        val ledger = Ledger(failOnChunk = 2)
        val input = rows(250)
        var failure: ImportApplyLoop.Failed? = null
        try {
            ImportApplyLoop.run(input, 100, ledger::write, ledger::undo)
        } catch (e: ImportApplyLoop.Failed) {
            failure = e
        }
        assertEquals(100, failure!!.inserted)
        assertTrue(failure.undone)
        assertTrue("rows written before the failure are removed", ledger.written.isEmpty())

        ledger.newBatch()
        assertEquals(250, ImportApplyLoop.run(input, 100, ledger::write, ledger::undo))
        assertEquals(250, ledger.written.size)
        assertEquals(250, ledger.written.toSet().size)
    }

    @Test fun b8_anUndoThatAlsoFailsIsReported() = runBlocking {
        var failure: ImportApplyLoop.Failed? = null
        try {
            ImportApplyLoop.run(rows(150), 100, { chunk -> if (chunk.first().sourceLine > 100) error("fake") }, { error("undo fake") })
        } catch (e: ImportApplyLoop.Failed) {
            failure = e
        }
        assertFalse(failure!!.undone)
        assertEquals(100, failure.inserted)
    }

    @Test fun b8_failedBatchesCanStillBeUndone() {
        assertTrue(ImportBatchStatus.Failed.isRollbackable)
    }
}
