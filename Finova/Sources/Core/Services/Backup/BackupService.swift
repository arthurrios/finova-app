//
//  BackupService.swift
//  Finova
//
//  Local backups the user can see and restore (docs/cloud-sync-plan.md section 4, plan step 2).
//
//  A backup is a full copy of the database (`DBHelper.snapshotDatabase`, `VACUUM INTO`) in
//  Documents/Backups, plus a small JSON file next to it with the values that live outside the
//  database (the balance offsets). The same folder already holds the snapshots the app takes
//  before risky migrations and imports, so those show up here too and can be restored.
//
//  Restore never swaps the database under the running app. It is staged: a marker file names the
//  backup, and the next launch applies it in `applyPendingRestoreIfNeeded`, BEFORE `DBHelper`
//  opens the database. That step first copies the current database to a "pre-restore" backup, so
//  a restore can always be undone, and every migration then runs on the restored file as usual.
//

import Foundation
import SQLite3

struct BackupInfo: Equatable {
    let url: URL
    /// The tag in the filename, e.g. "manual", "pre-import", "pre-restore".
    let tag: String
    let date: Date
    /// Live (not deleted) transactions in the backup, or nil if the file could not be read.
    let transactionCount: Int?
    let sizeBytes: Int64
}

enum BackupError: Error, Equatable {
    case notADatabase
    case damaged
    case missingTables
    case madeByNewerApp
    case copyFailed
    case snapshotFailed
    /// The backup is waiting to be restored on the next launch, so it can not be deleted.
    case waitingToRestore
    case deleteFailed
}

final class BackupService {
    static let shared = BackupService(
        backupsDirectory: BackupService.defaultBackupsDirectory,
        liveDatabaseURL: BackupService.defaultLiveDatabaseURL)

    static var defaultDocuments: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var defaultBackupsDirectory: URL { defaultDocuments.appendingPathComponent("Backups", isDirectory: true) }
    static var defaultLiveDatabaseURL: URL { defaultDocuments.appendingPathComponent("AppFinance.sqlite") }

    /// UserDefaults keys that hold money state outside the database. Saved with every backup made
    /// here and put back on restore, or a restored ledger would show the wrong balance.
    static let sidecarKeyPrefixes = ["balanceOffset_", "balanceHistoryStart_v1_"]

    static let pendingRestoreFileName = "pending-restore.json"
    /// Set after a launch applied a restore, so the app can tell the user once.
    static let lastRestoreResultKey = "backup.lastRestoreResult"

    let backupsDirectory: URL
    let liveDatabaseURL: URL
    private let defaults: UserDefaults
    private let fileManager = FileManager.default

    init(backupsDirectory: URL, liveDatabaseURL: URL, defaults: UserDefaults = .standard) {
        self.backupsDirectory = backupsDirectory
        self.liveDatabaseURL = liveDatabaseURL
        self.defaults = defaults
    }

    // MARK: - List

    /// Every backup in the folder, newest first.
    func list() -> [BackupInfo] {
        let files = (try? fileManager.contentsOfDirectory(
            at: backupsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files
            .filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix("AppFinance-") }
            .compactMap(info(for:))
            .sorted { $0.date > $1.date }
    }

    func info(for url: URL) -> BackupInfo? {
        guard let (tag, timestamp) = Self.parse(url) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return BackupInfo(
            url: url, tag: tag, date: Date(timeIntervalSince1970: TimeInterval(timestamp)),
            transactionCount: Self.liveTransactionCount(at: url), sizeBytes: size)
    }

    /// `AppFinance-<tag>-<unix seconds>.sqlite`. The tag may contain hyphens.
    static func parse(_ url: URL) -> (tag: String, timestamp: Int)? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix("AppFinance-") else { return nil }
        var parts = stem.dropFirst("AppFinance-".count).split(separator: "-").map(String.init)
        guard parts.count >= 2, let timestamp = Int(parts.removeLast()) else { return nil }
        return (parts.joined(separator: "-"), timestamp)
    }

    // MARK: - Create

    /// A backup the user asked for. Returns nil if the copy failed.
    @discardableResult
    func createBackup(tag: String = "manual", snapshot: (String) -> URL? = { DBHelper.shared.snapshotDatabase(tag: $0) }) -> BackupInfo? {
        guard let url = snapshot(tag) else { return nil }
        writeSidecar(for: url)
        return info(for: url)
    }

    // MARK: - Import

