//
//  SyncFieldClocks.swift
//  Finova
//
//  Field clocks for cloud sync (plan step 3a). Nothing here sends data anywhere.
//
//  Every change to a synced field gets a clock (an HLC, see docs/sync-wire-format.md section 2),
//  stamped by SQL triggers so that every write path gets one, also the paths nobody remembers.
//  The clocks live in their own tables, so the app tables keep their shape:
//
//  - `SyncClock`: one row. The last clock this device gave out, the device id, and the
//    `applying` flag. While `applying = 1` (the inbound path writes cloud changes) no trigger stamps.
//  - `SyncFieldState (tbl, uuid, field, clock, dirty)`: one row per field that changed here.
//    An insert writes ONE row with field `*` ("every field, at this clock") instead of one row per
//    field: that keeps the table about as small as the number of rows, not 40 times larger.
//    The clock of a field = the larger of its own row and the `*` row (clocks compare as text).
//    A hard delete writes field `_deleted`, so the delete is on record even though the row is gone.
//  - `SyncState (key, value)`: sync bookkeeping (first full pull done, positions, place).
//
//  The SQL is plain and the same on Android (no app functions, no upsert, no conflict clause in
//  a trigger). See docs/sync-wire-format.md section 7 for why.
//

import Foundation
import Security

/// One synced table: its name on the wire, its local name, and the local columns that travel.
/// A column travels under its own name, except `is_deleted`, which travels as `_deleted`.
struct SyncedTable {
    let wire: String
    let local: String
    let columns: [String]
}

enum SyncFieldClocks {
    static let allFieldsMarker = "*"
    static let deletedField = "_deleted"

    /// Fields added after rows had already synced. Empty here with no clock means "this phone never
    /// heard of it", not "empty on purpose": such a field is left out of the row, so the cloud's value
    /// is taken and no phone sends its own emptiness. Without this, two people who only updated erased
    /// each other's photo: the "keep a local value from before sync" rule kept the new empty column.
    static let lateFields: [String: Set<String>] = [
        "group_members": ["photo", "access", "place", "family_notes", "family_share"],
        "groups": ["part_view", "family_visibility"], "transactions": ["family_transfer"],
        "credit_cards": ["accounts"],
    ]

    /// Wire name of a local column.
    static func wireField(forColumn column: String) -> String {
        column == "is_deleted" ? deletedField : column
    }

