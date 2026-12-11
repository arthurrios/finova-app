//
//  SyncActivity.swift
//  Finova
//
//  One progress signal for everything that shows or protects a sync run: the background task
//  that keeps a run alive after the app closes, the Live Activity, and the Settings → Sync screen.
//  Each listens here, so none of them edits the run code (plan 2026-12-11, step 0). With two clouds
//  the hub also keeps a board: every cloud of the pass with its own progress (Arthur, 2026-12-11).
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
        /// The first full read of a second cloud, on a device whose data already came from the
        /// other cloud. Needed once (that cloud may hold changes, e.g. from an Android phone on
        /// Drive only) and mostly a no-op, so it is shown as "checking", never as a big download.
        case check

        /// The kind of a run that is not a move. `placePulled`: this cloud's own first read
        /// ended; `anyPlacePulled`: some cloud's first read ended on this device.
        static func forRun(placePulled: Bool, anyPlacePulled: Bool) -> Kind {
            if !anyPlacePulled { return .first }
            return placePulled ? .catchUp : .check
        }
    }

    /// A check run: the counts are not shown, only "Checking…".
    var isCheck: Bool { kind == .check }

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

/// Every cloud of one sync pass (one run over the connected clouds), in order. Each cloud waits
/// for its turn, runs, then ends done or failed. Settings → Sync and the Live Activity show it.
struct SyncActivityBoard: Equatable {
    struct Cloud: Equatable {
        /// "iCloud" or "Google Drive".
        var place: String
        /// Nil while the cloud waits for its turn.
        var state: SyncActivityState?

        var isWaiting: Bool { state == nil }
        var isRunning: Bool { state.map { !$0.isFinished } ?? false }
    }

    private(set) var clouds: [Cloud] = []

    /// A cloud runs or waits for its turn.
    var isActive: Bool { clouds.contains { $0.isWaiting || $0.isRunning } }

    func cloud(_ place: String) -> Cloud? { clouds.first { $0.place == place } }

    /// A new pass: these clouds wait, in this order.
    mutating func plan(_ places: [String]) {
        clouds = places.map { Cloud(place: $0, state: nil) }
    }

    /// One cloud's newest state. A cloud the pass did not list joins at the end.
    mutating func record(_ state: SyncActivityState) {
        if let index = clouds.firstIndex(where: { $0.place == state.place }) {
            clouds[index].state = state
        } else {
            clouds.append(Cloud(place: state.place, state: state))
        }
    }

    /// The pass ended. A cloud that never started (iOS stopped the run first) leaves the list.
    mutating func finishPlan() {
        clouds.removeAll { $0.isWaiting }
    }
}

extension Notification.Name {
    /// `SyncActivityHub.board` changed. Posted on the main thread; the object is the hub.
    static let syncActivityBoardChanged = Notification.Name("syncActivityBoardChanged")
}

/// The "N received" count of one run. The cloud reports the count of the page it is reading
/// (`onFetched`); the session reports the total after each page (`.downloading`). Shown alone, the
/// page count fell back to ~100 on every new page. This adds the pages already read and never
/// goes down. Not thread-safe: the caller holds a lock.
struct SyncDownloadCounter {
    /// Changes in the pages already read.
    private var pagesBefore = 0
    private var shown = 0

    /// The session's total after a page. Nil when the count does not go up.
    mutating func pageDone(total: Int) -> Int? {
        pagesBefore = max(pagesBefore, total)
        return show(pagesBefore)
    }

    /// The cloud's count inside the page it is reading now.
    mutating func fetched(inPage count: Int) -> Int? {
        show(pagesBefore + count)
    }

    private mutating func show(_ count: Int) -> Int? {
        guard count > shown else { return nil }
        shown = count
        return count
    }
}

/// Anything that follows sync runs. Called on the sync queue: hop to the main thread for UI.
protocol SyncActivityObserver: AnyObject {
    /// A pass over these clouds starts; each one then starts, progresses and ends in turn.
    func syncDidPlan(_ places: [String])
    func syncDidStart(_ state: SyncActivityState)
    func syncDidProgress(_ state: SyncActivityState)
    func syncDidEnd(_ state: SyncActivityState)
    /// The pass ended. Clouds that did not start will not start in it.
    func syncDidFinishPlan()
}

extension SyncActivityObserver {
    func syncDidPlan(_ places: [String]) {}
    func syncDidFinishPlan() {}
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

    // MARK: Board

    private var boardValue = SyncActivityBoard()
    private let boardLock = NSLock()

    /// Every cloud of the current (or last) pass. Safe from any thread, never waits on the sync.
    var board: SyncActivityBoard { boardLock.withLock { boardValue } }

    private func changeBoard(_ change: (inout SyncActivityBoard) -> Void) {
        boardLock.withLock { change(&boardValue) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .syncActivityBoardChanged, object: self) }
    }

    // MARK: Events

    func plan(_ places: [String]) {
        changeBoard { $0.plan(places) }
        current.forEach { $0.syncDidPlan(places) }
    }

    func start(_ state: SyncActivityState) {
        changeBoard { $0.record(state) }
        current.forEach { $0.syncDidStart(state) }
    }

    func progress(_ state: SyncActivityState) {
        changeBoard { $0.record(state) }
        current.forEach { $0.syncDidProgress(state) }
    }

    func end(_ state: SyncActivityState) {
        changeBoard { $0.record(state) }
        current.forEach { $0.syncDidEnd(state) }
    }

    func finishPlan() {
        changeBoard { $0.finishPlan() }
        current.forEach { $0.syncDidFinishPlan() }
    }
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