    /// Copies a file the user picked (Files, AirDrop) into the backups folder, after checking it is
    /// a healthy Nituva database. It can then be restored like any other backup.
    @discardableResult
    func importBackup(from source: URL, now: Date = Date()) throws -> BackupInfo {
        try Self.validate(databaseAt: source, newestSchema: Self.schemaVersion(at: liveDatabaseURL))
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let target = backupsDirectory.appendingPathComponent(
            "AppFinance-imported-\(Int(now.timeIntervalSince1970)).sqlite")
        do {
            if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
            try fileManager.copyItem(at: source, to: target)
        } catch {
            throw BackupError.copyFailed
        }
        let sidecar = Self.sidecarURL(for: source)
        if fileManager.fileExists(atPath: sidecar.path) {
            try? fileManager.copyItem(at: sidecar, to: Self.sidecarURL(for: target))
        }
        Self.excludeFromDeviceBackup(target)
        guard let info = info(for: target) else { throw BackupError.copyFailed }
        return info
    }

    /// Checks that `url` is a SQLite file, passes a quick integrity check, has the core tables,
    /// and was not written by a newer app (whose data this build might not understand).
    static func validate(databaseAt url: URL, newestSchema: Int?) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw BackupError.notADatabase }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        try? handle.close()
        guard header == Data("SQLite format 3\u{0}".utf8) else { throw BackupError.notADatabase }

        guard let db = openReadOnly(url) else { throw BackupError.notADatabase }
        defer { sqlite3_close(db) }
        guard queryText(db, "PRAGMA quick_check;") == "ok" else { throw BackupError.damaged }
        let tables = Set(queryColumn(db, "SELECT name FROM sqlite_master WHERE type = 'table';"))
        guard tables.isSuperset(of: ["Transactions", "Budgets"]) else { throw BackupError.missingTables }
        if let newest = newestSchema, (queryInt(db, "PRAGMA user_version;") ?? 0) > newest {
            throw BackupError.madeByNewerApp
        }
    }

    // MARK: - Delete

    /// Deletes one backup and the balance values saved next to it. Only files in the backups folder
    /// can go, and never the one a staged restore is about to use.
    func delete(_ backup: BackupInfo) throws {
        let name = backup.url.lastPathComponent
        guard Self.parse(backup.url) != nil else { throw BackupError.deleteFailed }
        guard name != pendingRestoreBackupName else { throw BackupError.waitingToRestore }
        let file = backupsDirectory.appendingPathComponent(name)
        // The database first: if that fails, the backup must keep its balance values.
        if fileManager.fileExists(atPath: file.path) {
            do { try fileManager.removeItem(at: file) } catch { throw BackupError.deleteFailed }
        }
        let leftovers = [Self.sidecarURL(for: file)]
            + ["-wal", "-shm"].map { URL(fileURLWithPath: file.path + $0) }
        for url in leftovers where fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Restore (staged)

    /// Marks `backup` to be restored on the next launch. Nothing changes until then.
    func stageRestore(_ backup: BackupInfo) throws {
        try Self.validate(databaseAt: backup.url, newestSchema: Self.schemaVersion(at: liveDatabaseURL))
        let marker = ["file": backup.url.lastPathComponent]
        let data = try JSONSerialization.data(withJSONObject: marker)
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        try data.write(to: backupsDirectory.appendingPathComponent(Self.pendingRestoreFileName), options: .atomic)
    }

    var hasPendingRestore: Bool {
        fileManager.fileExists(atPath: backupsDirectory.appendingPathComponent(Self.pendingRestoreFileName).path)
    }

    /// The file name of the backup a staged restore will use, or nil when none is waiting.
    var pendingRestoreBackupName: String? {
        let marker = backupsDirectory.appendingPathComponent(Self.pendingRestoreFileName)
        guard let data = try? Data(contentsOf: marker) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: String])?["file"]
    }

    func cancelPendingRestore() {
        try? fileManager.removeItem(at: backupsDirectory.appendingPathComponent(Self.pendingRestoreFileName))
    }

    enum RestoreOutcome: String {
        case restored
        case failedKeptCurrent
    }

    /// Runs at launch, before the database is opened. Applies a staged restore:
    /// 1. copies the current database to a `pre-restore` backup (stops if that fails),
    /// 2. replaces the database with the chosen backup,
    /// 3. puts back the backup's balance values.
    /// The marker is removed in every case, so a broken backup can not block every launch.
    @discardableResult
    func applyPendingRestoreIfNeeded(now: Date = Date()) -> RestoreOutcome? {
        let markerURL = backupsDirectory.appendingPathComponent(Self.pendingRestoreFileName)
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        defer { try? fileManager.removeItem(at: markerURL) }

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let name = object["file"],
              !name.contains("/"),
              case let source = backupsDirectory.appendingPathComponent(name),
              (try? Self.validate(databaseAt: source, newestSchema: nil)) != nil
        else {
            logError("[Backup] Pending restore is unreadable; nothing changed")
            return record(.failedKeptCurrent)
        }

        // 1. Keep what is there now. If this fails, do not restore: never lose the current data.
        if fileManager.fileExists(atPath: liveDatabaseURL.path) {
            let saved = backupsDirectory.appendingPathComponent(
                "AppFinance-pre-restore-\(Int(now.timeIntervalSince1970)).sqlite")
            guard Self.vacuumCopy(from: liveDatabaseURL, to: saved) else {
                logError("[Backup] Could not save the current database; restore cancelled")
                return record(.failedKeptCurrent)
            }
            Self.excludeFromDeviceBackup(saved)
            writeSidecar(for: saved)
        }

        // 2. Replace the database (and its WAL files, which belong to the old one).
        let staging = liveDatabaseURL.deletingLastPathComponent()
            .appendingPathComponent("AppFinance.restoring.sqlite")
        do {
            try? fileManager.removeItem(at: staging)
            try fileManager.copyItem(at: source, to: staging)
            for suffix in ["-wal", "-shm"] {
                try? fileManager.removeItem(at: URL(fileURLWithPath: liveDatabaseURL.path + suffix))
            }
            if fileManager.fileExists(atPath: liveDatabaseURL.path) {
                _ = try fileManager.replaceItemAt(liveDatabaseURL, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: liveDatabaseURL)
            }
        } catch {
            logError("[Backup] Restore copy failed: \(error). The current database was saved as pre-restore.")
            try? fileManager.removeItem(at: staging)
            return record(.failedKeptCurrent)
        }

        // 3. Balance values that live outside the database.
        applySidecar(of: source)
        logWarning("[Backup] Restored \(name)")
        return record(.restored)
    }

    /// The result of the last launch-time restore, once. The caller shows it to the user.
    func takeLastRestoreOutcome() -> RestoreOutcome? {
        defer { defaults.removeObject(forKey: Self.lastRestoreResultKey) }
        return defaults.string(forKey: Self.lastRestoreResultKey).flatMap(RestoreOutcome.init)
    }

    private func record(_ outcome: RestoreOutcome) -> RestoreOutcome {
        defaults.set(outcome.rawValue, forKey: Self.lastRestoreResultKey)
        return outcome
    }

    // MARK: - Sidecar (values outside the database)

    static func sidecarURL(for backup: URL) -> URL {
        backup.deletingPathExtension().appendingPathExtension("json")
    }

    func writeSidecar(for backup: URL) {
        var values: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation()
        where Self.sidecarKeyPrefixes.contains(where: key.hasPrefix) {
            values[key] = value
        }
        guard JSONSerialization.isValidJSONObject(values),
              let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        else { return }
        let url = Self.sidecarURL(for: backup)
        try? data.write(to: url, options: .atomic)
        Self.excludeFromDeviceBackup(url)
    }

    /// Puts back the saved values. Keys the backup does not have are left as they are.
    func applySidecar(of backup: URL) {
        guard let data = try? Data(contentsOf: Self.sidecarURL(for: backup)),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        for (key, value) in values where Self.sidecarKeyPrefixes.contains(where: key.hasPrefix) {
            defaults.set(value, forKey: key)
        }
    }

    // MARK: - SQLite helpers

    static func schemaVersion(at url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path), let db = openReadOnly(url) else { return nil }
        defer { sqlite3_close(db) }
        return queryInt(db, "PRAGMA user_version;")
    }

    static func liveTransactionCount(at url: URL) -> Int? {
        guard let db = openReadOnly(url) else { return nil }
        defer { sqlite3_close(db) }
        let columns = Set(queryColumn(db, "SELECT name FROM pragma_table_info('Transactions');"))
        guard !columns.isEmpty else { return nil }
        let sql = columns.contains("is_deleted")
            ? "SELECT COUNT(*) FROM Transactions WHERE is_deleted IS NULL OR is_deleted = 0;"
            : "SELECT COUNT(*) FROM Transactions;"
        return queryInt(db, sql)
    }

    /// A consistent copy of a database that may have a WAL, made without the app's connection.
    static func vacuumCopy(from source: URL, to target: URL) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(source.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return false
        }
        defer { sqlite3_close(db) }
        try? FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let escaped = target.path.replacingOccurrences(of: "'", with: "''")
        return sqlite3_exec(db, "VACUUM INTO '\(escaped)';", nil, nil, nil) == SQLITE_OK
    }

    static func excludeFromDeviceBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private static func openReadOnly(_ url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        return db
    }

    private static func queryColumn(_ db: OpaquePointer, _ sql: String) -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 0) { out.append(String(cString: text)) }
        }
        return out
    }

    private static func queryText(_ db: OpaquePointer, _ sql: String) -> String? {
        queryColumn(db, sql).first
    }

    private static func queryInt(_ db: OpaquePointer, _ sql: String) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : nil
    }
}
