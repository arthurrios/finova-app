package com.arthurrios.finova.data.repo

import androidx.room.withTransaction
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.ImportBatchEntity
import com.arthurrios.finova.data.db.ImportBatchRowEntity
import com.arthurrios.finova.domain.importer.ImportApplyLoop
import com.arthurrios.finova.domain.importer.ImportBatch
import com.arthurrios.finova.domain.importer.ImportBatchStatus
import com.arthurrios.finova.domain.importer.ImportRollback
import com.arthurrios.finova.domain.importer.ImportRollbackReport
import com.arthurrios.finova.domain.importer.ImportableRow
import com.arthurrios.finova.domain.importer.FaturaApplyPlanner
import com.arthurrios.finova.domain.importer.FaturaInfo
import com.arthurrios.finova.domain.importer.ImportWrite
import com.arthurrios.finova.domain.importer.ImportWritePlan
import com.arthurrios.finova.domain.importer.MatchKind
import com.arthurrios.finova.domain.importer.MatchedBefore
import com.arthurrios.finova.domain.importer.MatchedRollback
import com.arthurrios.finova.domain.importer.MatchedRow
import com.arthurrios.finova.domain.importer.NewRow
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.data.db.ImportMatchedRowEntity
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import java.util.UUID

/**
 * Statement imports as reversible batches. Port of ImportApplyService, ImportRollbackService and
 * ImportBatchRepository, minus everything sync (Android has none): an undo is a plain local delete.
 */
class ImportRepository(private val db: FinovaDatabase, private val finance: FinanceRepository) {
    private val space get() = finance.space
    private val g get() = space.groupId
    private val dao = db.imports()

    class Request(
        val sourceFilename: String,
        val fileHash: String,
        val fileByteCount: Int,
        val columnMapping: String,
        val rowsInFile: Int,
        val rowsSkipped: Int,
        val rowsFailed: Int,
        val rows: List<ImportableRow>,
        /** Set for a PDF fatura: its rows go on the card's statement and parcelas become series. */
        val fatura: FaturaInfo? = null,
        /** Bill payments tied to a card: each marks that card's bill paid. Undo reopens it. */
        val billPayments: List<com.arthurrios.finova.domain.importer.ImportBillPayment> = emptyList(),
    )

    class TooManyRows(val count: Int, val limit: Int) : Exception()

    val history: Flow<List<ImportBatch>> = dao.observeHistory().map { rows -> rows.map { it.toModel() } }

    suspend fun appliedFingerprints(): Set<String> = dao.appliedFingerprints().toSet()

    /** The latest import of this exact file still in force, if any. */
    suspend fun priorImport(fileHash: String): ImportBatch? = dao.appliedWithHash(fileHash).firstOrNull()?.toModel()

    suspend fun liveCount(uuid: String): Int = dao.liveCount(uuid)

    /** What the user sees of a batch still in the ledger: hidden installment parents left out. */
    suspend fun visibleCount(uuid: String): Int = dao.visibleCount(uuid)

    /** Every card, deleted ones too: a fatura matches only live ones (plan §6.1). */
    suspend fun cards(): List<com.arthurrios.finova.domain.model.CreditCard> = db.creditCards().getAll(g).map { it.toModel() }

    /**
     * The fatura's statement S as it is now, and the rows on it, for the review screen (plan §6.2b).
     * Never creates S: null when it does not exist yet.
     */
    suspend fun faturaStatement(
        card: com.arthurrios.finova.domain.model.CreditCard,
        due: java.time.LocalDate,
    ): Pair<com.arthurrios.finova.domain.model.CreditCardStatement?, List<com.arthurrios.finova.domain.model.Transaction>> {
        val statement = com.arthurrios.finova.domain.importer.pdf.FaturaBillComparison.existingStatement(
            db.statements().getAll(g).map { it.toModel() }, card, due, finance.statementRule(),
        ) ?: return null to emptyList()
        return statement to db.transactions().getAll(g).map { it.toDomain() }.filter { it.statementId == statement.id }
    }

