package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SyncValue
import android.content.Context
import android.util.Log
import androidx.sqlite.db.SupportSQLiteDatabase
import java.io.File
import com.arthurrios.finova.domain.sync.SyncSpace
import java.security.SecureRandom

/**
 * Field clocks for cloud sync (plan step 3c). Nothing here sends data anywhere.
 *
 * The same SQL as iOS `SyncFieldClocks.swift` (docs/sync-wire-format.md section 7): every change to
 * a synced field gets a clock in `SyncFieldState`, stamped by plain-SQL triggers, so every write path
 * gets one. One difference: Android columns keep their own names, and each maps to its wire name
 * here. A link is stored as a local id (`statement_id`) and travels as the other row's uuid
 * (`statement_uuid`): the step 4 sender looks the uuid up when it sends, so a link never holds an
 * old uuid. A change of the id stamps the wire field.
 *
 * Plus two uuid triggers per table: fill a missing uuid after an insert, and keep the uuid if an
 * update writes null (a row built without its uuid). Neither gives a uuid twice.
 */
object SyncFieldClocks {
    const val ALL_FIELDS = "*"
    const val DELETED_FIELD = "_deleted"

    /**
     * Fields added after rows had already synced (iOS `lateFields`). Empty here with no clock means
     * "this phone never heard of it", not "empty on purpose": such a field is left out of the row, so
     * the cloud's value is taken and no phone sends its own emptiness. Without this, two people who
     * only updated erased each other's photo.
     */
    val lateFields: Map<String, Set<String>> = mapOf(
        "group_members" to setOf("photo", "access", "place", "family_notes", "family_share"),
        "groups" to setOf("part_view", "family_visibility"),
        "transactions" to setOf("family_transfer"),
        "credit_cards" to setOf("accounts"),
    )

    /** [values] without the late fields this phone never heard of. */
    fun withoutUnknownLateFields(table: String, values: Map<String, SyncValue>, clocks: Map<String, HybridLogicalClock>): Map<String, SyncValue> {
        val late = lateFields[table] ?: return values
        return values.filterNot { (field, value) -> field in late && value == SyncValue.Null && field !in clocks }
    }

    /** One synced table: its wire name, its local name, and local column → wire field. */
    class Table(val wire: String, val local: String, val columns: Map<String, String>)

    private fun same(vararg names: String) = names.associateWith { it }

