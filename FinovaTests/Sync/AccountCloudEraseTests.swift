//
//  AccountCloudEraseTests.swift
//  FinovaTests
//
//  Deleting the Nituva account deletes its sync copy: only this login's own space, never another
//  login's or a group's, and a failure is reported, never hidden. Fakes only, no real accounts.
//

import CloudKit
import XCTest
@testable import Finova

/// A fake iCloud zone for one login.
private final class FakeZoneEraser: CloudSpaceEraser {
    let place = SyncPlace.icloud
    var reachable = true
    var owner: String?
    var zoneExists = true
    var eraseError: Error?
    var eraseCalls = 0
    var marker = false
    var markerError: Error?
    var identity: String? = "icloud-user-1"

    func isReachable() throws -> Bool { reachable }
    func cloudIdentity() throws -> String? { identity }
    func writeDeletedMarker() throws {
        if let markerError { throw markerError }
        marker = true
    }
    func hasDeletedMarker() throws -> Bool { marker }
    func ownerMarker() throws -> String? { zoneExists ? owner : nil }
    func eraseSpace() throws {
        eraseCalls += 1
        if let eraseError { throw eraseError }
        zoneExists = false
    }
    func spaceIsGone() throws -> Bool { !zoneExists }
}

/// Fails the first `failures` deletes, like a dropped connection.
private final class FlakyDriveFolder: DriveAPI {
    let inner = FakeDriveFolder()
    var failures = 0
    func list(properties: [String: String]) throws -> [DriveFile] { try inner.list(properties: properties) }
    func download(id: String) throws -> Data { try inner.download(id: id) }
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        try inner.create(name: name, properties: properties, data: data)
    }
    func delete(id: String) throws {
        if failures > 0 { failures -= 1; throw URLError(.notConnectedToInternet) }
        try inner.delete(id: id)
    }
}

/// Refuses to create the "deleted" marker file.
private final class MarkerRefusingFolder: DriveAPI {
    let inner = FakeDriveFolder()
    func list(properties: [String: String]) throws -> [DriveFile] { try inner.list(properties: properties) }
    func download(id: String) throws -> Data { try inner.download(id: id) }
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        if properties["kind"] == "deleted" { throw DriveSyncError.http(403, "insufficientPermissions") }
        return try inner.create(name: name, properties: properties, data: data)
    }
    func delete(id: String) throws { try inner.delete(id: id) }
}

final class AccountCloudEraseTests: XCTestCase {
    private let me = "uid-me"
    private let other = "uid-other"

    /// A Drive folder with my space, another login's space and a group-like space.
    private func seededFolder(_ folder: DriveAPI) throws {
        _ = try folder.create(name: "\(me).owner.json", properties: ["space": me, "kind": "owner", "account": me], data: Data())
        for seq in 1...3 {
            _ = try folder.create(name: "\(me).d1.changes.\(seq).jsonl",
                                  properties: ["space": me, "kind": "changes", "device": "d1", "seq": "\(seq)"], data: Data())
        }
        _ = try folder.create(name: "\(other).owner.json", properties: ["space": other, "kind": "owner", "account": other], data: Data())
        _ = try folder.create(name: "\(other).d2.changes.1.jsonl",
                              properties: ["space": other, "kind": "changes", "device": "d2", "seq": "1"], data: Data())
        _ = try folder.create(name: "group-x.changes.1.jsonl",
                              properties: ["space": "group-x", "kind": "changes", "device": "d1", "seq": "1"], data: Data())
    }

