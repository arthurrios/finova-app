package com.arthurrios.finova.domain.sync

/**
 * The merge rules of docs/cloud-sync-plan.md section 3, as pure code: no database, no network.
 * Port of the iOS `SyncFieldMerge.swift`; the shared cases in `sync-fixtures/` keep the two the same.
 *
 * - R1: fields merge one by one, by clock. The cloud never writes a whole row over a local row.
 *   A local value without a clock is NOT overwritten by the cloud when the values differ.
 * - R2: nothing here can produce a deletion from a missing row or field. A delete is only the
 *   `_deleted` field, with a clock, like any other field.
 */

/** One value on the wire (docs/sync-wire-format.md section 3). */
sealed interface SyncValue {
    data class Int(val value: Long) : SyncValue
    data class Text(val value: String) : SyncValue
    data class Bool(val value: Boolean) : SyncValue
    data object Null : SyncValue
}

/** The name of the delete mark field (docs/sync-wire-format.md section 1). */
const val SYNC_DELETED_FIELD = "_deleted"

/** The wire table of the synced settings (docs/sync-wire-format.md "settings"). */
private const val SETTINGS_TABLE = "settings"

/** One change on the wire: some fields of one row, each with its clock. */
data class SyncChange(
    val table: String,
    val id: String,
    val values: Map<String, SyncValue>,
    val clocks: Map<String, HybridLogicalClock>,
    val schema: kotlin.Int = 1,
)

/** What this device knows about one row. A value with no clock was written before sync existed. */
data class SyncRowState(
    val values: Map<String, SyncValue> = emptyMap(),
    val clocks: Map<String, HybridLogicalClock> = emptyMap(),
) {
    val isDeleted: Boolean get() = values[SYNC_DELETED_FIELD] == SyncValue.Bool(true)
}

/** The result of merging one inbound change into one local row. */
data class SyncMergeOutcome(
    /** Fields to write locally: the inbound value and the inbound clock. */
    val apply: Map<String, Pair<SyncValue, HybridLogicalClock>> = emptyMap(),
    /** Fields where the local side is newer than the cloud: send the local value again. */
    val resend: Set<String> = emptySet(),
    /** Local fields that had no clock and now get one from the inbound change (same value). */
    val adoptClock: Map<String, HybridLogicalClock> = emptyMap(),
    /** Local fields with no clock that differ from the cloud: keep local, stamp a NEW clock, send it. */
    val stampAndResend: Set<String> = emptySet(),
    /** Inbound fields ignored because they had no valid clock. */
    val rejected: Set<String> = emptySet(),
) {
    val changesLocalRow: Boolean get() = apply.isNotEmpty()
}

object SyncFieldMerge {
    /** Merges an inbound change into the local state of the same row ([local] null: this device does not have it). */
    fun merge(local: SyncRowState?, inbound: SyncChange): SyncMergeOutcome {
        val row = local ?: SyncRowState()
        val apply = mutableMapOf<String, Pair<SyncValue, HybridLogicalClock>>()
        val resend = mutableSetOf<String>()
        val adopt = mutableMapOf<String, HybridLogicalClock>()
        val stamp = mutableSetOf<String>()
        val rejected = mutableSetOf<String>()

        for ((field, value) in inbound.values) {
            val inboundClock = inbound.clocks[field]
            if (inboundClock == null) {
                // A value without a clock can not be ordered, so it never wins.
                rejected += field
                continue
            }
            val localClock = row.clocks[field]
            if (localClock == null) {
                val localValue = row.values[field]
                when {
                    // This device never had this field: take it.
                    !row.values.containsKey(field) -> apply[field] = value to inboundClock
                    // Same value, written before sync: just learn its clock.
                    localValue == value -> adopt[field] = inboundClock
                    // A setting with no clock was never edited here: it is a value held from before
                    // sync. Any clocked value beats it (iOS SyncFieldMerge, SyncedSettings).
                    inbound.table == SETTINGS_TABLE -> apply[field] = value to inboundClock
                    // A legacy local value that differs: keep local, give it a new clock, send it.
                    else -> stamp += field
                }
                continue
            }
            when {
                // Two "oldest" clocks (a setting the app decided, a seeded built-in): neither was
                // edited, so the device id must not decide. The cloud keeps the value it has
                // (iOS SyncFieldMerge; real-device run 4, 2026-12-10).
                localClock.millis == 0L && inboundClock.millis == 0L && inboundClock != localClock ->
                    apply[field] = value to inboundClock
                inboundClock > localClock -> apply[field] = value to inboundClock
                inboundClock < localClock -> resend += field
                // Equal clocks: the same change seen twice. Nothing to do.
            }
        }
        return SyncMergeOutcome(apply, resend, adopt, stamp, rejected)
    }

    /** Applies an outcome to a row state. `stampAndResend` fields get [newClock]. */
    fun applying(outcome: SyncMergeOutcome, row: SyncRowState?, newClock: () -> HybridLogicalClock): SyncRowState {
        val values = (row?.values ?: emptyMap()).toMutableMap()
        val clocks = (row?.clocks ?: emptyMap()).toMutableMap()
        for ((field, entry) in outcome.apply) {
            values[field] = entry.first
            clocks[field] = entry.second
        }
        clocks.putAll(outcome.adoptClock)
        for (field in outcome.stampAndResend) clocks[field] = newClock()
        return SyncRowState(values, clocks)
    }
}

/** The mass-delete brake of plan section 3.4. */
object SyncDeleteBrake {
    const val MAX_DELETES_PER_BATCH = 50
    const val MAX_DELETE_SHARE = 0.20
    /** The share rule starts at this many deletes, so deleting 1 of 4 rows does not ask. */
    const val MIN_DELETES_FOR_SHARE_RULE = 10

    /** True when an inbound batch would delete so many live rows that sync must stop, back up, and ask. */
    fun mustAsk(deletes: kotlin.Int, liveRows: kotlin.Int): Boolean {
        if (deletes <= 0) return false
        if (deletes > MAX_DELETES_PER_BATCH) return true
        if (deletes < MIN_DELETES_FOR_SHARE_RULE || liveRows <= 0) return false
        return deletes.toDouble() / liveRows > MAX_DELETE_SHARE
    }
}

/** When an inbound change is big enough to take a backup first (plan case C18). */
object SyncBigChange {
    const val MIN_ROWS = 10
    const val MIN_SHARE = 0.30

    fun needsBackup(changedRows: kotlin.Int, liveRows: kotlin.Int): Boolean {
        if (liveRows <= 0 || changedRows < MIN_ROWS) return false
        return changedRows.toDouble() / liveRows >= MIN_SHARE
    }
}
