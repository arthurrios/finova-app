//
//  TwoCloudSyncTests.swift
//  FinovaTests
//
//  Both-at-once sync (Arthur, 2026-12-11): a device syncs with iCloud AND Google Drive. Real database
//  files, two fake clouds that merge by clock (`MergingFakeCloud`), no network.
//
//  - A change counts as sent only for the cloud that took it (`SyncSent`).
//  - What comes in from one cloud goes out to the other, so the clouds converge.
//  - One uuid is one row; per field, the newest clock wins.
//  - A failing cloud does not stop the other; it catches up later.
//  - Inbound pages are written in short transactions: a UI write never waits long.
//

import CloudKit
import XCTest
@testable import Finova

/// A cloud that fails every call while `failing` is set, like iCloud answering "slow down".
final class FailingCloud: SyncCloud {
    let inner: MergingFakeCloud
    var failing: Error?
    init(inner: MergingFakeCloud) { self.inner = inner }
    func accountMarker() throws -> String? {
        if let failing { throw failing }
        return try inner.accountMarker()
    }
    func claim(account: String) throws { try inner.claim(account: account) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        if let failing { throw failing }
        return try inner.pull(after: token, limit: limit)
    }
    func push(_ changes: [SyncChange], from device: String) throws {
        if let failing { throw failing }
        try inner.push(changes, from: device)
    }
}

final class TwoCloudSyncTests: XCTestCase {
    private final class Device {
        let db: DBHelper
        let path: URL
        let id: String
        let account: String
        let clock: HybridLogicalClockGenerator

        init(id: String, account: String) {
            self.id = id
            self.account = account
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaTwoCloud-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            clock = HybridLogicalClockGenerator(device: id)
        }

        func store(_ place: SyncPlace) -> DatabaseSyncStore {
            DatabaseSyncStore(db: db, account: account, place: place, backup: { _ in true })
        }

        @discardableResult
        func sync(_ place: SyncPlace, _ cloud: SyncCloud) throws -> SyncRunReport {
            let store = store(place)
            if let local = store.currentLocalClock() { clock.observe(local) }
            return try SyncSession(store: store, cloud: cloud, clock: clock).run()
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }

        func unsent(_ place: SyncPlace) -> Int { store(place).dirtyFieldCount() }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var account: String!
    private var devices: [Device] = []
    private var icloud: MergingFakeCloud!
    private var drive: MergingFakeCloud!

    override func setUp() {
        super.setUp()
        account = "sync_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
        icloud = MergingFakeCloud()
        drive = MergingFakeCloud()
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        devices.forEach { $0.remove() }
        devices = []
        super.tearDown()
    }

    private func device(_ id: String) -> Device {
        let made = Device(id: id, account: account)
        devices.append(made)
        return made
    }

    private func add(on device: Device, title: String, amount: Int = 5_000) throws -> String {
        let id = try TransactionRepository(db: device.db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: title, amount: amount))
        return device.scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
    }

    private func value(_ device: Device, _ column: String, _ uuid: String) -> Any? {
        device.scalar("SELECT \(column) FROM Transactions WHERE uuid = ?;", [uuid])
    }

    private func setAmount(_ device: Device, _ uuid: String, _ amount: Int) {
        XCTAssertTrue(device.db.runStatement("UPDATE Transactions SET amount = ? WHERE uuid = ?;", [amount, uuid]))
    }

    // MARK: - Step 1: sent per cloud

    func testAChangeIsSentOnlyForTheCloudThatTookIt() throws {
        let phone = device("0000000a")
        _ = try add(on: phone, title: "Coffee")

        XCTAssertEqual(try phone.sync(.icloud, icloud).pushedChanges, 1)
        XCTAssertEqual(phone.unsent(.icloud), 0, "iCloud has it")
        XCTAssertGreaterThan(phone.unsent(.drive), 0, "Drive does not have it yet")
        XCTAssertEqual(phone.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1;") as? Int, 0,
                       "`dirty` keeps its old meaning: some cloud has it (statement repairs rely on it)")

        XCTAssertEqual(try phone.sync(.drive, drive).pushedChanges, 1)
        XCTAssertEqual(phone.unsent(.drive), 0)
        XCTAssertEqual(try phone.sync(.icloud, icloud).pushedChanges, 0, "nothing goes to iCloud twice")
    }