    func testDriveDeletesOnlyMyOwnSpace() throws {
        let folder = FakeDriveFolder()
        try seededFolder(folder)
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })

        let result = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.erased, [.drive])
        XCTAssertTrue(try folder.list(properties: ["space": me]).isEmpty, "my space is gone")
        XCTAssertEqual(try folder.list(properties: ["space": other]).count, 2, "another login's space stays")
        XCTAssertEqual(try folder.list(properties: ["space": "group-x"]).count, 1, "a group space stays")
    }

    func testAnotherOwnerMarkerIsNeverDeleted() throws {
        let folder = FakeDriveFolder()
        _ = try folder.create(name: "x.owner.json", properties: ["space": me, "kind": "owner", "account": other], data: Data())
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })

        let result = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])

        XCTAssertEqual(result.failed[.drive], .otherAccount)
        XCTAssertEqual(folder.files.count, 1, "nothing deleted")
    }

    func testDriveNotConnectedFailsWhenUsedAndIsSkippedWhenNot() throws {
        let folder = FakeDriveFolder()
        try seededFolder(folder)
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { false })

        let used = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])
        XCTAssertEqual(used.failed[.drive], .signedOut, "never pretend it worked")
        XCTAssertFalse(used.succeeded)

        let unused = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [])
        XCTAssertTrue(unused.succeeded)
        XCTAssertEqual(unused.skipped, [.drive])
        XCTAssertEqual(try folder.list(properties: ["space": me]).count, 4, "nothing deleted while not connected")
    }

    func testOfflineDriveFailsThenRetryDeletesTheRest() throws {
        let folder = FlakyDriveFolder()
        try seededFolder(folder)
        folder.failures = 2
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })

        let first = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])
        XCTAssertEqual(first.failed[.drive], .offline)
        XCTAssertFalse(try folder.list(properties: ["space": me]).isEmpty)

        let retry = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])
        XCTAssertTrue(retry.succeeded)
        XCTAssertTrue(try folder.list(properties: ["space": me]).isEmpty)
        XCTAssertEqual(try folder.list(properties: ["space": other]).count, 2)
    }

    func testICloudZoneIsDeletedAndAMissingZoneCountsAsDone() {
        let zone = FakeZoneEraser()
        zone.owner = me
        XCTAssertEqual(CloudAccountEraser.erase(account: me, erasers: [zone], usedPlaces: [.icloud]).erased, [.icloud])
        XCTAssertFalse(zone.zoneExists)

        let again = CloudAccountEraser.erase(account: me, erasers: [zone], usedPlaces: [.icloud])
        XCTAssertTrue(again.succeeded, "no zone left = nothing to delete")
    }

    func testICloudProblemsAreReported() {
        let signedOut = FakeZoneEraser()
        signedOut.reachable = false
        XCTAssertEqual(CloudAccountEraser.erase(account: me, erasers: [signedOut], usedPlaces: [.icloud]).failed[.icloud], .signedOut)

        let offline = FakeZoneEraser()
        offline.eraseError = CKError(.networkUnavailable)
        let result = CloudAccountEraser.erase(account: me, erasers: [offline], usedPlaces: [.icloud])
        XCTAssertEqual(result.failed[.icloud], .offline)
        XCTAssertTrue(offline.zoneExists)

        let otherZone = FakeZoneEraser()
        otherZone.owner = other
        XCTAssertEqual(CloudAccountEraser.erase(account: me, erasers: [otherZone], usedPlaces: [.icloud]).failed[.icloud], .otherAccount)
        XCTAssertEqual(otherZone.eraseCalls, 0, "another login's zone is never deleted")
    }

    func testOneCloudFailingDoesNotStopTheOther() throws {
        let zone = FakeZoneEraser()
        zone.reachable = false
        let folder = FakeDriveFolder()
        try seededFolder(folder)
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })

        let result = CloudAccountEraser.erase(account: me, erasers: [zone, drive], usedPlaces: [.icloud, .drive])

        XCTAssertEqual(result.erased, [.drive])
        XCTAssertEqual(result.failed[.icloud], .signedOut)
    }

    func testPendingEraseIsKeptUntilRemoved() {
        let defaults = UserDefaults(suiteName: "AccountCloudEraseTests")!
        defaults.removePersistentDomain(forName: "AccountCloudEraseTests")
        let pending = PendingCloudErase(defaults: defaults)
        let entry = PendingCloudErase.Entry(places: [.icloud, .drive], identities: [.drive: "a@example.com"])
        pending.set(me, entry)
        XCTAssertEqual(pending.all[me], entry)
        pending.remove(me)
        XCTAssertNil(pending.all[me])
    }

    func testTheRetryRunsForADeletedAccountThatIsStillRemembered() {
        // Left at the failure dialog: no sign-out, so the app still remembers the deleted uid, but
        // Firebase has no user. The retry goes by Firebase's user.
        let entries = ["deleted-uid": PendingCloudErase.Entry(places: [.icloud])]
        XCTAssertEqual(PendingCloudErase.retryPlan(entries, firebaseUid: nil).run, ["deleted-uid"])
        XCTAssertEqual(PendingCloudErase.retryPlan(entries, firebaseUid: "someone-else").run, ["deleted-uid"])
        XCTAssertEqual(PendingCloudErase.retryPlan(entries, firebaseUid: "deleted-uid").run, [],
                       "never while Firebase is signed in as that account")
    }

    func testAJobWaitingForTheFirebaseDeleteNeverDeletes() {
        let waiting = ["uid": PendingCloudErase.Entry(places: [.icloud], waitingForAccountDelete: true)]
        let notSure = PendingCloudErase.retryPlan(waiting, firebaseUid: nil)
        XCTAssertEqual(notSure.run, [], "a crash before Firebase answered: the account may still exist")
        XCTAssertEqual(notSure.drop, [])
        let stillThere = PendingCloudErase.retryPlan(waiting, firebaseUid: "uid")
        XCTAssertEqual(stillThere.drop, ["uid"], "signed in as that account: the delete did not happen")
    }

    func testJobsMoveFromUserDefaultsAndAreKeptInTheStore() {
        let suite = "AccountCloudEraseTests-jobs-\(UUID().uuidString)"
        let legacy = UserDefaults(suiteName: suite)!
        defer { legacy.removePersistentDomain(forName: suite) }
        let store = SyncedKeychainJobs(legacy: legacy)
        let key = "test.jobs.\(UUID().uuidString)"
        defer { store.set(nil, forKey: key) }
        legacy.set(Data("old".utf8), forKey: key)
        XCTAssertEqual(store.data(forKey: key), Data("old".utf8), "an older build's list is read")
        XCTAssertNil(legacy.data(forKey: key), "and moved out of UserDefaults")
        store.set(Data("new".utf8), forKey: key)
        XCTAssertEqual(store.data(forKey: key), Data("new".utf8))
        store.set(nil, forKey: key)
        XCTAssertNil(store.data(forKey: key))
    }

    // MARK: - Other devices and retries

    /// Device A deletes the account. Device B is still signed in: it has pending rows and pushes
    /// (inserts) after the delete, which rebuilds the space. B's next run finds the marker, removes
    /// the copy again and stops: nothing of the account stays in the cloud.
    func testAnotherSignedInDeviceCannotBringTheCopyBack() throws {
        let folder = FakeDriveFolder()
        let deviceB = DriveSyncCloud(api: folder, space: me, device: "B", seqStore: MemoryDriveSeqStore())
        try deviceB.claim(account: me)
        try deviceB.push([Self.change("t1")], from: "B")

        // Device A deletes the account.
        let eraserA = DriveSpaceEraser(api: folder, space: me, connected: { true })
        XCTAssertTrue(CloudAccountEraser.erase(account: me, erasers: [eraserA], usedPlaces: [.drive]).succeeded)
        XCTAssertTrue(try folder.list(properties: ["space": me]).isEmpty)

        // B, mid-run or before its next check, sends a pending row: the space comes back.
        try deviceB.claim(account: me)
        try deviceB.push([Self.change("t2")], from: "B")
        XCTAssertFalse(try folder.list(properties: ["space": me]).isEmpty)

        // B's next run: the marker stops it before any pull or push, and the copy is removed again.
        let eraserB = DriveSpaceEraser(api: folder, space: me, connected: { true })
        XCTAssertTrue(try DeletedAccountGuard.accountWasDeleted(eraser: eraserB))
        XCTAssertTrue(try folder.list(properties: ["space": me]).isEmpty, "the rebuilt copy is gone again")
        XCTAssertEqual(try folder.list(properties: ["kind": "deleted"]).count, 1, "the marker stays")
    }

    func testTheMarkerSurvivesTheSpaceDeleteAndHoldsNoUid() throws {
        let folder = FakeDriveFolder()
        try seededFolder(folder)
        let eraser = DriveSpaceEraser(api: folder, space: me, connected: { true })
        _ = CloudAccountEraser.erase(account: me, erasers: [eraser], usedPlaces: [.drive])
        _ = CloudAccountEraser.erase(account: me, erasers: [eraser], usedPlaces: [.drive])
        let markers = try folder.list(properties: ["kind": "deleted"])
        XCTAssertEqual(markers.count, 1, "written once")
        XCTAssertNil(markers[0].appProperties?["space"])
        XCTAssertFalse(markers[0].name.contains(me), "the uid itself is not written")
        XCTAssertTrue(try eraser.hasDeletedMarker())
    }

    func testAnOtherLoginIsNotStoppedByTheMarker() throws {
        let folder = FakeDriveFolder()
        try seededFolder(folder)
        _ = CloudAccountEraser.erase(account: me, erasers: [DriveSpaceEraser(api: folder, space: me, connected: { true })], usedPlaces: [.drive])
        let otherEraser = DriveSpaceEraser(api: folder, space: other, connected: { true })
        XCTAssertFalse(try DeletedAccountGuard.accountWasDeleted(eraser: otherEraser))
        XCTAssertEqual(try folder.list(properties: ["space": other]).count, 2)
    }

    func testRetryOnlyRunsAgainstTheSameCloudAccount() throws {
        let zone = FakeZoneEraser()
        zone.identity = "icloud-user-2"
        let retry = CloudAccountEraser.erase(account: me, erasers: [zone], usedPlaces: [.icloud],
                                             expectedIdentities: [.icloud: "icloud-user-1"])
        XCTAssertEqual(retry.failed[.icloud], .signedOut, "another Apple ID now: not done, kept for later")
        XCTAssertEqual(zone.eraseCalls, 0)
        XCTAssertFalse(zone.marker)

        zone.identity = "icloud-user-1"
        XCTAssertTrue(CloudAccountEraser.erase(account: me, erasers: [zone], usedPlaces: [.icloud],
                                               expectedIdentities: [.icloud: "icloud-user-1"]).succeeded)
    }

    func testTheEraseRecordsTheCloudAccount() throws {
        let folder = FakeDriveFolder()
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { false }, identity: { "a@example.com" })
        let zone = FakeZoneEraser()
        zone.eraseError = CKError(.networkFailure)
        let result = CloudAccountEraser.erase(account: me, erasers: [zone, drive], usedPlaces: [.icloud, .drive])
        XCTAssertEqual(result.identities[.icloud], "icloud-user-1")
        XCTAssertEqual(result.failed[.drive], .signedOut)
    }

    /// The marker can not be written (record type not in the Production schema yet, Drive refuses
    /// the file): the space is NOT deleted, and the failure goes to "Try again" / "Delete it myself".
    func testNoMarkerMeansNoDelete() throws {
        let zone = FakeZoneEraser()
        zone.markerError = CKError(.serverRejectedRequest)
        let result = CloudAccountEraser.erase(account: me, erasers: [zone], usedPlaces: [.icloud])
        XCTAssertNotNil(result.failed[.icloud])
        XCTAssertEqual(zone.eraseCalls, 0)
        XCTAssertTrue(zone.zoneExists)

        let folder = MarkerRefusingFolder()
        try seededFolder(folder)
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })
        let driveResult = CloudAccountEraser.erase(account: me, erasers: [drive], usedPlaces: [.drive])
        XCTAssertNotNil(driveResult.failed[.drive])
        XCTAssertEqual(try folder.list(properties: ["space": me]).count, 4, "nothing deleted without the marker")
    }

    /// A user who never synced (every Release user today) is never blocked: a cloud this device
    /// did not use fails quietly, even when the marker can not be written there.
    func testAnUnusedCloudNeverBlocksTheDelete() throws {
        let folder = MarkerRefusingFolder()
        let drive = DriveSpaceEraser(api: folder, space: me, connected: { true })
        let zone = FakeZoneEraser()
        zone.markerError = CKError(.serverRejectedRequest)
        let result = CloudAccountEraser.erase(account: me, erasers: [zone, drive], usedPlaces: [])
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(Set(result.skipped), [.icloud, .drive])

        let offline = FakeZoneEraser()
        offline.eraseError = CKError(.networkUnavailable)
        XCTAssertTrue(CloudAccountEraser.erase(account: me, erasers: [offline], usedPlaces: []).succeeded)
    }

    /// Same tag as Android `DriveAccountEraser.markerTag`, so both apps read one Drive marker.
    func testMarkerTagMatchesAndroid() {
        XCTAssertEqual(AccountDeletedMarker.tag(account: "abc"), "FinovaSync-ba7816bf8f01cfea")
    }

    private static func change(_ id: String) -> SyncChange {
        SyncChange(table: "transactions", id: id, values: ["amount": .int(5000)],
                   clocks: ["amount": HybridLogicalClock("0001765300000000-0003-a1b2c3d4")!], schema: 1)
    }

    func testFailureMessageNamesEachCloudAndItsSteps() {
        var result = CloudEraseResult()
        result.failed[.icloud] = .signedOut
        let message = SettingsViewModel.cloudFailureMessage(result)
        XCTAssertTrue(message.contains("settings.delete.account.cloud.reason.icloudSignedOut".localized))
        let steps = SettingsViewModel.manualSteps(for: result)
        XCTAssertTrue(steps.contains("settings.delete.account.cloud.manual.icloud".localized))
        XCTAssertFalse(steps.contains("settings.delete.account.cloud.manual.drive".localized), "only the cloud that failed")
    }
}

