package com.arthurrios.finova.data.groups

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupChangeLog
import com.arthurrios.finova.domain.groups.GroupRowHistory
import com.arthurrios.finova.domain.groups.GroupRunChanges
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD

/**
 * The local log of group transaction changes and the read side of [GroupRowHistory] (iOS
 * `GroupChangeLog` and `GroupRowHistoryReader`). On this phone only: never synced.
 *
 * Edits made here are written by a trigger, changes from the other phones by [record]. A `date` of
 * the trigger is an epoch day and one from the cloud is in epoch seconds: see [epochDayOrSeconds].
 */
internal object GroupChangeLogStore {
    private const val TRIGGER = "trg_groupchangelog_transactions"

    /** Where a wire field lives on Android. The card is logged as its uuid, as on iOS. */
    private fun expression(field: String, row: String) = when (field) {
        "credit_card_uuid" -> "(SELECT c.uuid FROM credit_cards c WHERE c.id = $row.credit_card_id)"
        SYNC_DELETED_FIELD -> "$row.is_deleted"
        else -> "$row.`$field`"
    }.let { if (field in GroupChangeLog.FLAG_FIELDS) "IFNULL($it, 0)" else it }

    /** On every open, after the clock tables. DROP + CREATE keeps the trigger text current. */
    fun install(db: SupportSQLiteDatabase) {
        val rows = GroupChangeLog.FIELDS.joinToString(" UNION ALL ") {
            "SELECT '$it' AS f, ${expression(it, "OLD")} AS o, ${expression(it, "NEW")} AS n"
        }
        listOf(
            """CREATE TABLE IF NOT EXISTS GroupChangeLog (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                tbl TEXT NOT NULL, uuid TEXT NOT NULL, at_ms INTEGER NOT NULL,
                device TEXT, who_uid TEXT, field TEXT NOT NULL, old_value TEXT, new_value TEXT
            )""",
            "CREATE INDEX IF NOT EXISTS idx_groupchangelog_row ON GroupChangeLog(tbl, uuid)",
            "DROP TRIGGER IF EXISTS $TRIGGER",
            """CREATE TRIGGER $TRIGGER AFTER UPDATE ON transactions
            WHEN (SELECT applying FROM SyncClock WHERE id = 1) = 0 AND NEW.shared_group_id IS NOT NULL AND NEW.uuid IS NOT NULL
            BEGIN
                INSERT INTO GroupChangeLog (tbl, uuid, at_ms, device, who_uid, field, old_value, new_value)
                SELECT '${GroupChangeLog.TABLE}', NEW.uuid, CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER),
                       (SELECT device FROM SyncClock WHERE id = 1), NULL, f, o, n
                  FROM ($rows) WHERE o IS NOT n;
            END""",
        ).forEach(db::execSQL)
    }

    /** What one group run changed on this phone. */
    fun record(db: SupportSQLiteDatabase, run: GroupRunChanges) {
        for ((key, line) in GroupChangeLog.linesToRecord(run)) {
            db.execSQL(
                "INSERT INTO GroupChangeLog (tbl, uuid, at_ms, device, who_uid, field, old_value, new_value) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                arrayOf(key.table, key.id, line.atMillis, line.device, line.whoUid, line.field, line.old, line.new),
            )
        }
    }

    /** The row is gone from this phone, or its first lines are not a person's changes. */
    fun forget(db: SupportSQLiteDatabase, uuid: String) =
        db.execSQL("DELETE FROM GroupChangeLog WHERE tbl = ? AND uuid = ?", arrayOf(GroupChangeLog.TABLE, uuid))

    fun lines(db: SupportSQLiteDatabase, uuid: String): List<GroupChangeLog.Line> = db.query(
        "SELECT at_ms, device, who_uid, field, old_value, new_value FROM GroupChangeLog WHERE tbl = ? AND uuid = ? ORDER BY at_ms, id",
        arrayOf(GroupChangeLog.TABLE, uuid),
    ).use { c ->
        fun text(i: Int) = if (c.isNull(i)) null else c.getString(i)
        buildList { while (c.moveToNext()) add(GroupChangeLog.Line(c.getLong(0), text(1), text(2), c.getString(3), text(4), text(5))) }
    }

    /**
     * The history of one row, or null for a personal row. [table] is `transactions` or
     * `wallet_entries` (the same name here and on the wire).
     */
    fun load(db: SupportSQLiteDatabase, table: String, uuid: String, me: String?, loadGroup: (String) -> FamilyGroup?): GroupRowHistory? {
        val (groupId, maker) = db.query("SELECT shared_group_id, created_by_uid FROM $table WHERE uuid = ? AND shared_group_id IS NOT NULL", arrayOf(uuid))
            .use { c -> if (c.moveToFirst()) c.getString(0) to (if (c.isNull(1)) null else c.getString(1)) else return null }
        val group = loadGroup(groupId) ?: return null
        val clocks = mutableMapOf<String, HybridLogicalClock>()
        db.query("SELECT field, clock FROM SyncFieldState WHERE tbl = ? AND uuid = ?", arrayOf(table, uuid)).use { c ->
            while (c.moveToNext()) HybridLogicalClock.parse(c.getString(1))?.let { clocks[c.getString(0)] = it }
        }
        if (table != GroupChangeLog.TABLE) return GroupRowHistory.build(maker, clocks, group, me)
        // A yes/no field that is "no" today is left out: old iPhone edit forms wrote 0 over nothing
        // on every save, which stamped the field without a real change.
        db.query("SELECT is_recurring, has_installments FROM transactions WHERE uuid = ?", arrayOf(uuid)).use { c ->
            if (c.moveToFirst()) {
                if (c.getLong(0) == 0L) clocks -= "is_recurring"
                if (c.getLong(1) == 0L) clocks -= setOf("has_installments", "total_installments")
            }
        }
        return GroupRowHistory.withLog(GroupRowHistory.build(maker, clocks, group, me), lines(db, uuid), group, me)
    }

    /** A logged `date`: an epoch day (this phone) or epoch seconds (the cloud). No real date is near the limit. */
    fun epochDayOrSeconds(value: Long, zone: java.time.ZoneId): java.time.LocalDate =
        if (value in -1_000_000L..1_000_000L) java.time.LocalDate.ofEpochDay(value)
        else java.time.Instant.ofEpochSecond(value).atZone(zone).toLocalDate()
}
