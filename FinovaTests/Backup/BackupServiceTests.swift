//
//  BackupServiceTests.swift
//  FinovaTests
//
//  Backups and restore (docs/cloud-sync-plan.md section 4). Every test works in its own temporary
//  folder with its own small SQLite files and its own UserDefaults suite: nothing here touches the
//  app's real database.
//

import XCTest
import SQLite3
@testable import Finova

final class BackupServiceTests: XCTestCase {

    private var root: URL!
    private var backups: URL!
    private var live: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var service: BackupService!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BackupServiceTests-\(UUID().uuidString)")
        backups = root.appendingPathComponent("Backups", isDirectory: true)
        live = root.appendingPathComponent("AppFinance.sqlite")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        suiteName = "BackupServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        service = BackupService(backupsDirectory: backups, liveDatabaseURL: live, defaults: defaults)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    /// A small database with the core tables, `live` live transactions and `deleted` deleted ones.
    @discardableResult
    private func makeDatabase(at url: URL, live liveCount: Int, deleted: Int = 0, userVersion: Int = 5) throws -> URL {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var sql = """
            CREATE TABLE Transactions (id INTEGER PRIMARY KEY, title TEXT, is_deleted INTEGER);
            CREATE TABLE Budgets (id INTEGER PRIMARY KEY);
            PRAGMA user_version = \(userVersion);
            """
        for i in 0..<liveCount { sql += "INSERT INTO Transactions (title, is_deleted) VALUES ('live\(i)', 0);" }
        for i in 0..<deleted { sql += "INSERT INTO Transactions (title, is_deleted) VALUES ('gone\(i)', 1);" }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return url
    }