/// The order in the Settings screen: Firebase account → cloud copy → this device's data.
final class AccountDeleteCloudOrderTests: XCTestCase {
    private final class Spy: SettingsViewModelDelegate {
        var onFailure: (() -> Void)?
        var onCloudFailure: (() -> Void)?
        var onDone: (() -> Void)?
        func didRequestReAuthentication() { onFailure?() }
        func didFailAccountDeletion(title: String, message: String) { onFailure?() }
        func didFailCloudErase(title: String, message: String, manualSteps: String) { onCloudFailure?() }
        func didCompleteAccountDeletion() { onDone?() }
        func didUpdateBiometricUI(isEnabled: Bool, biometricType: String) {}
        func didRequestOpenSettings(title: String, message: String) {}
        func didUpdateAppVersion(version: String) {}
        func didUpdateCurrency(displayText: String) {}
        func didUpdateTagTranslation(isEnabled: Bool, isSupported: Bool) {}
        func didEncounterBiometricError(title: String, message: String) {}
        func shouldShowLoading(_ show: Bool, message: String?) {}
    }

    private let uid = "test_cloud_erase_\(UUID().uuidString)"
    private var erasedFor: [String] = []
    private var cloudResults: [CloudEraseResult] = []

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = uid
        erasedFor = []
    }

    override func tearDown() {
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func makeViewModel(authError: Error?, spy: Spy) -> SettingsViewModel {
        let viewModel = SettingsViewModel()
        viewModel.delegate = spy
        viewModel.deleteAuthAccount = { completion in completion(authError) }
        viewModel.signOutAfterDeletion = {}
        viewModel.eraseCloudCopy = { [unowned self] account, done in
            self.erasedFor.append(account)
            done(self.cloudResults.isEmpty ? CloudEraseResult() : self.cloudResults.removeFirst())
        }
        return viewModel
    }

    func testARefusedAccountDeleteLeavesTheCloudCopyAlone() {
        let spy = Spy()
        let viewModel = makeViewModel(authError: NSError(domain: "FIRAuthErrorDomain", code: 17020), spy: spy)
        let answered = expectation(description: "refusal")
        spy.onFailure = { answered.fulfill() }
        viewModel.deleteAccount()
        wait(for: [answered], timeout: 5)
        XCTAssertTrue(erasedFor.isEmpty)
    }

    func testCloudFailureIsShownAndRetryFinishes() {
        var failed = CloudEraseResult()
        failed.failed[.drive] = .offline
        cloudResults = [failed, CloudEraseResult(erased: [.drive])]
        let spy = Spy()
        let viewModel = makeViewModel(authError: nil, spy: spy)

        let cloudFailed = expectation(description: "cloud failure shown")
        spy.onCloudFailure = { cloudFailed.fulfill() }
        spy.onDone = { XCTFail("must not report success while the cloud copy stays") }
        viewModel.deleteAccount()
        wait(for: [cloudFailed], timeout: 5)
        XCTAssertEqual(erasedFor, [uid], "the cloud delete used the deleted login's uid")

        let done = expectation(description: "done after retry")
        spy.onDone = { done.fulfill() }
        viewModel.retryCloudErase()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(erasedFor, [uid, uid])
    }
}
