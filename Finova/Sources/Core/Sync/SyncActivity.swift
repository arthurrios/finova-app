//
//  SyncActivity.swift
//  Finova
//
//  One progress signal for everything that shows or protects a sync run: the background task
//  that keeps a run alive after the app closes, the Live Activity, and later the Settings → Sync
//  screen. Each listens here, so none of them edits the run code (plan 2026-12-11, step 0).
//

import Foundation

/// What a sync run is doing, for one cloud.
struct SyncActivityState: Equatable {
    enum Kind: String, Equatable {
        /// This device's first full download or upload.
        case first
        /// A normal run: catch-up at launch, the 30 s check, a push after an edit.
        case catchUp
        /// Moving the data to another cloud.
        case move
    }

    enum Phase: Equatable {
        case starting
        case downloading(received: Int)
        case saving(saved: Int, total: Int)
        case sending(sent: Int, total: Int)
        case done
        case failed(reason: String)
    }

    /// "iCloud" or "Google Drive".
    var place: String
    var kind: Kind
    /// The user asked for this run (first sync, a move, "Sync now"). Only these may ask iOS to keep
    /// running after the app closes (BGContinuedProcessingTask is for work the user started).
    var userStarted: Bool
    var phase: Phase = .starting

    var isFinished: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

    /// 0...1 when the step has a total, nil while the total is not known (downloading).
    var fraction: Double? {
        switch phase {
        case .saving(let done, let total), .sending(let done, let total):
            return total > 0 ? min(1, Double(done) / Double(total)) : nil
        case .done: return 1
        default: return nil
        }
    }

    /// Folds one run event into the state.
    mutating func apply(_ progress: SyncProgress) {
        switch progress {
        case .started(let firstSync):
            if firstSync, kind == .catchUp { kind = .first }
            phase = .starting
        case .downloading(let received): phase = .downloading(received: received)
        case .saving(let saved, let total): phase = .saving(saved: saved, total: total)
        case .sending(let sent, let total): phase = .sending(sent: sent, total: total)
        case .finished: phase = .done
        }
    }
}

/// Anything that follows sync runs. Called on the sync queue: hop to the main thread for UI.
protocol SyncActivityObserver: AnyObject {
    func syncDidStart(_ state: SyncActivityState)
    func syncDidProgress(_ state: SyncActivityState)
    func syncDidEnd(_ state: SyncActivityState)
}

/// The list of observers, held weakly. Thread-safe.
final class SyncActivityHub {
    static let shared = SyncActivityHub()

    private struct Weak { weak var observer: SyncActivityObserver? }
    private var observers: [Weak] = []
    private let lock = NSLock()

    func add(_ observer: SyncActivityObserver) {
        lock.withLock {
            observers.removeAll { $0.observer == nil || $0.observer === observer }
            observers.append(Weak(observer: observer))
        }
    }

    func remove(_ observer: SyncActivityObserver) {
        lock.withLock { observers.removeAll { $0.observer == nil || $0.observer === observer } }
    }

    private var current: [SyncActivityObserver] { lock.withLock { observers.compactMap(\.observer) } }

    func start(_ state: SyncActivityState) { current.forEach { $0.syncDidStart(state) } }
    func progress(_ state: SyncActivityState) { current.forEach { $0.syncDidProgress(state) } }
    func end(_ state: SyncActivityState) { current.forEach { $0.syncDidEnd(state) } }
}

/// One run's tracker: turns run events into start / progress / end calls on the hub, once each.
final class SyncActivityRun {
    private let hub: SyncActivityHub
    private var state: SyncActivityState
    private var ended = false
    private let lock = NSLock()

    init(state: SyncActivityState, hub: SyncActivityHub = .shared) {
        self.state = state
        self.hub = hub
        hub.start(state)
    }

    func handle(_ progress: SyncProgress) {
        let snapshot: SyncActivityState? = lock.withLock {
            guard !ended else { return nil }
            state.apply(progress)
            return state
        }
        if let snapshot { hub.progress(snapshot) }
    }

    /// Ends the run once. Later calls do nothing.
    func finish(failure: String?) {
        let snapshot: SyncActivityState? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            state.phase = failure.map { .failed(reason: $0) } ?? .done
            return state
        }
        if let snapshot { hub.end(snapshot) }
    }
}
