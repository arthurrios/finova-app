//
//  SyncNetworkWaiterTests.swift
//  FinovaTests
//
//  Offline edits go out when the internet comes back (RC test 2026-12-18): when the app waits for
//  the network, that it never waits twice, stops waiting once nothing is left, does not loop on a
//  network that looks up but is not, and tells iOS only after the woken run ended.
//

import XCTest
@testable import Finova

final class SyncNetworkWaiterTests: XCTestCase {

    // MARK: Fakes

    private final class FakeSession: SyncNetworkWaitSession {
        var waiting = 0
        var starts: [Date?] = []
        var cancels = 0
        func waitingCount(_ done: @escaping (Int) -> Void) { done(waiting) }
        func start(earliest: Date?) { starts.append(earliest); waiting += 1 }
        func cancelAll() { cancels += 1; waiting = 0 }
    }

    private var clock = Date(timeIntervalSince1970: 1_000_000)

    private func makeWaiter(_ session: FakeSession) -> SyncNetworkWaiter {
        let waiter = SyncNetworkWaiter(now: { [unowned self] in self.clock })
        waiter.attach(session)
        return waiter
    }

    private let offlineLeft = SyncBackgroundOutcome(stoppedEarly: false, failed: true, offline: true, workLeft: true)
    private let allSent = SyncBackgroundOutcome(stoppedEarly: false, failed: false, offline: false, workLeft: false)

    // MARK: Policy

    func testOfflineWithChangesLeftWaitsForTheNetwork() {
        XCTAssertEqual(SyncNetworkWaitPolicy.action(after: offlineLeft), .arm)
    }

    func testNothingLeftStopsWaiting() {
        XCTAssertEqual(SyncNetworkWaitPolicy.action(after: allSent), .disarm)
        // Offline but nothing to send (a pull only): no reason to wake the app.
        let offlineNothing = SyncBackgroundOutcome(stoppedEarly: false, failed: true, offline: true, workLeft: false)
        XCTAssertEqual(SyncNetworkWaitPolicy.action(after: offlineNothing), .disarm)
    }

    func testOtherFailuresAndSkippedCloudsKeepTheWait() {
        // Drive 5xx: the resume task covers it; a wait already set stays.
        let busy = SyncBackgroundOutcome(stoppedEarly: false, failed: true, offline: false, workLeft: true)
        XCTAssertEqual(SyncNetworkWaitPolicy.action(after: busy), .keep)
        // The next 30 s check skipped the offline cloud (its 10 s retry wait): it must not drop the wait.
        let skipped = SyncBackgroundOutcome(stoppedEarly: false, failed: false, offline: false, workLeft: true)
        XCTAssertEqual(SyncNetworkWaitPolicy.action(after: skipped), .keep)
    }

