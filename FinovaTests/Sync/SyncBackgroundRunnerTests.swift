//
//  SyncBackgroundRunnerTests.swift
//  FinovaTests
//
//  Which background help a sync run gets (continued task, resume later, or nothing more), and that
//  a run told to stop ends at a batch edge with its pull position kept.
//

import XCTest
@testable import Finova

final class SyncBackgroundRunnerTests: XCTestCase {

    // MARK: Fakes

    private final class FakeHandle: SyncContinuedTaskHandle {
        var expirationHandler: (() -> Void)?
        var progress: [(Int64, Int64)] = []
        var subtitles: [String] = []
        var completed: Bool?
        var completeCalls = 0
        func setProgress(completed: Int64, total: Int64) { progress.append((completed, total)) }
        func update(title: String, subtitle: String) { subtitles.append(subtitle) }
        func complete(success: Bool) { completed = success; completeCalls += 1 }
    }

    private final class FakeSystem: SyncBackgroundSystem {
        var continuedAvailable = true
        var submitFails = false
        /// Start the continued task at once (as iOS does with the `.fail` strategy).
        var launchAtOnce = true
        var shortBegun: [String] = []
        var shortEnded: [Int] = []
        var shortExpirations: [() -> Void] = []
        var continuedSubmitted = 0
        var resumeScheduled = 0
        var pendingLaunch: ((SyncContinuedTaskHandle) -> Void)?
        let handle = FakeHandle()

        func beginShortTask(name: String, expiration: @escaping () -> Void) -> Int {
            shortBegun.append(name)
            shortExpirations.append(expiration)
            return shortBegun.count
        }
        func endShortTask(_ token: Int) { shortEnded.append(token) }
        func submitContinued(title: String, subtitle: String,
                             launch: @escaping (SyncContinuedTaskHandle) -> Void) throws {
            if submitFails { throw SyncBackgroundError.notAvailable }
            continuedSubmitted += 1
            if launchAtOnce { launch(handle) } else { pendingLaunch = launch }
        }
        func scheduleResume() throws { resumeScheduled += 1 }
    }

    private func makeRunner(_ system: FakeSystem) -> (SyncBackgroundRunner, SyncActivityHub) {
        let hub = SyncActivityHub()
        return (SyncBackgroundRunner(system: system, hub: hub), hub)
    }

    private let unfinished = SyncBackgroundOutcome(stoppedEarly: false, failed: true, workLeft: true)

    // MARK: Policy

    func testPolicyChoosesContinuedOnlyForUserStartedRunsWhereAvailable() {
        XCTAssertEqual(SyncBackgroundPolicy.plan(userStarted: true, continuedAvailable: true), .continued)
        let byHand: Set<String> = ["sync now"]
        XCTAssertTrue(SyncBackgroundPolicy.mayContinue(reason: "sync now", userStartedReasons: byHand, appActive: false))
        XCTAssertTrue(SyncBackgroundPolicy.mayContinue(reason: "local edit", userStartedReasons: byHand, appActive: true))
        XCTAssertFalse(SyncBackgroundPolicy.mayContinue(reason: "local edit", userStartedReasons: byHand, appActive: false))
        for reason in ["poll", "push", "background", "launch"] {
            XCTAssertFalse(SyncBackgroundPolicy.mayContinue(reason: reason, userStartedReasons: byHand, appActive: true), reason)
        }
        XCTAssertEqual(SyncBackgroundPolicy.plan(userStarted: false, continuedAvailable: true), .short,
                       "automatic runs never ask for a continued task")
        XCTAssertEqual(SyncBackgroundPolicy.plan(userStarted: true, continuedAvailable: false), .short,
                       "before iOS 26 every run uses the short time")
    }

