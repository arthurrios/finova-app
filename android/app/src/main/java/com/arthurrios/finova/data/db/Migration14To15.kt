package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 15: `FamilyGroupMembers.photo`, each member's small profile photo (`GroupMemberPhotos`, as
 * iOS). Nullable, base64 text. A photo that came before this version waits in `SyncExtraFields` as a
 * JSON list of one text, where `SyncJson` writes `/` as `\/`; it moves into the column.
 *
 * The version before also refused the photos of the other members (`GroupChangeGuard`) and moved its
 * pull position past them, so every group is read once more from the start.
 */
object Migration14To15 : Migration(14, 15) {
    override fun migrate(db: SupportSQLiteDatabase) {
        if (!Migration9To10.hasColumn(db, "FamilyGroupMembers", "photo")) {
            db.execSQL("ALTER TABLE `FamilyGroupMembers` ADD COLUMN `photo` TEXT")
        }
        if (hasTable(db, "SyncExtraFields")) {
            val waiting = "e.tbl = 'group_members' AND e.field = 'photo' AND e.uuid = FamilyGroupMembers.uuid"
            db.execSQL(
                "UPDATE FamilyGroupMembers SET photo = (SELECT replace(substr(e.value, 3, length(e.value) - 4), '\\/', '/') FROM SyncExtraFields e WHERE $waiting) " +
                    "WHERE EXISTS (SELECT 1 FROM SyncExtraFields e WHERE $waiting AND e.value LIKE '[\"%\"]')",
            )
            db.execSQL("DELETE FROM SyncExtraFields WHERE tbl = 'group_members' AND field = 'photo'")
        }
        if (hasTable(db, "SyncState")) db.execSQL("DELETE FROM SyncState WHERE key LIKE 'sync_pull_token@%:group:%'")
    }

    private fun hasTable(db: SupportSQLiteDatabase, name: String): Boolean =
        db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '$name'").use { it.moveToFirst() }
}