    /**
     * What [apply] will write: plain rows, or the card links, matches and new series for a fatura
     * and for rows the user put on a card.
     */
    suspend fun writePlan(request: Request): ImportWritePlan {
        if (request.fatura == null && request.rows.none { it.cardId != null }) return ImportWritePlan.plain(request.rows)
        return FaturaApplyPlanner.plan(
            rows = request.rows,
            info = request.fatura,
            cards = db.creditCards().getAll(g).map { it.toModel() },
            statements = db.statements().getAll(g).map { it.toModel() },
            ledger = db.transactions().getAll(g).map { it.toDomain() },
            owners = dao.liveRows().associate { it.transactionId to it.batchUuid },
            rule = finance.statementRule(),
        )
    }

    /**
     * Writes a reviewed import. The ORDER is the crash safety, as on iOS: the batch is saved on its
     * own first and moved out of `applying` only after the last row, so a batch found in `applying`
     * later was cut short and [reconcileInterrupted] settles it by recounting.
     */
    suspend fun apply(request: Request, progress: (done: Int, total: Int) -> Unit = { _, _ -> }): ImportBatch {
        if (request.rows.size > MAX_ROWS_PER_BATCH) throw TooManyRows(request.rows.size, MAX_ROWS_PER_BATCH)
        val plan = writePlan(request)
        // Every row written counts, series parents and future parcelas included.
        if (plan.rowsWritten > MAX_ROWS_PER_BATCH) throw TooManyRows(plan.rowsWritten, MAX_ROWS_PER_BATCH)
        val now = System.currentTimeMillis()
        val dates = request.rows.map { it.transaction.date }
        var batch = ImportBatch(
            uuid = UUID.randomUUID().toString().uppercase(),
            createdAt = now,
            appliedAt = now,
            sourceFilename = request.sourceFilename,
            fileHash = request.fileHash,
            fileByteCount = request.fileByteCount,
            columnMapping = request.columnMapping,
            rowsInFile = request.rowsInFile,
            rowsSelected = request.rows.size,
            rowsSkipped = request.rowsSkipped,
            rowsFailed = request.rowsFailed,
            // Stored amounts are magnitudes; the sign comes back from the type.
            amountTotal = request.rows.sumOf { it.transaction.signedAmount },
            dateMin = dates.minOrNull(),
            dateMax = dates.maxOrNull(),
            status = ImportBatchStatus.Applying,
        )
        val batchId = dao.insertBatch(batch.toEntity())

        // Statements the fatura needs (S and the cycles its future parcelas land on), before any row.
        val statementIds = HashMap<Long, Long>()
        if (plan.newStatements.isNotEmpty()) db.withTransaction {
            plan.newStatements.forEach { statementIds[it.id] = db.statements().insert(it.copy(id = 0).toEntity(), space) }
        }
        val rowIds = HashMap<Long, Long>()
        fun resolve(t: Transaction) = t.copy(
            statementId = t.statementId?.let { if (it < 0) statementIds.getValue(it) else it },
            parentTransactionId = t.parentTransactionId?.let { if (it < 0) rowIds.getValue(it) else it },
        )
        val statementsById = db.statements().getAll(g).associateBy { it.id }
        var inserted = 0
        // The file's rows that were added, as the review screen counts them: a new series writes a
        // parent and future months too, and a matched row writes nothing.
        var added = 0

        try {
            // Committed in chunks: a crash keeps whole chunks with their membership, and the bar moves.
            ImportApplyLoop.run(
                rows = plan.writes,
                chunkSize = CHUNK,
                write = { chunk ->
                    db.withTransaction {
                        var written = 0
                        var addedHere = 0
                        val members = mutableListOf<ImportBatchRowEntity>()
                        val matched = mutableListOf<ImportMatchedRowEntity>()
                        for (write in chunk) {
                            if (write.addsFileRow) addedHere++
                            for (row in write.inserts) {
                                val t = resolve(row.transaction)
                                val id = db.transactions().insert(t.toEntity(), space)
                                SyncIdentity(db).assignTransaction(id, t)
                                rowIds[row.tempId] = id
                                // Counted as the user sees them: a series' hidden parent is not one.
                                if (!(t.hasInstallments && t.parentTransactionId == null)) written++
                                members += ImportBatchRowEntity(
                                    batchUuid = batch.uuid,
                                    transactionId = id,
                                    sourceLine = row.sourceLine,
                                    rowFingerprint = row.fingerprint,
                                    snapshot = ImportRollback.snapshot(t.copy(id = id)),
                                )
                                if (write is ImportWrite.Join) matched += ImportMatchedRowEntity(
                                    batchUuid = batch.uuid, transactionId = id, kind = MatchKind.Joined.key, beforeJson = null,
                                    afterSnapshot = ImportRollback.snapshot(t.copy(id = id)), ownerBatchUuid = write.ownerBatch,
                                    rowFingerprint = row.fingerprint, matchedAt = System.currentTimeMillis(),
                                )
                            }
                            if (write is ImportWrite.Match) {
                                val after = resolve(write.after)
                                if (after != write.before) db.transactions().update(after.toEntity(), space)
                                val before = MatchedBefore.of(write.before, write.before.statementId?.let { statementsById[it] }?.toModel())
                                matched += ImportMatchedRowEntity(
                                    batchUuid = batch.uuid, transactionId = after.id, kind = MatchKind.Matched.key, beforeJson = before.toJson(),
                                    afterSnapshot = ImportRollback.snapshot(after), ownerBatchUuid = write.ownerBatch,
                                    rowFingerprint = write.fingerprint, matchedAt = System.currentTimeMillis(),
                                )
                            }
                        }
                        if (members.isNotEmpty()) dao.insertRows(members)
                        if (matched.isNotEmpty()) dao.insertMatched(matched)
                        inserted += written
                        added += addedHere
                    }
                },
                // The rows written so far go through the ordinary undo, so a retry cannot double them.
                undo = {
                    dao.updateBatch(batch.copy(status = ImportBatchStatus.Failed).toEntity(batchId))
                    rollback(batch.uuid)
                },
                progress = progress,
            )
        } catch (e: ImportApplyLoop.Failed) {
            // Undone: the batch is rolled back. Not undone: it stays `failed`, and its rows count as
            // imported (see appliedFingerprints) until the user removes them from history.
            runCatching { finance.settle() }
            val current = dao.batch(batch.uuid)?.toModel() ?: batch
            val failed = if (current.status == ImportBatchStatus.RolledBack) current.copy(rowsInserted = inserted, rowsAdded = added, finishedAt = System.currentTimeMillis()) else
                batch.copy(status = ImportBatchStatus.Failed, rowsInserted = inserted, rowsAdded = added, finishedAt = System.currentTimeMillis())
            dao.updateBatch(failed.withNote("Apply failed after ${e.inserted} row(s): ${e.cause.message}").toEntity(batchId))
            throw e.cause
        }
        // Every touched statement's total, S and the ones future parcelas went on.
        finance.settle()
        markBillsPaid(request.billPayments, batch.uuid)
        batch = batch.copy(status = ImportBatchStatus.Applied, rowsInserted = inserted, rowsAdded = added, finishedAt = System.currentTimeMillis())
        dao.updateBatch(batch.toEntity(batchId))
        return batch
    }

