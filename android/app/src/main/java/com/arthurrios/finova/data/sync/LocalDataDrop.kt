package com.arthurrios.finova.data.sync

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncSpace

/**
 * Removes this login's PERSONAL synced rows because the cloud's copy takes their place (iOS
 * `dropLocalDataForCloud`). Nothing is recorded as a delete to send. Group rows are never touched.
 * Pure SQL, so unit tests run it on a real SQLite. The caller holds a transaction and a backup.
 */
internal object LocalDataDrop {
    /** The tables with data a person makes. The app itself can make categories, wallets and settings. */
    private val USER_TABLES = listOf("transactions", "budgets", "credit_cards", "budget_allocations", "wallet_entries")

    fun hasOwnData(db: SupportSQLiteDatabase): Boolean = USER_TABLES.any { table ->
        db.query("SELECT 1 FROM $table WHERE is_deleted = 0 AND shared_group_id IS NULL LIMIT 1").use { it.moveToFirst() }
    }

    fun drop(db: SupportSQLiteDatabase, tables: List<SyncSpaceSql.Table>): Set<SyncRowKey> {
        val dropped = mutableSetOf<SyncRowKey>()
        // The triggers record nothing while `applying` is set.
        db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        try {
            for (table in tables) {
                // Settings stay, without clocks: the cloud's settings win.
                if (table.wire == SyncFieldClocks.SETTINGS) {
                    db.execSQL("DELETE FROM SyncFieldState WHERE tbl = ?", arrayOf(table.wire))
                    continue
                }
                val scope = SyncSpaceSql.rowScope(SyncSpace.Personal, table.hasGroupColumn)
                // The built-in categories are on every device.
                val keep = if (table.wire == "categories") " AND uuid NOT LIKE 'builtin.%'" else ""
                val where = "uuid IS NOT NULL AND ${scope.sql}$keep"
                db.query("SELECT uuid FROM ${table.local} WHERE $where", scope.args.toTypedArray()).use { c ->
                    while (c.moveToNext()) dropped += SyncRowKey(table.wire, c.getString(0))
                }
                db.execSQL("DELETE FROM ${table.local} WHERE $where", scope.args.toTypedArray())
                // Also what is kept beside the rows: a left field would bring its row back.
                for (side in SIDE_TABLES) {
                    db.execSQL("DELETE FROM $side WHERE tbl = ? AND NOT EXISTS (SELECT 1 FROM ${table.local} r WHERE r.uuid = $side.uuid)", arrayOf(table.wire))
                }
            }
            // Rows of tables this app version does not know are kept only beside: part of the old copy too.
            val known = (tables.map { it.wire } + SyncSpace.GROUP_ONLY_TABLES).joinToString { "'$it'" }
            for (side in SIDE_TABLES) db.execSQL("DELETE FROM $side WHERE tbl NOT IN ($known)")
            // Local rows that point at a dropped series by its id.
            db.execSQL("DELETE FROM recurring_exclusions WHERE NOT EXISTS (SELECT 1 FROM transactions t WHERE t.id = recurring_exclusions.parent_id)")
        } finally {
            db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
        }
        return dropped
    }

    private val SIDE_TABLES = listOf("SyncFieldState", "SyncExtraFields", "SyncWireOriginals")
}
