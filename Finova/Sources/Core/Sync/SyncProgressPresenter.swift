//
//  SyncProgressPresenter.swift
//  Finova
//
//  Turns the steps of a sync run into what the first-sync progress screen shows (Arthur,
//  2026-12-10). The screen shows on a device's first sync, or when a run brings in more than
//  200 records. Day-to-day syncs keep the skeletons and never see it.
//

import Foundation

struct SyncProgressDisplay: Equatable {
    var title: String
    var detail: String
    /// 0...1, or nil while the total is not known yet (the screen shows a spinner).
    var fraction: Double?
    /// The number that changes inside `detail`, split out so only its digits roll on screen:
    /// `detail` == countPrefix + number(count) + countSuffix.
    var count: Int? = nil
    var countPrefix = ""
    var countSuffix = ""
}

struct SyncProgressPresenter {
    private(set) var firstSync = false
    private(set) var visible = false
    /// The sync place the texts name: "iCloud" or "Google Drive". The texts say "iCloud"; it is
    /// swapped for the place in every language ("ao iCloud" -> "ao Google Drive" reads right too).
    var place = "iCloud"

    /// A check run (the second cloud's first read, data already here from the other cloud) never
    /// shows the full screen, however many rows it reads: the toast covers it (Arthur, 2026-12-11).
    let check: Bool

    init(place: String = "iCloud", check: Bool = false) {
        self.place = place
        self.check = check
    }

    private func text(_ key: String) -> String {
        key.localized.replacingOccurrences(of: "iCloud", with: place)
    }

    /// The screen for this step, or nil when no screen shows.
    mutating func handle(_ progress: SyncProgress) -> SyncProgressDisplay? {
        switch progress {
        case .started(let first):
            firstSync = first
            visible = first
            // "Connecting", not "Bringing": a device that only has data to save would see a
            // download title first (real run, 2026-12-11).
            return visible ? display(title: "sync.progress.startTitle", detail: text("sync.progress.checking")) : nil
        case .downloading(let received):
            showIfNeeded(incoming: received)
            guard visible else { return nil }
            if received == 0 {
                return display(title: "sync.progress.startTitle", detail: text("sync.progress.checking"))
            }
            return counted(title: "sync.progress.title", format: "sync.progress.received".localized, count: received, total: nil)
        case .saving(let saved, let total):
            showIfNeeded(incoming: total)
            return visible
                ? display(title: "sync.progress.title", count: saved, of: total)
                : nil
        case .sending(let sent, let total):
            return visible ? display(title: "sync.progress.sendingTitle", count: sent, of: total) : nil
        case .finished:
            visible = false
            return nil
        }
    }

    private mutating func showIfNeeded(incoming: Int) {
        if !visible, !check, SyncProgressScreen.shows(firstSync: firstSync, incoming: incoming) { visible = true }
    }

    private func display(title: String, detail: String) -> SyncProgressDisplay {
        SyncProgressDisplay(title: text(title), detail: detail, fraction: nil)
    }

    private func display(title: String, count: Int, of total: Int) -> SyncProgressDisplay {
        var display = counted(title: title, format: "sync.progress.count".localized, count: count, total: total)
        display.fraction = total > 0 ? min(1, Double(count) / Double(total)) : nil
        return display
    }

    /// `format` has the changing count as its first %@ and, when given, the total as its second.
    /// The words and the total stay still on screen; only the count's digits roll.
    private func counted(title: String, format: String, count: Int, total: Int?) -> SyncProgressDisplay {
        let marker = "%@"
        var prefix = format
        var suffix = ""
        if let range = format.range(of: marker) {
            prefix = String(format[..<range.lowerBound])
            suffix = String(format[range.upperBound...])
        }
        if let total, let range = suffix.range(of: marker) {
            suffix.replaceSubrange(range, with: Self.number(total))
        }
        return SyncProgressDisplay(
            title: text(title),
            detail: prefix + Self.number(count) + suffix,
            fraction: nil,
            count: count, countPrefix: prefix, countSuffix: suffix)
    }

    /// "1,200" or "1.200": the phone's own number format.
    static func number(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

/// What the small sync toast at the top shows (Arthur, 2026-12-10: the old toast, on glass).
enum SyncToastState: Equatable {
    case syncing
    case synced
    case failed
    /// One cloud failed and says why (rate limit, sign-in expired, storage full, offline).
    /// The text is ready to show (`SyncCloudProblem.message(place:)`).
    case problem(String)
}

/// One toast for a whole pass over every connected cloud (Arthur, 2026-12-11): "Syncing…" shows from
/// the first cloud that brings in or sends something and stays up while the next cloud runs; "Synced"
/// (or the failure) shows only when the last cloud ends. A cloud's own problem toast still shows at
/// once; after it, the pass shows nothing more (a "Syncing…" over it would never hide). A pass that
/// iOS stopped before every cloud ran says nothing: it hides a "Syncing…" it showed. Thread-safe:
/// clouds report from different threads.
final class SyncPassToast {
    private let lock = NSLock()
    private var tracker = SyncToastTracker()
    private var started = false
    private var problemShown = false
    private var anyFailed = false

    /// The toast for this step, or nil to leave it as it is. Only the pass's first `.started`
    /// reaches the tracker, so a toast the first cloud showed is not shown again.
    func handle(_ progress: SyncProgress, screenVisible: Bool) -> SyncToastState? {
        lock.withLock {
            if problemShown { return nil }
            if case .started = progress {
                if started { return nil }
                started = true
            }
            return tracker.handle(progress, screenVisible: screenVisible)
        }
    }

    /// One cloud ended. Its problem toast, if any, is the toast to show now.
    func cloudEnded(failed: Bool, problem: String?) -> SyncToastState? {
        lock.withLock {
            if failed { anyFailed = true }
            guard let problem else { return nil }
            problemShown = true
            return .problem(problem)
        }
    }

    enum Ending: Equatable {
        /// Leave the toast as it is: it never showed, or a problem toast is up and hides itself.
        case none
        case show(SyncToastState)
        /// Hide "Syncing…" with no message: iOS stopped the pass before every cloud ran.
        case hide
    }

    /// The pass ended. `stoppedEarly`: a cloud did not run, so "Synced" would not be true.
    func finish(stoppedEarly: Bool = false) -> Ending {
        lock.withLock {
            if problemShown { return .none }
            guard let state = tracker.finish(failed: anyFailed) else { return .none }
            return stoppedEarly ? .hide : .show(state)
        }
    }
}

/// Decides when the toast shows. It shows only when a run really moves records, and never while
/// the full progress screen is up: an empty 30 s check stays silent.
struct SyncToastTracker {
    private(set) var shown = false

    /// The toast for this step, or nil to leave it as it is. `screenVisible` is the progress
    /// screen's state after the same step.
    mutating func handle(_ progress: SyncProgress, screenVisible: Bool) -> SyncToastState? {
        switch progress {
        case .started:
            shown = false
            return nil
        case .downloading(let count), .saving(_, let count), .sending(_, let count):
            guard count > 0, !shown, !screenVisible else { return nil }
            shown = true
            return .syncing
        case .finished:
            return nil
        }
    }

    /// The toast when the run ends: nil keeps it hidden (it never showed).
    func finish(failed: Bool) -> SyncToastState? {
        guard shown else { return nil }
        return failed ? .failed : .synced
    }
}
