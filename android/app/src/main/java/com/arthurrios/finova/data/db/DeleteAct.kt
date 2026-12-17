package com.arthurrios.finova.data.db

import android.util.Log
import androidx.room.RoomDatabase
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.sync.SyncSpaceSql
import com.arthurrios.finova.domain.sync.DeleteActCover
import com.arthurrios.finova.domain.sync.SyncSpace
import java.util.UUID

/**
 * "This person deleted N rows on purpose". Port of iOS `DeleteAct.swift` (Arthur chose option A,
 * 2026-12-14).
 *
 * The delete brake (`SyncDeleteBrake`) stops a sync that would delete many rows, because a bug or a
 * wiped cloud looks the same as a big delete. A person's big delete (a series, many rows) now sends
 * a small synced note with it: a `delete_acts` row with the maker's device id and the clock range of
 * the act. A device that pulls deletes a note covers applies them without asking
 * (`DeleteActCover`). Deletes with no note still stop and ask.
 *
 * How rows are counted: [run] opens an act; SQL triggers on every synced table count each local
 * delete (a row marked deleted, or a row removed). At the end one note is written, only when 10 or
 * more rows went (smaller deletes never stop a sync). Inbound applies (`SyncClock.applying = 1`)
 * are never counted. Android has one database per account; deletes are counted per space (personal,
 * or one family group, iOS `DeleteActCounts`), and each space gets its own note, synced in that space.
 * The group tables themselves (`groups`, `group_members`) are never counted, as on iOS.
 */
object DeleteAct {
    const val WIRE = DeleteActCover.WIRE
    const val LOCAL = "DeleteActs"
    /** Fewer rows than this never trip the brake (`SyncDeleteBrake.MIN_DELETES_FOR_SHARE_RULE`). */
    const val MIN_ROWS_FOR_NOTE = 10

    /** Not a Room table (like `SyncSettings`): only sync reads and writes it. */
    val createTables: List<String> = listOf(
        """CREATE TABLE IF NOT EXISTS $LOCAL (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            uuid TEXT UNIQUE,
            rows INTEGER NOT NULL DEFAULT 0,
            made_ms INTEGER NOT NULL DEFAULT 0,
            device TEXT,
            first_clock TEXT,
            last_clock TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0
        )""",
        "CREATE TABLE IF NOT EXISTS DeleteActOpen (id INTEGER PRIMARY KEY CHECK (id = 1), first_clock TEXT)",
        // One count per space: '' = personal, else the group id (iOS `DeleteActCounts`).
        "DROP TABLE IF EXISTS DeleteActCount",
        "CREATE TABLE IF NOT EXISTS DeleteActCounts (space TEXT PRIMARY KEY NOT NULL, rows INTEGER NOT NULL DEFAULT 0)",
        "DELETE FROM DeleteActOpen",
        "DELETE FROM DeleteActCounts",
    )

    /** The space of a note (family groups, Room version 12). Added to a table made before. */
    fun addSpaceColumns(db: SupportSQLiteDatabase) {
        val has = SyncFieldClocks.columnNames(db, LOCAL)
        for (column in listOf("shared_group_id", "created_by_uid")) {
            if (column !in has) db.execSQL("ALTER TABLE $LOCAL ADD COLUMN $column TEXT")
        }
    }

    fun triggerNames(table: SyncFieldClocks.Table): List<String> =
        if (counts(table)) listOf("upd", "del").map { "trg_deleteact_${table.wire}_$it" } else emptyList()

    private fun counts(table: SyncFieldClocks.Table) =
        table.wire != WIRE && table.wire != SyncFieldClocks.SETTINGS && table.wire !in SyncSpace.GROUP_ONLY_TABLES

