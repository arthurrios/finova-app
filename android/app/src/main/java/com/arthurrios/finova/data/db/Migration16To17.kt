package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 17: `credit_cards.accounts`, which account a card belongs to, by statement
 * (`CardAccountHistory`, iOS 2027-01-01). Nullable text: null is the main account, as before.
 *
 * A value that came before this version waits in `SyncExtraFields` and moves into the column.
 */
object Migration16To17 : Migration(16, 17) {
    override fun migrate(db: SupportSQLiteDatabase) =
        Migration15To16.addText(db, listOf(Migration15To16.Column("credit_cards", "credit_cards", "accounts")))
}
