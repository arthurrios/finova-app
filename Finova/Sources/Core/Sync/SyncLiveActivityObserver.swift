//
//  SyncLiveActivityObserver.swift
//  Finova
//
//  Shows big sync runs as a Live Activity (lock screen + Dynamic Island). Plan 2026-12-11,
//  track C. Small syncs keep the toast only.
//
//  Big = a first sync, a cloud move, or a catch-up that brings in more than the progress
//  screen's threshold (SyncProgressScreen.minIncoming). The app updates the activity itself: no
//  server, no push tokens.
//

import ActivityKit
import Foundation
import UIKit

/// What the Live Activity should do next. Pure, so the show/hide rule is easy to test.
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
    /// The run that ended; the activity stays a few seconds with its last state, then ends.
    private(set) var isEnding = false
    private var places: [String] = []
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
        case .catchUp:
            switch state.phase {
            case .downloading(let received): return received > SyncProgressScreen.minIncoming
            case .saving(_, let total): return total > SyncProgressScreen.minIncoming
            default: return false
            }
        }
    }

    mutating func start(_ state: SyncActivityState, now: Date) -> Action? {
        runIsBig = Self.isBig(state)
        // A run that starts while the last one waits to end (the second cloud): one activity.
        if isLive { return show(state, now: now, force: true) }
        return runIsBig ? show(state, now: now, force: true) : nil
    }

    mutating func progress(_ state: SyncActivityState, now: Date) -> Action? {
        if !runIsBig, Self.isBig(state) { runIsBig = true }
        guard runIsBig || isLive else { return nil }
        return show(state, now: now, force: false)
    }

    /// The run ended. A live activity shows done / failed; `finish()` removes it later.
    mutating func end(_ state: SyncActivityState, now: Date) -> Action? {
        defer { runIsBig = false }
        guard isLive else { return nil }
        let action = show(state, now: now, force: true)
        isEnding = true
        return action
    }

    /// Called a few seconds after `end`. Nil when another run took the activity over.
    mutating func finish() -> Action? {
        guard isLive, isEnding, let last = lastSent else { return nil }
        isLive = false
        isEnding = false
        places = []
        lastSent = nil
        lastSentAt = .distantPast
        return .end(last)
    }

    private mutating func show(_ state: SyncActivityState, now: Date, force: Bool) -> Action? {
        places.removeAll { $0 == state.place }
        places.append(state.place)
        let content = Self.content(for: state, places: places)
        let wasLive = isLive
        isEnding = false
        if wasLive {
            guard content != lastSent else { return nil }
            let stepChanged = content.step != lastSent?.step || content.places != lastSent?.places
                || content.kind != lastSent?.kind
            guard force || stepChanged || now.timeIntervalSince(lastSentAt) >= minUpdateInterval else { return nil }
        }
        isLive = true
        lastSent = content
        lastSentAt = now
        return wasLive ? .update(content) : .start(content)
    }

    static func content(for state: SyncActivityState, places: [String]) -> Content {
        let kind: SyncLiveActivityAttributes.Kind
        switch state.kind {
        case .first: kind = .first
        case .catchUp: kind = .catchUp
        case .move: kind = .move
        }
        var content = Content(places: places, kind: kind, step: .connecting, count: 0, total: 0,
                              fraction: state.fraction)
        switch state.phase {
        case .starting: content.step = .connecting
        case .downloading(let received): content.step = .receiving; content.count = received
        case .saving(let saved, let total): content.step = .saving; content.count = saved; content.total = total
        case .sending(let sent, let total): content.step = .sending; content.count = sent; content.total = total
        case .done: content.step = .done
        case .failed: content.step = .failed
        }
        return content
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
    /// Test builds only: plays a fake cloud move on this observer alone (no sync, no account, no
    /// data), to look at the lock screen and the Dynamic Island. Launch with `-syncLiveActivityDemo`
    /// (ends done) or `-syncLiveActivityDemo failed`. About 20 s of progress, then the last state
    /// stays 60 s before the activity ends, so it can be photographed.
    private func playDemo() {
        let args = ProcessInfo.processInfo.arguments
        let fails = args.firstIndex(of: "-syncLiveActivityDemo").map { args.indices.contains($0 + 1) && args[$0 + 1] == "failed" } ?? false
        // Keep the app running in the background, as a real sync does (track B).
        DispatchQueue.main.async {
            var task = UIBackgroundTaskIdentifier.invalid
            task = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(task) }
        }
        var state = SyncActivityState(place: "Google Drive", kind: .move, userStarted: true)
        let total = 1_240
        queue.asyncAfter(deadline: .now() + 2) { self.syncDidStart(state) }
        for step in 1...20 {
            queue.asyncAfter(deadline: .now() + 2 + Double(step)) {
                state.phase = step <= 4 ? .downloading(received: step * 150)
                    : .sending(sent: min(total, (step - 4) * 80), total: total)
                if step == 20 { state.phase = fails ? .failed(reason: "demo") : .done }
                // Shown as progress so the last state stays on screen; the run ends 60 s later.
                self.syncDidProgress(state)
            }
        }
        queue.asyncAfter(deadline: .now() + 82) { self.syncDidEnd(state) }
    }
    #endif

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
            guard self.plan.isEnding else { return }
            self.endGeneration += 1
            let generation = self.endGeneration
            self.queue.asyncAfter(deadline: .now() + self.endDelay) {
                guard generation == self.endGeneration else { return }
                self.perform(self.plan.finish())
            }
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
