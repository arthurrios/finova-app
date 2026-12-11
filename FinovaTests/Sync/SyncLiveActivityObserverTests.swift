//
//  SyncLiveActivityObserverTests.swift
//  FinovaTests
//
//  When the sync Live Activity shows, what it shows, and when it goes away (plan 2026-12-11, track C).
//

import XCTest
@testable import Finova

final class SyncLiveActivityObserverTests: XCTestCase {

    private typealias Content = SyncLiveActivityAttributes.ContentState

    private func state(_ kind: SyncActivityState.Kind, _ phase: SyncActivityState.Phase,
                       place: String = "iCloud") -> SyncActivityState {
        SyncActivityState(place: place, kind: kind, userStarted: false, phase: phase)
    }

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: - Show / hide rule

    func testAFirstSyncAndAMoveShowAtOnce() {
        for kind in [SyncActivityState.Kind.first, .move] {
            var plan = SyncLiveActivityPlan()
            guard case .start(let content)? = plan.start(state(kind, .starting), now: t0) else {
                return XCTFail("\(kind) shows at start")
            }
            XCTAssertEqual(content.step, .connecting)
            XCTAssertEqual(content.places, ["iCloud"])
        }
    }

    func testASmallCatchUpNeverShows() {
        var plan = SyncLiveActivityPlan()
        XCTAssertNil(plan.start(state(.catchUp, .starting), now: t0))
        XCTAssertNil(plan.progress(state(.catchUp, .downloading(received: SyncProgressScreen.minIncoming)), now: t0))
        XCTAssertNil(plan.progress(state(.catchUp, .saving(saved: 10, total: SyncProgressScreen.minIncoming)), now: t0))
        XCTAssertNil(plan.progress(state(.catchUp, .sending(sent: 1, total: 5_000)), now: t0),
                     "only incoming changes count, like the progress screen")
        XCTAssertNil(plan.end(state(.catchUp, .done), now: t0))
        XCTAssertNil(plan.finish())
        XCTAssertFalse(plan.isLive)
    }

    func testACatchUpPastTheProgressScreenThresholdShows() {
        var plan = SyncLiveActivityPlan()
        XCTAssertNil(plan.start(state(.catchUp, .starting), now: t0))
        let big = SyncProgressScreen.minIncoming + 1
        guard case .start(let content)? = plan.progress(state(.catchUp, .downloading(received: big)), now: t0) else {
            return XCTFail("a big catch-up shows")
        }
        XCTAssertEqual(content.step, .receiving)
        XCTAssertEqual(content.count, big)
        XCTAssertNil(content.fraction)

        var saving = SyncLiveActivityPlan()
        _ = saving.start(state(.catchUp, .starting), now: t0)
        guard case .start(let saved)? = saving.progress(state(.catchUp, .saving(saved: 50, total: 400)), now: t0) else {
            return XCTFail("a big save shows")
        }
        XCTAssertEqual(saved.fraction, 0.125)
    }

    func testARunThatTurnsOutToBeAFirstSyncShows() {
        var plan = SyncLiveActivityPlan()
        XCTAssertNil(plan.start(state(.catchUp, .starting), now: t0))
        XCTAssertNotNil(plan.progress(state(.first, .starting), now: t0))
    }

    // MARK: - Throttle

    func testCountsAreThrottledButStepsAlwaysGoThrough() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 2)
        _ = plan.start(state(.first, .starting), now: t0)
        XCTAssertNotNil(plan.progress(state(.first, .saving(saved: 1, total: 100)), now: t0), "new step")
        XCTAssertNil(plan.progress(state(.first, .saving(saved: 2, total: 100)), now: t0.addingTimeInterval(1)))
        XCTAssertNotNil(plan.progress(state(.first, .saving(saved: 3, total: 100)), now: t0.addingTimeInterval(2.1)))
        XCTAssertNotNil(plan.progress(state(.first, .sending(sent: 1, total: 100)), now: t0.addingTimeInterval(2.2)),
                        "a new step is never held back")
        XCTAssertNil(plan.progress(state(.first, .sending(sent: 1, total: 100)), now: t0.addingTimeInterval(9)),
                     "the same content is not sent twice")
    }

    // MARK: - End

    func testDoneShowsThenTheActivityEnds() {
        var plan = SyncLiveActivityPlan()
        _ = plan.start(state(.move, .starting), now: t0)
        _ = plan.progress(state(.move, .sending(sent: 1, total: 100)), now: t0)
        guard case .update(let done)? = plan.end(state(.move, .done), now: t0.addingTimeInterval(0.1)) else {
            return XCTFail("done always shows, throttle or not")
        }
        XCTAssertEqual(done.step, .done)
        XCTAssertEqual(done.fraction, 1)
        XCTAssertEqual(plan.finish(), .end(done))
        XCTAssertFalse(plan.isLive)
        XCTAssertNil(plan.finish(), "ends once")
    }

    func testAFailedRunShowsFailed() {
        var plan = SyncLiveActivityPlan()
        _ = plan.start(state(.first, .starting), now: t0)
        guard case .update(let failed)? = plan.end(state(.first, .failed(reason: "rate limited")), now: t0) else {
            return XCTFail("failed shows")
        }
        XCTAssertEqual(failed.step, .failed)
        XCTAssertTrue(failed.isFinished)
    }

    func testTheSecondCloudJoinsTheSameActivity() {
        var plan = SyncLiveActivityPlan()
        _ = plan.start(state(.first, .starting, place: "iCloud"), now: t0)
        _ = plan.end(state(.first, .done, place: "iCloud"), now: t0)
        guard case .update(let both)? = plan.start(state(.catchUp, .starting, place: "Google Drive"), now: t0) else {
            return XCTFail("a run during the done pause takes the activity over")
        }
        XCTAssertEqual(both.places, ["iCloud", "Google Drive"])
        XCTAssertNil(plan.finish(), "the activity does not end under the running second cloud")
        _ = plan.end(state(.catchUp, .done, place: "Google Drive"), now: t0)
        XCTAssertNotNil(plan.finish())
    }

    // MARK: - Observer

    private final class FakePresenter: SyncLiveActivityPresenting {
        var calls: [String] = []
        var last: Content?
        let ended = XCTestExpectation(description: "ended")
        func start(_ content: Content) { calls.append("start"); last = content }
        func update(_ content: Content) { calls.append("update:\(content.step.rawValue)"); last = content }
        func end(_ content: Content) { calls.append("end"); last = content; ended.fulfill() }
        func endLeftovers() { calls.append("leftovers") }
    }

    func testTheObserverFollowsTheHubAndEndsAfterTheDelay() {
        let hub = SyncActivityHub()
        let presenter = FakePresenter()
        let observer = SyncLiveActivityObserver(presenter: presenter, endDelay: 0.05, minUpdateInterval: 0)
        observer.register(hub: hub)
        observer.register(hub: hub)

        SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .catchUp, userStarted: false), hub: hub)
            .finish(failure: nil)
        observer.waitForIdle()
        XCTAssertEqual(presenter.calls, ["leftovers"], "a small run shows nothing; leftovers are ended once")

        let run = SyncActivityRun(state: SyncActivityState(place: "Google Drive", kind: .move, userStarted: true), hub: hub)
        run.handle(.sending(sent: 5, total: 10))
        run.finish(failure: nil)
        wait(for: [presenter.ended], timeout: 2)
        XCTAssertEqual(presenter.calls, ["leftovers", "start", "update:sending", "update:done", "end"])
        XCTAssertEqual(presenter.last?.places, ["Google Drive"])
    }
}
