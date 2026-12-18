//
//  SyncBackgroundRunner.swift
//  Finova
//
//  Keeps a sync run going after the app closes (plan 2026-12-11, track B).
//
//  - A run the user started (first sync, a cloud move, "Sync now", test-panel commands) asks iOS 26+
//    for a BGContinuedProcessingTask. iOS keeps it running after the app closes and shows its
//    progress, which comes from SyncActivityHub.
//  - The run after a local edit, when it starts with the app in front, asks for it too (Arthur
//    chose this 2026-12-14). If the app leaves before the edit's run starts, the run starts at once
//    (willResignActive) so the request is still made from the front.
//  - Every other run (launch, the 30 s check, a push, the app going away) and every
//    run on iOS before 26 holds the short background time (`beginBackgroundTask`, about 30 s). If
//    the run does not end in that time, a BGProcessingTask (`.sync.resume`) finishes it later,
//    when iOS chooses (often on charge and Wi-Fi). No promise on timing.
//  - When iOS takes the time away, the run stops at the next batch edge (SyncRunOptions.shouldStop):
//    pages are saved whole with their pull position, sent batches are marked sent.
//
//  Apple rule (BGTaskRequest.h, iOS 26 SDK): a continued-task identifier ought to use wildcard
//  notation, `<bundle id>.<context>.*` in BGTaskSchedulerPermittedIdentifiers, and each request
//  submits `<bundle id>.<context>.<unique>`. The request is made "on behalf of the currently
//  foregrounded app", so it is submitted only from a run the user started on screen.
//
//  All work stays on the sync queue: this file only adds bookkeeping around a run.
//

import BackgroundTasks
import Foundation
import UIKit

/// How a run is kept alive.
enum SyncBackgroundPlan: Equatable {
    /// iOS 26+: a continued task. iOS keeps the run going after the app closes.
    case continued
    /// The short background time (about 30 s). If the run does not end, it resumes later.
    case short
}

/// What is left to do after a run.
enum SyncBackgroundFollowUp: Equatable {
    /// The run ended, or there is nothing a later run could do: no extra task.
    case plain
    /// The run stopped early or failed with work left: a BGProcessingTask finishes it later.
    case resume
}

/// What one run left behind, for the follow-up choice.
struct SyncBackgroundOutcome: Equatable {
    /// The run stopped at a batch edge before the end (iOS took the time away).
    var stoppedEarly = false
    /// The run ended with an error (offline, iCloud busy, Drive 5xx...).
    var failed = false
    /// A cloud (or a family group) failed because there was no internet. `failed` is set too.
    /// SyncNetworkWaiter then waits for the network to come back.
    var offline = false
    /// After the run: unsent changes, or the first full download not done. False when sync is off,
    /// paused, signed out or not a test login: a later run could do nothing either.
    var workLeft = false
}

/// The pure rules. Tested in SyncBackgroundRunnerTests.
enum SyncBackgroundPolicy {
    static func plan(userStarted: Bool, continuedAvailable: Bool) -> SyncBackgroundPlan {
        userStarted && continuedAvailable ? .continued : .short
    }

    /// Runs that may ask for the continued task: the ones the user started by hand, and the run
    /// after a local edit while the app is in front (or just leaving it). Arthur chose this
    /// 2026-12-14. Note: Apple means continued tasks for work the user started; App Review may
    /// question one after every edit.
    static func mayContinue(reason: String, userStartedReasons: Set<String>, appActive: Bool) -> Bool {
        if userStartedReasons.contains(reason) { return true }
        return reason == "local edit" && appActive
    }

    static func followUp(after outcome: SyncBackgroundOutcome) -> SyncBackgroundFollowUp {
        guard outcome.workLeft else { return .plain }
        return outcome.stoppedEarly || outcome.failed ? .resume : .plain
    }

    /// The identifier to submit a continued task with, from the Info.plist list. A wildcard entry
    /// (`…sync.continued.*`) gives a new identifier per request; an exact entry is used as is.
    /// Nil when the list has neither: no continued task then.
    static func continuedIdentifier(permitted: [String], bundleID: String, unique: String) -> String? {
        let base = "\(bundleID).sync.continued"
        if permitted.contains(base + ".*") { return "\(base).\(unique)" }
        if permitted.contains(base) { return base }
        return nil
    }

