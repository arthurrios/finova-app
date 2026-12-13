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
    /// The download with this number (1 = the first) fails once, like a dropped connection.
    var failDownloadNumber: Int?
    private let lock = NSLock()
    private var _downloads = 0
    var downloads: Int { lock.withLock { _downloads } }

    func list(properties: [String: String]) throws -> [DriveFile] {
        files.filter { file in
            !hidden.contains(file.id) && properties.allSatisfy { file.appProperties?[$0.key] == $0.value }
        }
    }

    /// Called from several threads at once: the receive downloads files in parallel.
    func download(id: String) throws -> Data {
        try lock.withLock {
            _downloads += 1
            if _downloads == failDownloadNumber { throw DriveSyncError.http(503, "dropped") }
            guard let data = contents[id] else { throw DriveSyncError.http(404, "not found") }
            return data
        }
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

/// An in-memory `DriveSeqStore`, shared by two cloud objects of one device to act as an app restart.
final class MemoryDriveSeqStore: DriveSeqStore {
    var next: Int?
    func load() -> Int? { next }
    func save(_ next: Int) { self.next = next }
}

/// An in-memory `DriveFileCache`.
final class MemoryDriveCache: DriveFileCache {
    private let lock = NSLock()
    private var kept: [String: (device: String, seq: Int, data: Data)] = [:]
    var count: Int { lock.withLock { kept.count } }

    func data(device: String, seq: Int, id: String) -> Data? { lock.withLock { kept[id]?.data } }
    func store(_ data: Data, device: String, seq: Int, id: String) {
        lock.withLock { kept[id] = (device, seq, data) }
    }
    func dropApplied(_ applied: [String: Int]) {
        lock.withLock { kept = kept.filter { $0.value.seq > (applied[$0.value.device] ?? 0) } }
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

        func sync(pageSize: Int = 500, pushBatchSize: Int = 100) throws -> SyncRunReport {
            if let local = store.currentLocalClock() { clock.observe(local) }
            return try SyncSession(store: store, cloud: cloud, clock: clock,
                                   pageSize: pageSize, pushBatchSize: pushBatchSize).run(SyncRunOptions())
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }
    }

    private func device(_ id: String, cache: DriveFileCache? = nil) -> Device {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaDrive-\(id)-\(UUID().uuidString).sqlite")
        paths.append(path)
        let db = DBHelper(path: path, syncDeviceId: id)
        return Device(db: db,
                      store: DatabaseSyncStore(db: db, account: account, backup: { _ in true }),
                      cloud: DriveSyncCloud(api: folder, space: account, device: id, cache: cache),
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

    // MARK: - First download speed

    /// Many small files (a long history) arrive whole through parallel downloads, across pages,
    /// and the read position ends after the last file.
    func testManyFilesArriveAcrossPages() throws {
        let a = device("aaaaaaaa")
        for i in 0..<40 { _ = try add("Row \(i)", on: a) }
        _ = try a.sync(pushBatchSize: 1)
        XCTAssertEqual(folder.files.filter { $0.appProperties?["kind"] == "changes" }.count, 40)

        let b = device("bbbbbbbb")
        let report = try b.sync(pageSize: 7)
        XCTAssertGreaterThan(report.pulledPages, 1)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE title LIKE 'Row %';") as? Int, 40)
        let before = folder.downloads
        _ = try b.sync()
        XCTAssertEqual(folder.downloads, before, "every file was applied: nothing is read again")
    }

    /// A first download that stops halfway keeps the files it got. The next try downloads only
    /// the missing ones, and the copies are dropped once applied.
    func testAStoppedFirstDownloadGoesOnFromTheFilesItHas() throws {
        let a = device("aaaaaaaa")
        for i in 0..<30 { _ = try add("Row \(i)", on: a) }
        _ = try a.sync(pushBatchSize: 1)

        let cache = MemoryDriveCache()
        let b = device("bbbbbbbb", cache: cache)
        let start = folder.downloads
        folder.failDownloadNumber = start + 20
        XCTAssertThrowsError(try b.sync())
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE title LIKE 'Row %';") as? Int, 0,
                       "nothing is saved before the whole download is in")
        let gotFirstTime = folder.downloads - start - 1
        XCTAssertEqual(cache.count, gotFirstTime)

        folder.failDownloadNumber = nil
        let retry = folder.downloads
        _ = try b.sync()
        XCTAssertEqual(folder.downloads - retry, 30 - gotFirstTime, "kept files are not downloaded again")
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE title LIKE 'Row %';") as? Int, 30)

        _ = try b.sync()
        XCTAssertEqual(cache.count, 0, "applied files leave the device cache at the next run")
    }

    /// The app's disk cache: a stored file reads back, and applied files are deleted.
    func testTheDiskCacheKeepsAndDropsFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drive-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = DriveDiskCache(space: "space/1", root: root)
        cache.store(Data("one".utf8), device: "aaaaaaaa", seq: 1, id: "f1")
        cache.store(Data("two".utf8), device: "aaaaaaaa", seq: 2, id: "f2")
        XCTAssertEqual(cache.data(device: "aaaaaaaa", seq: 1, id: "f1"), Data("one".utf8))
        cache.dropApplied(["aaaaaaaa": 1])
        XCTAssertNil(cache.data(device: "aaaaaaaa", seq: 1, id: "f1"))
        XCTAssertEqual(cache.data(device: "aaaaaaaa", seq: 2, id: "f2"), Data("two".utf8))
    }

    /// Parallel downloads keep the page size of reading one by one: a page ends at the first
    /// file boundary at or past the limit.
    func testPagesStopAtTheLimitWithParallelDownloads() throws {
        let a = device("aaaaaaaa")
        for i in 0..<20 { _ = try add("Row \(i)", on: a) }
        _ = try a.sync(pushBatchSize: 1)
        let b = device("bbbbbbbb")
        let first = try b.cloud.pull(after: nil, limit: 4)
        XCTAssertEqual(first.changes.count, 4, "1-change files: the page stops at 4, not at the batch of 6")
        XCTAssertTrue(first.hasMore)
        let second = try b.cloud.pull(after: first.nextToken, limit: 4)
        XCTAssertEqual(Set(second.changes.map(\.id)).intersection(first.changes.map(\.id)), [],
                       "the next page starts after the last file used")
    }

    /// Six calls told to slow down at the same moment pause together and count the wait once.
    func testParallelSlowDownsCountOnce() {
        let now = Date()
        var pause = DriveSharedPause(waited: 0, budget: 20, pausedUntil: .distantPast)
        for _ in 0..<6 { XCTAssertTrue(pause.reserve(5, now: now)) }
        XCTAssertEqual(pause.waited, 5, accuracy: 0.001)
        XCTAssertEqual(pause.pausedUntil, now.addingTimeInterval(5))
        XCTAssertTrue(pause.reserve(10, now: now), "a longer ask adds only the extra 5 s")
        XCTAssertEqual(pause.waited, 10, accuracy: 0.001)
        XCTAssertFalse(pause.reserve(30, now: now), "past the budget: give up")
    }

    // MARK: - File numbers

    private func numbers(of device: String) -> [Int] {
        folder.files.filter { $0.appProperties?["device"] == device }
            .compactMap { $0.appProperties?["seq"].flatMap(Int.init) }.sorted()
    }

    /// "Start the cloud fresh" (2026-12-12): the generation survives a round trip on Drive, the
    /// newest one wins, and the old one is removed. iCloud keeps the same text in one field.
    func testASpaceGenerationIsWrittenAndReadBack() throws {
        let cloud = DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa")
        XCTAssertNil(try cloud.readGeneration())
        try cloud.writeGeneration(SyncSpaceGeneration(id: "g1", device: "aaaaaaaa", ready: false))
        XCTAssertEqual(try cloud.readGeneration(), SyncSpaceGeneration(id: "g1", device: "aaaaaaaa", ready: false))
        Thread.sleep(forTimeInterval: 0.01)
        try cloud.writeGeneration(SyncSpaceGeneration(id: "g1", device: "aaaaaaaa", ready: true))
        XCTAssertEqual(try cloud.readGeneration()?.ready, true)
        XCTAssertEqual(folder.files.filter { $0.appProperties?["kind"] == "generation" }.count, 1)
        try cloud.deleteSpace()
        XCTAssertNil(try cloud.readGeneration(), "an emptied space has no generation")

        let text = SyncSpaceGeneration(id: "g2", device: "bbbbbbbb", ready: true).text
        XCTAssertEqual(SyncSpaceGeneration(text: text), SyncSpaceGeneration(id: "g2", device: "bbbbbbbb", ready: true))
        XCTAssertNil(SyncSpaceGeneration(text: "sync_uid_123"), "the owner record's account is not a generation")
    }

    /// The list hides the newest file after an app restart: the device still takes a new number.
    func testANumberIsNotTakenTwiceWhenTheListLags() throws {
        let seqs = MemoryDriveSeqStore()
        let a = device("aaaaaaaa")
        let first = DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa", seqStore: seqs)
        let aFirst = Device(db: a.db, store: a.store, cloud: first, clock: a.clock)
        _ = try add("One", on: aFirst); _ = try aFirst.sync()
        _ = try add("Two", on: aFirst); _ = try aFirst.sync()
        XCTAssertEqual(numbers(of: "aaaaaaaa"), [1, 2])

        let newest = folder.files.first { $0.appProperties?["seq"] == "2" }!
        folder.hidden = [newest.id]
        let restarted = Device(db: a.db, store: a.store,
                               cloud: DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa", seqStore: seqs),
                               clock: a.clock)
        _ = try add("Three", on: restarted); _ = try restarted.sync()
        folder.hidden = []
        XCTAssertEqual(numbers(of: "aaaaaaaa"), [1, 2, 3], "file 2 is not written again")
    }

    /// Two files with the same number (a number taken twice before this fix, or a retried upload):
    /// a reader takes the changes of both.
    func testTwoFilesWithTheSameNumberAreBothRead() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let one = try add("One", on: a); _ = try a.sync()
        let two = try add("Two", on: a); _ = try a.sync()
        let newest = folder.files.first { $0.appProperties?["seq"] == "2" }!
        folder.hidden = [newest.id]
        // No kept number (the old app): the restarted device takes number 2 again.
        let restarted = Device(db: a.db, store: a.store,
                               cloud: DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa"), clock: a.clock)
        let three = try add("Three", on: restarted); _ = try restarted.sync()
        folder.hidden = []
        XCTAssertEqual(numbers(of: "aaaaaaaa"), [1, 2, 2])

        _ = try b.sync()
        for (uuid, title) in [(one, "One"), (two, "Two"), (three, "Three")] {
            XCTAssertEqual(b.scalar("SELECT title FROM Transactions WHERE uuid = ?;", [uuid]) as? String, title)
        }
    }

    /// Every file of the device is hidden from the list: the kept number still moves on.
    func testANumberIsNotTakenTwiceWhenTheListHidesEveryFile() throws {
        let seqs = MemoryDriveSeqStore()
        let base = device("aaaaaaaa")
        let a = Device(db: base.db, store: base.store,
                       cloud: DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa", seqStore: seqs),
                       clock: base.clock)
        _ = try add("One", on: a); _ = try a.sync()
        folder.hidden = Set(folder.files.map(\.id))
        let restarted = Device(db: a.db, store: a.store,
                               cloud: DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa", seqStore: seqs),
                               clock: a.clock)
        _ = try add("Two", on: restarted); _ = try restarted.sync()
        folder.hidden = []
        XCTAssertEqual(numbers(of: "aaaaaaaa"), [1, 2])
    }

    /// The test panel empties the space: the device starts again at file 1.
    func testDeletingTheSpaceStartsAtFileOne() throws {
        let seqs = MemoryDriveSeqStore()
        let base = device("aaaaaaaa")
        let cloud = DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa", seqStore: seqs)
        let a = Device(db: base.db, store: base.store, cloud: cloud, clock: base.clock)
        _ = try add("One", on: a); _ = try a.sync()
        _ = try add("Two", on: a); _ = try a.sync()
        try cloud.deleteSpace()
        _ = try add("Three", on: a); _ = try a.sync()
        XCTAssertEqual(numbers(of: "aaaaaaaa").first, 1)
    }

    /// A page that ends at its limit does not cut between two files with the same number.
    func testAPageNeverEndsBetweenTwoFilesWithTheSameNumber() throws {
        let a = device("aaaaaaaa"), b = device("bbbbbbbb")
        let one = try add("One", on: a); _ = try a.sync()
        let two = try add("Two", on: a); _ = try a.sync()
        let newest = folder.files.first { $0.appProperties?["seq"] == "2" }!
        folder.hidden = [newest.id]
        let restarted = Device(db: a.db, store: a.store,
                               cloud: DriveSyncCloud(api: folder, space: account, device: "aaaaaaaa"), clock: a.clock)
        let three = try add("Three", on: restarted); _ = try restarted.sync()
        folder.hidden = []
        XCTAssertEqual(numbers(of: "aaaaaaaa"), [1, 2, 2])

        _ = try b.sync(pageSize: 1)
        for (uuid, title) in [(one, "One"), (two, "Two"), (three, "Three")] {
            XCTAssertEqual(b.scalar("SELECT title FROM Transactions WHERE uuid = ?;", [uuid]) as? String, title)
        }
    }
}
