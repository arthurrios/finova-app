package com.arthurrios.finova.data.db

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.Index
import androidx.room.Insert
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Update
import kotlinx.coroutines.flow.Flow
import java.time.LocalDate

/** One statement import. Port of the iOS `ImportBatches` table; local only, like iOS. */
@Entity(tableName = "import_batches", indices = [Index(value = ["uuid"], unique = true), Index("created_at")])
data class ImportBatchEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val uuid: String,
    @ColumnInfo(name = "created_at") val createdAt: Long,
    @ColumnInfo(name = "applied_at") val appliedAt: Long? = null,
    @ColumnInfo(name = "finished_at") val finishedAt: Long? = null,
    @ColumnInfo(name = "rolled_back_at") val rolledBackAt: Long? = null,
    @ColumnInfo(name = "source_filename") val sourceFilename: String,
    @ColumnInfo(name = "file_hash") val fileHash: String,
    @ColumnInfo(name = "file_byte_count") val fileByteCount: Int,
    @ColumnInfo(name = "column_mapping") val columnMapping: String,
    @ColumnInfo(name = "rows_in_file") val rowsInFile: Int,
    @ColumnInfo(name = "rows_selected") val rowsSelected: Int,
    @ColumnInfo(name = "rows_inserted") val rowsInserted: Int,
    @ColumnInfo(name = "rows_skipped") val rowsSkipped: Int,
    @ColumnInfo(name = "rows_failed") val rowsFailed: Int,
    @ColumnInfo(name = "rows_removed") val rowsRemoved: Int,
    @ColumnInfo(name = "amount_total") val amountTotal: Long,
    @ColumnInfo(name = "date_min") val dateMin: LocalDate?,
    @ColumnInfo(name = "date_max") val dateMax: LocalDate?,
    val status: String,
    val notes: String? = null,
    /** See `ImportBatch.rowsAdded`. 0 on batches written before this column (schema 8). */
    @ColumnInfo(name = "rows_added", defaultValue = "0") val rowsAdded: Int = 0,
)

/**
 * A transaction a batch created. Its own table, as on iOS (`ImportBatchRows`): it outlives the
 * transaction, and [snapshot] is how an undo tells an untouched row from one the user edited since.
 */
@Entity(
    tableName = "import_batch_rows",
    indices = [Index("batch_uuid"), Index("transaction_id"), Index("row_fingerprint")],
)
data class ImportBatchRowEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    @ColumnInfo(name = "batch_uuid") val batchUuid: String,
    @ColumnInfo(name = "transaction_id") val transactionId: Long,
    @ColumnInfo(name = "source_line") val sourceLine: Int?,
    @ColumnInfo(name = "row_fingerprint") val rowFingerprint: String,
    val snapshot: String,
)

/**
 * A row an import matched (child n of a planned series, updated in place) or joined (child n added
 * to someone else's series). B6 follow-up, R5. [beforeJson] is what an undo puts back on a matched
 * row; [afterSnapshot] is how the match left it, so an undo leaves a row the user edited since.
 * [ownerBatchUuid] is the import that created the touched row (or the joined series' parent), null
 * for rows typed by hand: while this batch is in force, that import cannot be undone.
 * [restoredAt] is when an undo put [beforeJson] back (Android rows carry no updated_at).
 */
@Entity(
    tableName = "import_matched_rows",
    indices = [Index("batch_uuid"), Index("transaction_id"), Index("owner_batch_uuid"), Index("row_fingerprint")],
)
data class ImportMatchedRowEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    @ColumnInfo(name = "batch_uuid") val batchUuid: String,
    @ColumnInfo(name = "transaction_id") val transactionId: Long,
    val kind: String,
    @ColumnInfo(name = "before_json") val beforeJson: String?,
    @ColumnInfo(name = "after_snapshot") val afterSnapshot: String,
    @ColumnInfo(name = "owner_batch_uuid") val ownerBatchUuid: String?,
    @ColumnInfo(name = "row_fingerprint") val rowFingerprint: String,
    @ColumnInfo(name = "matched_at") val matchedAt: Long,
    @ColumnInfo(name = "restored_at") val restoredAt: Long? = null,
)

