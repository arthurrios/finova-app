package com.arthurrios.finova.data.sync

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncRowKey

/**
 * The second set of sent marks of a group that moves from an older Drive folder to slot files. The
 * owner's phone syncs both places until every member moved. `SyncFieldState.dirty` is the mark of the
 * place the group is registered at; the older folder's marks are here: the clock it holds per field.
 * (iOS keeps `SyncSent` per place.)
 */
internal class GroupBridgeMarks(private val db: SupportSQLiteDatabase, private val groupId: String) {
    init {
        db.execSQL(
            """CREATE TABLE IF NOT EXISTS GroupBridgeSent (
                space TEXT NOT NULL, tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, clock TEXT NOT NULL,
                PRIMARY KEY (space, tbl, uuid, field)) WITHOUT ROWID""",
        )
    }

    /** The move starts: the older folder holds what is clean now. [filter]: the group's clocks. */
    fun start(filter: SyncSpaceSql.Filter) {
        forget()
        db.execSQL(
            """INSERT INTO GroupBridgeSent (space, tbl, uuid, field, clock)
               SELECT ?, s.tbl, s.uuid, s.field, s.clock FROM SyncFieldState s WHERE s.dirty = 0 AND ${filter.sql}""",
            (listOf<Any?>(groupId) + filter.args).toTypedArray(),
        )
    }

    fun forget() = db.execSQL("DELETE FROM GroupBridgeSent WHERE space = ?", arrayOf(groupId))

    /** The fields the older folder does not hold yet, in table and row order. */
    fun unsent(filter: SyncSpaceSql.Filter): Map<SyncRowKey, Set<String>> {
        val out = linkedMapOf<SyncRowKey, MutableSet<String>>()
        db.query(
            """SELECT s.tbl, s.uuid, s.field FROM SyncFieldState s
                WHERE NOT EXISTS (SELECT 1 FROM GroupBridgeSent b WHERE b.space = ? AND b.tbl = s.tbl AND b.uuid = s.uuid
                                     AND b.field = s.field AND b.clock >= s.clock)
                  AND ${filter.sql} ORDER BY s.tbl, s.uuid""",
            (listOf<Any?>(groupId) + filter.args).toTypedArray(),
        ).use { c -> while (c.moveToNext()) out.getOrPut(SyncRowKey(c.getString(0), c.getString(1))) { mutableSetOf() } += c.getString(2) }
        return out
    }

    /** The older folder holds [clock] for the field. */
    fun note(key: SyncRowKey, field: String, clock: String) = db.execSQL(
        "INSERT OR REPLACE INTO GroupBridgeSent (space, tbl, uuid, field, clock) VALUES (?, ?, ?, ?, ?)",
        arrayOf(groupId, key.table, key.id, field, clock),
    )

    fun markSent(changes: List<SyncChange>) {
        for (change in changes) {
            val key = SyncRowKey(change.table, change.id)
            for ((field, clock) in change.clocks) note(key, field, clock.toString())
            // `*` is sent when every field it covers went out at least as new as it.
            change.clocks.values.minOrNull()?.let { oldest ->
                db.execSQL(
                    """INSERT OR REPLACE INTO GroupBridgeSent (space, tbl, uuid, field, clock)
                       SELECT ?, tbl, uuid, field, clock FROM SyncFieldState WHERE tbl = ? AND uuid = ? AND field = ? AND clock <= ?""",
                    arrayOf(groupId, key.table, key.id, SyncFieldClocks.ALL_FIELDS, oldest.toString()),
                )
            }
        }
    }
}

/** Clears "not sent" for what the cloud showed in a first full pull. */
internal object GroupHeldMarks {
    fun note(
        db: SupportSQLiteDatabase,
        held: Map<SyncRowKey, Map<String, HybridLogicalClock>>,
        clocksOf: (SyncRowKey) -> Map<String, HybridLogicalClock>?,
    ) {
        for ((key, clocks) in held) {
            val unsent = db.query("SELECT field FROM SyncFieldState WHERE tbl = ? AND uuid = ? AND dirty = 1", arrayOf(key.table, key.id))
                .use { c -> buildSet { while (c.moveToNext()) add(c.getString(0)) } }
            if (unsent.isEmpty()) continue
            for ((field, clock) in clocks) {
                if (field in unsent) db.execSQL(
                    "UPDATE SyncFieldState SET dirty = 0 WHERE tbl = ? AND uuid = ? AND field = ? AND clock <= ?",
                    arrayOf(key.table, key.id, field, clock.toString()),
                )
            }
            // `*` covers every field of the row: clean only when the cloud holds them all.
            if (SyncFieldClocks.ALL_FIELDS !in unsent) continue
            val mine = clocksOf(key) ?: continue
            if (mine.isNotEmpty() && mine.all { (field, clock) -> clocks[field]?.let { it >= clock } == true }) {
                db.execSQL(
                    "UPDATE SyncFieldState SET dirty = 0 WHERE tbl = ? AND uuid = ? AND field = ?",
                    arrayOf(key.table, key.id, SyncFieldClocks.ALL_FIELDS),
                )
            }
        }
    }
}
