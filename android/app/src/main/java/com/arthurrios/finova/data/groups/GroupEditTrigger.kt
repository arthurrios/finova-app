package com.arthurrios.finova.data.groups

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.SyncSpace

/**
 * Whether a local write asks for a group run (iOS: `GroupSyncController` runs after a group edit).
 * Only an unsent clock of a group row counts, so a personal edit never starts a group run, and the
 * rows a group run writes (pulled, so already sent) never start another one. While a run is going
 * on, only a clock stamped after it started counts (like personal sync's `SyncEditTrigger`).
 */
object GroupEditTrigger {
    private const val GROUP_COLUMN = "shared_group_id"

    /** The SQL count; its one argument is the clock the edit must be newer than ("" = any). */
    fun sql(groupTables: List<Pair<String, String>>): String {
        val groupOnly = SyncSpace.GROUP_ONLY_TABLES.sorted().joinToString { "'$it'" }
        val rows = groupTables.joinToString("") { (wire, local) ->
            " OR (s.tbl = '$wire' AND EXISTS (SELECT 1 FROM $local g WHERE g.uuid = s.uuid AND g.$GROUP_COLUMN IS NOT NULL))"
        }
        return "SELECT COUNT(*) FROM SyncFieldState s WHERE s.dirty = 1 AND s.clock > ? AND (s.tbl IN ($groupOnly)$rows)"
    }

    /** Synced tables with the group column in [db]: wire name to local name. */
    fun groupTables(db: SupportSQLiteDatabase): List<Pair<String, String>> =
        SyncFieldClocks.tables.filter { hasGroupColumn(db, it.local) }.map { it.wire to it.local }

    private fun hasGroupColumn(db: SupportSQLiteDatabase, table: String): Boolean =
        db.query("PRAGMA table_info(`$table`)").use { cursor ->
            val name = cursor.getColumnIndex("name")
            generateSequence { if (cursor.moveToNext()) cursor.getString(name) else null }.any { it == GROUP_COLUMN }
        }

    /** A group row has an unsent edit newer than [since] (null: any unsent edit). */
    fun edited(db: SupportSQLiteDatabase, since: String?, tables: List<Pair<String, String>> = groupTables(db)): Boolean =
        db.query(sql(tables), arrayOf<Any?>(since ?: "")).use { it.moveToFirst() && it.getLong(0) > 0 }
}
