package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.domain.sync.SyncJson

/**
 * Version 16: what each person of a family group sees, and money between Personal and a group (iOS
 * 2027-01-01, docs/family-groups-build.md). All nullable text.
 *
 * - `transactions.family_transfer`: the two rows of a transfer between a group and a person.
 * - `FamilyGroupMembers`: `access` (preset and choices), `place` (that person's own space),
 *   `family_notes` (money asked for, answers), `family_share` (what an adult shows the owner).
 * - `FamilyGroups`: `part_view` (only in a limited person's space), `family_visibility` (the owner's
 *   choices per item), `also_in` (an iCloud group's copy in Google Drive).
 *
 * A value that came before this version waits in `SyncExtraFields` as a JSON list of one item and
 * moves into its column. Nothing is stamped: the triggers are built again after the migrations.
 */
object Migration15To16 : Migration(15, 16) {
    internal class Column(val local: String, val wire: String, val name: String)

    private val columns = listOf(Column("transactions", "transactions", "family_transfer")) +
        listOf("access", "place", "family_notes", "family_share").map { Column("FamilyGroupMembers", "group_members", it) } +
        listOf("part_view", "family_visibility", "also_in").map { Column("FamilyGroups", "groups", it) }

    override fun migrate(db: SupportSQLiteDatabase) = addText(db, columns)

    /** Adds nullable text [columns], with the values that waited for them. */
    internal fun addText(db: SupportSQLiteDatabase, columns: List<Column>) {
        for (column in columns) {
            if (!Migration9To10.hasColumn(db, column.local, column.name)) {
                db.execSQL("ALTER TABLE `${column.local}` ADD COLUMN `${column.name}` TEXT")
            }
        }
        val extras = db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'SyncExtraFields'").use { it.moveToFirst() }
        if (extras) columns.forEach { adopt(db, it) }
    }

    private fun adopt(db: SupportSQLiteDatabase, column: Column) {
        val waiting = db.query(
            "SELECT e.uuid, e.value FROM SyncExtraFields e WHERE e.tbl = ? AND e.field = ? " +
                "AND EXISTS (SELECT 1 FROM ${column.local} r WHERE r.uuid = e.uuid)",
            arrayOf(column.wire, column.name),
        ).use { c -> buildList { while (c.moveToNext()) add(c.getString(0) to c.getString(1)) } }
        if (waiting.isEmpty()) return
        // An update here must not look like an edit made on this phone.
        val hasClock = db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'SyncClock'").use { it.moveToFirst() }
        if (hasClock) db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        for ((uuid, json) in waiting) {
            val text = runCatching { (SyncJson.parse(json) as List<*>).single() as String? }.getOrNull()
            if (text != null) db.execSQL("UPDATE ${column.local} SET ${column.name} = ? WHERE uuid = ?", arrayOf(text, uuid))
            db.execSQL("DELETE FROM SyncExtraFields WHERE tbl = ? AND uuid = ? AND field = ?", arrayOf(column.wire, uuid, column.name))
        }
        if (hasClock) db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
    }
}