    val tables: List<Table> = listOf(
        Table(
            "transactions", "transactions",
            same(
                "title", "category", "type", "amount", "date", "is_recurring", "has_installments",
                "installment_number", "total_installments", "original_amount", "is_statement_overridden",
                "is_early_payment", "is_cancellation_refund", "is_statement_payment", "business_day_rule",
                "unadjusted_date", "series_period", "repeat_rule", "fx_currency", "fx_amount", "fx_rate_micros", "fx_rate_date",
                "fx_locked_at", "fx_entry_rate_micros", "fx_entry_rate_date", "fx_is_received", "fx_rate_source",
                "fx_fee_bps", "fx_spread_micros", "wallet_transfer_uuid", "family_transfer",
            ) + mapOf(
                "budget_month" to "budget_month_date",
                "credit_card_id" to "credit_card_uuid",
                "statement_id" to "statement_uuid",
                "parent_transaction_id" to "parent_transaction_uuid",
                "settled_by_transaction_id" to "settled_by_transaction_uuid",
                "cancelled_by_transaction_id" to "cancelled_by_transaction_uuid",
                "statement_payment_id" to "statement_payment_uuid",
                "is_deleted" to DELETED_FIELD,
            ),
        ),
        Table("budgets", "budgets", mapOf("month" to "month_date", "amount" to "amount", "is_deleted" to DELETED_FIELD)),
        Table(
            "credit_cards", "credit_cards",
            same("name", "last_four_digits", "card_brand", "closing_day", "due_day", "credit_limit", "card_color", "is_default", "created_at", "accounts") +
                mapOf("is_deleted" to DELETED_FIELD),
        ),
        Table(
            "credit_card_statements", "credit_card_statements",
            same("closing_date", "due_date", "is_paid", "paid_date", "paid_amount", "is_dates_overridden", "created_at") +
                mapOf("credit_card_id" to "credit_card_uuid", "is_deleted" to DELETED_FIELD),
        ),
        Table(
            "budget_allocations", "budget_allocations",
            mapOf(
                "month" to "month_date", "category" to "category_key", "amount" to "allocated_amount",
                "is_recurring" to "is_recurring", "parent_allocation_id" to "parent_allocation_uuid", "repeat_rule" to "repeat_rule",
                "is_deleted" to DELETED_FIELD,
            ),
        ),
        // Wallets (2.0): the same wire fields as iOS `SyncFieldClocks.swift`. Android keeps shorter
        // cost column names, and a split part links to its income by local id (travels as a uuid).
        Table(
            "wallets", "wallets",
            same("name", "currency", "opening_balance_minor", "opening_date", "sort_order", "is_archived", "created_at") +
                mapOf(
                    "spread_micros" to "cost_spread_micros", "fee_bps" to "cost_fee_bps", "iof_bps" to "cost_iof_bps",
                    "fixed_fee_minor" to "cost_fixed_fee_minor", "fixed_fee_currency" to "cost_fixed_fee_currency",
                    "is_deleted" to DELETED_FIELD,
                ),
        ),
        Table(
            "wallet_entries", "wallet_entries",
            same(
                "wallet_uuid", "kind", "amount_minor", "date", "title", "category", "transfer_uuid", "rate_micros",
                "counter_currency", "counter_amount_minor", "market_rate_micros", "fee_main_minor", "iof_main_minor",
                "split_source_minor", "series_uuid", "series_kind", "series_period", "installment_number",
                "total_installments", "original_amount_minor", "business_day_rule", "unadjusted_date",
                "credit_card_uuid", "statement_uuid", "series_end_period", "created_at",
            ) + mapOf(
                "spread_micros" to "cost_spread_micros", "fee_bps" to "cost_fee_bps", "iof_bps" to "cost_iof_bps",
                "fixed_fee_minor" to "cost_fixed_fee_minor", "fixed_fee_currency" to "cost_fixed_fee_currency",
                "split_of_transaction_id" to "split_of_tx_uuid",
                "is_deleted" to DELETED_FIELD,
            ),
        ),
        Table(
            "currency_budgets", "currency_budgets",
            mapOf("currency" to "currency", "month" to "month_date", "amount" to "amount", "is_deleted" to DELETED_FIELD),
        ),
        Table(
            "currency_budget_allocations", "currency_budget_allocations",
            mapOf(
                "currency" to "currency", "month" to "month_date", "category_key" to "category_key",
                "amount" to "allocated_amount", "is_recurring" to "is_recurring", "repeat_rule" to "repeat_rule",
                "is_deleted" to DELETED_FIELD,
            ),
        ),
        Table(
            "categories", "categories",
            same("key", "name", "name_language", "icon_asset", "color_index", "sort_order", "is_hidden", "created_at") +
                mapOf("is_deleted" to DELETED_FIELD),
        ),
        // One row per synced setting (docs/sync-wire-format.md "settings", iOS `SyncedSettings`).
        // Not a Room table: `SyncedSettings` copies the rows to `user_settings`, where the app reads them.
        Table(SETTINGS, SETTINGS_TABLE, mapOf("value" to "value", "is_deleted" to DELETED_FIELD)),
        // Delete notes (iOS `DeleteAct`): not a Room table either, see `DeleteAct`.
        Table(
            DeleteAct.WIRE, DeleteAct.LOCAL,
            same("rows", "made_ms", "device", "first_clock", "last_clock") + mapOf("is_deleted" to DELETED_FIELD),
        ),
        // Family groups (Room version 12): synced only in a group space, never in the personal one
        // (`SyncSpace.includes`). The same wire fields as iOS `SyncFieldClocks.swift`.
        Table(
            SyncSpace.GROUPS_TABLE, "FamilyGroups",
            same("name", "currency", "owner_uid", "created_at", "balance_offset", "moved_to", "notice_key", "part_view", "family_visibility", "also_in") +
                mapOf("is_deleted" to DELETED_FIELD),
        ),
        Table(
            SyncSpace.MEMBERS_TABLE, "FamilyGroupMembers",
            same(
                "uid", "name", "role", "permissions", "publishes", "device_ids", "cloud_id", "is_removed",
                "joined_at", "move_account", "moved_for", "push_tokens", "device_keys", "photo",
                "access", "place", "family_notes", "family_share",
            ) + mapOf("is_deleted" to DELETED_FIELD),
        ),
    )

