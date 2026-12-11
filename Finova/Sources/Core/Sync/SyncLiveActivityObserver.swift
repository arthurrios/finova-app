//
//  SyncLiveActivityObserver.swift
//  Finova
//
//  Shows big sync runs as a Live Activity (lock screen + Dynamic Island). Plan 2026-12-11,
//  track C. Small syncs keep the toast only. With two clouds: one row per cloud, each with its own
//  bar (Arthur, 2026-12-11).
//
//  Big = a first sync, a cloud move, or a catch-up that brings in more than the progress
//  screen's threshold (SyncProgressScreen.minIncoming). The app updates the activity itself: no
//  server, no push tokens.
//

import ActivityKit
import Foundation
import UIKit

/// What the Live Activity should do next. Pure, so the show/hide rule is easy to test.
/// One activity covers one pass over the connected clouds, with one row per cloud.
struct SyncLiveActivityPlan {
    typealias Content = SyncLiveActivityAttributes.ContentState

    enum Action: Equatable {
        case start(Content)
        case update(Content)
        /// Remove the activity from the screen now.
        case end(Content)
    }

    /// iOS limits how often an activity may change. Steps always go through; counts inside a
    /// step at most this often.
    var minUpdateInterval: TimeInterval = 2

    /// An activity is on screen (or waits to end after "done").
    private(set) var isLive = false
    /// Every cloud ended; the activity stays a few seconds with its last state, then ends.
    private(set) var isEnding = false
    /// The pass's clouds in order, and the newest state of each one that started.
    private var order: [String] = []
    private var states: [String: SyncActivityState] = [:]
    private var lastSent: Content?
    private var lastSentAt = Date.distantPast
    /// The current run is big enough to show.
    private var runIsBig = false

    init(minUpdateInterval: TimeInterval = 2) {
        self.minUpdateInterval = minUpdateInterval
    }

    static func isBig(_ state: SyncActivityState) -> Bool {
        switch state.kind {
        case .first, .move: return true
        // A second cloud's first read never starts an activity by itself; inside a live one it
        // shows as "Checking".
        case .check: return false
        case .catchUp:
            switch state.phase {
            case .downloading(let received): return received > SyncProgressScreen.minIncoming
            case .saving(_, let total): return total > SyncProgressScreen.minIncoming
            default: return false
            }
        }
    }

    /// A pass over these clouds starts. A live activity (the last pass's "done") shows them waiting.
    mutating func plan(_ places: [String], now: Date) -> Action? {
        order = places
        states = [:]
        guard isLive else { return nil }
        return show(now: now, force: true)
    }

    mutating func start(_ state: SyncActivityState, now: Date) -> Action? {
        runIsBig = Self.isBig(state)
        record(state)
        // A run that starts while the last one waits to end (the second cloud): one activity.
        if isLive { return show(now: now, force: true) }
        return runIsBig ? show(now: now, force: true) : nil
    }

    mutating func progress(_ state: SyncActivityState, now: Date) -> Action? {
        if !runIsBig, Self.isBig(state) { runIsBig = true }
        record(state)
        guard runIsBig || isLive else { return nil }
        return show(now: now, force: false)
    }

    /// One cloud ended. When every cloud of the pass ended, the activity shows done / failed and
    /// `finish()` removes it later; a cloud still waiting keeps it on.
    mutating func end(_ state: SyncActivityState, now: Date) -> Action? {
        defer { runIsBig = false }
        record(state)
        guard isLive else {
            // Nothing was shown and the pass is over: an earlier run's rows must not join the next one.
            if allEnded { forgetPass() }
            return nil
        }
        let action = show(now: now, force: true)
        isEnding = allEnded
        return action
    }

    /// The pass ended. Clouds that never started (iOS stopped the run) leave the activity.
    mutating func finishPlan(now: Date) -> Action? {
        order.removeAll { states[$0] == nil }
        guard isLive else { forgetPass(); return nil }
        guard !isEnding else { return nil }
        let action = show(now: now, force: true)
        isEnding = allEnded
        return action
    }

    /// Called a few seconds after the last cloud ended. Nil when another run took the activity over.
    mutating func finish() -> Action? {
        guard isLive, isEnding, let last = lastSent else { return nil }
        isLive = false
        isEnding = false
        forgetPass()
        lastSent = nil
        lastSentAt = .distantPast
        return .end(last)
    }

    private mutating func forgetPass() {
        order = []
        states = [:]
    }

    private var allEnded: Bool { order.allSatisfy { states[$0]?.isFinished ?? false } }

