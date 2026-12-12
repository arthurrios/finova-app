package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 11: `user_settings.balance_history_start`, the month the balance starts from (synced
 * setting `balanceHistoryStart`). Nullable, no backfill: null means "all history", which is what
 * Android always counted. Guarded, so a file that already has the column is left alone.
 */
object Migration10To11 : Migration(10, 11) {
    override fun migrate(db: SupportSQLiteDatabase) {
        val has = db.query("SELECT name FROM pragma_table_info('user_settings')").use { c ->
            buildSet { while (c.moveToNext()) add(c.getString(0)) }
        }
        if ("balance_history_start" !in has) {
            db.execSQL("ALTER TABLE `user_settings` ADD COLUMN `balance_history_start` INTEGER")
        }
    }
}
