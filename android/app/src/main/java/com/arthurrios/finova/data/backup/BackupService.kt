package com.arthurrios.finova.data.backup

import android.content.Context
import android.content.SharedPreferences
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.util.Log
import androidx.core.content.edit
import com.arthurrios.finova.data.db.FinovaDatabase
import org.json.JSONObject
import java.io.File
import java.io.InputStream

/** One backup file in the list. */
data class BackupInfo(val file: File, val tag: String, val epochSeconds: Long, val transactionCount: Int?, val sizeBytes: Long)

/** Why a file can not be used as a backup. */
enum class BackupError { NOT_A_DATABASE, DAMAGED, MISSING_TABLES, MADE_BY_NEWER_APP, COPY_FAILED }

class BackupException(val error: BackupError, cause: Throwable? = null) : Exception(error.name, cause)

/** What the last restore did. The dashboard shows it once. */
enum class RestoreOutcome { RESTORED, FAILED_KEPT_CURRENT }

/**
 * Backups of one account's database. Port of the iOS BackupService.
 *
 * - A backup is a full, single-file copy of the database in `files/backups/<database name>/`, plus a
 *   small JSON "sidecar" next to it with the allocation tags (they live in SharedPreferences, not in
 *   the database).
 * - Restore is staged: [stageRestore] only writes a marker. [applyPendingRestoreIfNeeded] does the swap
 *   on the next open of the database, before Room touches the file. It first saves the current data
 *   as a `pre-restore` backup and stops if that fails.
 *
 * Every method does disk work. Call them off the main thread.
 */