    private mutating func record(_ state: SyncActivityState) {
        if !order.contains(state.place) { order.append(state.place) }
        states[state.place] = state
    }

    private mutating func show(now: Date, force: Bool) -> Action? {
        let content = Self.content(order: order, states: states)
        let wasLive = isLive
        isEnding = false
        if wasLive {
            guard content != lastSent else { return nil }
            let stepChanged = content.clouds.map(\.step) != lastSent?.clouds.map(\.step)
                || content.places != lastSent?.places || content.kind != lastSent?.kind
            guard force || stepChanged || now.timeIntervalSince(lastSentAt) >= minUpdateInterval else { return nil }
        }
        isLive = true
        lastSent = content
        lastSentAt = now
        return wasLive ? .update(content) : .start(content)
    }

    static func content(order: [String], states: [String: SyncActivityState]) -> Content {
        let kinds = Set(states.values.map(\.kind))
        let kind: SyncLiveActivityAttributes.Kind = kinds.contains(.move) ? .move
            : kinds.contains(.first) ? .first : .catchUp
        let clouds = order.map { place in
            states[place].map(cloud(for:)) ?? SyncLiveActivityAttributes.Cloud(place: place, step: .waiting)
        }
        return Content(kind: kind, clouds: clouds)
    }

    static func cloud(for state: SyncActivityState) -> SyncLiveActivityAttributes.Cloud {
        var cloud = SyncLiveActivityAttributes.Cloud(place: state.place, step: .connecting, fraction: state.fraction)
        if state.isCheck, !state.isFinished {
            // No "N received": most of a check run is rows this device already has.
            cloud.step = .checking
            return cloud
        }
        switch state.phase {
        case .starting: cloud.step = .connecting
        case .downloading(let received): cloud.step = .receiving; cloud.count = received
        case .saving(let saved, let total): cloud.step = .saving; cloud.count = saved; cloud.total = total
        case .sending(let sent, let total): cloud.step = .sending; cloud.count = sent; cloud.total = total
        case .done: cloud.step = .done
        case .failed: cloud.step = .failed
        }
        return cloud
    }
}

/// Puts the activity on screen. The real one uses ActivityKit; tests use a fake.
protocol SyncLiveActivityPresenting: AnyObject {
    func start(_ content: SyncLiveActivityAttributes.ContentState)
    func update(_ content: SyncLiveActivityAttributes.ContentState)
    func end(_ content: SyncLiveActivityAttributes.ContentState)
    /// Ends activities left from an earlier launch (the app was closed during a sync).
    func endLeftovers()
}

/// Follows every sync run and drives the Live Activity for the big ones.
final class SyncLiveActivityObserver: SyncActivityObserver {
    static let shared = SyncLiveActivityObserver(presenter: ActivityKitSyncPresenter())

    /// How long "done" / "failed" stays before the activity goes away.
    let endDelay: TimeInterval
    private let presenter: SyncLiveActivityPresenting
    private let queue = DispatchQueue(label: "nituva.sync.liveActivity")
    private var plan: SyncLiveActivityPlan
    private var endGeneration = 0
    private var registered = false

    init(presenter: SyncLiveActivityPresenting, endDelay: TimeInterval = 4, minUpdateInterval: TimeInterval = 2) {
        self.presenter = presenter
        self.endDelay = endDelay
        self.plan = SyncLiveActivityPlan(minUpdateInterval: minUpdateInterval)
    }

    /// Called once at launch. Safe to call again.
    func register(hub: SyncActivityHub = .shared) {
        queue.sync {
            guard !registered else { return }
            registered = true
            presenter.endLeftovers()
        }
        hub.add(self)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-syncLiveActivityDemo") { playDemo() }
        #endif
    }

