//
//  DriveSyncCloudTests.swift
//  FinovaTests
//
//  Google Drive sync on a fake app data folder: two devices, the real merge core and database.
//

import XCTest
@testable import Finova

/// An in-memory Drive app data folder. `hidden` files exist but the list does not show them yet
/// (Drive's list can lag behind a new file).
final class FakeDriveFolder: DriveAPI {
    private(set) var files: [DriveFile] = []
    private var contents: [String: Data] = [:]
    var hidden: Set<String> = []
    private(set) var downloads = 0

    func list(properties: [String: String]) throws -> [DriveFile] {
        files.filter { file in
            !hidden.contains(file.id) && properties.allSatisfy { file.appProperties?[$0.key] == $0.value }
        }
    }

    func download(id: String) throws -> Data {
        downloads += 1
        guard let data = contents[id] else { throw DriveSyncError.http(404, "not found") }
        return data
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        let file = DriveFile(id: UUID().uuidString, name: name, appProperties: properties)
        files.append(file)
        contents[file.id] = data
        return file
    }

    func delete(id: String) throws {
        files.removeAll { $0.id == id }
        contents[id] = nil
    }
}

final class DriveSyncCloudTests: XCTestCase {
    private var account = ""
    private var folder: FakeDriveFolder!
    private var paths: [URL] = []

    override func setUp() {
        super.setUp()
        folder = FakeDriveFolder()
        account = "sync_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        for path in paths {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
        super.tearDown()
    }

    private struct Device {
        let db: DBHelper
        let store: DatabaseSyncStore
        let cloud: DriveSyncCloud
        let clock: HybridLogicalClockGenerator

        func sync() throws -> SyncRunReport {
            if let local = store.currentLocalClock() { clock.observe(local) }
            return try SyncSession(store: store, cloud: cloud, clock: clock).run(SyncRunOptions())
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }
    }

    private func device(_ id: String) -> Device {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaDrive-\(id)-\(UUID().uuidString).sqlite")
        paths.append(path)
        let db = DBHelper(path: path, syncDeviceId: id)
        return Device(db: db,
                      store: DatabaseSyncStore(db: db, account: account, backup: { _ in true }),
                      cloud: DriveSyncCloud(api: folder, space: account, device: id),
                      clock: HybridLogicalClockGenerator(device: id))
    }

