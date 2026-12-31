package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 14: `repeat_rule` on both allocation tables, how an allocation repeats (`AllocationRepeats`,
 * as iOS). The same steps as [Migration12To13]: a nullable column, and a rule an iPhone sent before
 * this version moves out of `SyncExtraFields` into it. No clock changes.
 */
object Migration13To14 : Migration(13, 14) {
    val TABLES = listOf("budget_allocations", "currency_budget_allocations")

    override fun migrate(db: SupportSQLiteDatabase) {
        for (table in TABLES) if (!Migration9To10.hasColumn(db, table, "repeat_rule")) {
            db.execSQL("ALTER TABLE `$table` ADD COLUMN `repeat_rule` TEXT")
        }
        val hasExtras = db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'SyncExtraFields'").use { it.moveToFirst() }
        if (!hasExtras) return
        for (table in TABLES) {
            val waiting = "e.tbl = '$table' AND e.field = 'repeat_rule' AND e.uuid = $table.uuid"
            db.execSQL(
                "UPDATE $table SET repeat_rule = (SELECT substr(e.value, 3, length(e.value) - 4) FROM SyncExtraFields e WHERE $waiting) " +
                    "WHERE EXISTS (SELECT 1 FROM SyncExtraFields e WHERE $waiting AND e.value LIKE '[\"%\"]')",
            )
            db.execSQL(
                "DELETE FROM SyncExtraFields WHERE tbl = '$table' AND field = 'repeat_rule' " +
                    "AND EXISTS (SELECT 1 FROM $table t WHERE t.uuid = SyncExtraFields.uuid)",
            )
        }
    }
}