    /// A resume task has no screen. It may sync without a signed-in screen only when the app last
    /// showed one (not the login, not a logout) and has not come to the front in this launch
    /// without one (the splash may wait for Face ID).
    static func resumeMayRun(inResumeTask: Bool, lastScreenWasSignedIn: Bool, screenShownWithoutSession: Bool) -> Bool {
        inResumeTask && lastScreenWasSignedIn && !screenShownWithoutSession
    }

    /// A run with no screen of its own: a resume task, or a push that woke (or launched) the app.
    /// Both follow `resumeMayRun`.
    static func isScreenlessRun(inResumeTask: Bool, inPushRun: Bool) -> Bool { inResumeTask || inPushRun }

    static func resumeIdentifier(permitted: [String], bundleID: String) -> String? {
        let id = "\(bundleID).sync.resume"
        return permitted.contains(id) ? id : nil
    }

    /// Progress units out of `totalUnits`, for the system progress bar. Never goes back, and stays
    /// below the total until the whole run ends (a run may sync two clouds one after the other).
    /// Download has no known total, so it creeps toward 30 %; save is 30–70 %; send 70–99 %.
    static let totalUnits: Int64 = 1000

    static func units(for phase: SyncActivityState.Phase, previous: Int64) -> Int64 {
        func share(_ done: Int, _ total: Int) -> Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
        let value: Double
        switch phase {
        case .starting: value = 10
        case .downloading(let received): value = 10 + 290 * Double(received) / Double(received + 1000)
        case .saving(let saved, let total): value = 300 + 400 * share(saved, total)
        case .sending(let sent, let total): value = 700 + 290 * share(sent, total)
        case .done, .failed: value = 990
        }
        return max(previous, min(totalUnits - 10, Int64(value)))
    }

    /// The line under the title, in plain words.
    static func subtitle(for state: SyncActivityState) -> String {
        let number = { (n: Int) in NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal) }
        switch state.phase {
        case .starting: return "Starting"
        case .downloading(let received): return "Downloading \(number(received))"
        case .saving(let saved, let total): return "Saving \(number(saved)) of \(number(total))"
        case .sending(let sent, let total): return "Sending \(number(sent)) of \(number(total))"
        case .done: return "Done"
        case .failed: return "Stopped"
        }
    }
}

// MARK: - Push completion

/// A push's completion handler, called once: when the run ends, or at the deadline if the run is
/// still going. iOS gives a push about 30 s and ends an app that does not answer in time.
final class PushCompletion: @unchecked Sendable {
    /// When the completion goes at the latest, under iOS's ~30 s.
    static let deadline: TimeInterval = 25

    private let lock = NSLock()
    private var done: (() -> Void)?

    init(_ done: @escaping () -> Void) { self.done = done }

    var isFinished: Bool { lock.withLock { done == nil } }

    /// Calls the completion if nobody did yet. True when this call sent it.
    @discardableResult
    func finish() -> Bool {
        let pending: (() -> Void)? = lock.withLock {
            defer { done = nil }
            return done
        }
        pending?()
        return pending != nil
    }
}

// MARK: - System seam

/// A running continued task, as the runner sees it.
protocol SyncContinuedTaskHandle: AnyObject {
    var expirationHandler: (() -> Void)? { get set }
    func setProgress(completed: Int64, total: Int64)
    func update(title: String, subtitle: String)
    func complete(success: Bool)
}

/// What the runner asks of iOS. The app uses `SystemSyncBackgroundTasks`; tests use a fake.
protocol SyncBackgroundSystem: AnyObject {
    var continuedAvailable: Bool { get }
    func beginShortTask(name: String, expiration: @escaping () -> Void) -> Int
    func endShortTask(_ token: Int)
    /// Submits a continued task. `launch` is called (any thread) once iOS starts it.
    func submitContinued(title: String, subtitle: String,
                         launch: @escaping (SyncContinuedTaskHandle) -> Void) throws
    func scheduleResume() throws
}

// MARK: - Runner

final class SyncBackgroundRunner: SyncActivityObserver {
    private final class Job {
        let id = UUID()
        let userStarted: Bool
        var stop = false
        var handle: SyncContinuedTaskHandle?
        var units: Int64 = 0
        init(userStarted: Bool) { self.userStarted = userStarted }
    }

    private let system: SyncBackgroundSystem
    private let lock = NSLock()
    private var job: Job?
    /// Short holds that bridge the hop onto the sync queue (`hold`).
    private var holds: Set<Int> = []
    private var lastUserPath = "none yet"
    private var lastAutoPath = "none yet"