    /**
     * Marks each tied bill paid, once, and records it so undo reopens it. The record also makes the
     * file's line "imported" (see appliedFingerprints): a second import of it is a duplicate.
     */
    private suspend fun markBillsPaid(payments: List<com.arthurrios.finova.domain.importer.ImportBillPayment>, uuid: String) {
        if (payments.isEmpty()) return
        val bills = com.arthurrios.finova.domain.importer.ImportBillPayments.bills(payments, db.statements().getAll(g).map { it.toModel() })
        for ((payment, bill) in bills) {
            finance.markStatementPaid(bill.id, payment.cents, payment.date)
            dao.insertMatched(listOf(ImportMatchedRowEntity(
                batchUuid = uuid, transactionId = bill.id, kind = MatchKind.PaidStatement.key, beforeJson = null,
                afterSnapshot = "", ownerBatchUuid = null, rowFingerprint = payment.fingerprint, matchedAt = System.currentTimeMillis(),
            )))
        }
    }

    /**
     * Removes the rows a batch created and puts back the rows it matched. A row the user edited since
     * is KEPT: a later edit is newer intent than the import that made it. Safe to run twice.
     *
     * Blocked, changing nothing, while a later import still in force matched or joined a row this
     * one created: undo goes newest first, or that import's undo would point at rows that are gone.
     */
    suspend fun rollback(uuid: String): ImportRollbackReport? {
        val entity = dao.batch(uuid) ?: return null
        val batch = entity.toModel()
        if (batch.status == ImportBatchStatus.RolledBack) return ImportRollbackReport(alreadyGone = batch.rowsRemoved)
        dao.dependents(uuid).firstOrNull()?.let { blocker ->
            return ImportRollbackReport(blockedBy = blocker.batchUuid, blockedByFilename = dao.batch(blocker.batchUuid)?.sourceFilename)
        }
        dao.updateBatch(batch.copy(status = ImportBatchStatus.RollingBack).toEntity(entity.id))

        // 0. Bills this import marked paid: open again, unless the user reopened them already.
        val records = dao.matched(uuid).map { it.toModel() }
        for (record in records.filter { it.kind == MatchKind.PaidStatement && it.restoredAt == null }) {
            db.statements().getById(record.transactionId, g)?.takeIf { it.isPaid }?.let {
                db.statements().update(it.copy(isPaid = false, paidDate = null, paidAmount = null, updatedAt = System.currentTimeMillis()), space)
            }
            dao.markBillReopened(uuid, record.transactionId, System.currentTimeMillis())
        }

        // 1. Matched rows back to how they were.
        val all = db.transactions().getAll(g).associate { it.id to it.toDomain() }
        val restore = MatchedRollback.restore(records, all)
        if (restore.rows.isNotEmpty()) {
            val now = System.currentTimeMillis()
            db.withTransaction {
                val beforeById = records.filter { it.kind == MatchKind.Matched }.associate { it.transactionId to it.before }
                db.transactions().updateAll(restore.rows.map { row -> withLiveStatement(row, beforeById[row.id]).toEntity() }, space)
                dao.markRestored(uuid, restore.rows.map { it.id }, now)
            }
        }

        // 2. The rows this batch created.
        val written = dao.rows(uuid).associate { it.transactionId to it.snapshot }
        val current = db.transactions().getAll(g).map { it.toDomain() }
        val (planned, report) = ImportRollback.plan(written, current.filter { it.id in written }.associateBy { it.id })
        val doomed = MatchedRollback.keepParentsInUse(planned, current)
        finance.deleteImported(doomed)
        finance.settle()

        val kept = report.editedKept + (planned.size - doomed.size) + restore.editedKept
        val full = report.copy(removed = doomed.size, editedKept = kept, restored = restore.rows.size)
        var done = batch.copy(status = ImportBatchStatus.RolledBack, rowsRemoved = full.removed, rolledBackAt = System.currentTimeMillis())
        if (kept > 0) done = done.withNote("$kept row(s) kept because they were edited after importing.")
        dao.updateBatch(done.toEntity(entity.id))
        return full
    }

