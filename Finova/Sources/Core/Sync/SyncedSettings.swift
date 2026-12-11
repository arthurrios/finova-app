//
//  SyncedSettings.swift
//  Finova
//
//  Settings that sync like rows (docs/sync-wire-format.md "settings"): the balance offset and the
//  month the balance starts from. The app keeps reading them from UserDefaults; this file keeps the
//  `SyncSettings` table (wire table `settings`) and UserDefaults the same.
//
//  - One row per setting and account. Its uuid is derived from the setting name, so every device
//    writes the same row.
//  - A user edit (Adjust balance) is written through the triggers, so it gets a clock and wins by
//    time like any other edit.
//  - A value the user did not edit on this device (the balance start the app decided, or a value
//    from before sync) is written with no clock. The first full pull then replaces it with the
//    value of another device, and it is sent only when the cloud has none (plan rule R2: a new
//    device never sends its default over the real value).
//

import Foundation

enum SyncedSettings {
    static let balanceOffset = "balanceOffset"
    static let balanceHistoryStart = "balanceHistoryStart"
    static let all = [balanceOffset, balanceHistoryStart]

    static func uuid(_ name: String) -> String { DeterministicIdentity.v5("setting|\(name)") }

    static func defaultsKey(_ name: String, uid: String) -> String {
        name == balanceOffset ? "balanceOffset_\(uid)" : BalanceHistoryStart.key(uid: uid)
    }

    private static func rowExists(_ name: String, uid: String, db: DBHelper) -> Bool {
        !db.queryRows("SELECT 1 AS x FROM SyncSettings WHERE uuid = ? AND user_id = ?;", [uuid(name), uid]).isEmpty
    }

    /// A user edit. The triggers stamp it.
    static func recordEdit(_ name: String, value: Int, uid: String, db: DBHelper = .shared) {
        if rowExists(name, uid: uid, db: db) {
            db.runStatement("UPDATE SyncSettings SET value = ?, is_deleted = 0 WHERE uuid = ? AND user_id = ?;",
                            [value, uuid(name), uid])
        } else {
            db.runStatement("INSERT INTO SyncSettings (uuid, user_id, name, value) VALUES (?, ?, ?, ?);",
                            [uuid(name), uid, name, value])
        }
    }

    /// Adjust balance. The offset was calibrated against this device's balance start, so the two
    /// travel as a pair: the start is re-stamped in the same edit (even "all history"). Whichever
    /// device's offset wins by clock, its start wins too, and no device gets one device's offset
    /// with another device's start.
    static func recordOffsetEdit(_ offset: Int, uid: String,
                                 defaults: UserDefaults = .standard, db: DBHelper = .shared) {
        try? db.inTransaction {
            recordEdit(balanceOffset, value: offset, uid: uid, db: db)
            if let start = defaults.object(forKey: defaultsKey(balanceHistoryStart, uid: uid)) as? Int {
                // The UPDATE trigger stamps only a changed value; force a new clock on the start.
                if rowExists(balanceHistoryStart, uid: uid, db: db) {
                    db.runStatement("UPDATE SyncSettings SET value = NULL WHERE uuid = ? AND user_id = ?;",
                                    [uuid(balanceHistoryStart), uid])
                }
                recordEdit(balanceHistoryStart, value: start, uid: uid, db: db)
            }
        }
    }

    /// A value this device holds but the user did not edit here. Written with no clock, and only
    /// when the row does not exist yet.
    static func recordUnclocked(_ name: String, value: Int, uid: String, db: DBHelper = .shared) {
        guard !rowExists(name, uid: uid, db: db) else { return }
        try? db.inTransaction {
            db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
            defer { db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
            db.runStatement("INSERT INTO SyncSettings (uuid, user_id, name, value) VALUES (?, ?, ?, ?);",
                            [uuid(name), uid, name, value])
        }
    }

    /// The value a device has before it knows anything: it never travels as a value.
    static func isDefault(_ name: String, _ value: Int) -> Bool {
        name == balanceOffset ? value == 0 : value == BalanceHistoryStart.allHistory
    }

    /// Before a sync: settings this device had before sync get their row (no clock). Defaults
    /// (offset 0, start "all history") get no row: an empty device must not send them.
    static func backfill(uid: String, defaults: UserDefaults = .standard, db: DBHelper = .shared) {
        for name in all {
            guard let stored = defaults.object(forKey: defaultsKey(name, uid: uid)) as? Int else { continue }
            if isDefault(name, stored) { continue }
            recordUnclocked(name, value: stored, uid: uid, db: db)
        }
    }

    /// After a pull: copies the rows to UserDefaults. Returns true when a value changed.
    @discardableResult
    static func applyToDefaults(uid: String, defaults: UserDefaults = .standard, db: DBHelper = .shared) -> Bool {
        var changed = false
        for name in all {
            guard let row = db.queryRows(
                "SELECT value FROM SyncSettings WHERE uuid = ? AND user_id = ? AND is_deleted = 0;",
                [uuid(name), uid]).first,
                  let value = row["value"] as? Int else { continue }
            let key = defaultsKey(name, uid: uid)
            if defaults.object(forKey: key) as? Int != value {
                defaults.set(value, forKey: key)
                changed = true
            }
        }
        if changed { logInfo("[Sync] Settings from the cloud applied") }
        return changed
    }
}