    /// The synced tables and the columns that travel (docs/sync-wire-format.md section 4).
    /// The integer `WalletEntries.split_of_tx_id` never travels; its twin `split_of_tx_uuid` does.
    static let tables: [SyncedTable] = [
        SyncedTable(wire: "transactions", local: "Transactions", columns: [
            "title", "category", "type", "amount", "date", "budget_month_date", "is_recurring",
            "has_installments", "installment_number", "total_installments", "original_amount",
            "is_credit_card_statement", "is_statement_overridden", "credit_card_uuid", "statement_uuid",
            "parent_transaction_uuid", "settled_by_transaction_uuid", "is_early_payment",
            "cancelled_by_transaction_uuid", "is_cancellation_refund", "statement_payment_uuid",
            "is_statement_payment", "business_day_rule", "unadjusted_date", "series_period",
            "repeat_rule", "import_batch_uuid", "fx_currency", "fx_amount", "fx_rate_micros", "fx_rate_date",
            "fx_locked_at", "fx_entry_rate_micros", "fx_entry_rate_date", "fx_is_received",
            "fx_rate_source", "fx_fee_bps", "fx_spread_micros", "wallet_transfer_uuid", "family_transfer", "is_deleted",
        ]),
        SyncedTable(wire: "budgets", local: "Budgets", columns: [
            "month_date", "amount", "is_deleted",
        ]),
        SyncedTable(wire: "credit_cards", local: "CreditCards", columns: [
            "name", "last_four_digits", "card_brand", "closing_day", "due_day", "credit_limit",
            "card_color", "is_default", "created_at", "accounts", "is_deleted",
        ]),
        SyncedTable(wire: "credit_card_statements", local: "CreditCardStatements", columns: [
            "credit_card_uuid", "closing_date", "due_date", "is_paid", "paid_date", "paid_amount",
            "is_dates_overridden", "created_at", "is_deleted",
        ]),
        SyncedTable(wire: "budget_allocations", local: "BudgetAllocations", columns: [
            "month_date", "category_key", "allocated_amount", "is_recurring", "parent_allocation_uuid",
            "repeat_rule", "is_deleted",
        ]),
        SyncedTable(wire: "wallets", local: "Wallets", columns: [
            "name", "currency", "opening_balance_minor", "opening_date", "sort_order", "is_archived",
            "cost_spread_micros", "cost_fee_bps", "cost_iof_bps", "cost_fixed_fee_minor",
            "cost_fixed_fee_currency", "created_at", "is_deleted",
        ]),
        SyncedTable(wire: "wallet_entries", local: "WalletEntries", columns: [
            "wallet_uuid", "kind", "amount_minor", "date", "title", "category", "transfer_uuid",
            "rate_micros", "counter_currency", "counter_amount_minor", "market_rate_micros",
            "cost_spread_micros", "cost_fee_bps", "cost_iof_bps", "cost_fixed_fee_minor",
            "fee_main_minor", "iof_main_minor", "cost_fixed_fee_currency", "split_source_minor",
            "series_uuid", "series_kind", "series_period", "installment_number", "total_installments",
            "original_amount_minor", "business_day_rule", "unadjusted_date", "credit_card_uuid",
            "statement_uuid", "series_end_period", "split_of_tx_uuid", "created_at", "is_deleted",
        ]),
        SyncedTable(wire: "currency_budgets", local: "CurrencyBudgets", columns: [
            "currency", "month_date", "amount", "created_at", "is_deleted",
        ]),
        SyncedTable(wire: "currency_budget_allocations", local: "CurrencyBudgetAllocations", columns: [
            "currency", "month_date", "category_key", "allocated_amount", "is_recurring", "created_at",
            "repeat_rule", "is_deleted",
        ]),
        SyncedTable(wire: "categories", local: "Categories", columns: [
            "key", "is_builtin", "name", "name_language", "icon_asset", "color_index", "sort_order",
            "is_hidden", "created_at", "is_deleted",
        ]),
        // One row per synced setting (docs/sync-wire-format.md "settings"). See `SyncedSettings`.
        SyncedTable(wire: "settings", local: "SyncSettings", columns: [
            "value", "is_deleted",
        ]),
        // "N rows deleted on purpose" notes for the delete brake (`DeleteAct`).
        SyncedTable(wire: "delete_acts", local: "DeleteActs", columns: [
            "rows", "made_ms", "device", "first_clock", "last_clock", "is_deleted",
        ]),
        // Family groups (docs/family-groups-build.md): synced only in a group space, never in the
        // personal one (`SyncSpace.includes`). Wire names match `GroupWire`. The local members table
        // is `FamilyGroupMembers`: `GroupMembers` is the old (unused) 1.6.0 groups table.
        SyncedTable(wire: "groups", local: "FamilyGroups", columns: [
            "name", "currency", "owner_uid", "created_at", "balance_offset", "moved_to", "notice_key",
            "part_view", "family_visibility", "also_in", "is_deleted",
        ]),
        SyncedTable(wire: "group_members", local: "FamilyGroupMembers", columns: [
            "uid", "name", "role", "permissions", "publishes", "device_ids", "cloud_id", "is_removed",
            "joined_at", "move_account", "moved_for", "push_tokens", "device_keys", "photo",
            "access", "place", "family_notes", "family_share", "is_deleted",
        ]),
    ]

    // MARK: - SQL

    static let createTablesSQL = """
        CREATE TABLE IF NOT EXISTS SyncClock (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            last_ms INTEGER NOT NULL DEFAULT 0,
            counter INTEGER NOT NULL DEFAULT 0,
            device TEXT NOT NULL DEFAULT '00000000',
            applying INTEGER NOT NULL DEFAULT 0
        );
        INSERT OR IGNORE INTO SyncClock (id) VALUES (1);
        CREATE TABLE IF NOT EXISTS SyncFieldState (
            tbl TEXT NOT NULL,
            uuid TEXT NOT NULL,
            field TEXT NOT NULL,
            clock TEXT NOT NULL,
            dirty INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (tbl, uuid, field)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_syncfieldstate_dirty ON SyncFieldState(dirty) WHERE dirty = 1;
        CREATE TABLE IF NOT EXISTS SyncState (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT
        );
        CREATE TABLE IF NOT EXISTS SyncLocalEdit (id INTEGER PRIMARY KEY CHECK (id = 1), n INTEGER NOT NULL DEFAULT 0);
        INSERT OR IGNORE INTO SyncLocalEdit (id) VALUES (1);
        CREATE TABLE IF NOT EXISTS SyncSettings (
            uuid TEXT PRIMARY KEY NOT NULL,
            user_id TEXT NOT NULL,
            name TEXT,
            value,
            is_deleted INTEGER NOT NULL DEFAULT 0
        );
        """