class BackupService(
    private val databaseFile: File,
    val directory: File,
    private val tagPrefs: SharedPreferences,
    private val statePrefs: SharedPreferences,
    private val uid: String,
    private val newestSchema: Int = FinovaDatabase.VERSION,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    private val marker = File(directory, MARKER)
    private val tagKey = "allocationTagBook_v1_$uid"
    private val outcomeKey = "lastRestoreOutcome_$uid"

    // List

    fun list(): List<BackupInfo> =
        (directory.listFiles() ?: emptyArray())
            .mapNotNull { file -> BackupNaming.parse(file.name)?.let { file to it } }
            .map { (file, parsed) -> BackupInfo(file, parsed.tag, parsed.epochSeconds, transactionCount(file), file.length()) }
            .sortedByDescending { it.epochSeconds }

    // Make

    /** Copies the open database into a new backup. */
    fun createBackup(database: FinovaDatabase, tag: String = BackupNaming.MANUAL): BackupInfo {
        directory.mkdirs()
        val target = newBackupFile(tag)
        val temp = File(directory, target.name + ".tmp")
        try {
            snapshotOpenDatabase(database, temp)
            validate(temp, newestSchema)
            if (!temp.renameTo(target)) throw BackupException(BackupError.COPY_FAILED)
            writeSidecar(target)
        } finally {
            deleteWithCompanions(temp)
        }
        prune()
        return info(target)
    }

    /** Saves a file the user picked (for example from Drive) as an `imported` backup, after checks. */
    fun importBackup(input: InputStream): BackupInfo {
        directory.mkdirs()
        val target = newBackupFile(BackupNaming.IMPORTED)
        val temp = File(directory, target.name + ".tmp")
        try {
            input.use { source -> temp.outputStream().use { source.copyTo(it) } }
            validate(temp, newestSchema)
            if (!temp.renameTo(target)) throw BackupException(BackupError.COPY_FAILED)
        } finally {
            deleteWithCompanions(temp)
        }
        prune()
        return info(target)
    }

    fun importBackup(context: Context, uri: Uri): BackupInfo =
        importBackup(context.contentResolver.openInputStream(uri) ?: throw BackupException(BackupError.COPY_FAILED))

    // Delete

    /**
     * Deletes one backup and the allocation tags saved next to it. Returns false, and deletes nothing,
     * for a file that is not a backup in this folder or the one a staged restore is about to use.
     */
    fun delete(backup: File): Boolean {
        if (BackupNaming.parse(backup.name) == null || backup.name == pendingRestoreName) return false
        val file = File(directory, backup.name)
        // The database first: if that fails, the backup must keep its tags.
        if (file.exists() && !file.delete()) return false
        sidecar(file).delete()
        deleteWithCompanions(file)
        return true
    }

    // Restore

    /** Checks the backup, then asks for it on the next open of the database. Nothing changes yet. */
    fun stageRestore(backup: File) {
        validate(backup, newestSchema)
        require(backup.parentFile?.canonicalPath == directory.canonicalPath) { "Backup is not in the backups folder" }
        marker.writeText(backup.name)
    }

    val hasPendingRestore: Boolean get() = marker.exists()

    /** The file name of the backup a staged restore will use. Null when none is waiting. */
    val pendingRestoreName: String? get() = if (marker.exists()) marker.readText().trim() else null

    fun cancelPendingRestore() {
        marker.delete()
    }

    /**
     * Runs a staged restore. Call it before the database is opened. The marker is always removed,
     * so a bad backup can not block every launch.
     */
    fun applyPendingRestoreIfNeeded(): RestoreOutcome? {
        if (!marker.exists()) return null
        val outcome = try {
            val name = marker.readText().trim()
            val backup = File(directory, name)
            if (!BackupNaming.isSafeMarkerTarget(name) || !backup.exists()) {
                RestoreOutcome.FAILED_KEPT_CURRENT
            } else {
                validate(backup, newestSchema)
                if (databaseFile.exists()) savePreRestoreCopy()
                swapIn(backup)
                applySidecar(backup)
                RestoreOutcome.RESTORED
            }
        } catch (e: Exception) {
            Log.e(TAG, "Restore did not run; the current data is kept", e)
            RestoreOutcome.FAILED_KEPT_CURRENT
        } finally {
            marker.delete()
        }
        statePrefs.edit { putString(outcomeKey, outcome.name) }
        runCatching { prune() }
        return outcome
    }

    /** The result of the last restore, once. Null when there is nothing to show. */
    fun takeLastRestoreOutcome(): RestoreOutcome? {
        val raw = statePrefs.getString(outcomeKey, null) ?: return null
        statePrefs.edit { remove(outcomeKey) }
        return runCatching { RestoreOutcome.valueOf(raw) }.getOrNull()
    }

    /**
     * Saves a copy of the database before Room migrates it to a newer schema (cloud sync plan
     * step 3, risk fix: a migration rewrites the user's rows). Nothing happens for a new account (no
     * file yet) or a file already at the newest schema. Call it before the database is opened.
     */
    fun savePreMigrationCopyIfNeeded() {
        if (!databaseFile.exists()) return
        val version = runCatching {
            SQLiteDatabase.openDatabase(databaseFile.path, null, SQLiteDatabase.OPEN_READONLY).use { it.version }
        }.getOrNull() ?: return
        if (version == 0 || version >= newestSchema) return
        saveCopyOfClosedDatabase(BackupNaming.PRE_MIGRATION)
        prune()
    }

    private fun savePreRestoreCopy() = saveCopyOfClosedDatabase(BackupNaming.PRE_RESTORE)

    private fun saveCopyOfClosedDatabase(tag: String) {
        directory.mkdirs()
        val target = newBackupFile(tag)
        val temp = File(directory, target.name + ".tmp")
        try {
            // Nothing else has the file open yet. Opening it folds in the WAL; closing checkpoints it.
            SQLiteDatabase.openDatabase(databaseFile.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { it.moveToFirst() }
            }
            databaseFile.copyTo(temp, overwrite = true)
            File(databaseFile.path + "-wal").takeIf { it.exists() && it.length() > 0 }?.copyTo(File(temp.path + "-wal"), overwrite = true)
            toSingleFile(temp)
            validate(temp, newestSchema)
            if (!temp.renameTo(target)) throw BackupException(BackupError.COPY_FAILED)
            writeSidecar(target)
        } finally {
            deleteWithCompanions(temp)
        }
    }

    private fun swapIn(backup: File) {
        val staged = File(databaseFile.parentFile, databaseFile.name + ".restore")
        backup.copyTo(staged, overwrite = true)
        listOf("-wal", "-shm", "-journal").forEach { File(databaseFile.path + it).delete() }
        if (databaseFile.exists() && !databaseFile.delete()) throw BackupException(BackupError.COPY_FAILED)
        if (!staged.renameTo(databaseFile)) throw BackupException(BackupError.COPY_FAILED)
    }

    // Copy of an open database

    /**
     * Copies the database while Room has it open. An exclusive transaction stops every writer, so the
     * main file and its WAL can not change while they are copied. The copy is then folded into one file.
     */
    private fun snapshotOpenDatabase(database: FinovaDatabase, target: File) {
        val db = database.openHelper.writableDatabase
        db.query("PRAGMA wal_checkpoint(TRUNCATE)").use { it.moveToFirst() }
        db.beginTransaction()
        try {
            databaseFile.copyTo(target, overwrite = true)
            val wal = File(databaseFile.path + "-wal")
            if (wal.exists() && wal.length() > 0) wal.copyTo(File(target.path + "-wal"), overwrite = true)
        } finally {
            db.endTransaction()
        }
        toSingleFile(target)
    }

    /** Folds a copied WAL into the file and turns WAL off, so the backup is one plain file. */
    private fun toSingleFile(file: File) {
        SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { it.moveToFirst() }
            db.rawQuery("PRAGMA journal_mode=DELETE", null).use { it.moveToFirst() }
        }
        File(file.path + "-wal").delete()
        File(file.path + "-shm").delete()
    }

    // Sidecar (allocation tags)

    private fun sidecar(backup: File) = File(directory, backup.nameWithoutExtension + ".json")

    private fun writeSidecar(backup: File) {
        val json = JSONObject()
        tagPrefs.getString(tagKey, null)?.let { json.put("allocationTagBook", it) }
        sidecar(backup).writeText(json.toString())
    }

    /** A backup without a sidecar (an imported file) leaves the tags as they are. */
    private fun applySidecar(backup: File) {
        val file = sidecar(backup).takeIf { it.exists() } ?: return
        val json = runCatching { JSONObject(file.readText()) }.getOrNull() ?: return
        tagPrefs.edit(commit = true) {
            if (json.has("allocationTagBook")) putString(tagKey, json.getString("allocationTagBook")) else remove(tagKey)
        }
    }

    // Helpers

    private fun newBackupFile(tag: String): File {
        var seconds = now()
        while (File(directory, BackupNaming.fileName(tag, seconds)).exists()) seconds++
        return File(directory, BackupNaming.fileName(tag, seconds))
    }

    private fun info(file: File): BackupInfo {
        val parsed = BackupNaming.parse(file.name)!!
        return BackupInfo(file, parsed.tag, parsed.epochSeconds, transactionCount(file), file.length())
    }

    private fun prune() {
        BackupNaming.pruneCandidates(directory.list()?.toList().orEmpty()).forEach { name ->
            val file = File(directory, name)
            file.delete()
            sidecar(file).delete()
        }
    }

    private fun deleteWithCompanions(file: File) {
        listOf("", "-wal", "-shm", "-journal").forEach { File(file.path + it).delete() }
    }

    companion object {
        private const val TAG = "BackupService"
        const val MARKER = "pending-restore.txt"
        private val HEADER = "SQLite format 3\u0000".toByteArray(Charsets.US_ASCII)

        fun forUser(context: Context, uid: String): BackupService {
            val name = FinovaDatabase.fileName(uid)
            return BackupService(
                databaseFile = context.getDatabasePath(name),
                directory = File(context.filesDir, "backups/" + name.removeSuffix(".db")),
                tagPrefs = context.getSharedPreferences("allocation_tags", Context.MODE_PRIVATE),
                statePrefs = context.getSharedPreferences("finova_backups", Context.MODE_PRIVATE),
                uid = uid,
            )
        }

        /** Throws [BackupException] when the file is not a usable backup of this app. */
        fun validate(file: File, newestSchema: Int) {
            val head = ByteArray(HEADER.size)
            val read = runCatching { file.inputStream().use { it.read(head) } }.getOrDefault(-1)
            if (read != HEADER.size || !head.contentEquals(HEADER)) throw BackupException(BackupError.NOT_A_DATABASE)
            val db = try {
                SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
            } catch (e: Exception) {
                throw BackupException(BackupError.DAMAGED, e)
            }
            db.use {
                val check = runCatching { it.rawQuery("PRAGMA quick_check", null).use { c -> if (c.moveToFirst()) c.getString(0) else null } }.getOrNull()
                if (check != "ok") throw BackupException(BackupError.DAMAGED)
                val tables = it.rawQuery("SELECT name FROM sqlite_master WHERE type='table'", null).use { c ->
                    buildSet { while (c.moveToNext()) add(c.getString(0)) }
                }
                if (!tables.containsAll(listOf("transactions", "budgets"))) throw BackupException(BackupError.MISSING_TABLES)
                if (it.version > newestSchema) throw BackupException(BackupError.MADE_BY_NEWER_APP)
            }
        }

        private fun transactionCount(file: File): Int? = runCatching {
            SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                val hasTombstones = db.rawQuery("PRAGMA table_info(transactions)", null).use { c ->
                    var found = false
                    while (c.moveToNext()) if (c.getString(1) == "is_deleted") found = true
                    found
                }
                val sql = if (hasTombstones) "SELECT count(*) FROM transactions WHERE is_deleted = 0" else "SELECT count(*) FROM transactions"
                db.rawQuery(sql, null).use { if (it.moveToFirst()) it.getInt(0) else null }
            }
        }.getOrNull()
    }
}
