package com.arthurrios.finova.data.sync

import android.content.ContentValues
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.FreshStartStore
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncJoinChoice
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncRowWrite
import com.arthurrios.finova.domain.sync.SyncSpace
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.sync.SyncValue
import java.time.ZoneId

/**
 * The `SyncLocalStore` of the app: the account's Room database. Port of the iOS `DatabaseSyncStore`
 * (one cloud: Google Drive).
 *
 * - Values: the travelling columns of `SyncFieldClocks.tables`, turned into what iOS sends by
 *   `WireValues` (days, months, milliseconds, yes/no, links as uuids).
 * - Clocks: `SyncFieldState`. The clock of a field is the larger of its own row and the `*` row.
 * - Inbound rows are written with `SyncClock.applying = 1`, so the triggers stamp nothing; this file
 *   writes the arriving clocks itself, in the same transaction as the rows and the pull position.
 * - Fields and tables Android does not have (settings, iOS-only columns) are kept in
 *   `SyncExtraFields` and sent again with the row: a device never drops a field it does not know.
 * - A link whose row has not arrived yet is kept there too, and set once that row is in.
 * - Dates and months from another device are kept as they came (`SyncWireOriginals`): while the
 *   day or month here is still the one read from them, that exact value is sent again. So Android
 *   never moves an iPhone's 22:30 to noon, or an iPhone's month anchor to this phone's zone, and a
 *   phone in another zone cannot shift the date on the iPhone (Arthur, 2026-12-12: fix dates first).
 * - One database per account on Android, so no `user_id` filter is needed.
 * - One store per SPACE (family groups, iOS `DatabaseSyncStore.space`). Personal (the default) =
 *   rows with no `shared_group_id`; a group = that group's rows, whoever made them. Every row read
 *   goes through [scope], every clock read through [clockFilter]: the personal store never reads,
 *   counts or sends a group row, and a group store never a personal one. A group has its own state
 *   keys (first full pull = its hydration mark, pull position, generation), and `created_by_uid`
 *   travels in a group only. Sent marks: Android syncs to one cloud, so a field's `dirty` flag is
 *   its sent mark (iOS keeps `SyncSent` per cloud); a uuid lives in one space only, so a mark never
 *   crosses spaces.
 */