    /// Milliseconds since 1970, in plain SQL.
    private static let nowMs = "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)"

    /// Moves the clock forward once. A newer `now` resets the counter; else the counter goes up.
    /// The counter has 4 hex digits, so at 65535 the clock moves 1 ms ahead instead: a long
    /// single statement (one fixed `now`) must never print a 5-digit counter and break the order.
    static let tickSQL = """
        UPDATE SyncClock SET
            last_ms = CASE WHEN \(nowMs) > last_ms THEN \(nowMs)
                           WHEN counter >= 65535 THEN last_ms + 1
                           ELSE last_ms END,
            counter = CASE WHEN \(nowMs) > last_ms THEN 0
                           WHEN counter >= 65535 THEN 0
                           ELSE counter + 1 END
         WHERE id = 1;
        """

    /// Every local stamp also bumps this one-row table. `DBHelper` watches it (sqlite3_update_hook)
    /// and starts a sync a moment later, whatever screen or service made the change (2026-12-14:
    /// edits waited for the 30 s check, because many write paths post no change notification).
    /// Inbound applies (`applying = 1`) never fire these triggers, so they never start a run.
    static let localEditTable = "SyncLocalEdit"
    static let localEditSQL = "UPDATE SyncLocalEdit SET n = n + 1 WHERE id = 1;"

    static let clockSQL =
        "(SELECT printf('%016d-%04x-%s', last_ms, counter, device) FROM SyncClock WHERE id = 1)"

    private static let notApplying = "(SELECT applying FROM SyncClock WHERE id = 1) = 0"

    /// Two statements that set the clock of one field, with no conflict clause (Room's
    /// `INSERT OR ABORT` would override one inside a trigger): update the row if it exists, else insert it.
    private static func stampSQL(table: String, uuid: String, field: String, when condition: String? = nil) -> String {
        let extra = condition.map { " AND \($0)" } ?? ""
        let key = "tbl = '\(table)' AND uuid = \(uuid) AND field = '\(field)'"
        return """
            UPDATE SyncFieldState SET clock = \(clockSQL), dirty = 1 WHERE \(key)\(extra);
            INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                SELECT '\(table)', \(uuid), '\(field)', \(clockSQL), 1
                 WHERE \(condition ?? "1") AND NOT EXISTS (SELECT 1 FROM SyncFieldState WHERE \(key));
            """
    }

    static func triggerNames(for table: SyncedTable) -> [String] {
        ["ins", "uuid", "upd", "del"].map { "trg_sync_\(table.wire)_\($0)" }
    }

    /// A row's uuid changed (a generated row takes its fixed uuid right after it is made with a
    /// random one). No row has the old uuid now, so its clocks can never be sent: before this,
    /// they stayed "dirty" forever (thousands on a real phone). Sent at least once (a clean clock):
    /// the other devices have that copy, so it becomes a delete. Never sent: the clocks go.
    private static func oldIdentitySQL(for table: SyncedTable) -> String {
        let gone = "OLD.uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM \(table.local) WHERE uuid = OLD.uuid)"
        let wasSent = "EXISTS (SELECT 1 FROM SyncFieldState WHERE tbl = '\(table.wire)' AND uuid = OLD.uuid AND dirty = 0)"
        return """
            \(stampSQL(table: table.wire, uuid: "OLD.uuid", field: deletedField, when: "\(gone) AND \(wasSent)"))
            DELETE FROM SyncFieldState
             WHERE tbl = '\(table.wire)' AND uuid = OLD.uuid AND field <> '\(deletedField)' AND \(gone);
            """
    }

