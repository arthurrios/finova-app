package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue

/**
 * The change timeline of a group transaction, with old and new values. Port of the pure part of
 * iOS `GroupChangeLog.swift`.
 *
 * The field clocks only know the LAST change of each field and no values. So each phone also keeps
 * a small local log, never synced: edits made on this phone (iOS: an SQLite trigger) and changes that
 * arrive from the group (after each group sync run, [linesToRecord] compares each row before and
 * after the run, one line per changed field, with the member who made it).
 *
 * Values are text: integers as digits, booleans as "1"/"0", NULL as null. The yes/no fields count
 * null as "0", so an edit form that writes 0 over NULL is no change.
 *
 * Android: the log table, its trigger (iOS `installSQL`) and the read side (`lines(uuid:db:)`) belong
 * to the Room layer and are not here; this file holds what they must write.
 */
object GroupChangeLog {
    const val TABLE = "transactions"

    /** The fields the timeline shows, as wire names. */
    val FIELDS: List<String> = listOf(
        "title", "amount", "date", "category", "type", "credit_card_uuid",
        "is_recurring", "has_installments", "total_installments", SYNC_DELETED_FIELD,
    )

    /** Yes/no fields: null counts as "0". */
    val FLAG_FIELDS: Set<String> = setOf("is_recurring", "has_installments", SYNC_DELETED_FIELD)

    data class Line(
        val atMillis: Long,
        val device: String?,
        val whoUid: String?,
        val field: String,
        val old: String?,
        val new: String?,
    )

    /**
     * Inbound changes of one group run: one line per field whose value changed, per row. New rows are
     * not changes (the timeline starts with "Added by"), and a first pull has no "before". The pure
     * part of iOS `record(_:db:)`; the caller inserts the lines.
     */
    fun linesToRecord(run: GroupRunChanges, now: () -> Long = System::currentTimeMillis): List<Pair<SyncRowKey, Line>> {
        if (run.wasFirstPull) return emptyList()
        return run.changed.filter { it.table == TABLE }.flatMap { key ->
            val before = run.before[key]
            val after = run.after[key]
            if (before == null || before.values.isEmpty() || after == null) emptyList()
            else changedLines(before, after, run.makers[key], now).map { key to it }
        }
    }

    /** One line per timeline field whose value differs. */
    fun changedLines(
        before: SyncRowState,
        after: SyncRowState,
        maker: String?,
        now: () -> Long = System::currentTimeMillis,
    ): List<Line> = FIELDS.mapNotNull { field ->
        val old = text(before.values[field], field)
        val new = text(after.values[field], field)
        if (old == new) return@mapNotNull null
        val clock = after.clocks[field]
        Line(clock?.millis ?: now(), clock?.device, maker, field, old, new)
    }

    private fun text(value: SyncValue?, field: String): String? {
        val raw = when (value) {
            is SyncValue.Int -> value.value.toString()
            is SyncValue.Text -> value.value
            is SyncValue.Bool -> if (value.value) "1" else "0"
            SyncValue.Null, null -> null
        }
        return if (field in FLAG_FIELDS) raw ?: "0" else raw
    }
}