class RoomSyncStore(
    private val database: FinovaDatabase,
    override val account: String,
    private val zone: ZoneId = ZoneId.systemDefault(),
    private val backup: (String) -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis,
    /** The app's currency setting: its effective code, and how to adopt the account's. */
    private val currency: CurrencySetting? = null,
    /** The personal space of [account], or one family group. */
    val space: SyncSpace = SyncSpace.Personal,
    /**
     * A group that moves: this store is for the older Drive folder, kept in step next to the place the
     * group is registered at. It has its own state and sent marks ([GroupBridgeMarks]).
     */
    private val bridge: Boolean = false,
    /**
     * The inbox of a limited person's part (`FamilyDriveParts`), on the owner's phone: its own read position,
     * and what it writes is still to be sent to the group.
     */
    private val part: String? = null,
) : FreshStartStore {
    interface CurrencySetting {
        /** The code the app uses now (a pick, or the phone's). */
        val effective: String
        /** The code the user picked, or "auto". */
        val stored: String
        fun adopt(code: String)
    }

    private val db: SupportSQLiteDatabase get() = database.openHelper.writableDatabase

    /** Rows per write transaction while applying inbound changes. */
    var writeBatchSize = 50

    /** Rows that could not be written. Logged; the rest of the page is still applied. */
    val skippedRows = mutableListOf<Pair<SyncRowKey, String>>()

    // Set before init: promoteKnownExtras() reads it, and Kotlin sets fields top to bottom.
    private val columnCache = mutableMapOf<String, Map<String, Column>>()

    private val bridgeMarks by lazy { GroupBridgeMarks(db, requireNotNull(space.groupId)) }

    init {
        db.execSQL(
            """CREATE TABLE IF NOT EXISTS SyncExtraFields (
                tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL,
                PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID""",
        )
        // The wire value of a date or month as another device sent it, and the local value it was read as.
        db.execSQL(
            """CREATE TABLE IF NOT EXISTS SyncWireOriginals (
                tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL,
                wire INTEGER NOT NULL, local INTEGER NOT NULL,
                PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID""",
        )
        // Settings and the old-table promotion are personal: a group space has neither.
        if (space == SyncSpace.Personal) personalInit()
    }

    private fun personalInit() {
        promoteKnownExtras()
        database.runInTransaction {
            // An offset from before sync gets its row with no clock (iOS backfill), and settings kept
            // from the cloud before Android read them reach `user_settings` now.
            SyncedSettings.backfill(db)
            SyncedSettings.applyToUserSettings(db, zone)
            // Only after a full download: a new device never offers its phone's currency first.
            // Only a currency the user picked here (not "auto", the phone's language).
            if (firstPullDone) currency?.takeIf { it.stored != com.arthurrios.finova.data.UserSettingsStore.CURRENCY_AUTO }?.let { SyncedSettings.backfillCurrency(db, it.effective) }
        }
        adoptAccountCurrency()
    }

    /** The account's currency becomes this device's (also when it was "auto": the phone's language). */
    private fun adoptAccountCurrency() {
        val setting = currency ?: return
        val account = SyncedSettings.storedAccountCurrency(db) ?: return
        if (setting.stored == account) return
        // A pick made in Settings wins everywhere. A value a device only offered is taken by a device on
        // "auto", never over this device's own pick (two existing devices each offer theirs at first).
        if (SyncedSettings.isCurrencyEdited(db) || setting.stored == com.arthurrios.finova.data.UserSettingsStore.CURRENCY_AUTO) setting.adopt(account)
    }

    /**
     * Rows of a table Android did not sync before (the wallets, 2.0) were kept whole in
     * `SyncExtraFields`. Now that the table syncs, they become real rows, once: their clocks are
     * already here, so a later pull would see nothing new and never write them. Written with
     * `applying = 1`, so no trigger stamps a local edit.
     */
    private fun promoteKnownExtras() {
        database.runInTransaction {
            db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
            try {
                for (table in spaceTables) {
                    val wireFields = travelling(table).values.toSet()
                    val uuids = db.query(
                        "SELECT DISTINCT e.uuid FROM SyncExtraFields e WHERE e.tbl = ? " +
                            "AND NOT EXISTS (SELECT 1 FROM ${table.local} r WHERE r.uuid = e.uuid)",
                        arrayOf(table.wire),
                    ).use { c -> buildList { while (c.moveToNext()) add(c.getString(0)) } }
                    for (uuid in uuids) {
                        val key = SyncRowKey(table.wire, uuid)
                        val state = row(key) ?: continue
                        if (state.values.keys.none { it in wireFields }) continue
                        // The fields that now have a column leave SyncExtraFields; `apply` puts back
                        // only what still has no column (and links whose row is not here yet).
                        db.execSQL("DELETE FROM SyncExtraFields WHERE tbl = ? AND uuid = ?", arrayOf(table.wire, uuid))
                        apply(SyncRowWrite(key, state, emptySet(), emptySet()))
                    }
                }
                resolvePendingLinks()
            } finally {
                db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
            }
        }
    }

    private fun keepsOriginal(kind: WireValues.Kind) = kind == WireValues.Kind.DAY || kind == WireValues.Kind.MONTH

    private fun originals(key: SyncRowKey): Map<String, Pair<Long, Long>> =
        db.query("SELECT field, wire, local FROM SyncWireOriginals WHERE tbl = ? AND uuid = ?", arrayOf(key.table, key.id)).use { c ->
            buildMap { while (c.moveToNext()) put(c.getString(0), c.getLong(1) to c.getLong(2)) }
        }

    private fun rememberOriginal(key: SyncRowKey, field: String, value: SyncValue, local: Any?) {
        val wire = (value as? SyncValue.Int)?.value
        val read = (local as? Number)?.toLong()
        if (wire != null && read != null) {
            db.execSQL(
                "INSERT OR REPLACE INTO SyncWireOriginals (tbl, uuid, field, wire, local) VALUES (?, ?, ?, ?, ?)",
                arrayOf(key.table, key.id, field, wire, read),
            )
        } else {
            db.execSQL("DELETE FROM SyncWireOriginals WHERE tbl = ? AND uuid = ? AND field = ?", arrayOf(key.table, key.id, field))
        }
    }

    private class Column(val notNull: Boolean, val hasDefault: Boolean, val primaryKey: Boolean, val type: String)


    private fun columns(table: String): Map<String, Column> = columnCache.getOrPut(table) {
        db.query("SELECT name, \"notnull\", dflt_value, pk, type FROM pragma_table_info('$table')").use { c ->
            buildMap {
                while (c.moveToNext()) {
                    put(c.getString(0), Column(c.getInt(1) == 1, !c.isNull(2), c.getInt(3) > 0, c.getString(4).uppercase()))
                }
            }
        }
    }

    /** A synced table of THIS space. Null for a table the space does not sync. */
    private fun table(wire: String) =
        if (!space.includes(wire)) null else SyncFieldClocks.tables.firstOrNull { it.wire == wire }

    /** The synced tables of this space. */
    private val spaceTables: List<SyncFieldClocks.Table>
        get() = SyncFieldClocks.tables.filter { space.includes(it.wire) } // a getter: init reads it

    /**
     * The travelling columns this database really has: local column → wire field. In a group
     * `created_by_uid` travels too (it drives `GroupChangeGuard`); set once at insert, so the `*`
     * clock covers it. Personal sync does not send it (the personal wire is unchanged).
     */
    private fun travelling(table: SyncFieldClocks.Table): Map<String, String> {
        val existing = columns(table.local)
        val base = table.columns.filterKeys { it in existing }
        return if (space.groupId != null && CREATED_BY in existing) base + (CREATED_BY to CREATED_BY) else base
    }

    private fun hasGroupColumn(localTable: String) = GROUP_COLUMN in columns(localTable)

    /** THE row filter of this space for a local table. */
    private fun scope(localTable: String, alias: String? = null) = SyncSpaceSql.rowScope(space, hasGroupColumn(localTable), alias)

    /** The clocks (`SyncFieldState s`) of this space. */
    private val clockFilter: SyncSpaceSql.Filter
        get() = SyncSpaceSql.clockFilter(space, spaceTables.map { SyncSpaceSql.Table(it.wire, it.local, hasGroupColumn(it.local)) })

    private fun linkFields(table: SyncFieldClocks.Table): Map<String, String> =
        travelling(table).filterKeys { it in WireValues.linkTargets }.entries.associate { (local, wire) -> wire to local }

    // State

    /** "sync_<name>@drive:<account>" for personal (as before), "sync_<name>@drive:group:<id>:<account>" for a group. */
    private fun stateKey(name: String) = SyncSpaceSql.stateKey(
        space,
        when {
            bridge -> SyncSpaceSql.BRIDGE + name
            part != null -> SyncSpaceSql.part(part) + name
            else -> name
        },
        account,
    )

    private fun state(name: String): String? =
        db.query("SELECT value FROM SyncState WHERE key = ?", arrayOf(stateKey(name))).use { if (it.moveToFirst()) it.getString(0) else null }

    private fun setState(name: String, value: String?) {
        if (value == null) db.execSQL("DELETE FROM SyncState WHERE key = ?", arrayOf(stateKey(name)))
        else db.execSQL("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?)", arrayOf(stateKey(name), value))
    }

    /** The space was read in full once (its hydration mark). Per space: a group has its own. */
    override val firstPullDone: Boolean get() = state("first_pull_done") == "1"
    override val pullToken: String? get() = state("pull_token")

    // Read

    override fun row(key: SyncRowKey): SyncRowState? {
        // A table this space does not sync has no row here (a group never reads a personal setting).
        if (!space.includes(key.table)) return null
        val values = mutableMapOf<String, SyncValue>()
        var found = false
        val table = table(key.table)
        val localLinks = mutableSetOf<String>()
        val madeHere = mutableSetOf<String>()

        if (table != null) {
            val cols = travelling(table)
            val originals = originals(key)
            val group = if (hasGroupColumn(table.local)) GROUP_COLUMN else "NULL"
            db.query("SELECT ${cols.keys.joinToString()}, $group FROM ${table.local} WHERE uuid = ? LIMIT 1", arrayOf(key.id)).use { c ->
                if (c.moveToFirst()) {
                    // A row of another space on this device is not this store's row.
                    if (!SyncSpaceSql.inSpace(space, c.getString(cols.size))) return null
                    found = true
                    cols.entries.forEachIndexed { index, (local, wire) ->
                        val raw = c.raw(index)
                        val kind = WireValues.kind(table.local, local)
                        values[wire] = if (kind == WireValues.Kind.LINK) {
                            val uuid = (raw as? Long)?.let { uuidOf(WireValues.linkTargets.getValue(local), it) }
                            if (uuid != null) localLinks += wire
                            uuid?.let { SyncValue.Text(it) } ?: SyncValue.Null
                        } else {
                            val original = originals[wire]
                            if (keepsOriginal(kind) && original != null && (raw as? Number)?.toLong() == original.second) {
                                SyncValue.Int(original.first) // unchanged here: the value as it came
                            } else {
                                WireValues.toWire(kind, raw, zone).also { if (kind == WireValues.Kind.DAY) madeHere += wire }
                            }
                        }
                    }
                }
            }
        }
        // Each day of a repeat has its own second (`RepeatRule.wireSeconds`).
        (values["repeat_rule"] as? SyncValue.Text)?.let { rule ->
            val seconds = RepeatRule.wireSeconds(rule.value)
            for (field in madeHere) (values[field] as? SyncValue.Int)?.let { values[field] = SyncValue.Int(it.value + seconds) }
        }
        db.query("SELECT field, value FROM SyncExtraFields WHERE tbl = ? AND uuid = ?", arrayOf(key.table, key.id)).use { c ->
            while (c.moveToNext()) {
                val field = c.getString(0)
                if (field in localLinks) continue // the link is set locally now
                decode(c.getString(1))?.let { values[field] = it; found = true }
            }
        }

        var star: HybridLogicalClock? = null
        val own = mutableMapOf<String, HybridLogicalClock>()
        db.query("SELECT field, clock FROM SyncFieldState WHERE tbl = ? AND uuid = ?", arrayOf(key.table, key.id)).use { c ->
            while (c.moveToNext()) {
                val clock = HybridLogicalClock.parse(c.getString(1)) ?: continue
                if (c.getString(0) == SyncFieldClocks.ALL_FIELDS) star = clock else own[c.getString(0)] = clock
            }
        }
        // A hard-deleted row: only its `_deleted` clock is left.
        if (!found) {
            val deleted = own[SYNC_DELETED_FIELD] ?: return null
            return SyncRowState(mapOf(SYNC_DELETED_FIELD to SyncValue.Bool(true)), mapOf(SYNC_DELETED_FIELD to deleted))
        }
        val clocks = values.keys.mapNotNull { field ->
            listOfNotNull(own[field], star).maxOrNull()?.let { field to it }
        }.toMap()
        return SyncRowState(SyncFieldClocks.withoutUnknownLateFields(key.table, values, clocks), clocks)
    }

    private fun Cursor.raw(index: Int): Any? = when (getType(index)) {
        Cursor.FIELD_TYPE_NULL -> null
        Cursor.FIELD_TYPE_INTEGER -> getLong(index)
        Cursor.FIELD_TYPE_FLOAT -> getDouble(index).toLong()
        else -> getString(index)
    }

    private fun uuidOf(localTable: String, id: Long): String? =
        db.query("SELECT uuid FROM $localTable WHERE id = ?", arrayOf(id)).use { if (it.moveToFirst()) it.getString(0) else null }

    private fun idOf(localTable: String, uuid: String): Long? =
        db.query("SELECT id FROM $localTable WHERE uuid = ? LIMIT 1", arrayOf(uuid)).use { if (it.moveToFirst()) it.getLong(0) else null }

    /** Every row of this space, deleted ones too. */
    fun allRows(): Map<SyncRowKey, SyncRowState> = spaceTables.filter { it.wire != DeleteAct.WIRE }.flatMap { table ->
        val scope = scope(table.local)
        db.query("SELECT uuid FROM ${table.local} WHERE uuid IS NOT NULL AND ${scope.sql}", scope.args.toTypedArray())
            .use { c -> buildList { while (c.moveToNext()) add(SyncRowKey(table.wire, c.getString(0))) } }
    }.mapNotNull { key -> row(key)?.let { key to it } }.toMap()

    override fun deleteNotes() = if (space.includes(DeleteAct.WIRE)) DeleteAct.covers(db, space) else emptyList()

    override fun liveRowCount(): Int = spaceTables.filter { it.wire != DeleteAct.WIRE }.sumOf { table ->
        val scope = scope(table.local)
        db.query("SELECT COUNT(*) FROM ${table.local} WHERE is_deleted = 0 AND uuid IS NOT NULL AND ${scope.sql}", scope.args.toTypedArray())
            .use { if (it.moveToFirst()) it.getInt(0) else 0 }
    }

    // Write

    override fun commit(writes: List<SyncRowWrite>, pullToken: String, firstPullDone: Boolean) {
        val ordered = writes.sortedBy { APPLY_ORDER.indexOf(it.key.table).let { i -> if (i < 0) Int.MAX_VALUE else i } }
        val chunks = ordered.chunked(writeBatchSize.coerceAtLeast(1)).ifEmpty { listOf(emptyList()) }
        chunks.forEachIndexed { index, batch ->
            val isLast = index == chunks.lastIndex
            database.runInTransaction {
                db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
                try {
                    batch.forEach(::apply)
                    if (isLast) resolvePendingLinks()
                    // Where the app reads them (iOS `settingsApplied`): the balance offset and start.
                    if (isLast && space == SyncSpace.Personal && writes.any { it.key.table == SyncFieldClocks.SETTINGS }) {
                        SyncedSettings.applyToUserSettings(db, zone)
                        adoptAccountCurrency()
                    }
                    advanceLocalClock(batch.flatMap { it.row.clocks.values })
                    if (isLast) {
                        setState("pull_token", pullToken)
                        if (firstPullDone) setState("first_pull_done", "1")
                    }
                } finally {
                    db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
                }
            }
        }
    }

    private fun apply(write: SyncRowWrite) {
        val key = write.key
        // A table this space does not sync: nothing is kept, not even a clock. A row sent into a
        // group under a personal-only table must never touch personal clocks (and the reverse).
        if (!space.includes(key.table)) {
            skip(key, "the table is not synced in this space")
            return
        }
        val extras = mutableMapOf<String, SyncValue>()
        val pending = mutableMapOf<String, SyncValue>()
        val table = table(key.table)

        if (table != null) {
            val existing = columns(table.local)
            val byWire = travelling(table).entries.associate { (local, wire) -> wire to local }
            val values = ContentValues()
            for ((field, value) in write.row.values) {
                val column = byWire[field]
                if (column == null) {
                    extras[field] = value
                    continue
                }
                val kind = WireValues.kind(table.local, column)
                if (kind == WireValues.Kind.LINK) {
                    val target = (value as? SyncValue.Text)?.value
                    val id = target?.let { idOf(WireValues.linkTargets.getValue(column), it) }
                    if (target != null && id == null) {
                        // The linked row has not arrived yet: kept, and set by resolvePendingLinks.
                        pending[field] = value
                        if (existing[column]?.notNull == true) values.put(column, 0L) else values.putNull(column)
                    } else {
                        values.putAny(column, id)
                        deleteExtra(key, field)
                    }
                } else {
                    val local = WireValues.toLocal(kind, value, zone)
                    // An empty value for a column Android requires (iOS may leave the budget month
                    // empty): keep what the row has, or let `insert` fill it.
                    if (local == null && existing[column]?.notNull == true) continue
                    if (keepsOriginal(kind)) rememberOriginal(key, field, value, local)
                    values.putAny(column, local)
                }
            }
            val group = if (hasGroupColumn(table.local)) GROUP_COLUMN else "NULL"
            val held = db.query("SELECT $group FROM ${table.local} WHERE uuid = ? LIMIT 1", arrayOf(key.id)).use {
                if (it.moveToFirst()) Held(it.getString(0)) else null
            }
            // Never overwritten: a uuid held by a row of another space stays as it is.
            if (held != null && !SyncSpaceSql.inSpace(space, held.group)) {
                skip(key, "the uuid belongs to another space on this device")
                return
            }
            val exists = held != null
            when {
                exists -> {
                    val scope = scope(table.local)
                    if (values.size() > 0 &&
                        db.update(table.local, SQLiteDatabase.CONFLICT_ABORT, values, "uuid = ? AND ${scope.sql}", (listOf<Any?>(key.id) + scope.args).toTypedArray()) < 0
                    ) {
                        skip(key, "update failed")
                    }
                }
                // Only a delete mark for a row this device never had: keep the clock, make no row.
                write.row.isDeleted && values.size() <= 1 -> Unit
                else -> if (!insert(key, table, values, existing)) return
            }
            // Android keeps a "has costs" flag; iOS has costs when one cost field is set.
            if (table.local == "wallet_entries") {
                db.execSQL(
                    "UPDATE wallet_entries SET has_costs = (spread_micros IS NOT NULL OR fee_bps IS NOT NULL " +
                        "OR fixed_fee_minor IS NOT NULL) WHERE uuid = ?",
                    arrayOf(key.id),
                )
            }
        } else {
            extras += write.row.values
        }

        for ((field, value) in extras + pending) {
            db.execSQL(
                "INSERT OR REPLACE INTO SyncExtraFields (tbl, uuid, field, value) VALUES (?, ?, ?, ?)",
                arrayOf(key.table, key.id, field, encode(value)),
            )
        }
        for ((field, clock) in write.row.clocks) {
            // The older folder holds this value now; the new files do not.
            val fromBridge = bridge && field in write.clean
            if (fromBridge) bridgeMarks.note(key, field, clock.toString())
            val dirty: Int? = if (fromBridge || part != null && field in write.clean) 1 else when (field) {
                in write.dirty -> 1
                in write.clean -> 0
                else -> null
            }
            // No upsert: SQLite 3.18 (Android 8) has none (docs/sync-wire-format.md section 7).
            val updated = db.compileStatement(
                "UPDATE SyncFieldState SET clock = ?, dirty = COALESCE(?, dirty) WHERE tbl = ? AND uuid = ? AND field = ?",
            ).use { s ->
                s.bindString(1, clock.toString())
                if (dirty == null) s.bindNull(2) else s.bindLong(2, dirty.toLong())
                s.bindString(3, key.table); s.bindString(4, key.id); s.bindString(5, field)
                s.executeUpdateDelete()
            }
            if (updated == 0) {
                db.execSQL(
                    "INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, ?)",
                    arrayOf(key.table, key.id, field, clock.toString(), dirty ?: 0),
                )
            }
        }
    }

    /** Inserts a row this device does not have yet. Required columns iOS does not send get local values. */
    private fun insert(key: SyncRowKey, table: SyncFieldClocks.Table, values: ContentValues, existing: Map<String, Column>): Boolean {
        values.put("uuid", key.id)
        // A group row is in the group's space, and belongs to the member who made it, else to this account.
        space.groupId?.let { id ->
            if (GROUP_COLUMN in existing) values.put(GROUP_COLUMN, id)
            if (CREATED_BY in existing && values.getAsString(CREATED_BY) == null) values.put(CREATED_BY, account)
        }
        for ((name, column) in existing) {
            if (values.containsKey(name) || !column.notNull || column.hasDefault) continue
            if (column.primaryKey && column.type == "INTEGER" && name == "id") continue
            when {
                // iOS may leave the budget month empty: the month of the date, as Android always stores one.
                name == "budget_month" -> values.getAsLong("date")?.let {
                    val day = java.time.LocalDate.ofEpochDay(it)
                    values.put(name, day.year * 100 + day.monthValue)
                }
                name == "created_at" || name == "updated_at" ->
                    values.put(name, if (table.local == "categories") now() / 1000 else now())
                name == "business_day_rule" -> values.put(name, "exact")
                name == "card_color" -> values.put(name, "blue")
                name == "sync_status" -> values.put(name, "pending")
                column.type == "TEXT" -> values.put(name, "")
                else -> values.put(name, 0L)
            }
            if (!values.containsKey(name)) {
                skip(key, "missing required field $name")
                return false
            }
        }
        val id = runCatching { db.insert(table.local, SQLiteDatabase.CONFLICT_ABORT, values) }.getOrElse { -1L }
        if (id < 0) {
            skip(key, "insert failed (a unique key may be held by another row)")
            return false
        }
        return true
    }

    /** Links that arrived before their row: set them now that the row may be here. */
    private fun resolvePendingLinks() {
        for (table in spaceTables) {
            val links = linkFields(table)
            if (links.isEmpty()) continue
            val marks = links.keys.joinToString { "?" }
            val rows = db.query(
                "SELECT uuid, field, value FROM SyncExtraFields WHERE tbl = ? AND field IN ($marks)",
                (listOf<Any?>(table.wire) + links.keys).toTypedArray(),
            ).use { c: Cursor -> buildList { while (c.moveToNext()) add(Triple(c.getString(0), c.getString(1), c.getString(2))) } }
            for ((uuid, field, json) in rows) {
                val target = (decode(json) as? SyncValue.Text)?.value ?: continue
                val column = links.getValue(field)
                val id = idOf(WireValues.linkTargets.getValue(column), target) ?: continue
                db.execSQL("UPDATE ${table.local} SET $column = ? WHERE uuid = ?", arrayOf(id, uuid))
                deleteExtra(SyncRowKey(table.wire, uuid), field)
            }
        }
    }

    private fun deleteExtra(key: SyncRowKey, field: String) =
        db.execSQL("DELETE FROM SyncExtraFields WHERE tbl = ? AND uuid = ? AND field = ?", arrayOf(key.table, key.id, field))

    private fun skip(key: SyncRowKey, reason: String) {
        skippedRows += key to reason
        Log.e(TAG, "Skipped ${key.table} ${key.id}: $reason")
    }

    /** Moves the SQL clock past what this run saw, so the next local edit is later than all of it. */
    private fun advanceLocalClock(clocks: List<HybridLogicalClock>) {
        val limit = now() + HybridLogicalClockGenerator.MAX_ADOPTED_DRIFT_MILLIS
        val top = clocks.filter { it.millis <= limit }.maxOrNull() ?: return
        db.execSQL(
            """UPDATE SyncClock SET
                counter = CASE WHEN ? > last_ms THEN ? WHEN ? = last_ms THEN MAX(counter, ?) ELSE counter END,
                last_ms = MAX(last_ms, ?)
             WHERE id = 1""",
            arrayOf(top.millis, top.counter, top.millis, top.counter, top.millis),
        )
    }

    /** The SQL clock as it is now, to start the in-memory clock of a run from it. */
    fun currentLocalClock(): HybridLogicalClock? =
        db.query("SELECT last_ms, counter, device FROM SyncClock WHERE id = 1").use { c ->
            if (!c.moveToFirst()) null
            else runCatching { HybridLogicalClock(c.getLong(0), c.getInt(1), c.getString(2)) }.getOrNull()
        }

    private fun newSqlClock(): String {
        db.execSQL(SyncFieldClocks.TICK)
        return db.query("SELECT ${SyncFieldClocks.CLOCK}").use { it.moveToFirst(); it.getString(0) }
    }

    // Send

    override fun dirtyChanges(): List<SyncChange> {
        if (firstPullDone && !bridge) space.groupId?.let { id ->
            database.runInTransaction { com.arthurrios.finova.data.db.GroupAllocationLinks.relink(db, id) }
        }
        stampRowsWithoutClocks()
        val filter = clockFilter
        val dirty: Map<SyncRowKey, Set<String>> = if (bridge) bridgeMarks.unsent(filter) else {
            val out = linkedMapOf<SyncRowKey, MutableSet<String>>()
            db.query("SELECT s.tbl, s.uuid, s.field FROM SyncFieldState s WHERE s.dirty = 1 AND ${filter.sql} ORDER BY s.tbl, s.uuid", filter.args.toTypedArray()).use { c ->
                while (c.moveToNext()) out.getOrPut(SyncRowKey(c.getString(0), c.getString(1))) { mutableSetOf() } += c.getString(2)
            }
            out
        }
        // A group's own row and its members first: a data row the cloud keeps refusing ends the send, and a later
        // batch with someone's photo or new phone would then never go.
        val first = setOf(com.arthurrios.finova.domain.groups.GroupWire.GROUPS_TABLE, com.arthurrios.finova.domain.groups.GroupWire.MEMBERS_TABLE)
        return dirty.entries.sortedBy { it.key.table !in first }.mapNotNull { (key, fields) ->
            val row = row(key) ?: return@mapNotNull null
            // Only what changed here: a row this device made (`*`) goes whole; a row from the cloud
            // sends just its edited fields. Untouched fields are not sent back in Android's units
            // (a day sent back as local noon under the iPhone's clock would replace 22:30 on a device
            // that had not read the iPhone's file yet).
            val wanted = if (SyncFieldClocks.ALL_FIELDS in fields) row.values.keys else fields
            val values = row.values.filterKeys { it in wanted && it in row.clocks }
            if (values.isEmpty()) null
            else SyncChange(key.table, key.id, values, row.clocks.filterKeys { it in values }, 1)
        }
    }

    /**
     * Rows from before sync have no clock. After the first full pull they get one `*` clock and are
     * sent. A row with clocks for some fields only (an edit before the first sync) gets the oldest
     * clock for the others, so a device without the row takes it whole (iOS `stampRowsWithoutClocks`).
     */
    private fun stampRowsWithoutClocks() {
        if (!firstPullDone) return
        database.runInTransaction {
            val fresh = newSqlClock()
            val device = currentLocalClock()?.device ?: return@runInTransaction
            val oldest = HybridLogicalClock(0, 0, device).toString()
            for (table in spaceTables) {
                val scope = scope(table.local, "r")
                // A setting with no clock was never edited here (a value from before sync): the
                // oldest clock, so any real edit on any device beats it (iOS SyncedSettings).
                val isSetting = table.wire == SyncFieldClocks.SETTINGS
                db.execSQL(
                    """INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                       SELECT ?, r.uuid, ?, ?, 1 FROM ${table.local} r
                        WHERE r.uuid IS NOT NULL AND ${scope.sql}
                          AND NOT EXISTS (SELECT 1 FROM SyncFieldState s WHERE s.tbl = ? AND s.uuid = r.uuid)""",
                    (listOf<Any?>(table.wire, SyncFieldClocks.ALL_FIELDS, if (isSetting) oldest else fresh) + scope.args + table.wire).toTypedArray(),
                )
                if (isSetting) continue
                for (field in travelling(table).values) {
                    if (SyncFieldClocks.lateFields[table.wire]?.contains(field) == true) continue
                    db.execSQL(
                        """INSERT OR IGNORE INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                           SELECT ?, r.uuid, ?, ?, 1 FROM ${table.local} r
                            WHERE r.uuid IS NOT NULL AND ${scope.sql}
                              AND NOT EXISTS (SELECT 1 FROM SyncFieldState s
                                               WHERE s.tbl = ? AND s.uuid = r.uuid AND s.field IN (?, ?))
                              -- Only rows never read from the cloud: a row another device sent has clean
                              -- clocks, and its missing fields are fields that device does not have.
                              AND NOT EXISTS (SELECT 1 FROM SyncFieldState k
                                               WHERE k.tbl = ? AND k.uuid = r.uuid AND k.dirty = 0)""",
                        (listOf<Any?>(table.wire, field, oldest) + scope.args + listOf(table.wire, SyncFieldClocks.ALL_FIELDS, field, table.wire)).toTypedArray(),
                    )
                }
            }
        }
    }

    /**
     * A group's first full pull from a place: what that place holds already is not sent back (after a
     * move every field starts as "not sent").
     */
    override fun noteHeld(held: Map<SyncRowKey, Map<String, HybridLogicalClock>>) {
        if (space == SyncSpace.Personal || bridge || part != null) return
        database.runInTransaction { GroupHeldMarks.note(db, held) { row(it)?.clocks } }
    }

    override fun markSent(changes: List<SyncChange>) {
        if (bridge) { database.runInTransaction { bridgeMarks.markSent(changes) }; return }
        database.runInTransaction {
            for (change in changes) {
                for ((field, clock) in change.clocks) {
                    db.execSQL(
                        "UPDATE SyncFieldState SET dirty = 0 WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?",
                        arrayOf(change.table, change.id, field, clock.toString()),
                    )
                }
                // `*` is sent when every field it covers went out at least as new as it.
                change.clocks.values.minOrNull()?.let { oldest ->
                    db.execSQL(
                        "UPDATE SyncFieldState SET dirty = 0 WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?",
                        arrayOf(change.table, change.id, SyncFieldClocks.ALL_FIELDS, oldest.toString()),
                    )
                }
            }
        }
    }

    override fun takeBackup(reason: String) = backup(reason)

    override fun restampAll(newClock: () -> HybridLogicalClock) {
        database.runInTransaction {
            for (table in spaceTables) {
                val scope = scope(table.local)
                val uuids = db.query("SELECT uuid FROM ${table.local} WHERE uuid IS NOT NULL AND ${scope.sql}", scope.args.toTypedArray()).use { c ->
                    buildList { while (c.moveToNext()) add(c.getString(0)) }
                }
                for (uuid in uuids) {
                    db.execSQL("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ?", arrayOf(table.wire, uuid))
                    db.execSQL(
                        "INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, 1)",
                        arrayOf(table.wire, uuid, SyncFieldClocks.ALL_FIELDS, newClock().toString()),
                    )
                }
            }
            setState("pull_token", null)
        }
    }

    /** The Drive space generation this phone last synced with (iOS `knownGeneration`). */
    override var knownGeneration: String?
        get() = state("space_generation")
        set(value) = setState("space_generation", value)

    /** No Drive state here: never connected, or forgotten. It joins the space like a new device. */
    override val isNewToPlace: Boolean get() = !firstPullDone && pullToken == null

    override val freshUploadPending: Boolean get() = state("fresh_pending") == "1"
    override val freshWipePending: Boolean get() = state("fresh_wipe") == "1"

    override fun beginFresh(generation: String) = database.runInTransaction {
        forgetPlace()
        setState("space_generation", generation)
        setState("fresh_pending", "1")
        setState("fresh_wipe", "1")
    }

    override fun freshWipeDone() = setState("fresh_wipe", null)
    override fun freshUploadDone() = setState("fresh_pending", null)

    // Joining a space that already has data. A group has no join choice: joining it is its own flow.

    override val joinChoice: SyncJoinChoice?
        get() = if (space != SyncSpace.Personal) null else state("join_choice")?.let { v -> SyncJoinChoice.entries.firstOrNull { it.wire == v } }

    override fun setJoinChoice(choice: SyncJoinChoice?) {
        if (space == SyncSpace.Personal) setState("join_choice", choice?.wire)
    }

    override val hasOwnData: Boolean get() = space == SyncSpace.Personal && LocalDataDrop.hasOwnData(db)

    override fun dropLocalDataForCloud(generation: String?): Set<SyncRowKey> {
        check(space == SyncSpace.Personal) { "Only the personal space gives way to its cloud copy" }
        var dropped = emptySet<SyncRowKey>()
        database.runInTransaction {
            dropped = LocalDataDrop.drop(db, spaceTables.map { SyncSpaceSql.Table(it.wire, it.local, hasGroupColumn(it.local)) })
            forgetPlace()
            setJoinChoice(SyncJoinChoice.Done)
            if (generation != null) {
                setState("space_generation", generation)
                setState("fresh_pending", null)
                setState("fresh_wipe", null)
            }
        }
        Log.w(TAG, "The cloud's copy takes over: removed ${dropped.size} rows of this phone (backup taken)")
        return dropped
    }

    /** Disconnected, or started fresh: forget the Drive read position and the "read in full" mark of this space. Data stays. */
    fun forgetPlace() {
        database.runInTransaction {
            val filter = clockFilter
            db.execSQL(
                "UPDATE SyncFieldState SET dirty = 1 WHERE EXISTS (SELECT 1 FROM SyncFieldState s WHERE s.tbl = SyncFieldState.tbl " +
                    "AND s.uuid = SyncFieldState.uuid AND s.field = SyncFieldState.field AND ${filter.sql})",
                filter.args.toTypedArray(),
            )
            setState("pull_token", null)
            setState("first_pull_done", null)
        }
    }

    /** Fields not sent yet, for the test screen. */
    fun dirtyFieldCount(): Int {
        val filter = clockFilter
        return db.query("SELECT COUNT(*) FROM SyncFieldState s WHERE s.dirty = 1 AND ${filter.sql}", filter.args.toTypedArray())
            .use { it.moveToFirst(); it.getInt(0) }
    }

    private class Held(val group: String?)

    companion object {
        private const val TAG = "RoomSyncStore"
        private const val GROUP_COLUMN = "shared_group_id"
        private const val CREATED_BY = "created_by_uid"

        /** Tables in the order inbound rows are written: a row's links point at rows written before it. */
        val APPLY_ORDER = listOf(
            "credit_cards", "credit_card_statements", "wallets", "categories", "budgets", "currency_budgets",
            "budget_allocations", "currency_budget_allocations", "transactions", "wallet_entries",
        )

        /** Stored like iOS: a one-item JSON list, so `null` round-trips. */
        fun encode(value: SyncValue): String = com.arthurrios.finova.domain.sync.SyncJson.write(
            listOf(
                when (value) {
                    is SyncValue.Int -> value.value
                    is SyncValue.Text -> value.value
                    is SyncValue.Bool -> value.value
                    SyncValue.Null -> null
                },
            ),
        )

        fun decode(json: String): SyncValue? {
            val list = runCatching { com.arthurrios.finova.domain.sync.SyncJson.parse(json) as? List<*> }.getOrNull() ?: return null
            return when (val v = list.firstOrNull()) {
                null -> SyncValue.Null
                is Boolean -> SyncValue.Bool(v)
                is Long -> SyncValue.Int(v)
                is String -> SyncValue.Text(v)
                else -> null
            }
        }

        private fun ContentValues.putAny(column: String, value: Any?) = when (value) {
            null -> putNull(column)
            is Long -> put(column, value)
            is Int -> put(column, value)
            is String -> put(column, value)
            is Boolean -> put(column, if (value) 1L else 0L)
            else -> put(column, value.toString())
        }
    }
}
