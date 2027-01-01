//
//  UserSyncRequestsTests.swift
//  FinovaTests
//
//  A tap on Connect or "Sync now" behind a family group's download: the screen says what it waits
//  for, and stops loading when the personal clouds ended (real phone, 2027-01-01).
//

import XCTest
@testable import Finova

final class UserSyncRequestsTests: XCTestCase {
    private final class FakeService: CloudSyncService {
        var connectedPlaces: [SyncPlace] = []
        var cloudHealth: [SyncPlace: SyncCloudHealth] = [:]
        var driveAccountEmail: String?
        var activityBoard = SyncActivityBoard()
        var userRequests = UserSyncRequests()
        var connectDone: ((Bool, String) -> Void)?
        var id = 0
        func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {
            id = userRequests.add(connecting: place)
            connectDone = done
        }
        func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {}
        func syncNow(done: @escaping (Bool, String) -> Void) { id = userRequests.add(connecting: nil) }
    }

    private final class Spy: CloudSyncSettingsViewModelDelegate {
        var rows: [CloudSyncRow] = []
        var syncing = false
        var failures: [String] = []
        func didUpdate(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool) { (self.rows, syncing) = (rows, isSyncing) }
        func didFail(_ message: String) { failures.append(message) }
    }

    func testAConnectBehindAGroupSaysWhatItWaitsFor() {
        let service = FakeService(), spy = Spy()
        service.userRequests.groupsRun = true
        let model = CloudSyncSettingsViewModel(service: service)
        model.delegate = spy
        model.connect(.icloud)
        XCTAssertEqual(spy.rows[0].status, "cloudSync.status.waitingGroup".localized)
        XCTAssertTrue(spy.rows[0].isRunning)
        XCTAssertEqual(spy.rows[1].status, "cloudSync.status.notConnected".localized, "only the tapped cloud")
        XCTAssertTrue(service.userRequests.connectWaits, "groups not started yet go after it")

        // The user leaves the screen and comes back: it still waits, so no second tap.
        let again = Spy(), reopened = CloudSyncSettingsViewModel(service: service)
        reopened.delegate = again
        reopened.refresh()
        XCTAssertTrue(again.syncing)

        // Its turn.
        service.userRequests.start(service.id)
        service.connectedPlaces = [.icloud]
        model.refresh()
        XCTAssertFalse(service.userRequests.connectWaits)
        XCTAssertNotEqual(spy.rows[0].status, "cloudSync.status.waitingGroup".localized)
        XCTAssertTrue(spy.syncing)

        // The cloud ended; the groups still run after it. The button is free again.
        service.userRequests.end(service.id)
        service.connectDone?(true, "idle")
        XCTAssertTrue(service.userRequests.groupsRun)
        XCTAssertFalse(spy.syncing)
        XCTAssertEqual(spy.failures, [])
    }

    func testSyncNowWaitsOnConnectedCloudsOnlyAndDoesNotStopGroups() {
        var requests = UserSyncRequests()
        _ = requests.add(connecting: nil)
        XCTAssertTrue(requests.isWaiting)
        XCTAssertFalse(requests.connectWaits)
        let rows = CloudSyncSettingsViewModel.rows(connected: [.icloud], health: [:], driveEmail: nil, now: Date(),
                                                   requests: requests)
        XCTAssertEqual(rows.map(\.isRunning), [true, false])
        XCTAssertEqual(rows[0].status, "cloudSync.status.queued".localized, "no group runs: only its turn")
    }

    func testAConnectThatFailsIsNeverSilent() {
        let service = FakeService(), spy = Spy()
        let model = CloudSyncSettingsViewModel(service: service)
        model.delegate = spy
        model.connect(.icloud)
        service.connectDone?(false, "signedOut")
        XCTAssertEqual(spy.failures.count, 1)
        // A problem already on the row needs no second message.
        var health = SyncCloudHealth()
        health.problem = .offline
        service.cloudHealth = [.icloud: health]
        service.connectDone?(false, "offline")
        XCTAssertEqual(spy.failures.count, 1)
    }
}