@Dao
interface ImportDao {
    @Insert
    suspend fun insertBatch(entity: ImportBatchEntity): Long

    @Update
    suspend fun updateBatch(entity: ImportBatchEntity)

    @Query("SELECT * FROM import_batches WHERE uuid = :uuid")
    suspend fun batch(uuid: String): ImportBatchEntity?

    @Query("SELECT * FROM import_batches ORDER BY created_at DESC LIMIT 100")
    fun observeHistory(): Flow<List<ImportBatchEntity>>

    @Query("SELECT * FROM import_batches WHERE status IN (:statuses)")
    suspend fun batchesWithStatus(statuses: List<String>): List<ImportBatchEntity>

    @Query("SELECT * FROM import_batches WHERE file_hash = :hash AND status = 'applied' ORDER BY created_at DESC")
    suspend fun appliedWithHash(hash: String): List<ImportBatchEntity>

    @Insert
    suspend fun insertRows(rows: List<ImportBatchRowEntity>)

    @Query("SELECT * FROM import_batch_rows WHERE batch_uuid = :uuid")
    suspend fun rows(uuid: String): List<ImportBatchRowEntity>

    /**
     * Rows of imports still in force: an undone import may be imported again. A `failed` batch's
     * rows count too until they are removed, or a retry would bring them in twice.
     */
    @Query(
        "SELECT r.row_fingerprint FROM import_batch_rows r JOIN import_batches b ON b.uuid = r.batch_uuid WHERE b.status IN ('applied', 'failed') " +
            "UNION ALL SELECT m.row_fingerprint FROM import_matched_rows m JOIN import_batches b ON b.uuid = m.batch_uuid WHERE b.status IN ('applied', 'failed')"
    )
    suspend fun appliedFingerprints(): List<String>

    /** Transaction id → the import still in force that created it: who owns a row a later import matches. */
    @Query("SELECT r.* FROM import_batch_rows r JOIN import_batches b ON b.uuid = r.batch_uuid WHERE b.status NOT IN ('rolledBack', 'preparing')")
    suspend fun liveRows(): List<ImportBatchRowEntity>

    @Insert
    suspend fun insertMatched(rows: List<ImportMatchedRowEntity>)

    @Query("SELECT * FROM import_matched_rows WHERE batch_uuid = :uuid")
    suspend fun matched(uuid: String): List<ImportMatchedRowEntity>

    /** Matched or joined records of OTHER imports still in force that point at rows [uuid] created. */
    @Query(
        "SELECT m.* FROM import_matched_rows m JOIN import_batches b ON b.uuid = m.batch_uuid " +
            "WHERE m.owner_batch_uuid = :uuid AND m.batch_uuid != :uuid AND b.status NOT IN ('rolledBack', 'preparing')"
    )
    suspend fun dependents(uuid: String): List<ImportMatchedRowEntity>

    @Query("UPDATE import_matched_rows SET restored_at = :at WHERE batch_uuid = :uuid AND kind = 'matched' AND transaction_id IN (:ids)")
    suspend fun markRestored(uuid: String, ids: List<Long>, at: Long)

    /** A bill this import marked paid is open again. Its record's transaction id is the statement id. */
    @Query("UPDATE import_matched_rows SET restored_at = :at WHERE batch_uuid = :uuid AND kind = 'paidStatement' AND transaction_id = :statementId")
    suspend fun markBillReopened(uuid: String, statementId: Long, at: Long)

    /** Rows of the batch still in the ledger. A deleted row is a tombstone now (sync plan step 3d), so it is left out. */
    @Query("SELECT COUNT(*) FROM import_batch_rows r JOIN transactions t ON t.id = r.transaction_id WHERE r.batch_uuid = :uuid AND t.is_deleted = 0")
    suspend fun liveCount(uuid: String): Int

    /** [liveCount] without the hidden parent of an installment series: the rows the user sees. */
    @Query("SELECT COUNT(*) FROM import_batch_rows r JOIN transactions t ON t.id = r.transaction_id WHERE r.batch_uuid = :uuid AND NOT (t.has_installments = 1 AND t.parent_transaction_id IS NULL)")
    suspend fun visibleCount(uuid: String): Int
}
