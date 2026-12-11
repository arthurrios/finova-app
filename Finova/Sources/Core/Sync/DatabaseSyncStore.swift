//
//  DatabaseSyncStore.swift
//  Finova
//
//  The `SyncLocalStore` of the app: the real SQLite database (cloud sync plan step 5).
//
//  - Values: the travelling columns of docs/sync-wire-format.md section 4, read and written as
//    they are stored. `is_deleted` travels as `_deleted`. Columns named `is_*`, `has_*` and
//    `fx_is_received` travel as yes/no.
//  - Clocks: `SyncFieldState`. The clock of a field is the larger of its own row and the `*` row
//    ("every field, at this clock", written by the insert trigger).
//  - Inbound rows are written with `SyncClock.applying = 1`, so the triggers stamp nothing; this
//    file writes the arriving clocks itself, in the same transaction as the rows and the pull token.
//  - Fields and tables this app does not know are kept in `SyncExtraFields` and sent again.
//  - Only rows of the signed-in account (`user_id`) are read, counted or sent (case C12).
//

import Foundation

enum SyncStoreError: Error, CustomStringConvertible {
    case writeFailed(String)

    var description: String {
        switch self {
        case .writeFailed(let what): return "Sync store write failed: \(what)"
        }
    }
}

final class DatabaseSyncStore: SyncLocalStore {
    let account: String
    private let db: DBHelper
    private let backup: (String) -> Bool
    private let now: () -> Date
    /// Copies pulled settings to where the app reads them (UserDefaults). Injected for tests.
    private let settingsApplied: (String) -> Void

    /// Rows that could not be written (for example a unique key another row holds). They are
    /// logged and listed in the debug dump; the rest of the page is still applied.
    private(set) var skippedRows: [(key: SyncRowKey, reason: String)] = []

    /// Tables in the order inbound rows are written: a row's links point at rows written before it.
    static let applyOrder = [
        "credit_cards", "credit_card_statements", "wallets", "categories", "budgets", "currency_budgets",
        "budget_allocations", "currency_budget_allocations", "transactions", "wallet_entries",
    ]

    init(db: DBHelper, account: String,
         backup: ((String) -> Bool)? = nil,
         now: @escaping () -> Date = Date.init,
         settingsApplied: ((String) -> Void)? = nil) {
        self.db = db
        self.account = account
        self.now = now
        self.settingsApplied = settingsApplied ?? { account in
            guard SyncedSettings.applyToDefaults(uid: account, db: db) else { return }
            DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
        }
        self.backup = backup ?? { reason in
            BackupService.shared.createBackup(tag: reason, snapshot: { db.snapshotDatabase(tag: $0) }) != nil
        }
        db.runStatement("""
            CREATE TABLE IF NOT EXISTS SyncExtraFields (
                tbl TEXT NOT NULL,
                uuid TEXT NOT NULL,
                field TEXT NOT NULL,
                value TEXT NOT NULL,
                PRIMARY KEY (tbl, uuid, field)
            ) WITHOUT ROWID;
            """, [])
    }

    // MARK: - State

    private func stateKey(_ name: String) -> String { "sync_\(name):\(account)" }

