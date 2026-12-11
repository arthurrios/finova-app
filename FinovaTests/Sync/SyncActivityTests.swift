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

    func testOnlyRunsTheUserAskedForCountAsUserStarted() {
        for reason in ["poll", "local edit", "launch", "push", "background", "signed in"] {
            XCTAssertFalse(SyncController.userStartedReasons.contains(reason), reason)
        }
        XCTAssertTrue(SyncController.userStartedReasons.contains("command"))
    }
}