    func testOfflineRunAlwaysAsksForTheResumeTask() {
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: offlineLeft), .resume)
    }

    func testEarliestStartKeepsAGapAfterAWake() {
        XCTAssertNil(SyncNetworkWaitPolicy.earliestStart(lastWake: nil, now: clock))
        let wake = clock
        XCTAssertEqual(SyncNetworkWaitPolicy.earliestStart(lastWake: wake, now: clock.addingTimeInterval(10)),
                       wake.addingTimeInterval(SyncNetworkWaitPolicy.minimumGap))
        XCTAssertNil(SyncNetworkWaitPolicy.earliestStart(lastWake: wake, now: clock.addingTimeInterval(61)))
    }

    func testProbeCarriesNoUserData() {
        let url = SyncNetworkWaitPolicy.probeURL
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "www.apple.com")
        XCTAssertNil(url.query)
        XCTAssertEqual(SyncNetworkWaitPolicy.sessionIdentifier(bundleID: "com.x"), "com.x.sync.network-wait")
    }

    // MARK: Waiter: dedupe

    func testTwoOfflineRunsStartOneDownload() {
        let session = FakeSession()
        let waiter = makeWaiter(session)
        waiter.update(after: offlineLeft)
        waiter.update(after: offlineLeft)
        XCTAssertEqual(session.starts.count, 1)
        XCTAssertTrue(waiter.isArmed)
    }

    func testADownloadFromAnEarlierLaunchIsNotDoubled() {
        let session = FakeSession()
        session.waiting = 1
        let waiter = makeWaiter(session)
        XCTAssertTrue(waiter.isArmed)
        waiter.update(after: offlineLeft)
        XCTAssertEqual(session.starts.count, 0)
    }

    func testAppOpenedAndSentEverythingDropsTheWait() {
        let session = FakeSession()
        let waiter = makeWaiter(session)
        waiter.update(after: offlineLeft)
        waiter.update(after: allSent)
        XCTAssertEqual(session.cancels, 1)
        XCTAssertFalse(waiter.isArmed)
        // Dropped twice: one cancel only.
        waiter.update(after: allSent)
        XCTAssertEqual(session.cancels, 1)
    }

    // MARK: Waiter: the network came back

    func testNetworkBackStartsARunOnce() {
        let session = FakeSession()
        let waiter = makeWaiter(session)
        var runs = 0
        waiter.onNetworkBack = { runs += 1 }
        waiter.update(after: offlineLeft)
        waiter.downloadEnded(cancelled: false)
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(waiter.isArmed)
    }

    func testACancelledDownloadIsNotTheNetwork() {
        let session = FakeSession()
        let waiter = makeWaiter(session)
        var runs = 0
        waiter.onNetworkBack = { runs += 1 }
        waiter.update(after: offlineLeft)
        waiter.downloadEnded(cancelled: true)
        XCTAssertEqual(runs, 0)
    }

    func testOfflineAgainRightAfterAWakeWaitsAMinute() {
        let session = FakeSession()
        let waiter = makeWaiter(session)
        waiter.update(after: offlineLeft)
        session.waiting = 0
        waiter.downloadEnded(cancelled: false)
        clock = clock.addingTimeInterval(5)
        // The clouds were still out of reach (a hotel login page): wait again, not at once.
        waiter.update(after: offlineLeft)
        XCTAssertEqual(session.starts.count, 2)
        XCTAssertNil(session.starts[0])
        XCTAssertEqual(session.starts[1], clock.addingTimeInterval(55))
    }

    // MARK: Waiter: telling iOS

    func testIOSIsToldOnlyAfterTheWokenRunEnds() {
        let waiter = makeWaiter(FakeSession())
        var told = 0
        var deadline: (() -> Void)?
        waiter.holdEventsCompletion({ told += 1 }, schedule: { _, work in deadline = work })
        waiter.wakeRunStarted()
        waiter.eventsDelivered()
        XCTAssertEqual(told, 0)
        waiter.wakeRunEnded()
        XCTAssertEqual(told, 1)
        deadline?()
        XCTAssertEqual(told, 1)
    }

    func testIOSIsToldAtOnceWhenNoRunIsNeeded() {
        let waiter = makeWaiter(FakeSession())
        var told = 0
        waiter.holdEventsCompletion({ told += 1 }, schedule: { _, _ in })
        waiter.eventsDelivered()
        XCTAssertEqual(told, 1)
    }

    func testIOSIsToldAtTheDeadlineWhenTheRunIsSlow() {
        let waiter = makeWaiter(FakeSession())
        var told = 0
        var deadline: (() -> Void)?
        var delay: TimeInterval = 0
        waiter.holdEventsCompletion({ told += 1 }, schedule: { seconds, work in delay = seconds; deadline = work })
        waiter.wakeRunStarted()
        waiter.eventsDelivered()
        deadline?()
        XCTAssertEqual(told, 1)
        XCTAssertLessThan(delay, 30)
        waiter.wakeRunEnded()
        XCTAssertEqual(told, 1)
    }

    // MARK: Groups and offline errors

    func testAGroupThatFailedOfflineInThisRunCounts() {
        let start = clock
        var offline = GroupSyncStatus()
        offline.lastRun = start.addingTimeInterval(1)
        offline.lastError = "no internet"
        offline.lastProblem = .offline
        var old = GroupSyncStatus()
        old.lastRun = start.addingTimeInterval(-60)
        old.lastError = "old"
        old.lastProblem = .offline
        var fine = GroupSyncStatus()
        fine.lastRun = start.addingTimeInterval(2)

        let found = SyncController.groupFailures(statuses: ["a": offline, "b": old, "c": fine], since: start)
        XCTAssertTrue(found.failed)
        XCTAssertTrue(found.offline)

        let onlyOld = SyncController.groupFailures(statuses: ["b": old, "c": fine], since: start)
        XCTAssertFalse(onlyOld.failed)
        XCTAssertFalse(onlyOld.offline)

        var busy = offline
        busy.lastProblem = .rateLimited(retryAfter: 60)
        let busyFound = SyncController.groupFailures(statuses: ["a": busy], since: start)
        XCTAssertTrue(busyFound.failed)
        XCTAssertFalse(busyFound.offline)
    }

    func testAnOldGoogleTokenWithNoInternetIsOfflineNotSignedOut() {
        let network = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let refresh = NSError(domain: "com.google.GIDSignIn", code: -4, userInfo: [NSUnderlyingErrorKey: network])
        XCTAssertEqual(SyncCloudProblem.classify(refresh), .offline)
        // A refused login stays "signed out".
        XCTAssertEqual(SyncCloudProblem.classify(NSError(domain: "com.google.GIDSignIn", code: -4)), .signedOut)
    }
}
