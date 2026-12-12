//
//  FreshStartTests.swift
//  FinovaTests
//
//  "Start the cloud fresh from this device" (2026-12-12) on a fake Drive folder: two devices with
//  real databases, the real merge core, and the gate the controller runs before each cloud run.
//

import XCTest
@testable import Finova

final class FreshStartTests: XCTestCase {
    private final class Device {
        let id: String
        let db: DBHelper
        let path: URL
        let account: String
        let store: DatabaseSyncStore
        let cloud: DriveSyncCloud
        let clock: HybridLogicalClockGenerator
        private(set) var backups: [String] = []

        init(id: String, account: String, folder: FakeDriveFolder) {
            self.id = id
            self.account = account
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FreshStart-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            var taken: [String] = []
            store = DatabaseSyncStore(db: db, account: account, place: .drive, backup: { taken.append($0); return true })
            backupsOf = { taken }
            cloud = DriveSyncCloud(api: folder, space: account, device: id)
            clock = HybridLogicalClockGenerator(device: id)
        }

        var backupsOf: () -> [String] = { [] }

        func storeFor(_ place: SyncPlace) -> DatabaseSyncStore {
            place == .drive ? store : DatabaseSyncStore(db: db, account: account, place: place, backup: { _ in true })
        }

        /// What the controller does for one run: the gate, then the run, then "ready" if complete.
        @discardableResult
        func run() throws -> FreshStart.GateOutcome {
            let outcome = try FreshStart.gate(remote: try cloud.readGeneration(), store: store, deviceId: id,
                                              storeFor: storeFor)
            switch outcome {
            case .wait, .leftOut: return outcome
            case .proceed, .adopted: break
            }
            if let local = store.currentLocalClock() { clock.observe(local) }
            let report = try SyncSession(store: store, cloud: cloud, clock: clock).run()
            if report.status == .ok { try FreshStart.markReadyIfComplete(cloud: cloud, store: store, deviceId: id) }
            return outcome
        }

        func startFresh() throws {
            try FreshStart.reset(cloud: cloud, store: store, account: account,
                                 generation: SyncSpaceGeneration(id: UUID().uuidString, device: id, ready: false))
        }

        func add(_ title: String) throws {
            _ = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title, amount: 1_000))
        }

        var titles: [String] {
            db.queryRows("SELECT title FROM Transactions WHERE user_id = ? AND is_deleted = 0 ORDER BY title;", [account])
                .compactMap { $0["title"] as? String }
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var account: String!
    private var folder: FakeDriveFolder!
    private var a: Device!
    private var b: Device!

    override func setUp() {
        super.setUp()
        account = "sync_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
        folder = FakeDriveFolder()
        a = Device(id: "0000000a", account: account, folder: folder)
        b = Device(id: "0000000b", account: account, folder: folder)
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        a.remove()
        b.remove()
        super.tearDown()
    }

    /// Both devices synced; B then wrote a wrong row. A starts fresh: B takes A's copy, the wrong
    /// row is gone everywhere, and B keeps a backup.
    func testTheOtherDeviceTakesTheFreshCopyAndTheWrongRowIsGone() throws {
        try a.add("Good")
        try a.run()
        try b.run()
        XCTAssertEqual(b.titles, ["Good"])
        try b.add("Wrong")
        try b.run()

        try a.startFresh()
        XCTAssertEqual(try b.run(), .wait, "A has not sent its copy yet")
        XCTAssertEqual(b.titles, ["Good", "Wrong"], "waiting reads and drops nothing")
        try a.run()
        XCTAssertEqual(try a.cloud.readGeneration()?.ready, true)

        guard case .adopted = try b.run() else { return XCTFail("B must take the fresh copy") }
        XCTAssertEqual(b.titles, ["Good"])
        XCTAssertTrue(b.backupsOf().contains("pre-fresh-cloud"))
        try a.run()
        XCTAssertEqual(a.titles, ["Good"], "the wrong row never came back to A")
        XCTAssertEqual(try b.run(), .proceed, "taken once, then normal runs")
    }

    /// A device that took a copy from one cloud blocks its other cloud until that cloud holds the
    /// same generation: the old copy there must not come back.
    func testACloudLeftOutIsNotReadAgain() throws {
        try a.add("Good")
        try a.run()
        try b.run()
        try a.startFresh()
        try a.run()
        guard case .adopted = try b.run() else { return XCTFail("B must take the fresh copy") }

        let icloud = b.storeFor(.icloud)
        XCTAssertNotNil(icloud.requiredGeneration)
        XCTAssertEqual(try FreshStart.gate(remote: nil, store: icloud, deviceId: b.id, storeFor: b.storeFor), .leftOut)
        let current = try a.cloud.readGeneration()
        XCTAssertEqual(try FreshStart.gate(remote: current, store: icloud, deviceId: b.id, storeFor: b.storeFor), .proceed,
                       "the same generation there: it may sync again")
        XCTAssertNil(icloud.requiredGeneration)
    }

    /// A fresh start that never ends: the others wait, and a new fresh start from another device
    /// ends it. The first device then takes that copy.
    func testAStuckFreshStartIsEndedByAnotherOne() throws {
        try a.add("From A")
        try a.run()
        try b.run()
        try b.add("From B")
        try b.run()

        try a.startFresh()          // A never sends its copy
        XCTAssertEqual(try b.run(), .wait)
        try b.startFresh()
        XCTAssertEqual(try b.run(), .proceed, "its own fresh start")
        XCTAssertEqual(try b.cloud.readGeneration()?.ready, true)

        guard case .adopted = try a.run() else { return XCTFail("A must take B's copy") }
        XCTAssertEqual(a.titles, ["From A", "From B"])
        XCTAssertEqual(b.titles, ["From A", "From B"])
    }

    /// A device that never synced joins a fresh space like any space: nothing is dropped.
    func testANewDeviceJoinsAFreshSpaceNormally() throws {
        try a.add("Good")
        try a.run()
        try a.startFresh()
        try a.run()

        XCTAssertEqual(try b.run(), .proceed)
        XCTAssertEqual(b.titles, ["Good"])
        XCTAssertFalse(b.backupsOf().contains("pre-fresh-cloud"))
    }
}
