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
}

struct SyncProgressPresenter {
    private(set) var firstSync = false
    private(set) var visible = false

    /// The screen for this step, or nil when no screen shows.
    mutating func handle(_ progress: SyncProgress) -> SyncProgressDisplay? {
        switch progress {
        case .started(let first):
            firstSync = first
            visible = first
            return visible ? display(title: "sync.progress.title", detail: "sync.progress.checking".localized) : nil
        case .downloading(let received):
            showIfNeeded(incoming: received)
            return visible
                ? display(title: "sync.progress.title", detail: "sync.progress.received".localized(Self.number(received)))
                : nil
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
        if !visible, SyncProgressScreen.shows(firstSync: firstSync, incoming: incoming) { visible = true }
    }

    private func display(title: String, detail: String) -> SyncProgressDisplay {
        SyncProgressDisplay(title: title.localized, detail: detail, fraction: nil)
    }

    private func display(title: String, count: Int, of total: Int) -> SyncProgressDisplay {
        SyncProgressDisplay(
            title: title.localized,
            detail: "sync.progress.count".localized(Self.number(count), Self.number(total)),
            fraction: total > 0 ? min(1, Double(count) / Double(total)) : nil
        )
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