    /** The wire table of the synced settings, and its local table. */
    /**
     * The Room tables an edit can land in, for Room's change watcher. Room throws (the app crashed on
     * every foreground) for a name it does not know: the settings rows and the delete notes are plain
     * tables, not Room ones. An Adjust balance shows up as `user_settings`.
     */
    val watchedRoomTables: List<String>
        get() = tables.filter { it.wire != SETTINGS && it.wire != DeleteAct.WIRE }.map { it.local } + "user_settings"

    const val SETTINGS = "settings"
    const val SETTINGS_TABLE = "SyncSettings"

    val createTables: List<String> = listOf(
        """CREATE TABLE IF NOT EXISTS SyncClock (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            last_ms INTEGER NOT NULL DEFAULT 0,
            counter INTEGER NOT NULL DEFAULT 0,
            device TEXT NOT NULL DEFAULT '00000000',
            applying INTEGER NOT NULL DEFAULT 0
        )""",
        "INSERT OR IGNORE INTO SyncClock (id) VALUES (1)",
        """CREATE TABLE IF NOT EXISTS SyncFieldState (
            tbl TEXT NOT NULL,
            uuid TEXT NOT NULL,
            field TEXT NOT NULL,
            clock TEXT NOT NULL,
            dirty INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (tbl, uuid, field)
        ) WITHOUT ROWID""",
        "CREATE INDEX IF NOT EXISTS idx_syncfieldstate_dirty ON SyncFieldState(dirty) WHERE dirty = 1",
        "CREATE TABLE IF NOT EXISTS SyncState (key TEXT PRIMARY KEY NOT NULL, value TEXT)",
        // `value` has no type, as on iOS: an integer stays an integer.
        """CREATE TABLE IF NOT EXISTS $SETTINGS_TABLE (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            uuid TEXT UNIQUE,
            name TEXT,
            value,
            is_deleted INTEGER NOT NULL DEFAULT 0
        )""",
    )

    private const val NOW_MS = "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)"

    internal const val TICK = """UPDATE SyncClock SET
            last_ms = CASE WHEN $NOW_MS > last_ms THEN $NOW_MS
                           WHEN counter >= 65535 THEN last_ms + 1
                           ELSE last_ms END,
            counter = CASE WHEN $NOW_MS > last_ms THEN 0
                           WHEN counter >= 65535 THEN 0
                           ELSE counter + 1 END
         WHERE id = 1;"""

    internal const val CLOCK = "(SELECT printf('%016d-%04x-%s', last_ms, counter, device) FROM SyncClock WHERE id = 1)"
    private const val NOT_APPLYING = "(SELECT applying FROM SyncClock WHERE id = 1) = 0"

    /** A random v4 uuid in plain SQL, upper case like iOS. */
    const val RANDOM_UUID_SQL = "upper(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || " +
        "substr(hex(randomblob(2)), 2) || '-' || substr('89AB', 1 + (abs(random()) % 4), 1) || " +
        "substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))"

    /** Update the clock row if it is there, else insert it. No conflict clause: see the doc, section 7. */
    private fun stamp(table: String, uuid: String, field: String, condition: String? = null): String {
        val extra = condition?.let { " AND $it" } ?: ""
        val key = "tbl = '$table' AND uuid = $uuid AND field = '$field'"
        return """UPDATE SyncFieldState SET clock = $CLOCK, dirty = 1 WHERE $key$extra;
            INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                SELECT '$table', $uuid, '$field', $CLOCK, 1
                 WHERE ${condition ?: "1"} AND NOT EXISTS (SELECT 1 FROM SyncFieldState WHERE $key);"""
    }

