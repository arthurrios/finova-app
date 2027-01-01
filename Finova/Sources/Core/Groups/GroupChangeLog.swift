//
//  GroupChangeLog.swift
//  Finova
//
//  The change timeline of a group transaction, with old and new values (Arthur, 2026-12-14).
//
//  The field clocks (`GroupRowHistory`) only know the LAST change of each field and no values. So
//  each phone also keeps a small local log, never synced:
//  - Edits made on this phone: an SQLite trigger on `Transactions` writes one line per changed
//    field (old value, new value, this phone's device id). It skips inbound applies (`applying`).
//  - Changes that arrive from the group: after each group sync run, `record` compares each row
//    before and after the run and writes one line per changed field, with the member who made it.
//  So every phone sees every change made after it got this build, its own and the others'.
//  Limits: older changes (before this build, or before the phone joined) are not in the log; the
//  reader then falls back to the clocks. A phone that was offline gets two members' edits of one
//  field as one change (CloudKit keeps one merged record), named after the newest maker.
//
//  Values are stored as text: integers as digits, booleans as "1"/"0", NULL as NULL. The yes/no
//  fields count NULL as "0", so an edit form that writes 0 over NULL is no change.
//

import Foundation

enum GroupChangeLog {

    static let table = "transactions"

    /// The fields the timeline shows, as wire names.
    static let fields = ["title", "amount", "date", "category", "type", "credit_card_uuid",
                         "is_recurring", "has_installments", "total_installments", syncDeletedField]

    /// Yes/no fields: NULL counts as "0".
    static let flagFields: Set<String> = ["is_recurring", "has_installments", syncDeletedField]

    /// The table and the trigger. Run on every open (after the clock tables exist): a table rebuild
    /// drops triggers, and DROP + CREATE keeps the trigger text current.
    static let installSQL: String = {
        func column(_ field: String) -> String { field == syncDeletedField ? "is_deleted" : field }
        let rows = fields.map { field -> String in
            let col = column(field)
            let old = flagFields.contains(field) ? "IFNULL(OLD.\(col), 0)" : "OLD.\(col)"
            let new = flagFields.contains(field) ? "IFNULL(NEW.\(col), 0)" : "NEW.\(col)"
            return "SELECT '\(field)' AS f, \(old) AS o, \(new) AS n"
        }.joined(separator: " UNION ALL ")
        return """
            CREATE TABLE IF NOT EXISTS GroupChangeLog (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                tbl TEXT NOT NULL, uuid TEXT NOT NULL, at_ms INTEGER NOT NULL,
                device TEXT, who_uid TEXT, field TEXT NOT NULL, old_value TEXT, new_value TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_groupchangelog_row ON GroupChangeLog(tbl, uuid);
            DROP TRIGGER IF EXISTS trg_groupchangelog_transactions;
            CREATE TRIGGER trg_groupchangelog_transactions AFTER UPDATE ON Transactions
            WHEN (SELECT applying FROM SyncClock WHERE id = 1) = 0
                 AND NEW.shared_group_id IS NOT NULL AND NEW.uuid IS NOT NULL
            BEGIN
                INSERT INTO GroupChangeLog (tbl, uuid, at_ms, device, who_uid, field, old_value, new_value)
                SELECT '\(table)', NEW.uuid, CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER),
                       (SELECT device FROM SyncClock WHERE id = 1), NULL, f, o, n
                  FROM (\(rows)) WHERE o IS NOT n;
            END;
            """
    }()

    struct Line: Equatable {
        let atMillis: Int64
        let device: String?
        let whoUid: String?
        let field: String
        let old: String?
        let new: String?
    }

    /// Inbound changes of one group run: one line per field whose value changed. New rows are not
    /// changes (the timeline starts with "Added by"), and a first pull has no "before".
    /// The history of rows that left this phone: it says what they held.
    static func forget(_ rows: Set<SyncRowKey>, db: DBHelper) {
        for key in rows where key.table == table {
            db.runStatement("DELETE FROM GroupChangeLog WHERE tbl = ? AND uuid = ?;", [key.table, key.id])
        }
    }

    static func record(_ run: GroupRunChanges, db: DBHelper) {
        guard !run.wasFirstPull else { return }
        for key in run.changed where key.table == table {
            guard let before = run.before[key] ?? nil, !before.values.isEmpty, let after = run.after[key] else { continue }
            let lines = changedLines(before: before, after: after, maker: run.makers[key])
            for line in lines {
                db.runStatement("""
                    INSERT INTO GroupChangeLog (tbl, uuid, at_ms, device, who_uid, field, old_value, new_value)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                    """, [table, key.id, Int(line.atMillis), line.device, line.whoUid, line.field, line.old, line.new])
            }
        }
    }

    /// The pure part of `record`.
    static func changedLines(before: SyncRowState, after: SyncRowState, maker: String?) -> [Line] {
        var lines: [Line] = []
        for field in fields {
            let old = text(before.values[field], field: field)
            let new = text(after.values[field], field: field)
            guard old != new else { continue }
            let clock = after.clocks[field]
            lines.append(Line(atMillis: clock.map { Int64($0.millis) } ?? Int64(Date().timeIntervalSince1970 * 1000),
                              device: clock?.device, whoUid: maker, field: field, old: old, new: new))
        }
        return lines
    }

    /// Oldest first.
    static func lines(uuid: String, db: DBHelper) -> [Line] {
        db.queryRows("""
            SELECT at_ms, device, who_uid, field, old_value, new_value FROM GroupChangeLog
             WHERE tbl = ? AND uuid = ? ORDER BY at_ms, id;
            """, [table, uuid]).compactMap { row in
            guard let field = row["field"] as? String else { return nil }
            let at = (row["at_ms"] as? Int).map(Int64.init) ?? (row["at_ms"] as? Int64) ?? 0
            return Line(atMillis: at, device: row["device"] as? String, whoUid: row["who_uid"] as? String,
                        field: field, old: stored(row["old_value"]), new: stored(row["new_value"]))
        }
    }

    private static func stored(_ any: Any?) -> String? {
        switch any {
        case let s as String: return s
        case let i as Int: return String(i)
        case let i as Int64: return String(i)
        case let d as Double: return String(Int64(d))
        default: return nil
        }
    }

    private static func text(_ value: SyncValue?, field: String) -> String? {
        let raw: String?
        switch value {
        case .int(let i)?: raw = String(i)
        case .text(let s)?: raw = s
        case .bool(let b)?: raw = b ? "1" : "0"
        case .null?, nil: raw = nil
        }
        if flagFields.contains(field) { return raw ?? "0" }
        return raw
    }
}