    /**
     * A restored row's statement may have emptied after the match moved the row off it, and been
     * removed: it is brought back (same cycle of the same card, else a new one with the saved dates).
     */
    private suspend fun withLiveStatement(row: Transaction, before: MatchedBefore?): Transaction {
        val statementId = row.statementId ?: return row
        if (db.statements().getById(statementId, g) != null) return row
        val cardId = row.creditCardId ?: return row.copy(statementId = null)
        val closing = before?.statementClosing ?: return row.copy(statementId = null)
        val sameCycle = db.statements().forCard(cardId, g)
            .filter { java.time.YearMonth.from(it.closingDate) == java.time.YearMonth.from(closing) }.minByOrNull { it.id }
        val id = sameCycle?.id ?: db.statements().insert(
            CreditCardStatement(creditCardId = cardId, closingDate = closing, dueDate = before.statementDue ?: closing).toEntity()
        , space)
        return row.copy(statementId = id)
    }

    /**
     * Settles batches a crash left mid-write: `applying` becomes applied with the rows actually there
     * (a partial import is a smaller import, not a corrupt one), `rollingBack` runs its undo again.
     * Called when the import screen opens, never at launch, as on iOS.
     */
    suspend fun reconcileInterrupted() {
        for (entity in dao.batchesWithStatus(listOf(ImportBatchStatus.Applying.key, ImportBatchStatus.RollingBack.key))) {
            val batch = entity.toModel()
            if (batch.status == ImportBatchStatus.Applying) {
                val live = dao.visibleCount(batch.uuid)
                dao.updateBatch(
                    batch.copy(status = ImportBatchStatus.Applied, rowsInserted = live, finishedAt = System.currentTimeMillis())
                        .withNote("Interrupted during apply; recovered $live row(s).").toEntity(entity.id),
                )
            } else {
                rollback(batch.uuid)
            }
        }
    }