    private func add(_ title: String, amount: Int = 5_000, on device: Device) throws -> String {
        let id = try TransactionRepository(db: device.db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: title, amount: amount))
        return device.scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
    }

    // MARK: - Tests

    /// One device writes, the other reads: rows arrive whole, through numbered files only that
    /// device writes, and the space gets one owner file.
    func testRowsTravelBetweenTwoDevices() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let rent = try add("Rent", amount: 150_000, on: a)
        XCTAssertGreaterThan(try a.sync().pushedChanges, 0)
        _ = try b.sync()
        XCTAssertEqual(b.scalar("SELECT amount FROM Transactions WHERE uuid = ?;", [rent]) as? Int, 150_000)
        XCTAssertEqual(folder.files.filter { $0.appProperties?["kind"] == "owner" }.count, 1)
        XCTAssertTrue(folder.files.filter { $0.appProperties?["kind"] == "changes" }
            .allSatisfy { $0.appProperties?["device"] == "aaaaaaaa" }, "b had nothing to send")
    }

    /// Both devices edit different fields of one row while apart: both edits survive on both.
    func testEditsFromBothDevicesMerge() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let row = try add("Gym", amount: 9_000, on: a)
        _ = try a.sync()
        _ = try b.sync()
        a.db.runStatement("UPDATE Transactions SET amount = 9900 WHERE uuid = ?;", [row])
        b.db.runStatement("UPDATE Transactions SET title = 'Gym plus' WHERE uuid = ?;", [row])
        _ = try a.sync()
        _ = try b.sync()
        _ = try a.sync()
        for d in [a, b] {
            XCTAssertEqual(d.scalar("SELECT amount FROM Transactions WHERE uuid = ?;", [row]) as? Int, 9_900)
            XCTAssertEqual(d.scalar("SELECT title FROM Transactions WHERE uuid = ?;", [row]) as? String, "Gym plus")
        }
    }

    /// The device that uploads takes its own files back in the same run (no second download), and a
    /// run with nothing new reads no file.
    func testTheUploadingRunTakesItsOwnFilesBack() throws {
        let a = device("aaaaaaaa")
        _ = try add("Rent", on: a)
        let first = try a.sync()
        XCTAssertGreaterThan(first.pushedChanges, 0)
        XCTAssertEqual(first.ownUploadsReceived, first.pushedChanges)
        let before = folder.downloads
        let next = try a.sync()
        XCTAssertEqual(next.pulledChanges, 0)
        XCTAssertEqual(folder.downloads, before, "nothing new: no file read")
    }

    /// Big uploads are split into files of at most 500 changes, numbered 1, 2, 3 per device.
    func testABigUploadIsSplitIntoNumberedFiles() throws {
        let a = device("aaaaaaaa")
        for i in 0..<1_100 { _ = try add("Row \(i)", on: a) }
        _ = try a.sync()
        let seqs = folder.files.filter { $0.appProperties?["kind"] == "changes" }
            .compactMap { $0.appProperties?["seq"].flatMap(Int.init) }.sorted()
        XCTAssertEqual(seqs, Array(1...seqs.count))
        XCTAssertGreaterThanOrEqual(seqs.count, 3)
        let b = device("bbbbbbbb")
        _ = try b.sync()
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE title LIKE 'Row %';") as? Int, 1_100)
    }

    /// Drive's list can show file 3 before file 2. The reader must not jump file 2: it waits, and
    /// takes both once the list shows file 2.
    func testAFileTheListDoesNotShowYetIsNotSkipped() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let one = try add("One", on: a); _ = try a.sync()
        let two = try add("Two", on: a); _ = try a.sync()
        let three = try add("Three", on: a); _ = try a.sync()
        let fileTwo = folder.files.first { $0.appProperties?["seq"] == "2" }!
        folder.hidden = [fileTwo.id]
        _ = try b.sync()
        XCTAssertNotNil(b.scalar("SELECT 1 FROM Transactions WHERE uuid = ?;", [one]))
        XCTAssertNil(b.scalar("SELECT 1 FROM Transactions WHERE uuid = ?;", [three]), "3 waits for 2")
        folder.hidden = []
        _ = try b.sync()
        XCTAssertNotNil(b.scalar("SELECT 1 FROM Transactions WHERE uuid = ?;", [two]))
        XCTAssertNotNil(b.scalar("SELECT 1 FROM Transactions WHERE uuid = ?;", [three]))
    }

    /// A delete travels as a delete.
    func testADeleteTravels() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let row = try add("Old", on: a)
        _ = try a.sync(); _ = try b.sync()
        b.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE uuid = ?;", [row])
        _ = try b.sync(); _ = try a.sync()
        XCTAssertEqual(a.scalar("SELECT is_deleted FROM Transactions WHERE uuid = ?;", [row]) as? Int, 1)
    }

    /// The wire form matches docs/sync-wire-format.md section 1, so Android reads the same files.
    func testTheFileLinesUseTheWireFormat() throws {
        let clock = HybridLogicalClock("0001765300000000-0003-a1b2c3d4")!
        let change = SyncChange(table: "transactions", id: "U1", values: ["amount": .int(5000)],
                                clocks: ["amount": clock], schema: 1)
        let line = String(data: DriveSyncCloud.encodeLines([change]), encoding: .utf8)!
        XCTAssertEqual(line, #"{"c":{"amount":"0001765300000000-0003-a1b2c3d4"},"id":"U1","s":1,"t":"transactions","v":{"amount":5000}}"#)
        XCTAssertEqual(try DriveSyncCloud.decodeLines(Data(line.utf8), name: "x"), [change])
    }
}
