//
//  DeleteAct.swift
//  Finova
//
//  "This person deleted N rows on purpose" (Arthur chose option A, 2026-12-14).
//
//  The delete brake (`SyncDeleteBrake`) stops a sync that would delete many rows, because a bug
//  or a wiped cloud looks the same as a big delete. A person's big delete (a series, a card with
//  its purchases, many rows) now sends a small synced note with it: a `delete_acts` row with the
//  number of rows deleted. A device that pulls the deletes together with notes that cover them
//  applies them without asking. Deletes with no note still stop and ask.
//
//  How the rows are counted: `DeleteAct.run` opens an act; SQL triggers on every synced table count
//  each local delete (a row marked deleted, or a row removed) per space (personal or a group);
//  at the end one note per space is written, only when 10 or more rows went (smaller deletes never
//  stop a sync). Inbound applies (`SyncClock.applying = 1`) are never counted.
//
//  A note covers ONLY its own deletes: it holds the maker's device id and the clock range of the
//  act (the clock before it opened, the clock when it closed). A delete is covered when its
//  `_deleted` clock is from that device and inside that range. A later bug or wipe has later
//  clocks, so no note covers it, and the brake still stops it.
//

import Foundation

enum DeleteAct {
    static let wire = "delete_acts"
    static let local = "DeleteActs"
    /// Fewer rows than this never trip the brake (`SyncDeleteBrake.minDeletesForShareRule`).
    static let minRowsForNote = 10

    static let createSQL = """
        CREATE TABLE IF NOT EXISTS DeleteActs (
            uuid TEXT PRIMARY KEY NOT NULL,
            user_id TEXT,
            shared_group_id TEXT,
            created_by_uid TEXT,
            rows INTEGER NOT NULL DEFAULT 0,
            made_ms INTEGER NOT NULL DEFAULT 0,
            device TEXT,
            first_clock TEXT,
            last_clock TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS DeleteActOpen (id INTEGER PRIMARY KEY CHECK (id = 1), first_clock TEXT);
        CREATE TABLE IF NOT EXISTS DeleteActCounts (space TEXT PRIMARY KEY NOT NULL, rows INTEGER NOT NULL DEFAULT 0);
        DELETE FROM DeleteActOpen;
        DELETE FROM DeleteActCounts;
        """

    /// The counting triggers for one synced table. `columns` = the local table's columns.
    static func countingSQL(for table: SyncedTable, columns: Set<String>) -> String {
        guard table.wire != wire, columns.contains("is_deleted"),
              table.wire != GroupWire.groupsTable, table.wire != GroupWire.membersTable else { return "" }
        let open = "EXISTS (SELECT 1 FROM DeleteActOpen) AND (SELECT applying FROM SyncClock WHERE id = 1) = 0"
        func bump(_ row: String) -> String {
            let space = columns.contains("shared_group_id") ? "IFNULL(\(row).shared_group_id, '')" : "''"
            return """
                INSERT INTO DeleteActCounts (space, rows) SELECT \(space), 0
                 WHERE NOT EXISTS (SELECT 1 FROM DeleteActCounts WHERE space = \(space));
                UPDATE DeleteActCounts SET rows = rows + 1 WHERE space = \(space);
                """
        }
        return """
            DROP TRIGGER IF EXISTS trg_deleteact_\(table.wire)_upd;
            CREATE TRIGGER trg_deleteact_\(table.wire)_upd AFTER UPDATE OF is_deleted ON \(table.local)
            WHEN NEW.is_deleted = 1 AND IFNULL(OLD.is_deleted, 0) = 0 AND \(open)
            BEGIN
            \(bump("NEW"))
            END;
            DROP TRIGGER IF EXISTS trg_deleteact_\(table.wire)_del;
            CREATE TRIGGER trg_deleteact_\(table.wire)_del AFTER DELETE ON \(table.local)
            WHEN IFNULL(OLD.is_deleted, 0) = 0 AND OLD.uuid IS NOT NULL AND \(open)
            BEGIN
            \(bump("OLD"))
            END;
            """
    }

    /// Runs `body` as one act of `account`. Nested calls join the outer act.
    @discardableResult
    static func run<T>(account: String?, db: DBHelper = .shared, _ body: () throws -> T) rethrows -> T {
        let isOuter = db.queryRows("SELECT 1 AS x FROM DeleteActOpen;", []).isEmpty
        if isOuter {
            db.runStatement("DELETE FROM DeleteActCounts;", [])
            db.runStatement("INSERT INTO DeleteActOpen (id, first_clock) VALUES (1, \(SyncFieldClocks.clockSQL));", [])
        }
        defer { if isOuter { close(account: account, db: db) } }
        return try body()
    }

    /// The current user, for call sites with no account at hand.
    static var currentAccount: String? { UIDUserDefaultsManager.shared.currentUserUID }

    private static func close(account: String?, db: DBHelper) {
        let counts = db.queryRows("SELECT space, rows FROM DeleteActCounts;", [])
        let range = db.queryRows(
            "SELECT o.first_clock AS first, \(SyncFieldClocks.clockSQL) AS last, "
                + "(SELECT device FROM SyncClock WHERE id = 1) AS device FROM DeleteActOpen o;", []).first
        db.runStatement("DELETE FROM DeleteActOpen;", [])
        db.runStatement("DELETE FROM DeleteActCounts;", [])
        guard let account, !account.isEmpty else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for row in counts {
            guard let rows = row["rows"] as? Int, rows >= minRowsForNote else { continue }
            let space = (row["space"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            db.runStatement("""
                INSERT INTO DeleteActs (uuid, user_id, shared_group_id, created_by_uid, rows, made_ms,
                                        device, first_clock, last_clock, is_deleted)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0);
                """, [UUID().uuidString, account, space, account, rows, now,
                      range?["device"] as? String, range?["first"] as? String, range?["last"] as? String])
            logInfo("[Sync] Delete note: \(rows) row(s) in \(space.map { String($0.prefix(8)) } ?? "personal")")
        }
    }

    /// One note's reach: deletes stamped by `device` with a clock in (first, last].
    struct Cover: Equatable {
        let device: String
        let first: String
        let last: String

        init?(device: String?, first: String?, last: String?) {
            guard let device, let first, let last, !device.isEmpty, first < last else { return nil }
            self.device = device
            self.first = first
            self.last = last
        }

        init?(_ values: [String: SyncValue]) {
            func text(_ key: String) -> String? {
                if case .text(let s)? = values[key] { return s }
                return nil
            }
            self.init(device: text("device"), first: text("first_clock"), last: text("last_clock"))
        }

        func covers(_ clock: HybridLogicalClock?) -> Bool {
            guard let clock, clock.device == device else { return false }
            let text = clock.description
            return text > first && text <= last
        }
    }

    /// The notes of this space this device holds.
    static func covers(scopeSQL: String, args: [Any?], db: DBHelper) -> [Cover] {
        db.queryRows(
            "SELECT device, first_clock, last_clock FROM DeleteActs WHERE IFNULL(is_deleted, 0) = 0 AND \(scopeSQL);",
            args).compactMap {
            Cover(device: $0["device"] as? String, first: $0["first_clock"] as? String, last: $0["last_clock"] as? String)
        }
    }
}