    #if DEBUG
    /// Test builds only: plays a fake 40-second pass over both clouds on this observer alone (no
    /// sync, no data), to look at the lock screen and the Dynamic Island. Launch with
    /// `-syncLiveActivityDemo` (ends done) or `-syncLiveActivityDemo failed` (Google Drive fails).
    private func playDemo() {
        let args = ProcessInfo.processInfo.arguments
        let fails = args.firstIndex(of: "-syncLiveActivityDemo")
            .map { args.indices.contains($0 + 1) && args[$0 + 1] == "failed" } ?? false
        // Keep the app running in the background, as a real sync does.
        DispatchQueue.main.async {
            var task = UIBackgroundTaskIdentifier.invalid
            task = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(task) }
        }
        let start = DispatchTime.now() + 3
        queue.asyncAfter(deadline: start) { self.syncDidPlan(["iCloud", "Google Drive"]) }
        var icloud = SyncActivityState(place: "iCloud", kind: .first, userStarted: true)
        var drive = SyncActivityState(place: "Google Drive", kind: .first, userStarted: true)
        queue.asyncAfter(deadline: start + 0.1) { self.syncDidStart(icloud) }
        let total = 1_240
        for second in 1...40 {
            queue.asyncAfter(deadline: start + Double(second)) {
                if second < 20 {
                    icloud.phase = .sending(sent: min(total, second * 70), total: total)
                    self.syncDidProgress(icloud)
                } else if second == 20 {
                    icloud.phase = .done
                    self.syncDidEnd(icloud)
                    self.syncDidStart(drive)
                } else if second < 40 {
                    drive.phase = .sending(sent: min(total, (second - 20) * 40), total: total)
                    self.syncDidProgress(drive)
                } else {
                    drive.phase = fails ? .failed(reason: "demo") : .done
                    self.syncDidEnd(drive)
                    self.syncDidFinishPlan()
                }
            }
        }
    }
    #endif

    func syncDidPlan(_ places: [String]) {
        let now = Date()
        queue.async { self.perform(self.plan.plan(places, now: now)) }
    }

    func syncDidFinishPlan() {
        let now = Date()
        queue.async {
            self.perform(self.plan.finishPlan(now: now))
            self.scheduleFinishIfEnding()
        }
    }

    func syncDidStart(_ state: SyncActivityState) {
        let now = Date()
        queue.async { self.perform(self.plan.start(state, now: now)) }
    }

    func syncDidProgress(_ state: SyncActivityState) {
        let now = Date()
        queue.async { self.perform(self.plan.progress(state, now: now)) }
    }

    func syncDidEnd(_ state: SyncActivityState) {
        let now = Date()
        queue.async {
            self.perform(self.plan.end(state, now: now))
            self.scheduleFinishIfEnding()
        }
    }

    /// On `queue`. Every cloud ended: the activity goes away after `endDelay`, unless a new run
    /// takes it over first.
    private func scheduleFinishIfEnding() {
        guard plan.isEnding else { return }
        endGeneration += 1
        let generation = endGeneration
        queue.asyncAfter(deadline: .now() + endDelay) {
            guard generation == self.endGeneration else { return }
            self.perform(self.plan.finish())
        }
    }

    /// Runs after everything queued so far (tests).
    func waitForIdle() { queue.sync {} }

    private func perform(_ action: SyncLiveActivityPlan.Action?) {
        switch action {
        case .start(let content): presenter.start(content)
        case .update(let content): presenter.update(content)
        case .end(let content): presenter.end(content)
        case nil: break
        }
    }
}

/// The real presenter. Calls run in order, one after another.
final class ActivityKitSyncPresenter: SyncLiveActivityPresenting {
    private var activity: Activity<SyncLiveActivityAttributes>?
    private var last: Task<Void, Never>?
    private let lock = NSLock()

    /// Content older than this shows as stale (the app stopped updating, for example it closed).
    private static let staleAfter: TimeInterval = 120

    private func enqueue(_ work: @escaping (ActivityKitSyncPresenter) async -> Void) {
        lock.withLock {
            let previous = last
            last = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                await work(self)
            }
        }
    }

    private static func content(_ state: SyncLiveActivityAttributes.ContentState) -> ActivityContent<SyncLiveActivityAttributes.ContentState> {
        ActivityContent(state: state, staleDate: state.isFinished ? nil : Date().addingTimeInterval(staleAfter))
    }

    func start(_ content: SyncLiveActivityAttributes.ContentState) {
        enqueue { presenter in
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                presenter.activity = try Activity.request(attributes: SyncLiveActivityAttributes(),
                                                          content: Self.content(content), pushType: nil)
            } catch {
                logError("[Sync] Live Activity did not start: \(error)")
            }
        }
    }

    func update(_ content: SyncLiveActivityAttributes.ContentState) {
        enqueue { presenter in
            await presenter.activity?.update(Self.content(content))
        }
    }

    func end(_ content: SyncLiveActivityAttributes.ContentState) {
        enqueue { presenter in
            await presenter.activity?.end(Self.content(content), dismissalPolicy: .immediate)
            presenter.activity = nil
        }
    }

    func endLeftovers() {
        enqueue { _ in
            for leftover in Activity<SyncLiveActivityAttributes>.activities {
                await leftover.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
