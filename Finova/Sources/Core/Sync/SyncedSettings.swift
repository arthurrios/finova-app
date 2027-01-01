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

    // MARK: - Two people on one phone

    /// The uuid of this person's row in the local table. A setting's uuid comes from its name alone,
    /// so it is the same for every person, and the table holds a uuid once: the second person who used
    /// this phone could save none of these settings. Their row takes "<uuid>|<person>" here. Only this
    /// phone knows it: `DatabaseSyncStore` sends and reads the plain uuid. The clocks are kept under
    /// the local id too, so one person's edit never touches the other's.
    static func localId(_ uuid: String, uid: String, db: DBHelper = .shared) -> String {
        let own = "\(uuid)|\(uid)"
        var owners: [String: String] = [:]
        for row in db.queryRows("SELECT uuid, user_id FROM SyncSettings WHERE uuid IN (?, ?);", [uuid, own]) {
            if let id = row["uuid"] as? String { owners[id] = row["user_id"] as? String ?? "" }
        }
        if owners[uuid] == uid { return uuid }
        return owners[own] != nil || owners[uuid] != nil ? own : uuid
    }

    /// The uuid that travels, from a local one.
    static func wireId(_ localId: String) -> String { String(localId.prefix { $0 != "|" }) }

    static func rowId(_ name: String, uid: String, db: DBHelper = .shared) -> String {
        localId(uuid(name), uid: uid, db: db)
    }

    // MARK: - Account currency

    /// The currency the account's amounts are kept in. One value for every device of the account:
    /// a device that keeps its own (from the phone's region) and converts with it wrote dollar
    /// amounts as reais into the shared data (2026-12-12). Not in `all`: it lives in the global
    /// currency setting, not in a per-account UserDefaults key.
    static let accountCurrency = "accountCurrency"

    /// "BRL" → one integer (three letters, 8 bits each), as the `value` column holds integers.
    static func packCurrency(_ code: String) -> Int? {
        let bytes = Array(code.uppercased().utf8)
        guard bytes.count == 3, bytes.allSatisfy({ (65...90).contains($0) }) else { return nil }
        return Int(bytes[0]) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])
    }

    static func unpackCurrency(_ value: Int) -> String? {
        let bytes = [UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        guard value >> 24 == 0, bytes.allSatisfy({ (65...90).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The account's currency, when a device of the account has set it.
    static func storedAccountCurrency(uid: String, db: DBHelper = .shared) -> String? {
        guard let row = db.queryRows(
            "SELECT value FROM SyncSettings WHERE uuid = ? AND user_id = ? AND is_deleted = 0;",
            [rowId(accountCurrency, uid: uid, db: db), uid]).first, let value = row["value"] as? Int else { return nil }
        return unpackCurrency(value)
    }

    /// True when the account currency comes from a pick in Settings on some device (a real clock),
    /// not from a device offering its own with no clock (the oldest clock, time 0).
    static func isCurrencyEdited(uid: String, db: DBHelper = .shared) -> Bool {
        guard let clock = db.queryRows(
            "SELECT MAX(clock) AS c FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ?;",
            [rowId(accountCurrency, uid: uid, db: db)]).first?["c"] as? String else { return false }
        return !clock.hasPrefix("0000000000000000")
    }

    /// The user picked a currency in Settings: it becomes the account's, on every device.
    static func recordCurrencyEdit(_ code: String, uid: String, db: DBHelper = .shared) {
        guard let packed = packCurrency(code) else { return }
        recordEdit(accountCurrency, value: packed, uid: uid, db: db)
    }

    /// The rate pass writes amounts in `appCurrency`. It may only when that is the account's
    /// currency (or the account has none yet, as before sync).
    static func allowsAutomaticConversion(appCurrency: String, uid: String?, db: DBHelper = .shared) -> Bool {
        guard let uid, let account = storedAccountCurrency(uid: uid, db: db) else { return true }
        return account == appCurrency.uppercased()
    }

    // MARK: - Text settings

    /// What the main account is called, for example the person's bank ("All wallets"). Text, not in
    /// `all`: read from the table, never copied to UserDefaults.
    static let mainAccountName = "mainAccountName"
    static let maxNameLength = 40
    /// The accounts a person left out of "All wallets": ids with commas between them. A group's has
    /// "|<group id>" after the name, and stays in the person's own settings.
    static let allWalletsOut = "allWalletsOut"
    /// How a new total is split between the accounts (`SplitPreset`). A group: "walletSplit|<group id>".
    static let walletSplit = "walletSplit"

    /// A text setting's value. Nil: no row, deleted or empty.
    static func text(_ name: String, uid: String, limit: Int? = maxNameLength, db: DBHelper = .shared) -> String? {
        let value = db.queryRows(
            "SELECT CAST(value AS TEXT) AS text FROM SyncSettings WHERE uuid = ? AND user_id = ? AND is_deleted = 0;",
            [rowId(name, uid: uid, db: db), uid]).first?["text"] as? String
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return clean.isEmpty ? nil : String(clean.prefix(limit ?? .max))
    }

    /// A user edit of a text setting. Empty text keeps the row, so the other devices clear theirs too.
    static func recordTextEdit(
        _ name: String, value: String, uid: String, limit: Int? = maxNameLength, db: DBHelper = .shared
    ) {
        let clean = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit ?? .max))
        guard clean != text(name, uid: uid, limit: limit, db: db) ?? "" else { return }
        write(name, value: clean, uid: uid, db: db)
    }

    static func defaultsKey(_ name: String, uid: String) -> String {
        name == balanceOffset ? "balanceOffset_\(uid)" : BalanceHistoryStart.key(uid: uid)
    }

    private static func rowExists(_ name: String, uid: String, db: DBHelper) -> Bool {
        !db.queryRows("SELECT 1 AS x FROM SyncSettings WHERE uuid = ? AND user_id = ?;", [rowId(name, uid: uid, db: db), uid]).isEmpty
    }

    /// A user edit. The triggers stamp it.
    static func recordEdit(_ name: String, value: Int, uid: String, db: DBHelper = .shared) {
        write(name, value: value, uid: uid, db: db)
    }

    private static func write(_ name: String, value: Any, uid: String, db: DBHelper) {
        if rowExists(name, uid: uid, db: db) {
            db.runStatement("UPDATE SyncSettings SET value = ?, is_deleted = 0 WHERE uuid = ? AND user_id = ?;",
                            [value, rowId(name, uid: uid, db: db), uid])
        } else {
            db.runStatement("INSERT INTO SyncSettings (uuid, user_id, name, value) VALUES (?, ?, ?, ?);",
                            [rowId(name, uid: uid, db: db), uid, name, value])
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
                                    [rowId(balanceHistoryStart, uid: uid, db: db), uid])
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
                            [rowId(name, uid: uid, db: db), uid, name, value])
        }
    }

    /// The value a device has before it knows anything: it never travels as a value.
    static func isDefault(_ name: String, _ value: Int) -> Bool {
        name == balanceOffset ? value == 0 : value == BalanceHistoryStart.allHistory
    }

    /// Before a sync: settings this device had before sync get their row (no clock). Defaults
    /// (offset 0, start "all history") get no row: an empty device must not send them.
    static func backfill(uid: String, defaults: UserDefaults = .standard, db: DBHelper = .shared,
                         includeCurrency: Bool = false) {
        // This device's currency, with no clock: sent only when the account has none yet. Only
        // after a full download, so a new device never offers its region's currency before it has
        // seen the account's.
        // Only a currency the user picked on this device (not "auto"): a region's guess must not
        // decide the account's currency, even on a tie of two unclocked values.
        if includeCurrency, !UserDefaultsManager.isUsingAutoCurrency(),
           let packed = packCurrency(AppConfig.currencyCode) {
            recordUnclocked(accountCurrency, value: packed, uid: uid, db: db)
        }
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
                [rowId(name, uid: uid, db: db), uid]).first,
                  let value = row["value"] as? Int else { continue }
            let key = defaultsKey(name, uid: uid)
            if defaults.object(forKey: key) as? Int != value {
                defaults.set(value, forKey: key)
                changed = true
            }
        }
        // The account's currency becomes this device's (also when it was "auto").
        // A pick made in Settings (clocked) wins on every device. A value a device only offered (no
        // clock) is taken by a device on "auto", never over this device's own pick: two existing
        // devices each offer theirs on their first sync, and the tie must not undo either user's pick.
        if let account = storedAccountCurrency(uid: uid, db: db), UserDefaultsManager.getCurrencyCode() != account,
           isCurrencyEdited(uid: uid, db: db) || UserDefaultsManager.isUsingAutoCurrency() {
            UserDefaultsManager.setCurrencyCode(account)
            changed = true
            DispatchQueue.main.async { NotificationCenter.default.post(name: .currencyDidChange, object: nil) }
        }
        if changed { logInfo("[Sync] Settings from the cloud applied") }
        return changed
    }
}
