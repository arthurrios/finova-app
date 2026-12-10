package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import java.time.LocalDate

/**
 * Where an import is in its life. Port of ImportBatchStatus. `Applying` and `RollingBack` are saved
 * BEFORE any row is written and cleared AFTER the last, so a batch found in either at the next visit
 * was cut short and is settled by recounting. (iOS also has the sync-only `rollbackDeferred`.)
 */
enum class ImportBatchStatus(val key: String) {
    Preparing("preparing"),
    Applying("applying"),
    Applied("applied"),
    RollingBack("rollingBack"),
    RolledBack("rolledBack"),
    Failed("failed");

    val isRollbackable: Boolean get() = this == Applied || this == Failed

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key } ?: Failed
    }
}

/** One import, as a reversible unit. Kept on this phone only. Port of ImportBatch.swift. */
data class ImportBatch(
    val uuid: String,
    val createdAt: Long,
    val appliedAt: Long? = null,
    val finishedAt: Long? = null,
    val rolledBackAt: Long? = null,
    val sourceFilename: String,
    /** SHA-256 of the bytes: "you already imported this file" is the cheapest guard against the commonest mistake. */
    val fileHash: String,
    val fileByteCount: Int,
    /** How the file was read, for history. Display data, never queried. */
    val columnMapping: String,
    val rowsInFile: Int,
    val rowsSelected: Int,
    val rowsInserted: Int = 0,
    val rowsSkipped: Int,
    val rowsFailed: Int,
    /** What an undo actually removed: rows edited after the import are kept. */
    val rowsRemoved: Int = 0,
    /** Signed total in cents, so the history list needs no join. */
    val amountTotal: Long,
    val dateMin: LocalDate?,
    val dateMax: LocalDate?,
    val status: ImportBatchStatus,
    val notes: String? = null,
    /**
     * How many of the file's rows this import added: plain rows, plus each "n/m" installment row
     * that created or joined a series. Counted at apply. [rowsInserted] counts the rows written
     * that the user sees (a series' hidden parent is left out), one per month of a new series, so
     * it reads higher. A row
     * matched to an installment already in the app adds nothing.
     */
    val rowsAdded: Int = 0,
) {
    fun withNote(note: String) = copy(notes = if (notes.isNullOrEmpty()) note else "$notes\n$note")

    /**
     * The number to show the user. Batches from before [rowsAdded] existed (and batches recovered
     * after a crash, which only know the live rows) store 0 there and fall back to an estimate:
     * never more than the rows chosen, never more than the rows written.
     */
    val rowsAddedFromFile: Int get() = if (rowsAdded > 0) rowsAdded else minOf(rowsSelected, rowsInserted)
}

/** What an undo did. */
data class ImportRollbackReport(
    val removed: Int = 0,
    /** Gone before the undo ran: deleted by hand, or a second undo. */
    val alreadyGone: Int = 0,
    /** Edited after the import, so kept: a later edit is newer intent than the import that made the row. */
    val editedKept: Int = 0,
    /** Matched rows put back to how they were before this import matched them. */
    val restored: Int = 0,
    /**
     * Not undone: a later import still in force matched or joined rows this one created. Undo goes
     * newest first. Nothing changed.
     */
    val blockedBy: String? = null,
    val blockedByFilename: String? = null,
)

object ImportRollback {
    /** The row as it was written, to tell later whether the user changed it. */
    fun snapshot(row: Transaction): String =
        legacySnapshot(row) + "|" + listOf(row.isRecurring, row.hasInstallments, row.parentTransactionId).joinToString("|")

    /**
     * The snapshot before the series fields joined it. A row turned into a recurring or installment
     * series after import must count as edited, or undo deletes it.
     */
    private fun legacySnapshot(row: Transaction): String =
        listOf(row.title, row.category.key, row.type.key, row.amount, row.date, row.budgetMonth, row.creditCardId).joinToString("|")

    /** Whether [row] is still as it was written. Batches written before the series fields still read. */
    fun isUnchanged(row: Transaction, snapshot: String): Boolean {
        if (snapshot(row) == snapshot) return true
        val legacy = snapshot.split('|').size == 7
        return legacy && legacySnapshot(row) == snapshot && !row.isRecurring && !row.hasInstallments && row.parentTransactionId == null
    }

    /**
     * Which of a batch's rows an undo removes. iOS compares the row's `updated_at` against the import
     * time; Android rows carry no edit stamp, so the row is compared with how it was written.
     *
     * @param written transaction id to snapshot, as recorded at import time.
     * @param current the rows still in the ledger, by id.
     */
    fun plan(written: Map<Long, String>, current: Map<Long, Transaction>): Pair<List<Long>, ImportRollbackReport> {
        val doomed = mutableListOf<Long>()
        var gone = 0
        var edited = 0
        for ((id, snapshot) in written) {
            val row = current[id]
            when {
                row == null -> gone++
                isUnchanged(row, snapshot) -> doomed += id
                else -> edited++
            }
        }
        return doomed to ImportRollbackReport(removed = doomed.size, alreadyGone = gone, editedKept = edited)
    }
}

/**
 * The write loop of an apply, free of the database so it can be tested. Rows go in [chunkSize]
 * chunks (each chunk with its batch membership, atomically, by [write]). When a chunk fails, the
 * chunks already written are removed by [undo] (the ordinary undo path) BEFORE the error goes on:
 * otherwise Apply, which stays on, would write them a second time.
 */
object ImportApplyLoop {
    class Failed(val inserted: Int, val undone: Boolean, override val cause: Throwable) : Exception(cause.message, cause)

    suspend fun <T> run(
        rows: List<T>,
        chunkSize: Int,
        write: suspend (List<T>) -> Unit,
        undo: suspend () -> Unit,
        progress: (done: Int, total: Int) -> Unit = { _, _ -> },
    ): Int {
        var inserted = 0
        try {
            for (chunk in rows.chunked(chunkSize)) {
                write(chunk)
                inserted += chunk.size
                progress(inserted, rows.size)
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            val undone = inserted == 0 || runCatching { undo() }.isSuccess
            throw Failed(inserted, undone, e)
        }
        return inserted
    }
}
