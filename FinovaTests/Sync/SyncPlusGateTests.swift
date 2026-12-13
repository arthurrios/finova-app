//
//  SyncPlusGateTests.swift
//  FinovaTests
//
//  Sync needs Nituva Plus (docs/subscription-plan.md 5f). The gate rules, and real sync runs on
//  database files with a fake cloud: a lapse keeps every row and sends nothing; a restore (first
//  download) works without Plus; Plus coming back sends what waited. Mirrors SyncPlusGateTest.kt.
//

import XCTest
@testable import Finova

final class SyncPlusGateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func policy(_ tier: PlanTier?, founder: Bool = false, syncUntil: Date? = nil) -> Bool {
        EntitlementPolicy.canSync(EntitlementPolicy.State(
            tier: tier, isFounder: founder, paywallEnabled: true, syncSpacePlusUntil: syncUntil, now: now))
    }

    // MARK: - Who may sync

    func testFreeCannotSync() {
        XCTAssertFalse(policy(.free))
        XCTAssertEqual(SyncPlusGate.mode(canSync: policy(.free), firstPullDone: true), .paused)
    }

    func testPlusFamilyAndFoundersCanSync() {
        for tier in [PlanTier.plus, .familyOwner, .familyMember] {
            XCTAssertEqual(SyncPlusGate.mode(canSync: policy(tier), firstPullDone: true), .full, "\(tier)")
        }
        XCTAssertEqual(SyncPlusGate.mode(canSync: policy(.free, founder: true), firstPullDone: true), .full)
    }

    func testAValidPlusUntilRecordCanSyncAndAnExpiredOneCannot() {
        XCTAssertEqual(SyncPlusGate.mode(canSync: policy(.free, syncUntil: now.addingTimeInterval(60)), firstPullDone: true), .full)
        XCTAssertEqual(SyncPlusGate.mode(canSync: policy(.free, syncUntil: now), firstPullDone: true), .paused)
    }

    func testRestoreIsNeverGated() {
        XCTAssertEqual(SyncPlusGate.mode(canSync: false, firstPullDone: false), .restoreOnly)
        XCTAssertEqual(SyncPlusGate.mode(canSync: true, firstPullDone: false), .full)
    }

    func testDebugTestLoginsKeepSyncingUnlessTheGateIsTurnedOn() {
        XCTAssertTrue(SyncPlusGate.allows(canSync: false, isDebugTestLogin: true, enforceInDebug: false))
        XCTAssertFalse(SyncPlusGate.allows(canSync: false, isDebugTestLogin: true, enforceInDebug: true))
        XCTAssertFalse(SyncPlusGate.allows(canSync: false, isDebugTestLogin: false, enforceInDebug: false))
        XCTAssertTrue(SyncPlusGate.allows(canSync: true, isDebugTestLogin: false, enforceInDebug: true))
    }

    func testAPausedCloudLeavesNoWorkForABackgroundRun() {
        XCTAssertFalse(SyncPlusGate.workLeft(mode: .paused, firstPullDone: true, unsentFields: 40))
        XCTAssertFalse(SyncPlusGate.workLeft(mode: .restoreOnly, firstPullDone: true, unsentFields: 40))
        XCTAssertTrue(SyncPlusGate.workLeft(mode: .restoreOnly, firstPullDone: false, unsentFields: 0))
        XCTAssertTrue(SyncPlusGate.workLeft(mode: .full, firstPullDone: true, unsentFields: 1))
    }

    func testSyncStartsAgainOnlyWhenPlusComesBack() {
        XCTAssertTrue(SyncPlusGate.resumes(before: false, after: true))
        XCTAssertFalse(SyncPlusGate.resumes(before: true, after: true))
        XCTAssertFalse(SyncPlusGate.resumes(before: true, after: false))
        XCTAssertFalse(SyncPlusGate.resumes(before: false, after: false))
    }

    // MARK: - Settings → Sync

    func testTheSyncScreenSaysWhySyncIsOff() {
        XCTAssertNil(CloudSyncPlusNotice.make(plusAllowed: true, connected: []))
        let free = CloudSyncPlusNotice.make(plusAllowed: false, connected: [])
        XCTAssertEqual(free?.kind, .needsPlus)
        XCTAssertEqual(free?.offersRestore, true, "a Free user may still download their cloud copy")
        let lapsed = CloudSyncPlusNotice.make(plusAllowed: false, connected: [.icloud])
        XCTAssertEqual(lapsed?.kind, .paused)
        XCTAssertEqual(lapsed?.offersRestore, true, "Drive is not connected yet")
        XCTAssertEqual(CloudSyncPlusNotice.make(plusAllowed: false, connected: [.icloud, .drive])?.offersRestore, false)

        var health = SyncCloudHealth()
        health.lastSync = now.addingTimeInterval(-600)
        let rows = CloudSyncSettingsViewModel.rows(connected: [.icloud], health: [.icloud: health],
                                                   driveEmail: nil, now: now, plusAllowed: false)
        XCTAssertEqual(rows[0].status, "cloudSync.status.pausedPlus".localized)
        XCTAssertTrue(rows[0].connected, "paused, not disconnected: the cloud copy stays")
    }

    // MARK: - Real runs

    private final class Device {
        let db: DBHelper
        let path: URL
        let account: String
        let clock: HybridLogicalClockGenerator

        init(id: String, account: String) {
            self.account = account
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaPlusGate-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            clock = HybridLogicalClockGenerator(device: id)
        }

        var store: DatabaseSyncStore { DatabaseSyncStore(db: db, account: account, place: .icloud, backup: { _ in true }) }

        /// One run the way SyncController runs it: the gate picks the mode.
        @discardableResult
        func sync(_ cloud: SyncCloud, canSync: Bool) throws -> SyncRunReport? {
            let store = store
            let mode = SyncPlusGate.mode(canSync: canSync, firstPullDone: store.firstPullDone)
            guard mode != .paused else { return nil }
            if let local = store.currentLocalClock() { clock.observe(local) }
            var options = SyncRunOptions()
            options.pullOnly = mode == .restoreOnly
            return try SyncSession(store: store, cloud: cloud, clock: clock).run(options)
        }

        func count() -> Int { db.queryRows("SELECT COUNT(*) AS n FROM Transactions;", []).first?["n"] as? Int ?? -1 }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var account: String!
    private var devices: [Device] = []
    private var cloud: MergingFakeCloud!

    override func setUp() {
        super.setUp()
        account = "plus_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
        cloud = MergingFakeCloud()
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

    private func add(on device: Device, title: String) throws {
        _ = try TransactionRepository(db: device.db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: title, amount: 5_000))
    }

    func testALapseKeepsEveryRowSendsNothingAndPlusBackSendsWhatWaited() throws {
        let phone = device("0000000a")
        try add(on: phone, title: "Rent")
        try add(on: phone, title: "Coffee")
        XCTAssertEqual(try phone.sync(cloud, canSync: true)?.pushedChanges, 2)
        let inCloud = cloud.rows.count

        // Plus lapses. The user keeps editing.
        try add(on: phone, title: "Lunch")
        XCTAssertNil(try phone.sync(cloud, canSync: false), "paused: no run, no call to the cloud")
        XCTAssertEqual(phone.count(), 3, "local data stays")
        XCTAssertEqual(cloud.rows.count, inCloud, "the cloud copy stays as it was: nothing sent, nothing deleted")
        XCTAssertGreaterThan(phone.store.dirtyFieldCount(), 0, "the new row waits, marked unsent")

        // Plus comes back: a normal run, pull first, then the waiting row goes.
        XCTAssertEqual(try phone.sync(cloud, canSync: true)?.pushedChanges, 1)
        XCTAssertEqual(phone.store.dirtyFieldCount(), 0)
        XCTAssertEqual(phone.count(), 3)
    }

    func testAFreeUserOnANewPhoneRestoresTheCloudCopyAndSendsNothing() throws {
        let old = device("0000000a")
        for title in ["Rent", "Coffee", "Lunch"] { try add(on: old, title: title) }
        try old.sync(cloud, canSync: true)
        let inCloud = cloud.rows

        let fresh = device("0000000b")
        try add(on: fresh, title: "Typed before the restore")
        try fresh.store.setJoinChoice(.addMine)
        let report = try XCTUnwrap(try fresh.sync(cloud, canSync: false), "restore runs without Plus")
        XCTAssertEqual(report.pulledChanges, 3)
        XCTAssertEqual(report.pushedChanges, 0, "nothing is sent without Plus")
        XCTAssertTrue(fresh.store.firstPullDone)
        XCTAssertEqual(fresh.count(), 4, "the cloud copy is here, and the phone's own row stays")
        XCTAssertEqual(cloud.rows.count, inCloud.count, "the cloud is not touched")

        // After the restore, the phone is paused like any Free device.
        XCTAssertNil(try fresh.sync(cloud, canSync: false))
    }

    // MARK: - "Plus until" record on Drive (SyncPlusRecord)

    private func plusFiles(_ folder: FakeDriveFolder) -> [DriveFile] {
        folder.files.filter { $0.appProperties?["kind"] == "plus" }
    }

    private func drive(_ folder: FakeDriveFolder, _ device: String) -> DriveSyncCloud {
        DriveSyncCloud(api: folder, space: account, device: device)
    }

    func testAPhoneWithPlusWritesTheRecord() throws {
        let folder = FakeDriveFolder()
        let end = now.addingTimeInterval(30 * 24 * 3600)
        XCTAssertEqual(try drive(folder, "iphone").refreshPlusRecord(wanted: end), end)
        let files = plusFiles(folder)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.appProperties?["device"], "iphone")
        XCTAssertEqual(SyncPlusRecord.decode(files.first?.appProperties?["until"]), end)

        // Lifetime and Founders: a clear "no end".
        let founder = FakeDriveFolder()
        XCTAssertEqual(try drive(founder, "iphone").refreshPlusRecord(wanted: SyncPlusRecord.noEnd), SyncPlusRecord.noEnd)
        XCTAssertEqual(plusFiles(founder).first?.appProperties?["until"], "never")
    }

    func testTheRecordIsWrittenAgainOnlyWhenItChanges() throws {
        let folder = FakeDriveFolder()
        let cloud = drive(folder, "android")
        let end = now.addingTimeInterval(3 * 24 * 3600)
        _ = try cloud.refreshPlusRecord(wanted: end)
        let first = try XCTUnwrap(plusFiles(folder).first?.id)
        _ = try cloud.refreshPlusRecord(wanted: end)
        _ = try cloud.refreshPlusRecord(wanted: end.addingTimeInterval(3600))
        XCTAssertEqual(plusFiles(folder).map(\.id), [first], "same value (or Play's horizon moved an hour): not written")
        _ = try cloud.refreshPlusRecord(wanted: end.addingTimeInterval(2 * 24 * 3600))
        XCTAssertEqual(plusFiles(folder).count, 1, "renewed: one file, the old one replaced")
        XCTAssertNotEqual(plusFiles(folder).first?.id, first)
        XCTAssertFalse(SyncPlusRecord.needsWrite(own: SyncPlusRecord.noEnd, wanted: SyncPlusRecord.noEnd))
        XCTAssertTrue(SyncPlusRecord.needsWrite(own: end, wanted: SyncPlusRecord.noEnd), "lifetime bought")
    }

    func testAnotherDevicesRecordUnlocksSyncAndAnExpiredOneDoesNot() throws {
        let folder = FakeDriveFolder()
        _ = try drive(folder, "iphone").refreshPlusRecord(wanted: now.addingTimeInterval(24 * 3600))
        let seen = try drive(folder, "android").refreshPlusRecord(wanted: nil)
        XCTAssertTrue(policy(.free, syncUntil: seen), "a Free phone syncs on the other device's Plus")
        XCTAssertTrue(plusFiles(folder).allSatisfy { $0.appProperties?["device"] == "iphone" }, "a Free phone writes nothing")

        let old = FakeDriveFolder()
        _ = try drive(old, "iphone").refreshPlusRecord(wanted: now.addingTimeInterval(-60))
        XCTAssertFalse(policy(.free, syncUntil: try drive(old, "android").refreshPlusRecord(wanted: nil)))
    }

    func testALapseKeepsTheRecordAndItIsNeverData() throws {
        let folder = FakeDriveFolder()
        let iphone = device("0000000a")
        let iphoneDrive = drive(folder, iphone.db.syncDeviceId)
        try add(on: iphone, title: "Rent")
        _ = try iphoneDrive.refreshPlusRecord(wanted: now.addingTimeInterval(24 * 3600))
        try iphone.sync(iphoneDrive, canSync: true)

        // Plus lapses: nothing to write, nothing deleted. The date runs out on its own.
        _ = try iphoneDrive.refreshPlusRecord(wanted: nil)
        XCTAssertEqual(plusFiles(folder).count, 1)

        // The record never reaches a database: a new device pulls the one transaction only.
        let fresh = device("0000000b")
        let report = try XCTUnwrap(try fresh.sync(drive(folder, fresh.db.syncDeviceId), canSync: false))
        XCTAssertEqual(fresh.count(), 1)
        XCTAssertEqual(report.pushedChanges, 0)
        XCTAssertEqual(plusFiles(folder).count, 1, "sync never deletes the record")
    }

    /// A new Android phone, Free, joins an iPhone's Drive space: the first (free) download reads the
    /// iPhone's record, so the next run is a full sync without any purchase.
    func testTheFirstDownloadReadsTheRecordSoANewPhoneSyncs() throws {
        let folder = FakeDriveFolder()
        let iphone = device("0000000a")
        let iphoneDrive = drive(folder, iphone.db.syncDeviceId)
        try add(on: iphone, title: "Rent")
        _ = try iphoneDrive.refreshPlusRecord(wanted: now.addingTimeInterval(30 * 24 * 3600))
        try iphone.sync(iphoneDrive, canSync: true)

        let android = device("0000000b")
        let androidDrive = drive(folder, android.db.syncDeviceId)
        try add(on: android, title: "Typed on Android")
        try android.store.setJoinChoice(.addMine)
        // The controller's order: the record first, then the run. Free, first download not done.
        XCTAssertEqual(SyncPlusGate.mode(canSync: policy(.free), firstPullDone: android.store.firstPullDone), .restoreOnly)
        let seen = try androidDrive.refreshPlusRecord(wanted: nil)
        let canSync = policy(.free, syncUntil: seen)
        XCTAssertTrue(canSync)
        let report = try XCTUnwrap(try android.sync(androidDrive, canSync: canSync))
        XCTAssertEqual(report.pulledChanges, 1)
        XCTAssertGreaterThan(report.pushedChanges, 0, "a full sync: Android's own row goes up")
    }
}
