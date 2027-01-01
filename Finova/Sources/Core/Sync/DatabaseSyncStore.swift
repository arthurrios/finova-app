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
//  - One store per cloud (`place`). Since 2026-12-11 a device may sync with iCloud AND Google Drive.
//    `SyncSent (tbl, uuid, field, place, clock)` holds the newest clock each cloud has of a field.
//    A field is unsent to a cloud while that cloud holds no clock as new as the field's. What
//    arrives from one cloud is recorded for that cloud only, so the other cloud gets it too.
//    `SyncFieldState.dirty` keeps its old meaning: 1 = no cloud has this clock yet.
//  - Inbound pages are written in short transactions (`writeBatchSize` rows), so a UI write never
//    waits long behind a big download. The pull position moves only with a page's last batch.
//  - One store per SPACE too (family groups, docs/family-groups-build.md). Personal (the default)
//    = `user_id = account AND shared_group_id IS NULL`; a group = `shared_group_id = <group>`, rows
//    of every member. Every row query goes through `scope`. A group space has its own state keys
//    (`SyncSpace.stateSuffix`) and sent marks (`SyncSpace.sentTag`); `created_by_uid` travels there.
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
    /// The cloud this store reads and sends for.
    let place: SyncPlace
    private let variant: String
    /// The personal space of `account`, or one family group.
    let space: SyncSpace
    /// Rows per write transaction while applying inbound changes.
    var writeBatchSize = 50
    /// The longest a write transaction of this store held the database, in seconds (tests, logs).
    private(set) var longestWriteHold: TimeInterval = 0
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

    /// `variant`: a second copy of the space in the same cloud (a Drive group's new files, next to its
    /// older folder) keeps its own marks and pull position.
    init(db: DBHelper, account: String, place: SyncPlace = .icloud, variant: String = "", space: SyncSpace = .personal,
         backup: ((String) -> Bool)? = nil,
         now: @escaping () -> Date = Date.init,
         settingsApplied: ((String) -> Void)? = nil) {
        self.db = db
        self.account = account
        self.place = place
        self.variant = variant
        self.space = space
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
        Self.createSentTable(db)
        Self.migrateToPerPlace(db: db, legacyPlace: SyncPlace.legacy)
    }

    // MARK: - Per-cloud sent marks

    static func createSentTable(_ db: DBHelper) {
        db.runStatement("""
            CREATE TABLE IF NOT EXISTS SyncSent (
                tbl TEXT NOT NULL,
                uuid TEXT NOT NULL,
                field TEXT NOT NULL,
                place TEXT NOT NULL,
                clock TEXT NOT NULL,
                PRIMARY KEY (tbl, uuid, field, place)
            ) WITHOUT ROWID;
            """, [])
    }

    private static let perPlaceMigrationKey = "sync_per_place_v1"

    /// Once per database: the single-cloud state becomes the state of the cloud the device used.
    /// Every clock that cloud took (`dirty = 0`) is recorded as sent to it, and its pull position
    /// and "read in full" mark move to its own keys. Nothing is sent again, nothing is read again.
    static func migrateToPerPlace(db: DBHelper, legacyPlace: SyncPlace) {
        guard db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [perPlaceMigrationKey]).first == nil else { return }
        do {
            try db.inTransaction {
                guard db.runStatement("""
                    INSERT OR IGNORE INTO SyncSent (tbl, uuid, field, place, clock)
                    SELECT tbl, uuid, field, ?, clock FROM SyncFieldState WHERE dirty = 0;
                    """, [legacyPlace.rawValue]) else { throw SyncStoreError.writeFailed("migrate sent") }
                for name in ["pull_token", "first_pull_done"] {
                    // "sync_pull_token:<account>" -> "sync_pull_token@icloud:<account>"
                    let old = "sync_\(name)"
                    guard db.runStatement("""
                        UPDATE OR IGNORE SyncState SET key = ? || substr(key, ?)
                         WHERE substr(key, 1, ?) = ?;
                        """, ["\(old)@\(legacyPlace.rawValue)", old.count + 1, old.count + 1, old + ":"]) else {
                        throw SyncStoreError.writeFailed("migrate \(name)")
                    }
                }
                guard db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, '1');",
                                      [perPlaceMigrationKey]) else { throw SyncStoreError.writeFailed("migrate flag") }
            }
            logInfo("[Sync] Sync state moved to per-cloud marks (\(legacyPlace.rawValue))")
        } catch {
            logError("[Sync] Per-cloud migration failed, will retry: \(error)")
        }
    }

    /// Fields this store's cloud does not hold yet. A field no cloud took (`dirty = 1`) is unsent
    /// everywhere; a field some cloud took is unsent to every other cloud until it takes it too.
    /// A clean field no cloud is on record for (a local template, a seeded default) is not sent.
    /// Only this space's fields: the personal store never picks a group row or a group-only table;
    /// a group store picks only rows with its own `shared_group_id` (a group row deleted for good
    /// has no row left to tell its space, so groups delete with tombstones only).
    private var unsentSQL: (sql: String, args: [Any?]) {
        var args: [Any?] = []
        let spaceFilter: String
        switch space {
        case .personal:
            let groupOnly = SyncSpace.groupOnlyTables.sorted().map { "'\($0)'" }.joined(separator: ", ")
            let groupRows = spaceTables.filter { hasGroupColumn($0.local) }.map {
                "(s.tbl = '\($0.wire)' AND EXISTS (SELECT 1 FROM \($0.local) g WHERE g.uuid = s.uuid AND g.shared_group_id IS NOT NULL))"
            }
            spaceFilter = "AND s.tbl NOT IN (\(groupOnly))"
                + (groupRows.isEmpty ? "" : " AND NOT (\(groupRows.joined(separator: " OR ")))")
        case .group(let id):
            let own = spaceTables.filter { hasGroupColumn($0.local) }.map {
                "(s.tbl = '\($0.wire)' AND EXISTS (SELECT 1 FROM \($0.local) g WHERE g.uuid = s.uuid AND g.shared_group_id = ?))"
            }
            args = Array(repeating: id, count: own.count)
            spaceFilter = own.isEmpty ? "AND 0" : "AND (\(own.joined(separator: " OR ")))"
        }
        let sql = """
        FROM SyncFieldState s
        WHERE (s.dirty = 1 OR EXISTS (SELECT 1 FROM SyncSent a
                                       WHERE a.tbl = s.tbl AND a.uuid = s.uuid AND a.field = s.field))
          \(spaceFilter)
          AND NOT EXISTS (SELECT 1 FROM SyncSent x
                           WHERE x.tbl = s.tbl AND x.uuid = s.uuid AND x.field = s.field
                             AND x.place = ? AND x.clock >= s.clock)
        """
        return (sql, args + [sentTag])
    }

    func unsentFields(_ key: SyncRowKey) -> Set<String>? {
        let key = localKey(key)
        let unsent = unsentSQL
        let rows = db.queryRows("SELECT s.field AS field \(unsent.sql) AND s.tbl = ? AND s.uuid = ?;",
                                unsent.args + [key.table, key.id])
        return Set(rows.compactMap { $0["field"] as? String })
    }

    /// The key of this account's row in the local tables. Only a setting's can differ from the one
    /// that travels: a second person on this phone (`SyncedSettings.localId`).
    private func localKey(_ key: SyncRowKey) -> SyncRowKey {
        guard key.table == "settings" else { return key }
        return SyncRowKey(table: key.table, id: SyncedSettings.localId(key.id, uid: account, db: db))
    }

    private func wireId(_ localId: String, table: String) -> String {
        table == "settings" ? SyncedSettings.wireId(localId) : localId
    }

    /// `SyncSent.place` of this store: the place for personal, "<place>:group:<id>" for a group.
    private var sentTag: String { space.sentTag(place) + variant }

    /// Records that this store's cloud holds `clock` (or newer) for the field.
    private func noteSent(table: String, id: String, field: String, clock: HybridLogicalClock) throws {
        guard db.runStatement("""
            INSERT INTO SyncSent (tbl, uuid, field, place, clock) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (tbl, uuid, field, place) DO UPDATE SET clock = MAX(SyncSent.clock, excluded.clock);
            """, [table, id, field, sentTag, clock.description]) else {
            throw SyncStoreError.writeFailed("sent mark \(table).\(field)")
        }
    }

    /// The cloud holds these clocks of the row. `*` ("every field, at this clock") counts as held
    /// when the cloud holds every field of the row at least as new.
    private func noteCloudHas(_ key: SyncRowKey, _ clocks: [String: HybridLogicalClock], rowFields: Set<String>) throws {
        for (field, clock) in clocks {
            try noteSent(table: key.table, id: key.id, field: field, clock: clock)
        }
        if !rowFields.isEmpty, rowFields.isSubset(of: clocks.keys), let oldest = rowFields.compactMap({ clocks[$0] }).min() {
            try noteSent(table: key.table, id: key.id, field: SyncFieldClocks.allFieldsMarker, clock: oldest)
        }
    }

    // MARK: - State

    /// "sync_<name>:<account>" for personal (as before), "sync_<name>:group:<id>:<account>" for a group.
    private func stateKey(_ name: String) -> String { "sync_\(name)\(space.stateSuffix):\(account)" }
    /// The key of a per-cloud value: "sync_pull_token@drive:<account>".
    private func placeKey(_ name: String, _ place: SyncPlace) -> String { "\(name)@\(place.rawValue)\(variant)" }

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

    var firstPullDone: Bool { state(placeKey("first_pull_done", place)) == "1" }
    var anyPlacePulled: Bool {
        firstPullDone || SyncPlace.allCases.contains { state("first_pull_done@\($0.rawValue)") == "1" }
    }
    var pullToken: String? { state(placeKey("pull_token", place)) }

    /// Forgets this cloud's pull position (the next pull starts from the beginning).
    private func clearPullToken(_ place: SyncPlace) throws { try setState(placeKey("pull_token", place), nil) }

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

    /// A synced table of THIS space. Nil for a table the space does not sync.
    private func table(_ wire: String) -> SyncedTable? {
        guard space.includes(table: wire) else { return nil }
        return SyncFieldClocks.tables.first { $0.wire == wire }
    }

    /// The synced tables of a space.
    static func dataTables(in space: SyncSpace) -> [SyncedTable] {
        SyncFieldClocks.tables.filter { space.includes(table: $0.wire) }
    }

    private var spaceTables: [SyncedTable] { Self.dataTables(in: space) }

    /// The columns that travel in this space: in a group `created_by_uid` travels too (it drives
    /// the ownership rule, `GroupChangeGuard`). It is set once, at insert, so the `*` clock covers it.
    /// Personal sync does not send it (unchanged wire for every personal row).
    private func spaceColumns(_ table: SyncedTable) -> [String] {
        guard space.groupId != nil, columns(of: table.local)[GroupWire.createdBy] != nil else { return table.columns }
        return table.columns + [GroupWire.createdBy]
    }

    /// The travelling columns this database really has.
    private func travelling(_ table: SyncedTable) -> [String] {
        let existing = columns(of: table.local)
        return spaceColumns(table).filter { existing[$0] != nil }
    }

    private func hasGroupColumn(_ localTable: String) -> Bool {
        columns(of: localTable)["shared_group_id"] != nil
    }

    /// THE row filter of this space for a local table: personal = this account's rows that are in
    /// no group; a group = that group's rows, whoever made them.
    private func scope(_ localTable: String, alias: String? = nil) -> (sql: String, args: [Any?]) {
        let p = alias.map { "\($0)." } ?? ""
        switch space {
        case .personal:
            return hasGroupColumn(localTable)
                ? ("\(p)user_id = ? AND \(p)shared_group_id IS NULL", [account])
                : ("\(p)user_id = ?", [account])
        case .group(let id):
            return ("\(p)shared_group_id = ?", [id])
        }
    }

    /// A local row with this owner and group column is a row of this space.
    private func inSpace(owner: String?, group: String?) -> Bool {
        switch space {
        case .personal: return owner == account && group == nil
        case .group(let id): return group == id
        }
    }

    private func groupColumnSQL(_ localTable: String) -> String {
        hasGroupColumn(localTable) ? "shared_group_id" : "NULL"
    }

    // MARK: - Read

    /// Built-in categories share one uuid (`builtin.<key>`) between this account's row and the
    /// local template with no user (seeded before login). Sync reads and writes this account's row;
    /// it used to find the template first, so built-in category edits never synced either way.
    static let ownRowFirst = "ORDER BY CASE WHEN user_id = ? THEN 0 ELSE 1 END LIMIT 1"

    func row(_ key: SyncRowKey) -> SyncRowState? { localRow(localKey(key)) }

    private func localRow(_ key: SyncRowKey) -> SyncRowState? {
        // A table this space does not sync has no row here (a group never reads a personal wallet).
        guard space.includes(table: key.table) else { return nil }
        var state = SyncRowState()
        var found = false

        if let table = table(key.table) {
            let cols = travelling(table)
            let rows = db.queryRows(
                "SELECT user_id AS __owner, \(groupColumnSQL(table.local)) AS __group, \(cols.joined(separator: ", ")) FROM \(table.local) WHERE uuid = ? \(Self.ownRowFirst);",
                [key.id, account])
            if let row = rows.first {
                // A row of another account, or of another space, on this device is not this store's row.
                guard inSpace(owner: row["__owner"] as? String, group: row["__group"] as? String) else { return nil }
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
        for field in SyncFieldClocks.lateFields[key.table] ?? []
        where state.values[field] == .null && state.clocks[field] == nil {
            state.values[field] = nil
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
        spaceTables.reduce(0) { total, table in
            let scope = scope(table.local)
            return total + (db.queryRows(
                "SELECT COUNT(*) AS n FROM \(table.local) WHERE is_deleted = 0 AND uuid IS NOT NULL AND \(scope.sql);",
                scope.args).first?["n"] as? Int ?? 0)
        }
    }

    // MARK: - Write

    func commit(_ writes: [SyncRowWrite], pullToken: String, firstPullDone: Bool) throws {
        let ordered = writes.sorted {
            (Self.applyOrder.firstIndex(of: $0.key.table) ?? Int.max) < (Self.applyOrder.firstIndex(of: $1.key.table) ?? Int.max)
        }
        // Short transactions: a UI write waits at most one batch. Writing a batch twice (the app
        // stopped before the last one) changes nothing: equal clocks merge to the same row.
        let size = max(1, writeBatchSize)
        var start = 0
        repeat {
            let end = min(start + size, ordered.count)
            let isLast = end == ordered.count
            try commitBatch(Array(ordered[start..<end]), pullToken: isLast ? pullToken : nil,
                            firstPullDone: isLast && firstPullDone, isLast: isLast)
            start = end
            // The database lock is not fair: taken back at once, a waiting UI write never gets in.
            // Hand it over to every waiting writer before the next batch.
            if !isLast { db.yieldToWaitingWriters() }
        } while start < ordered.count
        TransactionRepository.invalidateCache()
        if writes.contains(where: { $0.key.table == "settings" && !$0.cloudClocksOnly }) {
            settingsApplied(account)
        }
    }

    private func commitBatch(_ batch: [SyncRowWrite], pullToken: String?, firstPullDone: Bool, isLast: Bool) throws {
        let started = Date()
        defer { longestWriteHold = max(longestWriteHold, Date().timeIntervalSince(started)) }
        try db.inTransaction {
            guard db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []) else {
                throw SyncStoreError.writeFailed("applying flag")
            }
            do {
                for write in batch { try apply(write) }
                if isLast {
                    // Whole-table passes: once per page, after its last batch.
                    db.resolveUuidForeignKeys()
                    db.runStatement("""
                        UPDATE WalletEntries
                           SET split_of_tx_id = (SELECT t.id FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid)
                         WHERE split_of_tx_uuid IS NOT NULL
                           AND EXISTS (SELECT 1 FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid)
                           AND split_of_tx_id IS NOT (SELECT t.id FROM Transactions t WHERE t.uuid = WalletEntries.split_of_tx_uuid);
                        """, [])
                    // Another phone unlinked a part (its income was deleted but the part kept): the
                    // local integer link goes too, or this phone kept hiding the part and would delete
                    // it with an income it no longer belongs to.
                    db.runStatement("""
                        UPDATE WalletEntries SET split_of_tx_id = NULL
                         WHERE split_of_tx_id IS NOT NULL AND COALESCE(split_of_tx_uuid, '') = '';
                        """, [])
                }
                advanceLocalClock(past: batch.filter { !$0.cloudClocksOnly }.flatMap { $0.row.clocks.values })
                if let pullToken { try setState(placeKey("pull_token", place), pullToken) }
                if firstPullDone { try setState(placeKey("first_pull_done", place), "1") }
            } catch {
                db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", [])
                throw error
            }
            db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", [])
        }
    }

    private func apply(_ write: SyncRowWrite) throws {
        let key = localKey(write.key)
        if write.cloudClocksOnly {
            try noteCloudHas(key, write.inbound, rowFields: Set(write.row.values.keys))
            return
        }
        // A table this space does not sync: nothing is kept, not even a clock. A row sent into a
        // group under a personal-only table must never touch personal clocks (and the reverse).
        guard space.includes(table: key.table) else {
            skip(key, "the table is not synced in this space")
            return
        }
        var extras: [String: SyncValue] = [:]

        if let table = table(key.table) {
            let existing = columns(of: table.local)
            let travels = Set(spaceColumns(table))
            var values: [(column: String, value: SyncValue)] = []
            for (field, value) in write.row.values {
                let column = Self.column(forWireField: field)
                if travels.contains(column), existing[column] != nil {
                    values.append((column, value))
                } else {
                    extras[field] = value
                }
            }
            let owner = db.queryRows(
                "SELECT user_id, \(groupColumnSQL(table.local)) AS __group FROM \(table.local) WHERE uuid = ? \(Self.ownRowFirst);",
                [key.id, account]).first
            // A row with no user is a local template (a built-in category seeded before login):
            // this account gets its own row, made below like any new row.
            let ownerId = owner?["user_id"] as? String
            let ownerGroup = owner?["__group"] as? String
            let isTemplate = owner != nil && ownerId == nil && table.wire == "categories" && space == .personal
            if owner != nil && !isTemplate {
                // Never overwritten: a uuid held by another account or another space stays as it is.
                guard inSpace(owner: ownerId, group: ownerGroup) else {
                    skip(key, ownerGroup != nil || space != .personal
                         ? "the uuid belongs to another space on this device"
                         : "the uuid belongs to another account on this device")
                    return
                }
                if !values.isEmpty {
                    let sets = values.map { "\($0.column) = ?" }.joined(separator: ", ")
                    let rowFilter: (sql: String, arg: String) = space.groupId.map { ("shared_group_id = ?", $0) }
                        ?? ("user_id = ?", account)
                    guard db.runStatement("UPDATE \(table.local) SET \(sets) WHERE uuid = ? AND \(rowFilter.sql);",
                                          values.map { Self.binding($0.value) } + [key.id, rowFilter.arg]) else {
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
        if !write.inbound.isEmpty {
            try noteCloudHas(key, write.inbound, rowFields: Set(write.row.values.keys))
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
        // A group row belongs to the member who made it (`created_by_uid`), else to this account.
        let maker: String? = values.first { $0.column == GroupWire.createdBy }.flatMap {
            if case .text(let s) = $0.value { return s } else { return nil }
        }
        for (column, info) in existing where !given.contains(column) {
            switch column {
            case "user_id":
                columns.append(column); bindings.append(space.groupId != nil ? (maker ?? account) : account)
            case "shared_group_id" where space.groupId != nil:
                columns.append(column); bindings.append(space.groupId)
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
        // it nothing old is sent anyway. Personal only: these repairs take one user's rows and can
        // not be held to one group, and a group space repairs nothing in this step.
        if firstPullDone, space == .personal {
            // A pointer to a row that does not exist can not get a uuid twin; fix those first, or
            // the other device reads those rows as new series and makes their months again.
            db.relinkOrphanInstallments(userId: account)
            db.repairDanglingSeriesLinks(userId: account)
            // A card purchase on a statement that no longer exists has no statement uuid to send,
            // so it reaches the other device on no statement. Put it on its live one first.
            db.relinkDeadStatementLinks(userId: account)
            // Links that exist only as a local integer (rows from before step 3, the demo seeder,
            // older write paths) get their uuid twin: only the uuid travels. Without it the other
            // device gets series months with no series, rebuilds every month and sends the copies back.
            db.deriveUuidForeignKeys()
        }
        // Before the alerts read the rows of this run, too: a generated month is no news.
        if firstPullDone, let groupId = space.groupId { db.relinkAllocationMonths(groupId: groupId) }
        pruneOrphanClocks()
        let unsent = unsentSQL
        var keys = db.queryRows("SELECT DISTINCT s.tbl AS tbl, s.uuid AS uuid \(unsent.sql);", unsent.args)
        if space != .personal {
            // The group and its members first: a data row the cloud keeps refusing ends the send, and
            // a later batch with someone's photo or new phone would then never go.
            let first = [GroupWire.groupsTable, GroupWire.membersTable]
            let isFirst = { (entry: [String: Any]) in (entry["tbl"] as? String).map(first.contains) ?? false }
            keys = keys.filter(isFirst) + keys.filter { !isFirst($0) }
        }
        return keys.compactMap { entry -> SyncChange? in
            guard let tbl = entry["tbl"] as? String, let uuid = entry["uuid"] as? String,
                  let row = localRow(SyncRowKey(table: tbl, id: uuid)) else { return nil }
            let values = row.values.filter { row.clocks[$0.key] != nil }
            guard !values.isEmpty else { return nil }
            return SyncChange(table: tbl, id: wireId(uuid, table: tbl), values: values, clocks: row.clocks, schema: 1)
        }
    }

    /// Dirty clocks of a uuid no row has, with no delete to send and no extra fields: they can
    /// never be sent (`row` is nil), so they only made the dirty count wrong. Left by generated rows
    /// that took their fixed uuid before the uuid trigger cleaned the old one up.
    func pruneOrphanClocks() {
        var removed = 0
        for table in spaceTables {
            let orphan = """
                SELECT s.uuid FROM SyncFieldState s
                 WHERE s.tbl = ? AND s.dirty = 1
                   AND NOT EXISTS (SELECT 1 FROM \(table.local) r WHERE r.uuid = s.uuid)
                   AND NOT EXISTS (SELECT 1 FROM SyncFieldState d
                                    WHERE d.tbl = s.tbl AND d.uuid = s.uuid AND d.field = ?)
                   AND NOT EXISTS (SELECT 1 FROM SyncExtraFields e WHERE e.tbl = s.tbl AND e.uuid = s.uuid)
                """
            let before = rawDirtyCount()
            db.runStatement("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid IN (\(orphan));",
                            [table.wire, table.wire, syncDeletedField])
            removed += before - rawDirtyCount()
        }
        if removed > 0 { logInfo("[Sync] Removed \(removed) clocks of rows that no longer exist") }
    }

    /// Rows from before sync have no clock. After the first full pull they get one `*` clock and
    /// are sent (plan step 3a: "the first sync uploads them").
    private func stampRowsWithoutClocks() {
        guard firstPullDone, let fresh = newSQLClock() else { return }
        for table in spaceTables {
            let scope = scope(table.local, alias: "r")
            // A setting with no clock was decided by the app, never edited by the user here: it
            // gets the oldest clock there is, so any real edit on any device beats it (SyncedSettings).
            let clock = table.wire == "settings"
                ? HybridLogicalClock(millis: 0, counter: 0, device: db.syncDeviceId).description
                : fresh
            db.runStatement("""
                INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                SELECT ?, r.uuid, ?, ?, 1 FROM \(table.local) r
                 WHERE r.uuid IS NOT NULL AND \(scope.sql)
                   AND NOT EXISTS (SELECT 1 FROM SyncFieldState s WHERE s.tbl = ? AND s.uuid = r.uuid);
                """, [table.wire, SyncFieldClocks.allFieldsMarker, clock] + scope.args + [table.wire])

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
            for column in spaceColumns(table) {
                let field = SyncFieldClocks.wireField(forColumn: column)
                if SyncFieldClocks.lateFields[table.wire]?.contains(field) == true { continue }
                db.runStatement("""
                    INSERT OR IGNORE INTO SyncFieldState (tbl, uuid, field, clock, dirty)
                    SELECT ?, r.uuid, ?, ?, 1 FROM \(table.local) r
                     WHERE r.uuid IS NOT NULL AND \(scope.sql)
                       AND NOT EXISTS (SELECT 1 FROM SyncFieldState s
                                        WHERE s.tbl = ? AND s.uuid = r.uuid AND s.field IN (?, ?));
                    """, [table.wire, field, oldest] + scope.args + [table.wire, SyncFieldClocks.allFieldsMarker, field])
            }
        }
    }

    func markSent(_ changes: [SyncChange]) throws {
        let started = Date()
        defer { longestWriteHold = max(longestWriteHold, Date().timeIntervalSince(started)) }
        try db.inTransaction {
            for change in changes {
                // This cloud holds what was sent. `dirty` below means "no cloud has it".
                let key = localKey(SyncRowKey(table: change.table, id: change.id))
                try noteCloudHas(key, change.clocks,
                                 rowFields: Set(change.clocks.keys))
                for (field, clock) in change.clocks {
                    guard db.runStatement("""
                        UPDATE SyncFieldState SET dirty = 0
                         WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?;
                        """, [key.table, key.id, field, clock.description]) else {
                        throw SyncStoreError.writeFailed("mark sent")
                    }
                }
                // `*` is sent when every field it covers went out at least as new as it.
                if let oldest = change.clocks.values.min() {
                    db.runStatement("""
                        UPDATE SyncFieldState SET dirty = 0
                         WHERE tbl = ? AND uuid = ? AND field = ? AND dirty = 1 AND clock <= ?;
                        """, [key.table, key.id, SyncFieldClocks.allFieldsMarker, oldest.description])
                }
            }
        }
    }

    // MARK: - Joining a space that already has data

    /// A group has no join choice: joining a group is its own flow (a full pull of the group).
    var joinChoice: SyncJoinChoice? {
        guard space == .personal else { return nil }
        return state("join_choice").flatMap(SyncJoinChoice.init(rawValue:))
    }

    func setJoinChoice(_ choice: SyncJoinChoice?) throws {
        guard space == .personal else { return }
        try setState("join_choice", choice?.rawValue)
    }

    var hasOwnData: Bool {
        guard space == .personal else { return false }
        // Categories, wallets and settings can be made by the app itself on a new install.
        return ["Transactions", "Budgets", "CreditCards", "BudgetAllocations", "WalletEntries"].contains { table in
            let scope = scope(table)
            return (db.queryRows("SELECT 1 AS x FROM \(table) WHERE is_deleted = 0 AND \(scope.sql) LIMIT 1;",
                                 scope.args).first?["x"] as? Int) == 1
        }
    }

    func dropLocalDataForCloud() throws -> Set<SyncRowKey> {
        var dropped = Set<SyncRowKey>()
        try db.inTransaction {
            // No delete clocks: the delete trigger records nothing while `applying` is set.
            guard db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []) else {
                throw SyncStoreError.writeFailed("drop local data")
            }
            defer { db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
            for table in spaceTables {
                if table.wire == "settings" {
                    // Another person's settings on this phone keep their clocks.
                    db.runStatement("""
                        DELETE FROM SyncFieldState WHERE tbl = ?
                           AND uuid NOT IN (SELECT uuid FROM SyncSettings WHERE user_id <> ?);
                        """, [table.wire, account])
                    continue
                }
                let keep = table.wire == "categories" ? " AND uuid NOT LIKE 'builtin.%'" : ""
                let scope = scope(table.local)
                for row in db.queryRows("SELECT uuid FROM \(table.local) WHERE uuid IS NOT NULL AND \(scope.sql)\(keep);", scope.args) {
                    if let uuid = row["uuid"] as? String { dropped.insert(SyncRowKey(table: table.wire, id: uuid)) }
                }
                guard db.runStatement("DELETE FROM \(table.local) WHERE uuid IS NOT NULL AND \(scope.sql)\(keep);", scope.args),
                      db.runStatement("""
                        DELETE FROM SyncFieldState WHERE tbl = ?
                           AND NOT EXISTS (SELECT 1 FROM \(table.local) r WHERE r.uuid = SyncFieldState.uuid);
                        """, [table.wire]) else {
                    throw SyncStoreError.writeFailed("drop \(table.local)")
                }
            }
            for place in SyncPlace.allCases {
                db.runStatement("DELETE FROM SyncSent WHERE place = ?;", [space.sentTag(place) + variant])
                try clearPullToken(place)
            }
        }
        TransactionRepository.invalidateCache()
        logWarning("[Sync] Use the cloud's data: removed \(dropped.count) rows of this device (backup taken)")
        return dropped
    }

    func deleteNotes() -> [DeleteAct.Cover] {
        guard space.includes(table: DeleteAct.wire) else { return [] }
        let scope = scope(DeleteAct.local)
        return DeleteAct.covers(scopeSQL: scope.sql, args: scope.args, db: db)
    }

    func takeBackup(reason: String) throws {
        guard backup(reason) else { throw SyncStoreError.writeFailed("backup \(reason)") }
    }

    func restampAll(newClock: () -> HybridLogicalClock) throws {
        try db.inTransaction {
            for table in spaceTables {
                let scope = scope(table.local)
                for row in db.queryRows("SELECT uuid FROM \(table.local) WHERE uuid IS NOT NULL AND \(scope.sql);", scope.args) {
                    guard let uuid = row["uuid"] as? String else { continue }
                    db.runStatement("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ?;", [table.wire, uuid])
                    guard db.runStatement(
                        "INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, 1);",
                        [table.wire, uuid, SyncFieldClocks.allFieldsMarker, newClock().description]) else {
                        throw SyncStoreError.writeFailed("restamp")
                    }
                }
            }
            for place in SyncPlace.allCases { try clearPullToken(place) }
        }
    }

    /// This store's cloud lost its copy (zone deleted): send every row to it again with the clocks
    /// it has, and pull it from the start. No clock changes, so no device's newer edit loses. The
    /// other cloud keeps its marks: it still holds its copy.
    func markAllForResend() throws {
        try db.inTransaction {
            guard db.runStatement("DELETE FROM SyncSent WHERE place = ?;", [sentTag]) else {
                throw SyncStoreError.writeFailed("resend")
            }
            // A field no other cloud holds is now held by none: back to "no cloud has it".
            guard db.runStatement("""
                UPDATE SyncFieldState SET dirty = 1
                 WHERE NOT EXISTS (SELECT 1 FROM SyncSent a
                                    WHERE a.tbl = SyncFieldState.tbl AND a.uuid = SyncFieldState.uuid
                                      AND a.field = SyncFieldState.field);
                """, []) else {
                throw SyncStoreError.writeFailed("resend")
            }
            try clearPullToken(place)
        }
    }

    /// The user disconnected this cloud: forget its pull position, its "read in full" mark and
    /// what it holds, so a later connect reads it again and sends what it lacks. Local data stays.
    func forgetPlace() throws {
        try db.inTransaction {
            guard db.runStatement("DELETE FROM SyncSent WHERE place = ?;", [sentTag]) else {
                throw SyncStoreError.writeFailed("forget place")
            }
            guard db.runStatement("""
                UPDATE SyncFieldState SET dirty = 1
                 WHERE NOT EXISTS (SELECT 1 FROM SyncSent a
                                    WHERE a.tbl = SyncFieldState.tbl AND a.uuid = SyncFieldState.uuid
                                      AND a.field = SyncFieldState.field);
                """, []) else {
                throw SyncStoreError.writeFailed("forget place")
            }
            try clearPullToken(place)
            try setState(placeKey("first_pull_done", place), nil)
        }
    }

    // MARK: - Space generation ("Start the cloud fresh")

    /// The generation of this store's cloud space that this device last synced with.
    var knownGeneration: String? { state(placeKey("space_generation", place)) }
    func setKnownGeneration(_ id: String?) throws { try setState(placeKey("space_generation", place), id) }

    /// A fresh start left this cloud out: it is read again only once it holds this generation.
    var requiredGeneration: String? { state(placeKey("required_generation", place)) }
    func setRequiredGeneration(_ id: String?) throws { try setState(placeKey("required_generation", place), id) }

    /// This device started the space fresh and has not sent all its rows yet.
    var freshUploadPending: Bool { state(placeKey("fresh_pending", place)) == "1" }
    func setFreshUploadPending(_ on: Bool) throws { try setState(placeKey("fresh_pending", place), on ? "1" : nil) }

    /// True when this device holds no sync state for this store's cloud (never connected, or
    /// disconnected): it joins the space like a new device.
    var isNewToPlace: Bool { !firstPullDone && pullToken == nil }

    /// Another device started the space fresh: this device takes the new copy. A backup first,
    /// then every synced row of this device goes (none is sent), and every cloud reads from the
    /// start like a new device, so the repairs wait for the full download.
    func adoptFreshSpace() throws -> Set<SyncRowKey> {
        try takeBackup(reason: "pre-fresh-cloud")
        let dropped = try dropLocalDataForCloud()
        for other in SyncPlace.allCases { try setState(placeKey("first_pull_done", other), nil) }
        try setJoinChoice(.done)
        return dropped
    }

    // MARK: - Debug

    /// Fields this store's cloud does not hold yet, for the sync status line and the debug dump.
    func dirtyFieldCount() -> Int {
        let unsent = unsentSQL
        return db.queryRows("SELECT COUNT(*) AS n \(unsent.sql);", unsent.args).first?["n"] as? Int ?? 0
    }

    /// Fields no cloud holds yet.
    private func rawDirtyCount() -> Int {
        db.queryRows("SELECT COUNT(*) AS n FROM SyncFieldState WHERE dirty = 1;", []).first?["n"] as? Int ?? 0
    }

    /// Every synced row of this account, for the debug dump (docs/cloud-sync-e2e-test-plan.md section 3).
    func allRows() -> [SyncRowKey: SyncRowState] {
        var result: [SyncRowKey: SyncRowState] = [:]
        for table in spaceTables {
            let scope = scope(table.local)
            for row in db.queryRows("SELECT uuid FROM \(table.local) WHERE uuid IS NOT NULL AND \(scope.sql);", scope.args) {
                guard let uuid = row["uuid"] as? String else { continue }
                result[SyncRowKey(table: table.wire, id: wireId(uuid, table: table.wire))] =
                    localRow(SyncRowKey(table: table.wire, id: uuid))
            }
        }
        return result
    }
}