    /**
     * A row's uuid changed (a generated row takes its fixed uuid after it is made with a random one).
     * No row has the old uuid now, so its clocks can never be sent; before this they stayed dirty
     * forever. Sent at least once (a clean clock): it becomes a delete. Never sent: the clocks go.
     * Same SQL as iOS `oldIdentitySQL`.
     */
    private fun oldIdentity(table: Table): String {
        val gone = "OLD.uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ${table.local} WHERE uuid = OLD.uuid)"
        val wasSent = "EXISTS (SELECT 1 FROM SyncFieldState WHERE tbl = '${table.wire}' AND uuid = OLD.uuid AND dirty = 0)"
        return """${stamp(table.wire, "OLD.uuid", DELETED_FIELD, "$gone AND $wasSent")}
            DELETE FROM SyncFieldState
             WHERE tbl = '${table.wire}' AND uuid = OLD.uuid AND field <> '$DELETED_FIELD' AND $gone;"""
    }

    fun triggerNames(table: Table): List<String> =
        listOf("ins", "uuid", "upd", "del").map { "trg_sync_${table.wire}_$it" } +
            listOf("trg_${table.local}_uuid_fill", "trg_${table.local}_uuid_keep")

    /** Every trigger of one table, one statement per entry (Android runs one statement per call). */
    fun triggers(table: Table, existingColumns: Set<String>): List<String> {
        // A table this database does not have (yet): no triggers.
        if (existingColumns.isEmpty()) return emptyList()
        val columns = table.columns.filterKeys { it in existingColumns }
        val n = triggerNames(table)
        val anyChanged = columns.keys.joinToString(" OR ") { "NEW.$it IS NOT OLD.$it" }
        val perField = columns.entries.joinToString("\n") { (local, wire) ->
            stamp(table.wire, "NEW.uuid", wire, "NEW.$local IS NOT OLD.$local")
        }
        return n.map { "DROP TRIGGER IF EXISTS $it" } + listOf(
            """CREATE TRIGGER ${n[0]} AFTER INSERT ON ${table.local}
            WHEN $NOT_APPLYING AND NEW.uuid IS NOT NULL
            BEGIN
            $TICK
            ${stamp(table.wire, "NEW.uuid", ALL_FIELDS)}
            END""",
            """CREATE TRIGGER ${n[1]} AFTER UPDATE OF uuid ON ${table.local}
            WHEN $NOT_APPLYING AND NEW.uuid IS NOT NULL AND OLD.uuid IS NOT NEW.uuid
            BEGIN
            $TICK
            ${stamp(table.wire, "NEW.uuid", ALL_FIELDS)}
            ${oldIdentity(table)}
            END""",
            """CREATE TRIGGER ${n[2]} AFTER UPDATE ON ${table.local}
            WHEN $NOT_APPLYING AND NEW.uuid IS NOT NULL AND OLD.uuid IS NEW.uuid AND ($anyChanged)
            BEGIN
            $TICK
            $perField
            END""",
            """CREATE TRIGGER ${n[3]} AFTER DELETE ON ${table.local}
            WHEN $NOT_APPLYING AND OLD.uuid IS NOT NULL
            BEGIN
            $TICK
            ${stamp(table.wire, "OLD.uuid", DELETED_FIELD)}
            END""",
            """CREATE TRIGGER ${n[4]} AFTER INSERT ON ${table.local}
            WHEN NEW.uuid IS NULL
            BEGIN
            UPDATE ${table.local} SET uuid = $RANDOM_UUID_SQL WHERE rowid = NEW.rowid;
            END""",
            """CREATE TRIGGER ${n[5]} AFTER UPDATE OF uuid ON ${table.local}
            WHEN NEW.uuid IS NULL AND OLD.uuid IS NOT NULL
            BEGIN
            UPDATE ${table.local} SET uuid = OLD.uuid WHERE rowid = NEW.rowid;
            END""",
        )
    }