    private func titles(in url: URL) -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT title FROM Transactions ORDER BY id;", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(String(cString: sqlite3_column_text(stmt, 0))) }
        return out
    }

    private func backupURL(tag: String, at timestamp: Int) -> URL {
        backups.appendingPathComponent("AppFinance-\(tag)-\(timestamp).sqlite")
    }

    // MARK: - Names and list

    func testParseKeepsHyphensInTag() {
        let parsed = BackupService.parse(URL(fileURLWithPath: "/x/AppFinance-pre-ckrecordid-dedupe-v4-1700000000.sqlite"))
        XCTAssertEqual(parsed?.tag, "pre-ckrecordid-dedupe-v4")
        XCTAssertEqual(parsed?.timestamp, 1_700_000_000)
        XCTAssertNil(BackupService.parse(URL(fileURLWithPath: "/x/Other-manual-1.sqlite")))
        XCTAssertNil(BackupService.parse(URL(fileURLWithPath: "/x/AppFinance-manual-notanumber.sqlite")))
    }

    func testListIsNewestFirstAndCountsOnlyLiveTransactions() throws {
        try makeDatabase(at: backupURL(tag: "manual", at: 100), live: 2)
        try makeDatabase(at: backupURL(tag: "pre-import", at: 300), live: 4, deleted: 3)
        try makeDatabase(at: backupURL(tag: "pre-budgets-v2", at: 200), live: 1)
        try Data("not a backup".utf8).write(to: backups.appendingPathComponent("notes.txt"))

        let list = service.list()
        XCTAssertEqual(list.map(\.tag), ["pre-import", "pre-budgets-v2", "manual"])
        XCTAssertEqual(list.map(\.transactionCount), [4, 1, 2])
        XCTAssertEqual(list.first?.date, Date(timeIntervalSince1970: 300))
    }

    // MARK: - Create

    func testCreateBackupWritesSidecarWithBalanceValues() throws {
        defaults.set(1234, forKey: "balanceOffset_uidA")
        defaults.set(99.5, forKey: "balanceHistoryStart_v1_uidA")
        defaults.set("ignored", forKey: "somethingElse")
        let target = backupURL(tag: "manual", at: 500)

        let info = service.createBackup(snapshot: { tag in
            XCTAssertEqual(tag, "manual")
            return try? self.makeDatabase(at: target, live: 3)
        })

        XCTAssertEqual(info?.transactionCount, 3)
        let sidecar = try Data(contentsOf: BackupService.sidecarURL(for: target))
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: sidecar) as? [String: Any])
        XCTAssertEqual(values["balanceOffset_uidA"] as? Int, 1234)
        XCTAssertEqual(values["balanceHistoryStart_v1_uidA"] as? Double, 99.5)
        XCTAssertNil(values["somethingElse"])
    }

    func testCreateBackupReturnsNilWhenSnapshotFails() {
        XCTAssertNil(service.createBackup(snapshot: { _ in nil }))
    }

    // MARK: - Validate and import

    func testValidateRejectsNonDatabase() throws {
        let file = root.appendingPathComponent("fake.sqlite")
        try Data("hello, this is plain text and not sqlite".utf8).write(to: file)
        XCTAssertThrowsError(try BackupService.validate(databaseAt: file, newestSchema: nil)) {
            XCTAssertEqual($0 as? BackupError, .notADatabase)
        }
    }

    func testValidateRejectsDatabaseWithoutCoreTables() throws {
        let file = root.appendingPathComponent("other.sqlite")
        var db: OpaquePointer?
        sqlite3_open(file.path, &db)
        sqlite3_exec(db, "CREATE TABLE Things (id INTEGER);", nil, nil, nil)
        sqlite3_close(db)
        XCTAssertThrowsError(try BackupService.validate(databaseAt: file, newestSchema: nil)) {
            XCTAssertEqual($0 as? BackupError, .missingTables)
        }
    }

    func testValidateRejectsBackupFromNewerApp() throws {
        let file = try makeDatabase(at: root.appendingPathComponent("newer.sqlite"), live: 1, userVersion: 9)
        XCTAssertThrowsError(try BackupService.validate(databaseAt: file, newestSchema: 5)) {
            XCTAssertEqual($0 as? BackupError, .madeByNewerApp)
        }
        XCTAssertNoThrow(try BackupService.validate(databaseAt: file, newestSchema: 9))
    }

    func testImportCopiesValidFileIntoBackups() throws {
        try makeDatabase(at: live, live: 1, userVersion: 5)
        let picked = try makeDatabase(at: root.appendingPathComponent("picked.sqlite"), live: 7, userVersion: 5)

        let info = try service.importBackup(from: picked, now: Date(timeIntervalSince1970: 777))

        XCTAssertEqual(info.tag, "imported")
        XCTAssertEqual(info.transactionCount, 7)
        XCTAssertEqual(info.url.lastPathComponent, "AppFinance-imported-777.sqlite")
        XCTAssertTrue(FileManager.default.fileExists(atPath: picked.path), "the picked file is copied, not moved")
    }

    // MARK: - Restore

    func testStagedRestoreReplacesDatabaseAndKeepsPreRestoreCopy() throws {
        try makeDatabase(at: live, live: 2, userVersion: 5)
        defaults.set(10, forKey: "balanceOffset_uidA")
        let chosen = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 5)
        }))
        defaults.set(999, forKey: "balanceOffset_uidA")   // changed after the backup

        try service.stageRestore(chosen)
        XCTAssertTrue(service.hasPendingRestore)
        XCTAssertEqual(titles(in: live).count, 2, "nothing changes until the next launch")

        let outcome = service.applyPendingRestoreIfNeeded(now: Date(timeIntervalSince1970: 900))

        XCTAssertEqual(outcome, .restored)
        XCTAssertFalse(service.hasPendingRestore)
        XCTAssertEqual(titles(in: live), (0..<5).map { "live\($0)" })
        XCTAssertEqual(defaults.integer(forKey: "balanceOffset_uidA"), 10, "balance values come back too")

        let saved = backupURL(tag: "pre-restore", at: 900)
        XCTAssertEqual(titles(in: saved), ["live0", "live1"], "the data from before the restore is kept")
        let savedSidecar = try Data(contentsOf: BackupService.sidecarURL(for: saved))
        let savedValues = try XCTUnwrap(JSONSerialization.jsonObject(with: savedSidecar) as? [String: Any])
        XCTAssertEqual(savedValues["balanceOffset_uidA"] as? Int, 999)

        XCTAssertEqual(service.takeLastRestoreOutcome(), .restored)
        XCTAssertNil(service.takeLastRestoreOutcome(), "the message shows once")
    }

    func testRestoreIsUndoableFromPreRestoreBackup() throws {
        try makeDatabase(at: live, live: 2)
        let chosen = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 5)
        }))
        try service.stageRestore(chosen)
        service.applyPendingRestoreIfNeeded(now: Date(timeIntervalSince1970: 900))

        let undo = try XCTUnwrap(service.list().first { $0.tag == "pre-restore" })
        try service.stageRestore(undo)
        service.applyPendingRestoreIfNeeded(now: Date(timeIntervalSince1970: 950))

        XCTAssertEqual(titles(in: live), ["live0", "live1"])
    }

    func testBrokenMarkerKeepsCurrentDataAndClearsMarker() throws {
        try makeDatabase(at: live, live: 2)
        try Data(#"{"file":"AppFinance-manual-1.sqlite"}"#.utf8)
            .write(to: backups.appendingPathComponent(BackupService.pendingRestoreFileName))

        XCTAssertEqual(service.applyPendingRestoreIfNeeded(), .failedKeptCurrent)
        XCTAssertFalse(service.hasPendingRestore, "a bad marker must not block every launch")
        XCTAssertEqual(titles(in: live).count, 2)
    }

    func testMarkerCannotPointOutsideBackupsFolder() throws {
        try makeDatabase(at: live, live: 2)
        let outside = try makeDatabase(at: root.appendingPathComponent("evil.sqlite"), live: 9)
        try Data("{\"file\":\"../\(outside.lastPathComponent)\"}".utf8)
            .write(to: backups.appendingPathComponent(BackupService.pendingRestoreFileName))

        XCTAssertEqual(service.applyPendingRestoreIfNeeded(), .failedKeptCurrent)
        XCTAssertEqual(titles(in: live).count, 2)
    }

    func testNoMarkerDoesNothing() throws {
        try makeDatabase(at: live, live: 2)
        XCTAssertNil(service.applyPendingRestoreIfNeeded())
        XCTAssertTrue(service.list().isEmpty)
    }

    func testCancelPendingRestore() throws {
        let chosen = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 1)
        }))
        try service.stageRestore(chosen)
        service.cancelPendingRestore()
        XCTAssertFalse(service.hasPendingRestore)
        XCTAssertNil(service.applyPendingRestoreIfNeeded())
    }

    func testRestoreRemovesStaleWalFiles() throws {
        try makeDatabase(at: live, live: 2)
        let wal = URL(fileURLWithPath: live.path + "-wal")
        try Data("stale".utf8).write(to: wal)
        let chosen = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 3)
        }))
        try service.stageRestore(chosen)

        XCTAssertEqual(service.applyPendingRestoreIfNeeded(now: Date(timeIntervalSince1970: 900)), .restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
        XCTAssertEqual(titles(in: live).count, 3)
    }

    // MARK: - Delete

    func testDeleteRemovesTheBackupAndItsBalanceFileOnly() throws {
        try makeDatabase(at: live, live: 2)
        let old = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 1)
        }))
        let kept = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 200), live: 3)
        }))

        try service.delete(old)

        XCTAssertEqual(service.list(), [kept])
        XCTAssertFalse(FileManager.default.fileExists(atPath: BackupService.sidecarURL(for: old.url).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: BackupService.sidecarURL(for: kept.url).path))
        XCTAssertEqual(titles(in: live).count, 2, "the live data is never touched")
    }

    func testDeleteRefusesTheBackupWaitingToBeRestored() throws {
        let chosen = try XCTUnwrap(service.createBackup(snapshot: { _ in
            try? self.makeDatabase(at: self.backupURL(tag: "manual", at: 100), live: 1)
        }))
        try service.stageRestore(chosen)
        XCTAssertThrowsError(try service.delete(chosen)) {
            XCTAssertEqual($0 as? BackupError, .waitingToRestore)
        }
        XCTAssertEqual(service.list(), [chosen])

        service.cancelPendingRestore()
        try service.delete(chosen)
        XCTAssertTrue(service.list().isEmpty)
    }

    func testDeleteNeverTouchesAFileOutsideTheBackups() throws {
        try makeDatabase(at: live, live: 2)
        let notABackup = BackupInfo(url: live, tag: "manual", date: Date(), transactionCount: 2, sizeBytes: 1)
        XCTAssertThrowsError(try service.delete(notABackup)) {
            XCTAssertEqual($0 as? BackupError, .deleteFailed)
        }
        XCTAssertEqual(titles(in: live).count, 2)
    }

    // MARK: - Labels

    func testReasonLabelsCoverKnownTags() {
        XCTAssertEqual(BackupsViewController.reasonLabel(for: "manual"), "backups.reason.manual".localized)
        XCTAssertEqual(BackupsViewController.reasonLabel(for: "pre-restore"), "backups.reason.preRestore".localized)
        XCTAssertEqual(BackupsViewController.reasonLabel(for: "pre-import"), "backups.reason.preImport".localized)
        XCTAssertEqual(BackupsViewController.reasonLabel(for: "pre-budgets-v2"), "backups.reason.preUpdate".localized)
        XCTAssertEqual(BackupsViewController.reasonLabel(for: "pre-group-leave"), "backups.reason.preGroup".localized)
    }
}