    func testAnEditAfterBothSentIsUnsentForBoth() throws {
        let phone = device("0000000a")
        let uuid = try add(on: phone, title: "Coffee")
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)

        setAmount(phone, uuid, 7_000)
        XCTAssertGreaterThan(phone.unsent(.icloud), 0)
        XCTAssertGreaterThan(phone.unsent(.drive), 0)
    }

    func testMigrationKeepsTheOldCloudsMarksAndPosition() throws {
        let phone = device("0000000a")
        let uuid = try add(on: phone, title: "Coffee")
        _ = phone.store(.drive)   // the sync tables exist, as on a device that synced before
        // A device from before both-at-once sync: Drive took every field, read up to "7".
        let db = phone.db
        db.runStatement("UPDATE SyncFieldState SET dirty = 0;", [])
        db.runStatement("DELETE FROM SyncSent;", [])
        db.runStatement("DELETE FROM SyncState WHERE key LIKE 'sync_%';", [])
        db.runStatement("INSERT INTO SyncState (key, value) VALUES (?, '7');", ["sync_pull_token:\(account!)"])
        db.runStatement("INSERT INTO SyncState (key, value) VALUES (?, '1');", ["sync_first_pull_done:\(account!)"])

        DatabaseSyncStore.migrateToPerPlace(db: db, legacyPlace: .drive)

        XCTAssertEqual(phone.store(.drive).pullToken, "7")
        XCTAssertTrue(phone.store(.drive).firstPullDone)
        XCTAssertEqual(phone.unsent(.drive), 0, "nothing is sent to Drive again")
        XCTAssertNil(phone.store(.icloud).pullToken)
        XCTAssertFalse(phone.store(.icloud).firstPullDone, "iCloud is read in full before anything goes there")
        XCTAssertTrue(phone.store(.icloud).anyPlacePulled, "the device still has its whole ledger")
        XCTAssertGreaterThan(phone.unsent(.icloud), 0, "iCloud gets everything once it is connected")
        XCTAssertNil(phone.scalar("SELECT value FROM SyncState WHERE key = ?;", ["sync_pull_token:\(account!)"]))

        // Runs once: a second call changes nothing.
        DatabaseSyncStore.migrateToPerPlace(db: db, legacyPlace: .icloud)
        XCTAssertEqual(phone.store(.drive).pullToken, "7")
        XCTAssertNil(phone.store(.icloud).pullToken)
        XCTAssertEqual(value(phone, "title", uuid) as? String, "Coffee")
    }

    // MARK: - Step 2: pull from both and merge

    func testWhatComesFromOneCloudGoesToTheOther() throws {
        let mac = device("0000000b")      // iCloud only
        let phone = device("0000000a")    // both
        let android = device("0000000c")  // Drive only
        let uuid = try add(on: mac, title: "Rent", amount: 150_000)
        try mac.sync(.icloud, icloud)

        try phone.sync(.icloud, icloud)
        XCTAssertEqual(phone.unsent(.icloud), 0, "not sent back to iCloud")
        XCTAssertGreaterThan(phone.unsent(.drive), 0, "waiting for Drive")
        XCTAssertEqual(try phone.sync(.drive, drive).pushedChanges, 1)

        try android.sync(.drive, drive)
        XCTAssertEqual(value(android, "title", uuid) as? String, "Rent")
        XCTAssertEqual(value(android, "amount", uuid) as? Int, 150_000)

        // And back: an Android edit reaches the Mac through the phone.
        setAmount(android, uuid, 160_000)
        try android.sync(.drive, drive)
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)
        try phone.sync(.icloud, icloud)
        try mac.sync(.icloud, icloud)
        XCTAssertEqual(value(mac, "amount", uuid) as? Int, 160_000)
    }

    func testTheSameChangeFromBothCloudsIsNotSentBackOrDoubled() throws {
        let tablet = device("0000000b")   // both: puts the row in both clouds
        let phone = device("0000000a")    // both
        let uuid = try add(on: tablet, title: "Gym")
        try tablet.sync(.icloud, icloud)
        try tablet.sync(.drive, drive)

        try phone.sync(.icloud, icloud)
        let report = try phone.sync(.drive, drive)
        XCTAssertEqual(report.pushedChanges, 0, "Drive already holds it: nothing is sent")
        XCTAssertEqual(phone.unsent(.drive), 0)
        XCTAssertEqual(phone.scalar("SELECT COUNT(*) FROM Transactions WHERE uuid = ?;", [uuid]) as? Int, 1,
                       "one uuid is one row")
    }

    func testTheNewestFieldWinsAcrossClouds() throws {
        let mac = device("0000000b")      // iCloud
        let android = device("0000000c")  // Drive
        let phone = device("0000000a")    // both
        let uuid = try add(on: mac, title: "Market")
        try mac.sync(.icloud, icloud)
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)
        try android.sync(.drive, drive)

        // Both edit the same field; Android's edit is later.
        setAmount(mac, uuid, 1_111)
        Thread.sleep(forTimeInterval: 0.01)
        setAmount(android, uuid, 2_222)
        // Android also changes another field: per-field merge keeps both changes.
        XCTAssertTrue(android.db.runStatement("UPDATE Transactions SET title = 'Market (Android)' WHERE uuid = ?;", [uuid]))
        try mac.sync(.icloud, icloud)
        try android.sync(.drive, drive)

        for _ in 0..<2 {
            try phone.sync(.icloud, icloud)
            try phone.sync(.drive, drive)
        }
        try mac.sync(.icloud, icloud)
        try android.sync(.drive, drive)

        for device in [phone, mac, android] {
            XCTAssertEqual(value(device, "amount", uuid) as? Int, 2_222, "device \(device.id)")
            XCTAssertEqual(value(device, "title", uuid) as? String, "Market (Android)", "device \(device.id)")
        }
        XCTAssertEqual(try phone.sync(.icloud, icloud).pushedChanges, 0, "settled")
        XCTAssertEqual(try phone.sync(.drive, drive).pushedChanges, 0, "settled")
    }

    func testANewDeviceRestoresFromTheCloudItConnectsTo() throws {
        let phone = device("0000000a")
        let uuids = try (1...5).map { try add(on: phone, title: "Row \($0)") }
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)

        let fresh = device("0000000d")
        XCTAssertFalse(fresh.store(.drive).anyPlacePulled)
        try fresh.sync(.drive, drive)
        XCTAssertTrue(fresh.store(.drive).anyPlacePulled)
        XCTAssertFalse(fresh.store(.icloud).firstPullDone, "iCloud is not read yet")
        for uuid in uuids { XCTAssertNotNil(value(fresh, "title", uuid)) }
    }

    func testDisconnectingACloudForgetsOnlyThatCloud() throws {
        let phone = device("0000000a")
        _ = try add(on: phone, title: "Coffee")
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)

        try phone.store(.drive).forgetPlace()
        XCTAssertFalse(phone.store(.drive).firstPullDone)
        XCTAssertNil(phone.store(.drive).pullToken)
        XCTAssertGreaterThan(phone.unsent(.drive), 0, "a later connect sends what Drive lacks")
        XCTAssertTrue(phone.store(.icloud).firstPullDone)
        XCTAssertEqual(phone.unsent(.icloud), 0, "iCloud keeps its marks")
        XCTAssertEqual(phone.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1;") as? Int, 0,
                       "iCloud still has it, so it is not 'held by no cloud'")
        XCTAssertEqual(try phone.sync(.drive, drive).pushedChanges, 0,
                       "Drive's copy is read back first: it already holds the row")
    }

    func testAResetCloudGetsEverythingAgainAndTheOtherKeepsItsMarks() throws {
        let phone = device("0000000a")
        _ = try add(on: phone, title: "Coffee")
        try phone.sync(.icloud, icloud)
        try phone.sync(.drive, drive)

        try phone.store(.icloud).markAllForResend()
        XCTAssertGreaterThan(phone.unsent(.icloud), 0)
        XCTAssertEqual(phone.unsent(.drive), 0)

        // One cloud only: the reset makes the rows "held by no cloud" again, as before.
        let solo = device("0000000e")
        _ = try add(on: solo, title: "Tea")
        try solo.sync(.icloud, icloud)
        try solo.store(.icloud).markAllForResend()
        XCTAssertGreaterThan(solo.unsent(.icloud), 0)
        XCTAssertGreaterThan(solo.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1;") as? Int ?? 0, 0)
    }

    // MARK: - Step 3: one cloud fails, the other goes on

    func testDriveStillSyncsWhileICloudFailsAndICloudCatchesUpLater() throws {
        let phone = device("0000000a")
        let android = device("0000000c")
        let mac = device("0000000b")
        let flaky = FailingCloud(inner: icloud)
        let first = try add(on: phone, title: "Before")
        try phone.sync(.icloud, flaky)
        try phone.sync(.drive, drive)

        // iCloud starts refusing ("slow down"). The phone runs both, like SyncController does.
        flaky.failing = SyncCloudError.rateLimited(retryAfter: 120)
        let second = try add(on: phone, title: "During")
        var problems: [SyncPlace: SyncCloudProblem] = [:]
        for (place, cloud) in [(SyncPlace.icloud, flaky as SyncCloud), (.drive, drive as SyncCloud)] {
            do { try phone.sync(place, cloud) } catch { problems[place] = SyncCloudProblem.classify(error) }
        }
        XCTAssertEqual(problems[.icloud], .rateLimited(retryAfter: 120))
        XCTAssertNil(problems[.drive])
        try android.sync(.drive, drive)
        XCTAssertEqual(value(android, "title", second) as? String, "During", "Drive kept syncing")
        XCTAssertGreaterThan(phone.unsent(.icloud), 0, "iCloud's part waits")

        // iCloud works again: it catches up, and the Mac gets the row.
        flaky.failing = nil
        XCTAssertEqual(try phone.sync(.icloud, flaky).pushedChanges, 1)
        XCTAssertEqual(phone.unsent(.icloud), 0)
        try mac.sync(.icloud, icloud)
        XCTAssertEqual(value(mac, "title", first) as? String, "Before")
        XCTAssertEqual(value(mac, "title", second) as? String, "During")
    }

    func testAPullThatFailsMidwayKeepsThePositionOfTheLastSavedPage() throws {
        let mac = device("0000000b")
        for index in 1...30 { _ = try add(on: mac, title: "Row \(index)") }
        try mac.sync(.icloud, icloud)
        let phone = device("0000000a")
        let store = phone.store(.icloud)
        let session = SyncSession(store: store, cloud: icloud, clock: phone.clock, pageSize: 10)
        var options = SyncRunOptions()
        options.stopAfterPages = 1
        XCTAssertEqual(try session.run(options).status, .interrupted)
        XCTAssertEqual(phone.store(.icloud).pullToken, "10")
        XCTAssertNil(phone.store(.drive).pullToken, "the other cloud's position is its own")
    }

    // MARK: - Step 3: short write batches

    /// While a big download is written, a UI write on another thread must not wait behind it.
    func testABigDownloadNeverHoldsTheDatabaseLong() throws {
        let mac = device("0000000b")
        try mac.db.inTransaction {
            for index in 1...1_500 { _ = try self.add(on: mac, title: "Row \(index)", amount: index) }
        }
        try mac.sync(.icloud, icloud)

        func download(batch: Int) throws -> (hold: TimeInterval, uiWait: TimeInterval) {
            let phone = device(String(format: "%08x", Int.random(in: 0x1000_0000...0x7fff_ffff)))
            let store = phone.store(.icloud)
            store.writeBatchSize = batch
            let session = SyncSession(store: store, cloud: icloud, clock: phone.clock, pageSize: 1_500)
            // A UI write every few ms, on its own thread, timed from asking to getting the database.
            let lock = NSLock()
            var longestWait: TimeInterval = 0
            var running = true
            let ui = Thread {
                while lock.withLock({ running }) {
                    let asked = Date()
                    try? phone.db.inTransaction {
                        let waited = Date().timeIntervalSince(asked)
                        lock.withLock { longestWait = max(longestWait, waited) }
                        phone.db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES ('ui-probe', ?);",
                                              ["\(asked.timeIntervalSince1970)"])
                    }
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
            ui.start()
            defer { lock.withLock { running = false } }
            XCTAssertEqual(try session.run().pulledChanges, 1_500)
            lock.withLock { running = false }
            Thread.sleep(forTimeInterval: 0.02)
            return (store.longestWriteHold, lock.withLock { longestWait })
        }

        let short = try download(batch: 50)
        let long = try download(batch: 10_000)
        print("[TwoCloud] write hold: batches of 50 → \(Int(short.hold * 1000)) ms (UI waited \(Int(short.uiWait * 1000)) ms); "
              + "one transaction → \(Int(long.hold * 1000)) ms (UI waited \(Int(long.uiWait * 1000)) ms)")
        XCTAssertLessThan(short.hold, long.hold, "short batches hold the database for less time")
        // Relative, not a fixed time: on a busy machine every step is slower, but a UI write must
        // still get in between batches instead of waiting for the whole download.
        XCTAssertLessThan(short.uiWait, long.uiWait / 2, "a UI write waits about one batch, not the whole download")
        // Loose ceiling: a batch plus the send check after the pull (dirtyChanges, ~0.4 s on a busy
        // machine). A stall of the whole download (5 s here) still fails.
        XCTAssertLessThan(short.uiWait, 1.0, "a UI write never waits a whole second")
    }

    // MARK: - Step 3 and 4: problems, retry times, toasts

    func testCloudErrorsAreSortedIntoProblems() {
        XCTAssertEqual(SyncCloudProblem.classify(CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 90.0])),
                       .rateLimited(retryAfter: 90))
        XCTAssertEqual(SyncCloudProblem.classify(CKError(.quotaExceeded)), .storageFull)
        XCTAssertEqual(SyncCloudProblem.classify(CKError(.notAuthenticated)), .signedOut)
        XCTAssertEqual(SyncCloudProblem.classify(CKError(.networkUnavailable)), .offline)
        XCTAssertEqual(SyncCloudProblem.classify(SyncCloudError.rateLimited(retryAfter: 40)), .rateLimited(retryAfter: 40))
        XCTAssertEqual(SyncCloudProblem.classify(SyncCloudError.storageFull), .storageFull)
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.http(429, "")), .rateLimited(retryAfter: 60))
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.http(503, "")), .rateLimited(retryAfter: 60))
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.http(403, "{\"reason\":\"userRateLimitExceeded\"}")),
                       .rateLimited(retryAfter: 60))
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.http(403, "{\"reason\":\"storageQuotaExceeded\"}")), .storageFull)
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.http(401, "")), .signedOut)
        XCTAssertEqual(SyncCloudProblem.classify(DriveSyncError.notConnected), .signedOut)
        XCTAssertEqual(SyncCloudProblem.classify(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(SyncCloudProblem.classify(NSError(domain: "com.google.GIDSignIn", code: -4)), .signedOut)
    }

    func testAFailedCloudWaitsAndToastsOnlyOnANewProblem() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var health = SyncCloudHealth()
        XCTAssertTrue(health.failed(.rateLimited(retryAfter: 300), at: now, userStarted: false), "first time: toast")
        XCTAssertTrue(health.isWaiting(now: now.addingTimeInterval(299)))
        XCTAssertFalse(health.isWaiting(now: now.addingTimeInterval(301)))
        XCTAssertFalse(health.failed(.rateLimited(retryAfter: 300), at: now, userStarted: false),
                       "the 30 s check does not repeat the same toast")
        XCTAssertTrue(health.failed(.rateLimited(retryAfter: 300), at: now, userStarted: true), "Sync now always tells")
        XCTAssertTrue(health.failed(.offline, at: now, userStarted: false), "a new problem: toast")
        health.succeeded(at: now)
        XCTAssertNil(health.problem)
        XCTAssertFalse(health.isWaiting(now: now))
        XCTAssertEqual(health.lastSync, now)

        // Other errors back off: 1, 2, 4 … minutes, at most 30.
        var other = SyncCloudHealth()
        for _ in 0..<10 { other.failed(.other("x"), at: now, userStarted: false) }
        XCTAssertEqual(other.retryAt, now.addingTimeInterval(30 * 60))
    }

    func testToastTextsNameTheCloud() {
        let rate = SyncCloudProblem.rateLimited(retryAfter: 150).message(place: .icloud)
        XCTAssertTrue(rate.contains("iCloud"), rate)
        XCTAssertTrue(rate.contains("3"), "150 s is shown as 3 min: \(rate)")
        XCTAssertTrue(SyncCloudProblem.storageFull.message(place: .drive).contains("Google Drive"))
        XCTAssertTrue(SyncCloudProblem.offline.message(place: .drive).contains("Google Drive"))
        XCTAssertNotEqual(SyncCloudProblem.signedOut.message(place: .icloud),
                          SyncCloudProblem.signedOut.message(place: .drive))
        for problem in [SyncCloudProblem.rateLimited(retryAfter: 60), .signedOut, .storageFull, .offline, .other("x")] {
            for place in SyncPlace.allCases {
                XCTAssertFalse(problem.message(place: place).hasPrefix("sync.toast"), "missing text for \(problem)")
            }
        }
    }

    // MARK: - Step 5: Settings → Sync rows

    func testSettingsRowsShowEachCloud() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        var icloudHealth = SyncCloudHealth()
        icloudHealth.failed(.rateLimited(retryAfter: 120), at: now, userStarted: false)
        var driveHealth = SyncCloudHealth()
        driveHealth.succeeded(at: now.addingTimeInterval(-300))
        let rows = CloudSyncSettingsViewModel.rows(
            connected: [.icloud, .drive], health: [.icloud: icloudHealth, .drive: driveHealth],
            driveEmail: "sync-test@example.com", now: now)
        XCTAssertEqual(rows.map(\.place), [.icloud, .drive])
        XCTAssertTrue(rows[0].isProblem)
        XCTAssertTrue(rows[0].status.contains("iCloud"))
        XCTAssertFalse(rows[1].isProblem)
        XCTAssertTrue(rows[1].status.hasPrefix("sync-test@example.com"), "shows which Google account Drive uses")
        XCTAssertEqual(rows[1].actionTitle, "cloudSync.disconnect".localized)

        let off = CloudSyncSettingsViewModel.rows(connected: [], health: [:], driveEmail: nil, now: now)
        XCTAssertTrue(off.allSatisfy { !$0.connected && $0.actionTitle == "cloudSync.connect".localized })
    }

    func testASendErrorNamesTheRowsWhoseSavedCopyIsStale() {
        let zone = CKRecordZone.ID(zoneName: "FinovaSync-test", ownerName: CKCurrentUserDefaultName)
        let gone = CKRecord.ID(recordName: "transactions|T-1", zoneID: zone)
        let other = CKRecord.ID(recordName: "transactions|T-2", zoneID: zone)
        let error = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [
            gone: CKError(.unknownItem), other: CKError(.batchRequestFailed),
        ]])
        XCTAssertEqual(CloudKitSyncCloud.staleRecordIDs(error), [gone])
        XCTAssertTrue(CloudKitSyncCloud.sendRetryCodes.contains(.unknownItem))
        // TestFlight 2.0 (44): a conflict that arrives as a thrown error keeps the server's copy.
        let server = CKRecord(recordType: "SyncRow", recordID: other)
        let thrown = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        XCTAssertEqual(CloudKitSyncCloud.conflictRecords(thrown).map(\.recordID), [other])
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [
            other: CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server]),
            gone: CKError(.batchRequestFailed),
        ]])
        XCTAssertEqual(CloudKitSyncCloud.conflictRecords(partial).map(\.recordID), [other])
        XCTAssertTrue(CloudKitSyncCloud.sendRetryCodes.contains(.serverRecordChanged))
        let onlyConflicts = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [other: CKError(.serverRecordChanged)]])
        XCTAssertEqual(CloudKitSyncCloud.staleRecordIDs(onlyConflicts), [], "named rows, none stale: the error is thrown, no copy is dropped")
        XCTAssertEqual(CloudKitSyncCloud.staleRecordIDs(CKError(.unknownItem)), [], "no list: the caller drops every row's copy")
        XCTAssertTrue(SyncCloudProblem.classify(CKError(.unknownItem)) == .other("iCloud " + CloudKitSyncCloud.describe(CKError(.unknownItem))))
    }

    func testAFailedCloudShowsApplesOwnWordsUnderThePlainLine() {
        let now = Date()
        var health = SyncCloudHealth()
        let detail = CloudKitSyncError.sendFailed(["unknownItem 11: Record not found [transactions|T-1]"]).description
        _ = health.failed(SyncCloudProblem.classify(CloudKitSyncError.sendFailed(["unknownItem 11: Record not found [transactions|T-1]"])),
                          at: now, userStarted: true)
        let rows = CloudSyncSettingsViewModel.rows(connected: [.icloud], health: [.icloud: health], driveEmail: nil, now: now)
        XCTAssertTrue(rows[0].isProblem)
        XCTAssertTrue(rows[0].status.hasPrefix(String(format: "sync.toast.failed".localized, "iCloud")))
        XCTAssertTrue(rows[0].status.contains("unknownItem 11"), rows[0].status)
        XCTAssertTrue(detail.contains("1 rows"), detail)
        XCTAssertEqual(CloudKitSyncCloud.describe(CKError(.unknownItem)).prefix(15), "unknownItem 11:")
    }

    func testSettingsRowsShowEachCloudsOwnProgressDuringAPass() {
        let now = Date()
        var icloudHealth = SyncCloudHealth()
        icloudHealth.succeeded(at: now)
        var driveHealth = SyncCloudHealth()
        driveHealth.running = true
        var board = SyncActivityBoard()
        board.plan(["iCloud", "Google Drive"])
        board.record(SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: true, phase: .done))
        board.record(SyncActivityState(place: "Google Drive", kind: .catchUp, userStarted: true,
                                       phase: .sending(sent: 400, total: 1_240)))
        let rows = CloudSyncSettingsViewModel.rows(
            connected: [.icloud, .drive], health: [.icloud: icloudHealth, .drive: driveHealth],
            board: board, driveEmail: nil, now: now)
        XCTAssertEqual(rows[0].status, String(format: "cloudSync.status.synced".localized,
                                              CloudSyncSettingsViewModel.relative(now, now: now)),
                       "iCloud ended: its last sync time, no bar")
        XCTAssertNil(rows[0].progress)
        XCTAssertFalse(rows[0].isRunning)
        XCTAssertEqual(rows[1].status, String(format: "cloudSync.progress.sending".localized,
                                              400.formatted(), 1_240.formatted()))
        XCTAssertEqual(rows[1].progress ?? 0, 400.0 / 1_240.0, accuracy: 0.0001)
        XCTAssertTrue(rows[1].isRunning)

        // Before Drive's turn: iCloud runs, Drive waits in the same pass.
        var early = SyncActivityBoard()
        early.plan(["iCloud", "Google Drive"])
        early.record(SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: true,
                                       phase: .downloading(received: 75)))
        let waiting = CloudSyncSettingsViewModel.rows(
            connected: [.icloud, .drive], health: [:], board: early, driveEmail: nil, now: now)
        XCTAssertEqual(waiting[0].status, String(format: "cloudSync.progress.receiving".localized, 75.formatted()))
        XCTAssertNil(waiting[0].progress, "no total yet: the count only")
        XCTAssertEqual(waiting[1].status, "cloudSync.status.queued".localized)
        XCTAssertTrue(waiting[1].isRunning)

        // A second cloud's first read on a device that has the data: "Checking…", with its bar.
        var check = SyncActivityBoard()
        check.plan(["iCloud", "Google Drive"])
        check.record(SyncActivityState(place: "iCloud", kind: .first, userStarted: true, phase: .done))
        check.record(SyncActivityState(place: "Google Drive", kind: .check, userStarted: true,
                                       phase: .saving(saved: 685, total: 2_739)))
        let checking = CloudSyncSettingsViewModel.rows(
            connected: [.icloud, .drive], health: [:], board: check, driveEmail: nil, now: now)
        XCTAssertEqual(checking[1].status, "cloudSync.progress.checking".localized, "no 'Baixando 2.739'")
        XCTAssertEqual(checking[1].progress ?? 0, 685.0 / 2_739.0, accuracy: 0.0001)

        // After the pass the rows go back to the clouds' own state.
        early.finishPlan()
        let after = CloudSyncSettingsViewModel.rows(
            connected: [.icloud, .drive], health: [:], board: early, driveEmail: nil, now: now)
        XCTAssertEqual(after[1].status, "cloudSync.status.waiting".localized)
    }

    func testSyncNowAndConnectGoThroughTheService() {
        final class FakeService: CloudSyncService {
            var connectedPlaces: [SyncPlace] = []
            var cloudHealth: [SyncPlace: SyncCloudHealth] = [:]
            var driveAccountEmail: String?
            var activityBoard = SyncActivityBoard()
            var calls: [String] = []
            func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {
                calls.append("connect \(place.rawValue)")
                connectedPlaces.append(place)
                done(true, "idle")
            }
            func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {
                calls.append("disconnect \(place.rawValue)")
                connectedPlaces.removeAll { $0 == place }
                done(true, "")
            }
            func syncNow(done: @escaping (Bool, String) -> Void) { calls.append("sync now"); done(true, "idle") }
        }
        final class Spy: CloudSyncSettingsViewModelDelegate {
            var last: (rows: [CloudSyncRow], canSyncNow: Bool, syncing: Bool)?
            func didUpdate(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool) { last = (rows, canSyncNow, isSyncing) }
            func didFail(_ message: String) {}
        }
        let service = FakeService()
        let spy = Spy()
        let model = CloudSyncSettingsViewModel(service: service)
        model.delegate = spy
        model.load()
        XCTAssertEqual(spy.last?.canSyncNow, false, "nothing to sync with yet")
        model.connect(.icloud)
        XCTAssertEqual(spy.last?.rows.first?.connected, true)
        XCTAssertEqual(spy.last?.canSyncNow, true)
        model.syncNow()
        model.disconnect(.icloud)
        XCTAssertEqual(service.calls, ["connect icloud", "sync now", "disconnect icloud"])
        XCTAssertEqual(spy.last?.canSyncNow, false)
    }
}

