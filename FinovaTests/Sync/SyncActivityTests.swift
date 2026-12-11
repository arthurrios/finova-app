//
//  SyncActivityTests.swift
//  FinovaTests
//
//  The shared progress signal the background task and the Live Activity listen to.
//

import XCTest
@testable import Finova

final class SyncActivityTests: XCTestCase {

    private final class Recorder: SyncActivityObserver {
        var events: [String] = []
        var last: SyncActivityState?
        func syncDidStart(_ state: SyncActivityState) { events.append("start"); last = state }
        func syncDidProgress(_ state: SyncActivityState) { events.append("progress"); last = state }
        func syncDidEnd(_ state: SyncActivityState) { events.append("end"); last = state }
    }

    func testARunReportsStartProgressAndEndOnce() {
        let hub = SyncActivityHub()
        let recorder = Recorder()
        hub.add(recorder)
        let run = SyncActivityRun(state: SyncActivityState(place: "Google Drive", kind: .catchUp, userStarted: false), hub: hub)
        run.handle(.started(firstSync: true))
        run.handle(.sending(sent: 50, total: 200))
        XCTAssertEqual(recorder.last?.kind, .first, "a first sync is named first")
        XCTAssertEqual(recorder.last?.fraction, 0.25)
        run.finish(failure: nil)
        run.finish(failure: "late")
        run.handle(.sending(sent: 60, total: 200))
        XCTAssertEqual(recorder.events, ["start", "progress", "progress", "end"])
        XCTAssertEqual(recorder.last?.phase, .done)
        XCTAssertEqual(recorder.last?.place, "Google Drive")
    }

    func testAFailedRunEndsFailedAndObserversAreWeak() {
        let hub = SyncActivityHub()
        var recorder: Recorder? = Recorder()
        hub.add(recorder!)
        let run = SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: true), hub: hub)
        run.finish(failure: "rate limited")
        XCTAssertEqual(recorder?.last?.phase, .failed(reason: "rate limited"))
        XCTAssertTrue(recorder?.last?.isFinished == true)
        recorder = nil
        SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .move, userStarted: true), hub: hub).finish(failure: nil)
    }

    // MARK: - Board: every cloud of a pass with its own progress (Arthur, 2026-12-11)

    func testTheBoardShowsEachCloudWaitingRunningAndDone() {
        let hub = SyncActivityHub()
        hub.plan(["iCloud", "Google Drive"])
        XCTAssertTrue(hub.board.isActive)
        XCTAssertEqual(hub.board.clouds.map(\.place), ["iCloud", "Google Drive"])
        XCTAssertTrue(hub.board.clouds.allSatisfy(\.isWaiting))

        let icloud = SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: false), hub: hub)
        icloud.handle(.sending(sent: 400, total: 1_240))
        XCTAssertEqual(hub.board.cloud("iCloud")?.state?.phase, .sending(sent: 400, total: 1_240))
        XCTAssertTrue(hub.board.cloud("iCloud")?.isRunning == true)
        XCTAssertTrue(hub.board.cloud("Google Drive")?.isWaiting == true)
        icloud.finish(failure: nil)

        let drive = SyncActivityRun(state: SyncActivityState(place: "Google Drive", kind: .catchUp, userStarted: false), hub: hub)
        drive.handle(.saving(saved: 10, total: 40))
        XCTAssertEqual(hub.board.cloud("iCloud")?.state?.phase, .done, "a finished cloud keeps its done")
        XCTAssertEqual(hub.board.cloud("Google Drive")?.state?.fraction, 0.25)
        drive.finish(failure: "rate limited")
        hub.finishPlan()
        XCTAssertFalse(hub.board.isActive)
        XCTAssertEqual(hub.board.cloud("Google Drive")?.state?.phase, .failed(reason: "rate limited"))
    }

    func testACloudThatNeverStartedLeavesTheBoard() {
        var board = SyncActivityBoard()
        board.plan(["iCloud", "Google Drive"])
        board.record(SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: false, phase: .done))
        XCTAssertTrue(board.isActive, "Drive still waits")
        board.finishPlan()
        XCTAssertEqual(board.clouds.map(\.place), ["iCloud"])
        XCTAssertFalse(board.isActive)
    }

    func testTheHubPostsBoardChangesOnTheMainThread() {
        let hub = SyncActivityHub()
        let posted = expectation(forNotification: .syncActivityBoardChanged, object: hub) { _ in
            XCTAssertTrue(Thread.isMainThread)
            return true
        }
        DispatchQueue.global().async { hub.plan(["iCloud"]) }
        wait(for: [posted], timeout: 2)
    }

    // MARK: - Download count

    func testThreePagesOf500NeverCountDown() {
        var counter = SyncDownloadCounter()
        var shown: [Int] = []
        for page in 1...3 {
            // The cloud reports its count inside the page (Drive: after each file; CloudKit: per batch).
            for inPage in stride(from: 100, through: 500, by: 100) {
                if let count = counter.fetched(inPage: inPage) { shown.append(count) }
            }
            // Then the session reports the run's total.
            if let count = counter.pageDone(total: page * 500) { shown.append(count) }
        }
        XCTAssertEqual(zip(shown, shown.dropFirst()).filter { $0.0 >= $0.1 }.count, 0, "always goes up")
        XCTAssertEqual(shown.first, 100)
        XCTAssertEqual(shown.last, 1_500)
        XCTAssertTrue(shown.contains(600), "page 2 starts at 500 + 100, not back at 100")
    }

    func testOnlyRunsTheUserAskedForCountAsUserStarted() {
        for reason in ["poll", "local edit", "launch", "push", "background", "signed in"] {
            XCTAssertFalse(SyncController.userStartedReasons.contains(reason), reason)
        }
        XCTAssertTrue(SyncController.userStartedReasons.contains("command"))
    }
}