    /// The four clock triggers of one table, for the columns the table really has.
    static func triggersSQL(for table: SyncedTable, existingColumns: Set<String>) -> String {
        let columns = table.columns.filter { existingColumns.contains($0) }
        let names = triggerNames(for: table)
        let anyChanged = columns.map { "NEW.\($0) IS NOT OLD.\($0)" }.joined(separator: " OR ")
        let perField = columns.map {
            stampSQL(table: table.wire, uuid: "NEW.uuid", field: wireField(forColumn: $0),
                     when: "NEW.\($0) IS NOT OLD.\($0)")
        }.joined(separator: "\n")

        return """
            DROP TRIGGER IF EXISTS \(names[0]);
            DROP TRIGGER IF EXISTS \(names[1]);
            DROP TRIGGER IF EXISTS \(names[2]);
            DROP TRIGGER IF EXISTS \(names[3]);
            CREATE TRIGGER \(names[0]) AFTER INSERT ON \(table.local)
            WHEN \(notApplying) AND NEW.uuid IS NOT NULL
            BEGIN
            \(tickSQL)
            \(localEditSQL)
            \(stampSQL(table: table.wire, uuid: "NEW.uuid", field: allFieldsMarker))
            END;
            CREATE TRIGGER \(names[1]) AFTER UPDATE OF uuid ON \(table.local)
            WHEN \(notApplying) AND NEW.uuid IS NOT NULL AND OLD.uuid IS NOT NEW.uuid
            BEGIN
            \(tickSQL)
            \(localEditSQL)
            \(stampSQL(table: table.wire, uuid: "NEW.uuid", field: allFieldsMarker))
            \(oldIdentitySQL(for: table))
            END;
            CREATE TRIGGER \(names[2]) AFTER UPDATE ON \(table.local)
            WHEN \(notApplying) AND NEW.uuid IS NOT NULL AND OLD.uuid IS NEW.uuid AND (\(anyChanged))
            BEGIN
            \(tickSQL)
            \(localEditSQL)
            \(perField)
            END;
            CREATE TRIGGER \(names[3]) AFTER DELETE ON \(table.local)
            WHEN \(notApplying) AND OLD.uuid IS NOT NULL
            BEGIN
            \(tickSQL)
            \(localEditSQL)
            \(stampSQL(table: table.wire, uuid: "OLD.uuid", field: deletedField))
            END;
            """
    }

    /// Stable text hash (FNV-1a, 64 bit). Swift's `hashValue` changes on every launch.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}

/// The 8-hex-digit id of this app install (docs/sync-wire-format.md section 2.1).
///
/// Kept in the Keychain, "this device only", and never in the database: a database restored from a
/// backup or copied to another phone must not bring the id along, or two devices would hand out
/// the same clocks.
enum SyncDeviceId {
    private static let service = "com.arthurrios.finova.sync"
    private static let account = "device-id"

    static func isValid(_ id: String) -> Bool {
        id.count == 8 && id.allSatisfy { "0123456789abcdef".contains($0) }
    }

    static func random() -> String {
        String(format: "%08x", UInt32.random(in: .min ... .max))
    }

    /// If the Keychain can not be read or written, this id is used for the whole launch.
    private static let launchFallback = random()

    static func current() -> String {
        if let stored = read(), isValid(stored) { return stored }
        let fresh = random()
        if save(fresh) { return fresh }
        logError("[Sync] Could not keep the sync device id in the Keychain; using one for this launch")
        return launchFallback
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ id: String) -> Bool {
        SecItemDelete(baseQuery() as CFDictionary)
        var query = baseQuery()
        query[kSecValueData as String] = Data(id.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}

extension DBHelper {
    /// When a synced field of a local row last changed, on any device: the ms part of its sync
    /// clock. A new row has one clock for all its fields ("*") until the fields get their own;
    /// the newer of the two counts (clocks compare as text). Nil when the row has no clock.
    func syncClockMs(table: String, localTable: String, localId: Int, field: String) -> Int64? {
        let rows = queryRows(
            "SELECT MAX(s.clock) AS clock FROM SyncFieldState s JOIN \(localTable) t ON t.uuid = s.uuid "
                + "WHERE t.id = ? AND s.tbl = ? AND s.field IN (?, '\(SyncFieldClocks.allFieldsMarker)');",
            [localId, table, field])
        guard let clock = rows.first?["clock"] as? String,
              let ms = clock.split(separator: "-").first.flatMap({ Int64($0) }) else { return nil }
        return ms
    }
}
