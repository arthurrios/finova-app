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
        XCTAssertEqual(content.clouds.last?.count, big)
        XCTAssertNil(content.fraction)

        var saving = SyncLiveActivityPlan()
        _ = saving.start(state(.catchUp, .starting), now: t0)
        guard case .start(let saved)? = saving.progress(state(.catchUp, .saving(saved: 500, total: 4_000)), now: t0) else {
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

    // MARK: - Two clouds, one row each (Arthur, 2026-12-11)

    func testBothCloudsShowFromTheStartEachWithItsOwnProgress() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        XCTAssertNil(plan.plan(["iCloud", "Google Drive"], now: t0), "nothing shows before a big run")
        guard case .start(let first)? = plan.start(state(.first, .starting), now: t0) else {
            return XCTFail("a first sync shows")
        }
        XCTAssertEqual(first.clouds.map(\.place), ["iCloud", "Google Drive"])
        XCTAssertEqual(first.clouds.map(\.step), [.connecting, .waiting], "Drive waits for its turn")

        guard case .update(let sending)? = plan.progress(state(.first, .sending(sent: 620, total: 1_240)), now: t0) else {
            return XCTFail("progress shows")
        }
        XCTAssertEqual(sending.clouds[0].fraction, 0.5)
        XCTAssertEqual(sending.clouds[0].count, 620)
        XCTAssertEqual(sending.clouds[0].total, 1_240)
        XCTAssertEqual(sending.fraction, 0, "the compact island shows the lower %: Drive has not started")

        guard case .update(let icloudDone)? = plan.end(state(.first, .done), now: t0) else {
            return XCTFail("iCloud's done shows")
        }
        XCTAssertEqual(icloudDone.clouds.map(\.step), [.done, .waiting])
        XCTAssertFalse(icloudDone.isFinished, "the pass goes on")
        XCTAssertFalse(plan.isEnding)
        XCTAssertNil(plan.finish(), "the activity stays for the waiting cloud")

        _ = plan.start(state(.catchUp, .starting, place: "Google Drive"), now: t0)
        guard case .update(let drive)? = plan.progress(
            state(.catchUp, .sending(sent: 100, total: 400), place: "Google Drive"), now: t0) else {
            return XCTFail("a small second cloud still shows inside the live activity")
        }
        XCTAssertEqual(drive.clouds.map(\.step), [.done, .sending])
        XCTAssertEqual(drive.fraction, 0.25, "the lower %: iCloud is at 100%")
        XCTAssertEqual(drive.kind, .first, "the pass is a first sync")

        guard case .update(let done)? = plan.end(state(.catchUp, .done, place: "Google Drive"), now: t0) else {
            return XCTFail("done shows")
        }
        XCTAssertEqual(done.step, .done)
        XCTAssertTrue(plan.isEnding)
        XCTAssertEqual(plan.finish(), .end(done))
    }

    func testOneCloudFailsTheOtherGoesOn() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        _ = plan.plan(["iCloud", "Google Drive"], now: t0)
        _ = plan.start(state(.move, .starting), now: t0)
        _ = plan.end(state(.move, .failed(reason: "rate limited")), now: t0)
        XCTAssertFalse(plan.isEnding)
        _ = plan.start(state(.move, .starting, place: "Google Drive"), now: t0)
        guard case .update(let content)? = plan.progress(
            state(.move, .saving(saved: 30, total: 100), place: "Google Drive"), now: t0) else {
            return XCTFail("Drive shows")
        }
        XCTAssertEqual(content.clouds.map(\.step), [.failed, .saving])
        XCTAssertEqual(content.fraction, 0.3, "a failed cloud does not pull the % down")
        guard case .update(let end)? = plan.end(state(.move, .done, place: "Google Drive"), now: t0) else {
            return XCTFail("end shows")
        }
        XCTAssertEqual(end.step, .failed, "one cloud failed: the pass did not fully work")
    }

    func testACloudThatNeverStartedLeavesWhenThePassEnds() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        _ = plan.plan(["iCloud", "Google Drive"], now: t0)
        _ = plan.start(state(.first, .starting), now: t0)
        _ = plan.end(state(.first, .done), now: t0)
        XCTAssertFalse(plan.isEnding)
        // iOS stopped the background run before Drive's turn.
        guard case .update(let content)? = plan.finishPlan(now: t0) else { return XCTFail("the rows change") }
        XCTAssertEqual(content.places, ["iCloud"])
        XCTAssertEqual(content.step, .done)
        XCTAssertTrue(plan.isEnding)
        XCTAssertNotNil(plan.finish())
    }

    // MARK: - A second cloud's first read is a check, not a second big download

    func testTheKindOfARunComesFromWhatThisDeviceAlreadyRead() {
        XCTAssertEqual(SyncActivityState.Kind.forRun(placePulled: false, anyPlacePulled: false), .first)
        XCTAssertEqual(SyncActivityState.Kind.forRun(placePulled: false, anyPlacePulled: true), .check)
        XCTAssertEqual(SyncActivityState.Kind.forRun(placePulled: true, anyPlacePulled: true), .catchUp)
    }

    func testAFirstPullThenTheOtherCloudsFullReReadIsOneActivityWithTheSecondChecking() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        _ = plan.plan(["iCloud", "Google Drive"], now: t0)
        guard case .start? = plan.start(state(.first, .starting), now: t0) else { return XCTFail("the first pull shows") }
        _ = plan.progress(state(.first, .downloading(received: 2_739)), now: t0)
        _ = plan.end(state(.first, .done), now: t0)

        let drive = "Google Drive"
        guard case .update(let checking)? = plan.start(state(.check, .starting, place: drive), now: t0) else {
            return XCTFail("the live activity shows the second cloud")
        }
        XCTAssertEqual(checking.clouds.map(\.step), [.done, .checking])
        guard case .update(let reading)? = plan.progress(state(.check, .downloading(received: 2_739), place: drive), now: t0)
                ?? plan.progress(state(.check, .saving(saved: 100, total: 2_739), place: drive), now: t0) else {
            return XCTFail("progress inside the live activity")
        }
        XCTAssertEqual(reading.clouds[1].step, .checking, "no 'N received' for a check")
        XCTAssertEqual(reading.clouds[1].count, 0)
        XCTAssertEqual(reading.kind, .first, "the pass is still the first sync, not a second one")
        guard case .update(let done)? = plan.end(state(.check, .done, place: drive), now: t0) else {
            return XCTFail("done shows")
        }
        XCTAssertEqual(done.step, .done)
        XCTAssertEqual(plan.finish(), .end(done), "one activity, ended normally")
    }

    func testASecondCloudsReReadAloneNeverShows() {
        // The other cloud's first pull ended in an earlier run.
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        let drive = "Google Drive"
        XCTAssertNil(plan.plan([drive], now: t0))
        XCTAssertNil(plan.start(state(.check, .starting, place: drive), now: t0))
        XCTAssertNil(plan.progress(state(.check, .downloading(received: 50_000), place: drive), now: t0))
        XCTAssertNil(plan.progress(state(.check, .saving(saved: 1, total: 50_000), place: drive), now: t0))
        XCTAssertNil(plan.end(state(.check, .done, place: drive), now: t0))
        XCTAssertNil(plan.finishPlan(now: t0))
        XCTAssertFalse(plan.isLive)
    }

    func testARealCatchUpOnAnAlreadyPulledCloudIsStillBig() {
        var plan = SyncLiveActivityPlan(minUpdateInterval: 0)
        XCTAssertNil(plan.start(state(.catchUp, .starting, place: "Google Drive"), now: t0))
        guard case .start(let content)? = plan.progress(
            state(.catchUp, .downloading(received: SyncProgressScreen.minIncoming + 1), place: "Google Drive"), now: t0) else {
            return XCTFail("more than the threshold of real changes shows")
        }
        XCTAssertEqual(content.clouds.last?.step, .receiving)
    }

    func testTheContentStaysFarUnderTheActivityKitLimit() throws {
        let content = Content(kind: .first, clouds: [
            .init(place: "iCloud", step: .sending, count: 1_234_567, total: 9_999_999, fraction: 0.123456789),
            .init(place: "Google Drive", step: .saving, count: 1_234_567, total: 9_999_999, fraction: 0.987654321),
        ])
        let bytes = try JSONEncoder().encode(content).count
        XCTAssertLessThan(bytes, 400, "iOS allows 4 KB per update")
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

    func testThePassFromTheHubKeepsOneActivityForBothClouds() {
        let hub = SyncActivityHub()
        let presenter = FakePresenter()
        let observer = SyncLiveActivityObserver(presenter: presenter, endDelay: 0.05, minUpdateInterval: 0)
        observer.register(hub: hub)

        hub.plan(["iCloud", "Google Drive"])
        let icloud = SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .first, userStarted: true), hub: hub)
        icloud.finish(failure: nil)
        let drive = SyncActivityRun(state: SyncActivityState(place: "Google Drive", kind: .first, userStarted: true), hub: hub)
        drive.handle(.sending(sent: 5, total: 10))
        drive.finish(failure: nil)
        hub.finishPlan()
        wait(for: [presenter.ended], timeout: 2)
        XCTAssertEqual(presenter.calls.filter { $0 == "start" }.count, 1, "one activity for the pass")
        XCTAssertEqual(presenter.calls.last, "end")
        XCTAssertEqual(presenter.last?.places, ["iCloud", "Google Drive"])
        XCTAssertEqual(presenter.last?.step, .done)
    }
}