    /** The counting triggers of one synced table, one statement per entry. */
    fun triggers(table: SyncFieldClocks.Table, existingColumns: Set<String>): List<String> {
        if (!counts(table) || "is_deleted" !in existingColumns) return emptyList()
        val open = "EXISTS (SELECT 1 FROM DeleteActOpen) AND (SELECT applying FROM SyncClock WHERE id = 1) = 0"
        fun bump(row: String): String {
            val space = if ("shared_group_id" in existingColumns) "IFNULL($row.shared_group_id, '')" else "''"
            return """INSERT INTO DeleteActCounts (space, rows) SELECT $space, 0
                 WHERE NOT EXISTS (SELECT 1 FROM DeleteActCounts WHERE space = $space);
            UPDATE DeleteActCounts SET rows = rows + 1 WHERE space = $space;"""
        }
        val (upd, del) = triggerNames(table)
        return listOf(
            "DROP TRIGGER IF EXISTS $upd",
            "DROP TRIGGER IF EXISTS $del",
            """CREATE TRIGGER $upd AFTER UPDATE OF is_deleted ON ${table.local}
            WHEN NEW.is_deleted = 1 AND IFNULL(OLD.is_deleted, 0) = 0 AND $open
            BEGIN
            ${bump("NEW")}
            END""",
            """CREATE TRIGGER $del AFTER DELETE ON ${table.local}
            WHEN IFNULL(OLD.is_deleted, 0) = 0 AND OLD.uuid IS NOT NULL AND $open
            BEGIN
            ${bump("OLD")}
            END""",
        )
    }

    /** Runs [body] as one act. Nested calls join the outer act. */
    suspend fun <T> run(database: RoomDatabase, body: suspend () -> T): T {
        val db = database.openHelper.writableDatabase
        val isOuter = open(db)
        try {
            return body()
        } finally {
            if (isOuter) close(db, (database as? FinovaDatabase)?.accountId, System.currentTimeMillis())
        }
    }

    /** Opens an act unless one is open. True when this call opened it (the outer call). */
    internal fun open(db: SupportSQLiteDatabase): Boolean {
        val isOuter = db.query("SELECT 1 FROM DeleteActOpen").use { !it.moveToFirst() }
        if (isOuter) {
            db.execSQL("DELETE FROM DeleteActCounts")
            db.execSQL("INSERT INTO DeleteActOpen (id, first_clock) VALUES (1, ${SyncFieldClocks.CLOCK})")
        }
        return isOuter
    }

    /** Ends the act: one note per space where 10 or more rows went. [account] is the maker. */
    internal fun close(db: SupportSQLiteDatabase, account: String?, nowMs: Long): Int {
        val counts = db.query("SELECT space, rows FROM DeleteActCounts").use { c ->
            buildList { while (c.moveToNext()) add(c.getString(0) to c.getInt(1)) }
        }
        val range = db.query(
            "SELECT o.first_clock, ${SyncFieldClocks.CLOCK}, (SELECT device FROM SyncClock WHERE id = 1) FROM DeleteActOpen o",
        ).use { if (it.moveToFirst()) Triple(it.getString(0), it.getString(1), it.getString(2)) else null }
        db.execSQL("DELETE FROM DeleteActOpen")
        db.execSQL("DELETE FROM DeleteActCounts")
        if (range == null) return 0
        var notes = 0
        for ((space, rows) in counts) {
            if (rows < MIN_ROWS_FOR_NOTE) continue
            db.execSQL(
                "INSERT INTO $LOCAL (uuid, shared_group_id, created_by_uid, rows, made_ms, device, first_clock, last_clock, is_deleted) " +
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)",
                arrayOf(UUID.randomUUID().toString().uppercase(), space.ifEmpty { null }, account, rows, nowMs, range.third, range.first, range.second),
            )
            notes++
            runCatching { Log.i("Sync", "Delete note: $rows row(s) in ${if (space.isEmpty()) "personal" else space.take(8)}") }
        }
        return notes
    }

    /** The notes this device holds in one space. */
    fun covers(db: SupportSQLiteDatabase, space: SyncSpace = SyncSpace.Personal): List<DeleteActCover> {
        val scope = SyncSpaceSql.rowScope(space, "shared_group_id" in SyncFieldClocks.columnNames(db, LOCAL))
        return db.query(
            "SELECT device, first_clock, last_clock FROM $LOCAL WHERE IFNULL(is_deleted, 0) = 0 AND ${scope.sql}",
            scope.args.toTypedArray(),
        ).use { c ->
            buildList { while (c.moveToNext()) DeleteActCover.of(c.getString(0), c.getString(1), c.getString(2))?.let(::add) }
        }
    }
}