    /// What kept the last runs alive, for the test panel: "continued started", "continued refused
    /// (…)", "continued not started by iOS", "short", plus "+ resume" when a resume task was set.
    /// The last user-started run and the last automatic run are kept apart: locking the phone
    /// starts an automatic run right after the user's.
    var lastPath: String { lock.withLock { "you started: \(lastUserPath); automatic: \(lastAutoPath)" } }
    private func setPath(_ text: String, userStarted: Bool) {
        lock.withLock { if userStarted { lastUserPath = text } else { lastAutoPath = text } }
    }

    init(system: SyncBackgroundSystem, hub: SyncActivityHub = .shared) {
        self.system = system
        hub.add(self)
    }

    /// True once iOS asked to stop: the current run stops at the next batch edge.
    var shouldStop: Bool { lock.withLock { job?.stop ?? false } }

    /// iOS took the time away (an expiration handler).
    func requestStop() { lock.withLock { job?.stop = true } }

    /// The short time ran out. A run that holds a continued task goes on.
    private func stopUnlessContinued() { lock.withLock { if let job, job.handle == nil { job.stop = true } } }

    /// Runs `body` on the calling queue (the sync queue) and keeps it alive in the background.
    /// A call inside another protected run just runs `body`: the outer run owns the tasks.
    @discardableResult
    func protect(title: String, userStarted: Bool, _ body: () -> SyncBackgroundOutcome) -> SyncBackgroundOutcome {
        let current = Job(userStarted: userStarted)
        let isOuter: Bool = lock.withLock {
            guard job == nil else { return false }
            job = current
            return true
        }
        guard isOuter else { return body() }

        let shortToken = system.beginShortTask(name: title) { [weak self] in
            // Without a continued task, the run must stop: iOS pauses the app now.
            self?.lock.withLock { if current.handle == nil { current.stop = true } }
        }
        var path = "short"
        if SyncBackgroundPolicy.plan(userStarted: userStarted, continuedAvailable: system.continuedAvailable) == .continued {
            do {
                try system.submitContinued(title: title, subtitle: "Starting") { [weak self] handle in
                    self?.attach(handle, to: current)
                }
                path = "continued submitted"
            } catch {
                // iOS said no (busy, the app not in front, the key missing). The short time and the
                // resume task still cover the run.
                logWarning("[Sync] Continued task not started: \(error)")
                path = "continued refused (\((error as NSError).domain) \((error as NSError).code))"
            }
        }

        var outcome = body()

        let handle: SyncContinuedTaskHandle? = lock.withLock {
            if current.stop { outcome.stoppedEarly = true }
            if path == "continued submitted" {
                path = current.handle == nil ? "continued not started by iOS" : "continued started"
            }
            job = nil
            let handle = current.handle
            current.handle = nil
            return handle
        }
        if let handle {
            handle.setProgress(completed: SyncBackgroundPolicy.totalUnits, total: SyncBackgroundPolicy.totalUnits)
            handle.complete(success: !outcome.failed && !outcome.stoppedEarly)
        }
        if SyncBackgroundPolicy.followUp(after: outcome) == .resume {
            do {
                try system.scheduleResume()
                path += " + resume"
            } catch {
                logWarning("[Sync] Resume task not scheduled: \(error)")
                path += " + resume refused"
            }
        }
        setPath(path, userStarted: userStarted)
        system.endShortTask(shortToken)
        return outcome
    }

    /// Holds the short background time from now until `release` is called: covers the wait before
    /// a run reaches the sync queue (the app is going away).
    func hold(name: String) -> () -> Void {
        var token = 0
        token = system.beginShortTask(name: name) { [weak self] in
            self?.stopUnlessContinued()
            self?.release(token)
        }
        lock.withLock { _ = holds.insert(token) }
        return { [weak self] in self?.release(token) }
    }

    private func release(_ token: Int) {
        let owned = lock.withLock { holds.remove(token) != nil }
        if owned { system.endShortTask(token) }
    }

    private func attach(_ handle: SyncContinuedTaskHandle, to target: Job) {
        let live: Bool = lock.withLock {
            guard job === target else { return false }
            target.handle = handle
            return true
        }
        guard live else {
            // The run ended before iOS started the task.
            handle.complete(success: true)
            return
        }
        handle.expirationHandler = { [weak self, weak handle] in
            // iOS wants the task back now. Waiting for the run to reach a batch edge was too late
            // when a cloud call hung, and iOS ended the app. Complete it here; the run stops at its
            // next edge, and the end of `protect` finds no task left to complete.
            let owned: Bool = self?.lock.withLock {
                target.stop = true
                guard let current = target.handle, current === handle else { return false }
                target.handle = nil
                return true
            } ?? false
            if owned { handle?.complete(success: false) }
        }
        handle.setProgress(completed: target.units, total: SyncBackgroundPolicy.totalUnits)
    }