    /** FNV-1a, 64 bit, as iOS `stableHash`. */
    fun stableHash(text: String): String {
        var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toLong() and 0xff)
            hash *= 0x100000001b3L
        }
        return "%016x".format(hash)
    }

    /**
     * Creates the clock tables, writes this install's device id, clears `applying`, and builds the
     * triggers when their SQL changed or one is missing. Runs on every open, after any migration.
     */
    fun install(db: SupportSQLiteDatabase, deviceId: String) {
        (createTables + DeleteAct.createTables).forEach(db::execSQL)
        DeleteAct.addSpaceColumns(db)
        db.execSQL("UPDATE SyncClock SET device = ?, applying = 0 WHERE id = 1", arrayOf(deviceId))

        val statements = tables.flatMap { table ->
            val columns = columnNames(db, table.local)
            triggers(table, columns) + DeleteAct.triggers(table, columns)
        }
        val hash = stableHash(statements.joinToString("\n"))
        val stored = db.query("SELECT value FROM SyncState WHERE key = 'clock_triggers_hash'").use { if (it.moveToFirst()) it.getString(0) else null }
        val present = db.query("SELECT name FROM sqlite_master WHERE type = 'trigger'").use { c ->
            buildSet { while (c.moveToNext()) add(c.getString(0)) }
        }
        val wanted = tables.flatMap { table ->
            triggerNames(table).takeIf { columnNames(db, table.local).isNotEmpty() }.orEmpty() + DeleteAct.triggerNames(table).takeIf { "is_deleted" in columnNames(db, table.local) }.orEmpty()
        }
        if (stored == hash && present.containsAll(wanted)) return

        db.beginTransaction()
        try {
            statements.forEach(db::execSQL)
            db.execSQL("INSERT OR REPLACE INTO SyncState (key, value) VALUES ('clock_triggers_hash', ?)", arrayOf(hash))
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        tables.forEach { table ->
            val missing = table.columns.keys - columnNames(db, table.local)
            if (missing.isNotEmpty()) Log.w("SyncFieldClocks", "${table.local} has no ${missing.joinToString()}")
        }
    }

    /**
     * Removes a local tombstone whose uuid a row made again takes over (sync plan step 3d). Not a user
     * delete, so it runs with `applying = 1`: no `_deleted` clock, the same as iOS
     * (`assignDeterministicUuid`). Call it inside a transaction.
     */
    fun dropTombstone(db: SupportSQLiteDatabase, table: String, uuid: String, keepId: Long) {
        db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        try {
            db.execSQL("DELETE FROM $table WHERE uuid = ? AND is_deleted = 1 AND id <> ?", arrayOf(uuid, keepId))
        } finally {
            db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
        }
    }

    /**
     * A freshly seeded default (a built-in category) gets the oldest clock there is, as iOS
     * `CategoryRepository.ensureBuiltIns` does: a seed is not an edit, so a device that joins later
     * never undoes a hide or a rename made on another device before it.
     *
     * It is also marked as sent. Every device seeds the same rows with the same fixed uuids, so a
     * seed carries nothing new. Sent, it put 27 more records in the cloud from every new install
     * (a reinstall read them back as "received 54"). A rename or a hide stamps a real clock and goes out.
     */
    fun markSeeded(db: SupportSQLiteDatabase, table: String, uuids: List<String>) {
        for (uuid in uuids) {
            db.execSQL(
                "UPDATE SyncFieldState SET clock = (SELECT printf('%016d-%04x-%s', 0, 0, device) FROM SyncClock WHERE id = 1), " +
                    "dirty = 0 WHERE tbl = ? AND uuid = ? AND field = ?",
                arrayOf(table, uuid, ALL_FIELDS),
            )
        }
    }

    fun columnNames(db: SupportSQLiteDatabase, table: String): Set<String> =
        db.query("SELECT name FROM pragma_table_info('$table')").use { c ->
            buildSet { while (c.moveToNext()) add(c.getString(0)) }
        }
}

/**
 * This install's sync device id: 8 hex digits, made once. It lives in no-backup files, so a database
 * restored or copied to another phone never brings it along (docs/sync-wire-format.md section 2.1).
 */
object SyncDeviceId {
    private val pattern = Regex("^[0-9a-f]{8}$")

    fun isValid(id: String) = pattern.matches(id)

    fun random(): String = "%08x".format(SecureRandom().nextInt())

    fun current(context: Context): String {
        val file = File(context.noBackupFilesDir, "sync-device-id")
        runCatching { file.readText().trim() }.getOrNull()?.takeIf(::isValid)?.let { return it }
        val made = random()
        runCatching { file.writeText(made) }.onFailure { Log.e("SyncDeviceId", "Could not save the device id", it) }
        return made
    }
}