    func testPolicyResumesOnlyUnfinishedWork() {
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: .init(stoppedEarly: true, failed: false, workLeft: true)), .resume)
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: .init(stoppedEarly: false, failed: true, workLeft: true)), .resume)
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: .init(stoppedEarly: false, failed: false, workLeft: false)), .plain)
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: .init(stoppedEarly: true, failed: true, workLeft: false)), .plain,
                       "sync off or signed out: a later run could do nothing")
        XCTAssertEqual(SyncBackgroundPolicy.followUp(after: .init(stoppedEarly: false, failed: false, workLeft: true)), .plain,
                       "a run that ended normally leaves new edits to the next normal run")
    }

    func testContinuedIdentifierFollowsTheInfoPlistEntry() {
        let bundle = "com.arthurrios.FinanceApp.synctest"
        XCTAssertEqual(SyncBackgroundPolicy.continuedIdentifier(
            permitted: ["\(bundle).sync.continued.*"], bundleID: bundle, unique: "ab12"), "\(bundle).sync.continued.ab12")
        XCTAssertEqual(SyncBackgroundPolicy.continuedIdentifier(
            permitted: ["\(bundle).sync.continued"], bundleID: bundle, unique: "ab12"), "\(bundle).sync.continued")
        XCTAssertNil(SyncBackgroundPolicy.continuedIdentifier(permitted: ["\(bundle).sync.resume"], bundleID: bundle, unique: "x"))
        XCTAssertEqual(SyncBackgroundPolicy.resumeIdentifier(permitted: ["\(bundle).sync.resume"], bundleID: bundle),
                       "\(bundle).sync.resume")
    }

    func testProgressNeverGoesBackAndStaysBelowTheEndUntilTheRunEnds() {
        var units: Int64 = 0
        var seen: [Int64] = []
        let phases: [SyncActivityState.Phase] = [
            .starting, .downloading(received: 500), .downloading(received: 5000),
            .saving(saved: 500, total: 5000), .saving(saved: 5000, total: 5000),
            .sending(sent: 100, total: 200), .done,
            // A second cloud in the same run starts again from zero: the bar must not jump back.
            .starting, .sending(sent: 0, total: 10),
        ]
        for phase in phases {
            units = SyncBackgroundPolicy.units(for: phase, previous: units)
            seen.append(units)
        }
        XCTAssertEqual(seen, seen.sorted(), "never goes back")
        XCTAssertLessThan(seen.max()!, SyncBackgroundPolicy.totalUnits)
        XCTAssertGreaterThan(seen[2], seen[1], "downloading still moves without a known total")
    }

    func testResumeTaskRunsOnlyAfterASignedInScreenAndBeforeAnyOtherScreen() {
        XCTAssertTrue(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: true, lastScreenWasSignedIn: true, screenShownWithoutSession: false),
            "background launch after the dashboard: runs, even if iOS connected a scene")
        XCTAssertFalse(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: true, lastScreenWasSignedIn: false, screenShownWithoutSession: false),
            "last screen was the login or a logout")
        XCTAssertFalse(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: true, lastScreenWasSignedIn: true, screenShownWithoutSession: true),
            "the app came to the front on the splash or login in this launch")
        XCTAssertFalse(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: false, lastScreenWasSignedIn: true, screenShownWithoutSession: false),
            "only the resume task may run without a screen")
    }

    func testAPushRunFollowsTheSameRuleAsTheResumeTask() {
        let push = SyncBackgroundPolicy.isScreenlessRun(inResumeTask: false, inPushRun: true)
        XCTAssertTrue(push)
        XCTAssertTrue(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: push, lastScreenWasSignedIn: true, screenShownWithoutSession: false),
            "a push launched the app in the background after the dashboard: the group run goes on")
        XCTAssertFalse(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: push, lastScreenWasSignedIn: false, screenShownWithoutSession: false),
            "last screen was the login: no run")
        XCTAssertFalse(SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: push, lastScreenWasSignedIn: true, screenShownWithoutSession: true),
            "the app is on the splash or the login now: no run")
        XCTAssertFalse(SyncBackgroundPolicy.isScreenlessRun(inResumeTask: false, inPushRun: false),
                       "a poll or a timer run still needs the signed-in screen")
    }

    // MARK: Runner

    func testPanelShowsWhichPathKeptEachRunAlive() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "t", userStarted: true) { SyncBackgroundOutcome() }
        runner.protect(title: "t", userStarted: false) { self.unfinished }
        XCTAssertEqual(runner.lastPath, "you started: continued started; automatic: short + resume",
                       "the automatic run after a lock does not hide the user's run")

        let refused = FakeSystem()
        refused.submitFails = true
        let (runner2, _) = makeRunner(refused)
        runner2.protect(title: "t", userStarted: true) { SyncBackgroundOutcome() }
        XCTAssertTrue(runner2.lastPath.hasPrefix("you started: continued refused"), runner2.lastPath)

        let late = FakeSystem()
        late.launchAtOnce = false
        let (runner3, _) = makeRunner(late)
        runner3.protect(title: "t", userStarted: true) { SyncBackgroundOutcome() }
        XCTAssertTrue(runner3.lastPath.hasPrefix("you started: continued not started by iOS"), runner3.lastPath)
    }

    func testUserStartedRunGetsAContinuedTaskThatFollowsTheProgress() {
        let system = FakeSystem()
        let (runner, hub) = makeRunner(system)
        let outcome = runner.protect(title: "Nituva sync", userStarted: true) {
            let run = SyncActivityRun(state: SyncActivityState(place: "iCloud", kind: .first, userStarted: true), hub: hub)
            run.handle(.sending(sent: 50, total: 100))
            run.finish(failure: nil)
            return SyncBackgroundOutcome()
        }
        XCTAssertEqual(outcome, SyncBackgroundOutcome())
        XCTAssertEqual(system.continuedSubmitted, 1)
        XCTAssertEqual(system.resumeScheduled, 0)
        XCTAssertEqual(system.handle.completed, true)
        XCTAssertEqual(system.handle.progress.last?.0, SyncBackgroundPolicy.totalUnits, "full bar at the end")
        XCTAssertTrue(system.handle.subtitles.contains("Sending 50 of 100"))
        XCTAssertEqual(system.shortEnded.count, 1, "the short time is given back")
    }

    func testAutomaticRunUsesOnlyTheShortTimeAndResumesWhenUnfinished() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: false) { self.unfinished }
        XCTAssertEqual(system.continuedSubmitted, 0)
        XCTAssertEqual(system.shortBegun.count, 1)
        XCTAssertEqual(system.resumeScheduled, 1)
    }

    func testAutomaticRunThatEndsLeavesNoTask() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: false) { SyncBackgroundOutcome() }
        XCTAssertEqual(system.continuedSubmitted, 0)
        XCTAssertEqual(system.resumeScheduled, 0)
        XCTAssertEqual(system.shortEnded.count, 1)
    }

    func testOlderIOSFallsBackToShortTimeAndResumeForUserStartedRuns() {
        let system = FakeSystem()
        system.continuedAvailable = false
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: true) { self.unfinished }
        XCTAssertEqual(system.continuedSubmitted, 0)
        XCTAssertEqual(system.resumeScheduled, 1)
    }

    func testRefusedContinuedTaskStillResumesLater() {
        let system = FakeSystem()
        system.submitFails = true
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: true) { self.unfinished }
        XCTAssertEqual(system.resumeScheduled, 1)
        XCTAssertNil(system.handle.completed)
    }

    func testContinuedExpiryStopsTheRunAndResumesLater() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        let outcome = runner.protect(title: "Nituva sync", userStarted: true) {
            XCTAssertFalse(runner.shouldStop)
            system.handle.expirationHandler?()
            XCTAssertTrue(runner.shouldStop, "the run sees the stop at its next batch edge")
            return SyncBackgroundOutcome(workLeft: true)
        }
        XCTAssertTrue(outcome.stoppedEarly)
        XCTAssertEqual(system.handle.completed, false)
        XCTAssertEqual(system.resumeScheduled, 1)
        XCTAssertFalse(runner.shouldStop, "the stop ends with the run")
    }

    func testPushCompletionGoesOnceAndBeforeIOSsLimit() {
        var calls = 0
        let completion = PushCompletion { calls += 1 }
        XCTAssertFalse(completion.isFinished)
        XCTAssertTrue(completion.finish(), "the deadline (or the run's end) sends it")
        XCTAssertTrue(completion.isFinished, "a running group pass sees this and stops at its next group")
        XCTAssertFalse(completion.finish(), "the other one finds it already sent")
        XCTAssertEqual(calls, 1)
        XCTAssertLessThan(PushCompletion.deadline, 30, "iOS gives a push about 30 s")
    }

    func testAHungCloudCallEndsWithATimeout() {
        let started = Date()
        let expectation = expectation(description: "returns")
        var hungError: Error?
        var answered: Int?
        DispatchQueue.global().async {
            do {
                _ = try GroupCloudWait.run(timeout: 0.2) { () async throws -> Int in
                    try? await Task.sleep(for: .seconds(5))
                    return 1
                }
            } catch { hungError = error }
            answered = try? GroupCloudWait.run(timeout: 2) { 7 }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 4)
        XCTAssertTrue(hungError is GroupCloudWait.TimedOut)
        XCTAssertEqual(answered, 7, "a call that answers in time is unchanged")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    /// The member's phone of 2026-12-31: one iCloud call never answered, and sync loaded for good.
    /// Slow work that still reports goes on; work that went silent ends.
    func testSlowWorkThatReportsGoesOnAndSilentWorkEnds() {
        let done = expectation(description: "returns")
        var slow: Int?
        var silentError: Error?
        var silentTook: TimeInterval = 0
        DispatchQueue.global().async {
            slow = try? GroupCloudWait.run(timeout: 0.3, lastSign: { Date() }) { () async throws -> Int in
                try await Task.sleep(for: .seconds(1))
                return 1
            }
            let started = Date()
            let lastSign = started.addingTimeInterval(0.2)
            do {
                _ = try GroupCloudWait.run(timeout: 0.3, lastSign: { lastSign }) { () async throws -> Int in
                    try? await Task.sleep(for: .seconds(5))
                    return 1
                }
            } catch { silentError = error }
            silentTook = Date().timeIntervalSince(started)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(slow, 1)
        XCTAssertTrue(silentError is GroupCloudWait.TimedOut)
        XCTAssertGreaterThan(silentTook, 0.4, "the limit counts from the last sign")
        XCTAssertLessThan(silentTook, 3)
    }

    func testAHungCloudCallIsShownAsAProblemAndRetried() {
        let error = GroupCloudWait.TimedOut()
        XCTAssertEqual(SyncCloudProblem.classify(error), .other("iCloud did not answer in time"))
        XCTAssertEqual(CloudAccountEraser.classify(error), .offline)
    }

    func testContinuedExpiryCompletesTheTaskAtOnceEvenIfTheRunHangs() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: true) {
            system.handle.expirationHandler?()
            // The run is still inside a slow cloud call here.
            XCTAssertEqual(system.handle.completed, false, "iOS gets the task back before the run returns")
            XCTAssertEqual(system.handle.completeCalls, 1)
            return SyncBackgroundOutcome(workLeft: true)
        }
        XCTAssertEqual(system.handle.completeCalls, 1, "completed once, not again at the end of the run")
        XCTAssertEqual(system.resumeScheduled, 1, "the rest goes to the resume task")
    }

    func testShortTimeExpiryDoesNotStopARunThatHoldsAContinuedTask() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: true) {
            system.shortExpirations.first?()
            XCTAssertFalse(runner.shouldStop)
            return SyncBackgroundOutcome()
        }
        let system2 = FakeSystem()
        let (runner2, _) = makeRunner(system2)
        runner2.protect(title: "Nituva sync", userStarted: false) {
            system2.shortExpirations.first?()
            XCTAssertTrue(runner2.shouldStop, "without a continued task the run must stop")
            return SyncBackgroundOutcome()
        }
    }

    func testAContinuedTaskThatStartsAfterTheRunEndedIsClosedAtOnce() {
        let system = FakeSystem()
        system.launchAtOnce = false
        let (runner, _) = makeRunner(system)
        runner.protect(title: "Nituva sync", userStarted: true) { SyncBackgroundOutcome() }
        system.pendingLaunch?(system.handle)
        XCTAssertEqual(system.handle.completed, true)
    }

    func testNestedRunIsOwnedByTheOuterRun() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        runner.protect(title: "outer", userStarted: false) {
            runner.protect(title: "inner", userStarted: true) { self.unfinished }
            return SyncBackgroundOutcome()
        }
        XCTAssertEqual(system.shortBegun, ["outer"])
        XCTAssertEqual(system.continuedSubmitted, 0)
        XCTAssertEqual(system.resumeScheduled, 0)
    }

    func testHoldIsReleasedOnceAndItsExpiryStopsTheRun() {
        let system = FakeSystem()
        let (runner, _) = makeRunner(system)
        let release = runner.hold(name: "Nituva sync")
        release()
        release()
        XCTAssertEqual(system.shortEnded, [1])
    }

    // MARK: Session stop at a batch edge

    func testAStoppedRunKeepsWholePagesAndItsPullPosition() throws {
        let cloud = FakeSyncCloud()
        cloud.marker = "acct"
        for i in 0..<5 {
            cloud.put(SyncRowKey(table: "transactions", id: "t\(i)"),
                      SyncRowState(values: ["title": .text("row \(i)")],
                                   clocks: ["title": HybridLogicalClock(millis: 1_000 + Int64(i), counter: 0, device: "0000000b")]))
        }
        let store = InMemorySyncStore(account: "acct", firstPullDone: true, pullToken: nil)
        let session = SyncSession(store: store, cloud: cloud, clock: HybridLogicalClockGenerator(device: "0000000a"), pageSize: 2)
        var options = SyncRunOptions()
        var saves = 0
        session.onProgress = { if case .saving = $0 { saves += 1 } }
        options.shouldStop = { saves >= 1 }
        let report = try session.run(options)
        XCTAssertEqual(report.status, .interrupted)
        XCTAssertEqual(store.rows.count, 2, "one whole page saved, no half page")
        XCTAssertEqual(store.pullToken, "2", "the pull position matches what was saved")

        let rest = try session.run()
        XCTAssertEqual(rest.status, .ok)
        XCTAssertEqual(store.rows.count, 5, "the next run goes on from there")
    }

    func testAStoppedUploadMarksOnlyWholeBatchesSent() throws {
        let cloud = FakeSyncCloud()
        cloud.marker = "acct"
        let store = InMemorySyncStore(account: "acct", firstPullDone: true, pullToken: nil)
        for i in 0..<5 {
            store.write(SyncRowKey(table: "transactions", id: "t\(i)"), ["title": .text("row \(i)")],
                        clock: HybridLogicalClock(millis: 2_000 + Int64(i), counter: 0, device: "0000000a"))
        }
        let session = SyncSession(store: store, cloud: cloud, clock: HybridLogicalClockGenerator(device: "0000000a"),
                                  pushBatchSize: 2)
        var options = SyncRunOptions()
        var sent = 0
        session.onProgress = { if case .sending(let n, _) = $0 { sent = n } }
        options.shouldStop = { sent >= 2 }
        let report = try session.run(options)
        XCTAssertEqual(report.status, .interrupted)
        XCTAssertEqual(cloud.rows.count, 2)
        XCTAssertEqual(store.dirtyChanges().count, 3, "unsent rows stay marked for the next run")
    }
}
