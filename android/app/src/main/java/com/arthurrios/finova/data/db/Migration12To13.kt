package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 13: `transactions.repeat_rule`, how a series repeats (`RepeatRule`, as iOS). Nullable: null
 * is the plain monthly repeat every series had. Guarded, so a file that already has the column is
 * left alone.
 *
 * A rule that came from an iPhone before this version waits in `SyncExtraFields` as a JSON list of
 * one text (`["1|..."]`; the text has no character that JSON escapes). It moves into the column. No
 * clock changes: the clock that came with it is already in `SyncFieldState`, and the triggers of
 * version 12 do not know the column.
 */
object Migration12To13 : Migration(12, 13) {
    override fun migrate(db: SupportSQLiteDatabase) {
        if (!Migration9To10.hasColumn(db, "transactions", "repeat_rule")) {
            db.execSQL("ALTER TABLE `transactions` ADD COLUMN `repeat_rule` TEXT")
        }
        val hasExtras = db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'SyncExtraFields'").use { it.moveToFirst() }
        if (!hasExtras) return
        val waiting = "e.tbl = 'transactions' AND e.field = 'repeat_rule' AND e.uuid = transactions.uuid"
        db.execSQL(
            "UPDATE transactions SET repeat_rule = (SELECT substr(e.value, 3, length(e.value) - 4) FROM SyncExtraFields e WHERE $waiting) " +
                "WHERE EXISTS (SELECT 1 FROM SyncExtraFields e WHERE $waiting AND e.value LIKE '[\"%\"]')",
        )
        db.execSQL(
            "DELETE FROM SyncExtraFields WHERE tbl = 'transactions' AND field = 'repeat_rule' " +
                "AND EXISTS (SELECT 1 FROM transactions t WHERE t.uuid = SyncExtraFields.uuid)",
        )
    }
}