    // MARK: SyncActivityObserver (called on the sync queue)

    func syncDidStart(_ state: SyncActivityState) { show(state) }
    func syncDidProgress(_ state: SyncActivityState) { show(state) }
    func syncDidEnd(_ state: SyncActivityState) { show(state) }

    private func show(_ state: SyncActivityState) {
        let update: (SyncContinuedTaskHandle, Int64)? = lock.withLock {
            guard let job else { return nil }
            job.units = SyncBackgroundPolicy.units(for: state.phase, previous: job.units)
            return job.handle.map { ($0, job.units) }
        }
        guard let (handle, units) = update else { return }
        handle.setProgress(completed: units, total: SyncBackgroundPolicy.totalUnits)
        handle.update(title: "Nituva sync · \(state.place)", subtitle: SyncBackgroundPolicy.subtitle(for: state))
    }
}

// MARK: - iOS

final class SystemSyncBackgroundTasks: SyncBackgroundSystem {
    private let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
    private let bundleID = Bundle.main.bundleIdentifier ?? ""
    private let lock = NSLock()
    /// A launch handler may be registered once per identifier (a second one kills the app).
    private var registered: Set<String> = []
    private var tokens: [Int: UIBackgroundTaskIdentifier] = [:]
    private var nextToken = 1

    var resumeIdentifier: String? { SyncBackgroundPolicy.resumeIdentifier(permitted: permitted, bundleID: bundleID) }

    var continuedAvailable: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return SyncBackgroundPolicy.continuedIdentifier(permitted: permitted, bundleID: bundleID, unique: "x") != nil
    }

    func beginShortTask(name: String, expiration: @escaping () -> Void) -> Int {
        let token = lock.withLock { () -> Int in nextToken += 1; return nextToken }
        // beginBackgroundTask may be called from any thread.
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            expiration()
            self?.endShortTask(token)
        }
        lock.withLock { tokens[token] = id }
        return token
    }

    func endShortTask(_ token: Int) {
        guard let id = lock.withLock({ tokens.removeValue(forKey: token) }), id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
    }

    func submitContinued(title: String, subtitle: String,
                         launch: @escaping (SyncContinuedTaskHandle) -> Void) throws {
        guard #available(iOS 26.0, *),
              let id = SyncBackgroundPolicy.continuedIdentifier(
                permitted: permitted, bundleID: bundleID, unique: UUID().uuidString.prefix(8).lowercased())
        else { throw SyncBackgroundError.notAvailable }
        let isNew = lock.withLock { registered.insert(id).inserted }
        if isNew {
            // Continued-task handlers may be registered after launch (BGTaskScheduler.h). Queue nil:
            // a system background queue, never the main thread.
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                launch(ContinuedTaskHandle(task))
            }
            guard ok else { throw SyncBackgroundError.notPermitted(id) }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        // Start now or not at all: a queued task could start after this run already ended.
        request.strategy = .fail
        try BGTaskScheduler.shared.submit(request)
    }

    func scheduleResume() throws {
        guard let id = resumeIdentifier else { throw SyncBackgroundError.notAvailable }
        let request = BGProcessingTaskRequest(identifier: id)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try BGTaskScheduler.shared.submit(request)
    }

    /// Registers the resume handler. Must run before the app finishes launching (BGTaskScheduler.h).
    func registerResume(handler: @escaping (BGTask) -> Void) {
        guard let id = resumeIdentifier, lock.withLock({ registered.insert(id).inserted }) else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil, launchHandler: handler)
    }
}

enum SyncBackgroundError: Error {
    case notAvailable
    case notPermitted(String)
}

@available(iOS 26.0, *)
private final class ContinuedTaskHandle: SyncContinuedTaskHandle {
    private let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }

    var expirationHandler: (() -> Void)? {
        get { task.expirationHandler }
        set { task.expirationHandler = newValue }
    }

    func setProgress(completed: Int64, total: Int64) {
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = completed
    }

    func update(title: String, subtitle: String) { task.updateTitle(title, subtitle: subtitle) }
    func complete(success: Bool) { task.setTaskCompleted(success: success) }
}