    companion object {
        /** iOS caps one batch at 1000 rows for its sync engine; kept, so a file behaves the same on both. */
        const val MAX_ROWS_PER_BATCH = 1000
        private const val CHUNK = 100
    }
}

private fun ImportBatchEntity.toModel() = ImportBatch(
    uuid = uuid, createdAt = createdAt, appliedAt = appliedAt, finishedAt = finishedAt, rolledBackAt = rolledBackAt,
    sourceFilename = sourceFilename, fileHash = fileHash, fileByteCount = fileByteCount, columnMapping = columnMapping,
    rowsInFile = rowsInFile, rowsSelected = rowsSelected, rowsInserted = rowsInserted, rowsSkipped = rowsSkipped,
    rowsFailed = rowsFailed, rowsRemoved = rowsRemoved, amountTotal = amountTotal, dateMin = dateMin, dateMax = dateMax,
    status = ImportBatchStatus.fromKey(status), notes = notes, rowsAdded = rowsAdded,
)

private fun ImportBatch.toEntity(id: Long = 0) = ImportBatchEntity(
    id = id, uuid = uuid, createdAt = createdAt, appliedAt = appliedAt, finishedAt = finishedAt, rolledBackAt = rolledBackAt,
    sourceFilename = sourceFilename, fileHash = fileHash, fileByteCount = fileByteCount, columnMapping = columnMapping,
    rowsInFile = rowsInFile, rowsSelected = rowsSelected, rowsInserted = rowsInserted, rowsSkipped = rowsSkipped,
    rowsFailed = rowsFailed, rowsRemoved = rowsRemoved, amountTotal = amountTotal, dateMin = dateMin, dateMax = dateMax,
    status = status.key, notes = notes, rowsAdded = rowsAdded,
)

private fun ImportMatchedRowEntity.toModel() = MatchedRow(
    batchUuid = batchUuid, transactionId = transactionId, kind = MatchKind.fromKey(kind),
    before = beforeJson?.let(MatchedBefore::fromJson), afterSnapshot = afterSnapshot, ownerBatchUuid = ownerBatchUuid,
    fingerprint = rowFingerprint, matchedAt = matchedAt, restoredAt = restoredAt,
)