    private func state(_ name: String) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [stateKey(name)]).first?["value"] as? String
    }

    private func setState(_ name: String, _ value: String?) throws {
        let ok: Bool
        if let value {
            ok = db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [stateKey(name), value])
        } else {
            ok = db.runStatement("DELETE FROM SyncState WHERE key = ?;", [stateKey(name)])
        }
        if !ok { throw SyncStoreError.writeFailed("state \(name)") }
    }

    var firstPullDone: Bool { state("first_pull_done") == "1" }
    var pullToken: String? { state("pull_token") }

    // MARK: - Columns

    private var columnCache: [String: [String: (notNull: Bool, hasDefault: Bool)]] = [:]

    private func columns(of localTable: String) -> [String: (notNull: Bool, hasDefault: Bool)] {
        if let cached = columnCache[localTable] { return cached }
        var result: [String: (Bool, Bool)] = [:]
        for row in db.queryRows("SELECT name, \"notnull\" AS nn, dflt_value FROM pragma_table_info(?);", [localTable]) {
            guard let name = row["name"] as? String else { continue }
            result[name] = ((row["nn"] as? Int ?? 0) == 1, row["dflt_value"] != nil)
        }
        columnCache[localTable] = result
        return result
    }

    static func isYesNo(_ column: String) -> Bool {
        column.hasPrefix("is_") || column.hasPrefix("has_") || column == "fx_is_received"
    }

    static func column(forWireField field: String) -> String {
        field == syncDeletedField ? "is_deleted" : field
    }

    private func table(_ wire: String) -> SyncedTable? {
        SyncFieldClocks.tables.first { $0.wire == wire }
    }

    /// The travelling columns this database really has.
    private func travelling(_ table: SyncedTable) -> [String] {
        let existing = columns(of: table.local)
        return table.columns.filter { existing[$0] != nil }
    }

    // MARK: - Read

    /// Built-in categories share one uuid (`builtin.<key>`) between this account's row and the
    /// local template with no user (seeded before login). Sync reads and writes this account's row;
    /// it used to find the template first, so built-in category edits never synced either way.
    static let ownRowFirst = "ORDER BY CASE WHEN user_id = ? THEN 0 ELSE 1 END LIMIT 1"

    func row(_ key: SyncRowKey) -> SyncRowState? {
        var state = SyncRowState()
        var found = false

        if let table = table(key.table) {
            let cols = travelling(table)
            let rows = db.queryRows(
                "SELECT user_id AS __owner, \(cols.joined(separator: ", ")) FROM \(table.local) WHERE uuid = ? \(Self.ownRowFirst);",
                [key.id, account])
            if let row = rows.first {
                // A row of another account on this device is not this account's row.
                guard row["__owner"] as? String == account else { return nil }
                found = true
                for column in cols {
                    state.values[SyncFieldClocks.wireField(forColumn: column)] = Self.value(row[column], column: column)
                }
            }
        }
        for extra in db.queryRows("SELECT field, value FROM SyncExtraFields WHERE tbl = ? AND uuid = ?;", [key.table, key.id]) {
            guard let field = extra["field"] as? String, let json = extra["value"] as? String,
                  let value = Self.decode(json) else { continue }
            state.values[field] = value
            found = true
        }

        var star: HybridLogicalClock?
        var own: [String: HybridLogicalClock] = [:]
        for clockRow in db.queryRows("SELECT field, clock FROM SyncFieldState WHERE tbl = ? AND uuid = ?;", [key.table, key.id]) {
            guard let field = clockRow["field"] as? String, let text = clockRow["clock"] as? String,
                  let clock = HybridLogicalClock(text) else { continue }
            if field == SyncFieldClocks.allFieldsMarker { star = clock } else { own[field] = clock }
        }
        // A hard-deleted row: only its `_deleted` clock is left.
        if !found, let deleted = own[syncDeletedField] {
            state.values[syncDeletedField] = .bool(true)
            state.clocks[syncDeletedField] = deleted
            return state
        }
        guard found else { return nil }
        for field in state.values.keys {
            switch (own[field], star) {
            case let (a?, b?): state.clocks[field] = max(a, b)
            case let (a?, nil): state.clocks[field] = a
            case let (nil, b?): state.clocks[field] = b
            case (nil, nil): break
            }
        }
        return state
    }

    static func value(_ raw: Any?, column: String) -> SyncValue {
        switch raw {
        case let i as Int: return isYesNo(column) ? .bool(i != 0) : .int(Int64(i))
        case let d as Double: return .int(Int64(d))
        case let s as String: return .text(s)
        default: return .null
        }
    }

    static func binding(_ value: SyncValue) -> Any? {
        switch value {
        case .int(let i): return i
        case .text(let s): return s
        case .bool(let b): return b ? 1 : 0
        case .null: return nil
        }
    }

    static func encode(_ value: SyncValue) -> String {
        (try? String(data: JSONEncoder().encode([value]), encoding: .utf8)) ?? "[null]"
    }

    static func decode(_ json: String) -> SyncValue? {
        (try? JSONDecoder().decode([SyncValue].self, from: Data(json.utf8)))?.first
    }

    func liveRowCount() -> Int {
        SyncFieldClocks.tables.reduce(0) { total, table in
            total + (db.queryRows(
                "SELECT COUNT(*) AS n FROM \(table.local) WHERE is_deleted = 0 AND uuid IS NOT NULL AND user_id = ?;",
                [account]).first?["n"] as? Int ?? 0)
        }
    }

    // MARK: - Write

    func commit(_ writes: [SyncRowWrite], pullToken: String, firstPullDone: Bool) throws {
        let ordered = writes.sorted {
            (Self.applyOrder.firstIndex(of: $0.key.table) ?? Int.max) < (Self.applyOrder.firstIndex(of: $1.key.table) ?? Int.max)
        }
        try db.inTransaction {
            guard db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []) else {
                throw SyncStoreError.writeFailed("applying flag")
            }
            do {
                for write in ordered { try apply(write) }
                db.resolveUuidForeignKeys()
                db.runStatement("""
                    UPDATE WalletEntries
                       SET split_of_tx_id = (SELECT t.id FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid)
                     WHERE split_of_tx_uuid IS NOT NULL
                       AND EXISTS (SELECT 1 FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid)
                       AND split_of_tx_id IS NOT (SELECT t.id FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid);
                    """, [])
                advanceLocalClock(past: writes.flatMap { $0.row.clocks.values })
                try setState("pull_token", pullToken)
                if firstPullDone { try setState("first_pull_done", "1") }
            } catch {
                db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", [])
                throw error
            }
            db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", [])
        }
        TransactionRepository.invalidateCache()
        if writes.contains(where: { $0.key.table == "settings" }) {
            settingsApplied(account)
        }
    }

    private func apply(_ write: SyncRowWrite) throws {
        let key = write.key
        var extras: [String: SyncValue] = [:]

        if let table = table(key.table) {
            let existing = columns(of: table.local)
            var values: [(column: String, value: SyncValue)] = []
            for (field, value) in write.row.values {
                let column = Self.column(forWireField: field)
                if table.columns.contains(column), existing[column] != nil {
                    values.append((column, value))
                } else {
                    extras[field] = value
                }
            }
            let owner = db.queryRows("SELECT user_id FROM \(table.local) WHERE uuid = ? \(Self.ownRowFirst);",
                                     [key.id, account]).first
            // A row with no user is a local template (a built-in category seeded before login):
            // this account gets its own row, made below like any new row.
            let ownerId = owner?["user_id"] as? String
            let isTemplate = owner != nil && ownerId == nil && table.wire == "categories"
            if owner != nil && !isTemplate {
                guard ownerId == account else {
                    skip(key, "the uuid belongs to another account on this device")
                    return
                }
                if !values.isEmpty {
                    let sets = values.map { "\($0.column) = ?" }.joined(separator: ", ")
                    guard db.runStatement("UPDATE \(table.local) SET \(sets) WHERE uuid = ? AND user_id = ?;",
                                          values.map { Self.binding($0.value) } + [key.id, account]) else {
                        skip(key, "update failed")
                        return
                    }
                }
            } else if write.row.isDeleted && values.count <= 1 {
                // Only a delete mark for a row this device never had: keep the clock, make no row.
            } else {
                guard insert(key, table: table, values: values, existing: existing) else { return }
            }
        } else {
            extras = write.row.values
        }

        for (field, value) in extras {
            guard db.runStatement("INSERT OR REPLACE INTO SyncExtraFields (tbl, uuid, field, value) VALUES (?, ?, ?, ?);",
                                  [key.table, key.id, field, Self.encode(value)]) else {
                throw SyncStoreError.writeFailed("extra field \(field)")
            }
        }
        for (field, clock) in write.row.clocks {
            let dirty: Int?
            if write.dirty.contains(field) { dirty = 1 } else if write.clean.contains(field) { dirty = 0 } else { dirty = nil }
            guard db.runStatement("""
                INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, COALESCE(?, 0))
                ON CONFLICT (tbl, uuid, field) DO UPDATE SET clock = excluded.clock,
                    dirty = COALESCE(?, SyncFieldState.dirty);
                """, [key.table, key.id, field, clock.description, dirty, dirty]) else {
                throw SyncStoreError.writeFailed("clock \(key.table).\(field)")
            }
        }
    }

    /// Inserts a row this device does not have yet. Local-only columns that must not be empty get
    /// local values: the account, now, or the local id of a linked card.
    private func insert(_ key: SyncRowKey, table: SyncedTable, values: [(column: String, value: SyncValue)],
                        existing: [String: (notNull: Bool, hasDefault: Bool)]) -> Bool {
        var columns = ["uuid"] + values.map(\.column)
        var bindings: [Any?] = [key.id] + values.map { Self.binding($0.value) }
        let given = Set(columns)
        let seconds = Int(now().timeIntervalSince1970)
        for (column, info) in existing where !given.contains(column) {
            switch column {
            case "user_id":
                columns.append(column); bindings.append(account)
            case "created_at", "updated_at":
                columns.append(column); bindings.append(seconds)
            case "credit_card_id" where info.notNull:
                let cardUuid: String? = values.first { $0.column == "credit_card_uuid" }.flatMap {
                    if case .text(let s) = $0.value { return s } else { return nil }
                }
                let id = cardUuid.flatMap {
                    db.queryRows("SELECT id FROM CreditCards WHERE uuid = ?;", [$0]).first?["id"] as? Int
                }
                columns.append(column); bindings.append(id ?? 0)
            default:
                continue
            }
        }
        let missing = existing.filter { $0.value.notNull && !$0.value.hasDefault && !columns.contains($0.key) && $0.key != "id" }
        if !missing.isEmpty {
            skip(key, "missing required fields \(missing.keys.sorted())")
            return false
        }
        let marks = Array(repeating: "?", count: columns.count).joined(separator: ", ")
        guard db.runStatement("INSERT INTO \(table.local) (\(columns.joined(separator: ", "))) VALUES (\(marks));", bindings) else {
            skip(key, "insert failed (a unique key may be held by another row)")
            return false
        }
        return true
    }

    private func skip(_ key: SyncRowKey, _ reason: String) {
        skippedRows.append((key, reason))
        logError("[Sync] Skipped \(key.table) \(key.id): \(reason)")
    }

    /// Moves the SQL clock past what this run saw, so the next local edit is later than all of it.
    /// A clock more than 24 hours ahead is not adopted (docs/sync-wire-format.md section 2).
    private func advanceLocalClock(past clocks: [HybridLogicalClock]) {
        let limit = Int64(now().timeIntervalSince1970 * 1000) + HybridLogicalClockGenerator.maxAdoptedDriftMillis
        guard let top = clocks.filter({ $0.millis <= limit }).max() else { return }
        db.runStatement("""
            UPDATE SyncClock SET
                counter = CASE WHEN ? > last_ms THEN ? WHEN ? = last_ms THEN MAX(counter, ?) ELSE counter END,
                last_ms = MAX(last_ms, ?)
             WHERE id = 1;
            """, [top.millis, Int(top.counter), top.millis, Int(top.counter), top.millis])
    }

    /// The SQL clock as it is now, to start the in-memory clock of a run from it.
    func currentLocalClock() -> HybridLogicalClock? {
        guard let row = db.queryRows("SELECT last_ms, counter, device FROM SyncClock WHERE id = 1;", []).first,
              let ms = row["last_ms"] as? Int, let counter = row["counter"] as? Int,
              let device = row["device"] as? String else { return nil }
        return HybridLogicalClock(millis: Int64(ms), counter: UInt16(clamping: counter), device: device)
    }

    /// A new clock from the SQL clock (the same one the triggers use).
    private func newSQLClock() -> String? {
        guard db.runStatement(SyncFieldClocks.tickSQL, []) else { return nil }
        return db.queryRows("SELECT \(SyncFieldClocks.clockSQL) AS c;", []).first?["c"] as? String
    }

    // MARK: - Send

    func dirtyChanges() -> [SyncChange] {
        // Rows that never synced get their whole-row clock FIRST. The two repairs below write
        // single fields through the triggers; on a row with no clock yet that left only those
        // fields to send, and the other device skipped the row as incomplete (real-copy run,
        // 2026-12-10: 613 transactions never arrived).
        stampRowsWithoutClocks()
        // Both need the whole-row clocks above, which exist only after the first full pull; before
        // it nothing old is sent anyway.
        if firstPullDone {
            // A pointer to a row that does not exist can not get a uuid twin; fix those first, or
            // the other device reads those rows as new series and makes their months again.
            db.relinkOrphanInstallments(userId: account)
            db.repairDanglingSeriesLinks(userId: account)
            // Links that exist only as a local integer (rows from before step 3, the demo seeder,
            // older write paths) get their uuid twin: only the uuid travels. Without it the other
            // device gets series months with no series, rebuilds every month and sends the copies back.
            db.deriveUuidForeignKeys()
        }
        pruneOrphanClocks()
        let keys = db.queryRows("SELECT DISTINCT tbl, uuid FROM SyncFieldState WHERE dirty = 1;", [])
        return keys.compactMap { entry -> SyncChange? in
            guard let tbl = entry["tbl"] as? String, let uuid = entry["uuid"] as? String,
                  let row = row(SyncRowKey(table: tbl, id: uuid)) else { return nil }
            let values = row.values.filter { row.clocks[$0.key] != nil }
            guard !values.isEmpty else { return nil }
            return SyncChange(table: tbl, id: uuid, values: values, clocks: row.clocks, schema: 1)
        }
    }

    /// Dirty clocks of a uuid no row has, with no delete to send and no extra fields: they can
    /// never be sent (`row` is nil), so they only made the dirty count wrong. Left by generated rows
    /// that took their fixed uuid before the uuid trigger cleaned the old one up.
    func pruneOrphanClocks() {
        var removed = 0
        for table in SyncFieldClocks.tables {
            let orphan = """
                SELECT s.uuid FROM SyncFieldState s
                 WHERE s.tbl = ? AND s.dirty = 1
                   AND NOT EXISTS (SELECT 1 FROM \(table.local) r WHERE r.uuid = s.uuid)
                   AND NOT EXISTS (SELECT 1 FROM SyncFieldState d
                                    WHERE d.tbl = s.tbl AND d.uuid = s.uuid AND d.field = ?)
                   AND NOT EXISTS (SELECT 1 FROM SyncExtraFields e WHERE e.tbl = s.tbl AND e.uuid = s.uuid)
                """
            let before = dirtyFieldCount()
            db.runStatement("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid IN (\(orphan));",
                            [table.wire, table.wire, syncDeletedField])
            removed += before - dirtyFieldCount()
        }
        if removed > 0 { logInfo("[Sync] Removed \(removed) clocks of rows that no longer exist") }
    }

    /// Rows from before sync have no clock. After the first full pull they get one `*` clock and
    /// are sent (plan step 3a: "the first sync uploads them").
    private func stampRowsWithoutClocks() {
        guard firstPullDone, let fresh = newSQLClock() else { return }
        for table in SyncFieldClocks.tables {
            // A setting with no clock was decided by the app, never edited by the user here: it
            // gets the oldest clock there is, so any real edit on any device beats it (SyncedSettings).
            let clock = table.wire == "settings"
                ? HybridLogicalClock(millis: 0, counter: 0, device: db.syncDeviceId).description
                : fresh
            db.runStatement("""
                INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                SELECT ?, r.uuid, ?, ?, 1 FROM \(table.local) r
                 WHERE r.uuid IS NOT NULL AND r.user_id = ?
                   AND NOT EXISTS (SELECT 1 FROM SyncFieldState s WHERE s.tbl = ? AND s.uuid = r.uuid);
                """, [table.wire, SyncFieldClocks.allFieldsMarker, clock, account, table.wire])

            // A row from before sync that an app pass edited before the first sync (the USD reprice
            // at launch) has clocks for the edited fields only, and no `*`. Only those fields were
            // ever sent, and every other device skipped the row as incomplete (real two-device run,
            // 2026-12-11: 76 repriced rows never reached the Mac, whose statement repair then removed
            // the card statements that looked empty). Each missing field gets the OLDEST clock: a
            // device without the row takes it whole, and a device that has it keeps its own values.
            // Rows that came from the cloud carry a clock for every field, so this adds nothing there.
            // Settings are not rows of a ledger: a setting with no clock is handled above and by
            // SyncFieldMerge (any clocked value beats it).
            guard table.wire != "settings" else { continue }
            let oldest = HybridLogicalClock(millis: 0, counter: 0, device: db.syncDeviceId).description
            for column in table.columns {
                let field = SyncFieldClocks.wireField(forColumn: column)
                db.runStatement("""
                    INSERT OR IGNORE INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                    SELECT ?, r.uuid, ?, ?, 1 FROM \(table.local) r
                     WHERE r.uuid IS NOT NULL AND r.user_id = ?
                       AND NOT EXISTS (SELECT 1 FROM SyncFieldState s
                                        WHERE s.tbl = ? AND s.uuid = r.uuid AND s.field IN (?, ?));
                    """, [table.wire, field, oldest, account, table.wire, SyncFieldClocks.allFieldsMarker, field])
            }
        }
    }

    func markSent(_ changes: [SyncChange]) throws {
        try db.inTransaction {
            for change in changes {
                for (field, clock) in change.clocks {
                    guard db.runStatement("""
                        UPDATE SyncFieldState SET dirty = 0
                         WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?;
                        """, [change.table, change.id, field, clock.description]) else {
                        throw SyncStoreError.writeFailed("mark sent")
                    }
                }
                // `*` is sent when every field it covers went out at least as new as it.
                if let oldest = change.clocks.values.min() {
                    db.runStatement("""
                        UPDATE SyncFieldState SET dirty = 0
                         WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?;
                        """, [change.table, change.id, SyncFieldClocks.allFieldsMarker, oldest.description])
                }
            }
        }
    }

    func takeBackup(reason: String) throws {
        guard backup(reason) else { throw SyncStoreError.writeFailed("backup \(reason)") }
    }

    func restampAll(newClock: () -> HybridLogicalClock) throws {
        try db.inTransaction {
            for table in SyncFieldClocks.tables {
                for row in db.queryRows("SELECT uuid FROM \(table.local) WHERE uuid IS NOT NULL AND user_id = ?;", [account]) {
                    guard let uuid = row["uuid"] as? String else { continue }
                    db.runStatement("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ?;", [table.wire, uuid])
                    guard db.runStatement(
                        "INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, 1);",
                        [table.wire, uuid, SyncFieldClocks.allFieldsMarker, newClock().description]) else {
                        throw SyncStoreError.writeFailed("restamp")
                    }
                }
            }
            try setState("pull_token", nil)
        }
    }

    /// The cloud lost its copy (zone deleted): send every row again with the clocks it has, and
    /// pull from the start. No clock changes, so no device's newer edit loses.
    func markAllForResend() throws {
        try db.inTransaction {
            guard db.runStatement("UPDATE SyncFieldState SET dirty = 1;", []) else {
                throw SyncStoreError.writeFailed("resend")
            }
            try setState("pull_token", nil)
        }
    }

    // MARK: - Debug

    /// Fields not sent yet, for the sync status line and the debug dump.
    func dirtyFieldCount() -> Int {
        db.queryRows("SELECT COUNT(*) AS n FROM SyncFieldState WHERE dirty = 1;", []).first?["n"] as? Int ?? 0
    }

    /// Every synced row of this account, for the debug dump (docs/cloud-sync-e2e-test-plan.md section 3).
    func allRows() -> [SyncRowKey: SyncRowState] {
        var result: [SyncRowKey: SyncRowState] = [:]
        for table in SyncFieldClocks.tables {
            for row in db.queryRows("SELECT uuid FROM \(table.local) WHERE uuid IS NOT NULL AND user_id = ?;", [account]) {
                guard let uuid = row["uuid"] as? String else { continue }
                let key = SyncRowKey(table: table.wire, id: uuid)
                result[key] = self.row(key)
            }
        }
        return result
    }
}
