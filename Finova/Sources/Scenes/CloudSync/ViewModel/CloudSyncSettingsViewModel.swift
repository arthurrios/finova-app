//
//  CloudSyncSettingsViewModel.swift
//  Finova
//
//  Settings → Sync (both-at-once sync, 2026-12-11): one row per cloud with its state, connect and
//  disconnect, and "Sync now". The sync itself runs in `SyncController`, off the main thread; this
//  screen only reads its state and asks it to act. Debug builds only, like the sync.
//

import Foundation

/// What the screen needs from the sync. `SyncController` in the app, a fake in tests.
protocol CloudSyncService: AnyObject {
    var connectedPlaces: [SyncPlace] { get }
    var cloudHealth: [SyncPlace: SyncCloudHealth] { get }
    /// The Google account Drive syncs with, when connected.
    var driveAccountEmail: String? { get }
    /// Every cloud of the current pass with its own progress. Must not wait on the sync queue.
    var activityBoard: SyncActivityBoard { get }
    func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void)
    func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void)
    func syncNow(done: @escaping (Bool, String) -> Void)
    /// Ongoing sync may run (Nituva Plus, `SyncPlusGate`). False: a cloud downloads once, then pauses.
    var plusAllowsSync: Bool { get }
    /// What the user asked for and did not get yet. Must not wait on the sync queue.
    var userRequests: UserSyncRequests { get }
}

extension CloudSyncService {
    var plusAllowsSync: Bool { true }
    var userRequests: UserSyncRequests { UserSyncRequests() }
}

extension SyncController: CloudSyncService {
    /// With sync off, no cloud shows as connected: the list keeps iCloud as its default pick, and
    /// the screen showed "waiting for the first sync" with no Connect button (real app, 2026-12-11).
    var connectedPlaces: [SyncPlace] { isEnabled ? places : [] }
    var cloudHealth: [SyncPlace: SyncCloudHealth] { healthSnapshot }
    var driveAccountEmail: String? { DriveRESTClient.connectedEmail }
    var activityBoard: SyncActivityBoard { SyncActivityHub.shared.board }
}

/// One cloud's row.
struct CloudSyncRow: Equatable {
    let place: SyncPlace
    let connected: Bool
    let status: String
    let isProblem: Bool
    let isRunning: Bool
    /// 0...1 while this cloud runs a step with a known total (the thin bar); nil hides the bar.
    var progress: Double? = nil
    var actionTitle: String { connected ? "cloudSync.disconnect".localized : "cloudSync.connect".localized }
}

/// The note at the top of Settings → Sync when sync needs Nituva Plus (plan 5f).
struct CloudSyncPlusNotice: Equatable {
    enum Kind: Equatable {
        /// No cloud connected: sync is a Plus feature; a one-time download stays free.
        case needsPlus
        /// A cloud is connected but Plus is gone: paused, nothing deleted.
        case paused
    }
    let kind: Kind
    /// "Download my copy from the cloud" shows while a cloud is not connected yet.
    let offersRestore: Bool

    var title: String {
        kind == .paused ? "cloudSync.plus.paused.title".localized : "cloudSync.plus.needs.title".localized
    }
    var body: String {
        kind == .paused ? "cloudSync.plus.paused.body".localized : "cloudSync.plus.needs.body".localized
    }

    static func make(plusAllowed: Bool, connected: [SyncPlace]) -> CloudSyncPlusNotice? {
        guard !plusAllowed else { return nil }
        return CloudSyncPlusNotice(kind: connected.isEmpty ? .needsPlus : .paused,
                                   offersRestore: connected.count < SyncPlace.allCases.count)
    }
}

protocol CloudSyncSettingsViewModelDelegate: AnyObject {
    func didUpdate(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool)
    func didFail(_ message: String)
    /// nil hides the note.
    func didUpdatePlusNotice(_ notice: CloudSyncPlusNotice?)
}

extension CloudSyncSettingsViewModelDelegate {
    func didUpdatePlusNotice(_ notice: CloudSyncPlusNotice?) {}
}

final class CloudSyncSettingsViewModel {
    weak var delegate: CloudSyncSettingsViewModelDelegate?
    private let service: CloudSyncService
    private let now: () -> Date
    private var observers: [NSObjectProtocol] = []

    init(service: CloudSyncService = SyncController.shared, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.now = now
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func load() {
        if observers.isEmpty {
            // Both arrive on the main thread; neither reads through the sync queue.
            observers = [Notification.Name.syncStatusChanged, .syncActivityBoardChanged, Entitlements.didChange].map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in self?.refresh()
                }
            }
        }
        refresh()
    }

    func refresh() {
        let plusAllowed = service.plusAllowsSync
        let connected = service.connectedPlaces
        let rows = Self.rows(connected: connected, health: service.cloudHealth,
                             board: service.activityBoard, driveEmail: service.driveAccountEmail, now: now(),
                             plusAllowed: plusAllowed, requests: service.userRequests)
        let running = service.userRequests.isActive || rows.contains(where: \.isRunning)
        delegate?.didUpdatePlusNotice(CloudSyncPlusNotice.make(plusAllowed: plusAllowed, connected: connected))
        delegate?.didUpdate(rows: rows, canSyncNow: rows.contains(where: \.connected) && !running, isSyncing: running)
    }

    /// Connects a cloud. Google Drive: the screen asks the Google permission before this.
    func connect(_ place: SyncPlace) {
        service.connect(place) { [weak self] ok, message in
            guard let self else { return }
            self.refresh()
            guard !ok else { return }
            logWarning("[Sync] Connect \(place.rawValue): \(message)")
            // A cloud's own problem shows on its row. Anything else would end in silence.
            if !self.service.cloudHealth.values.contains(where: { $0.problem != nil }) {
                self.delegate?.didFail(String(format: "cloudSync.connectFailed".localized, place.displayName))
            }
        }
        refresh()
    }

    func disconnect(_ place: SyncPlace) {
        service.disconnect(place) { [weak self] _, _ in self?.refresh() }
    }

    func syncNow() {
        service.syncNow { [weak self] _, _ in self?.refresh() }
        refresh()
    }

    func driveConnectFailed(_ error: Error) {
        logWarning("[Sync] Google Drive not connected: \(error)")
        delegate?.didFail(String(format: "cloudSync.connectFailed".localized, SyncPlace.drive.displayName))
    }

    // MARK: - Rows (pure)

    static func rows(connected: [SyncPlace], health: [SyncPlace: SyncCloudHealth],
                     board: SyncActivityBoard = SyncActivityBoard(), driveEmail: String?, now: Date,
                     plusAllowed: Bool = true, requests: UserSyncRequests = UserSyncRequests()) -> [CloudSyncRow] {
        SyncPlace.allCases.map { place in
            let isOn = connected.contains(place)
            let entry = health[place] ?? SyncCloudHealth()
            let live = board.isActive ? board.cloud(place.displayName) : nil
            var status: String
            var problem = false
            var progress: Double?
            var running = isOn && entry.running
            if requests.waits(place, connected: isOn), !(live?.isRunning ?? false) {
                // Tapped, and another run still holds the queue: say what it waits for.
                status = (requests.groupsRun ? "cloudSync.status.waitingGroup" : "cloudSync.status.queued").localized
                running = true
            } else if !isOn {
                status = "cloudSync.status.notConnected".localized
            } else if let state = live?.state, !state.isFinished {
                // This cloud runs now: its own step and count.
                status = state.isCheck ? "cloudSync.progress.checking".localized : progressText(state.phase)
                progress = state.fraction
                running = true
            } else if let live, live.isWaiting {
                // The other cloud runs first; this one waits for its turn in the same pass.
                status = "cloudSync.status.queued".localized
                running = true
            } else if entry.running {
                status = "cloudSync.status.syncing".localized
            } else if !plusAllowed, entry.problem == nil {
                // No Plus: this cloud is paused (after its free first download). A problem still shows.
                status = "cloudSync.status.pausedPlus".localized
            } else if let issue = entry.problem {
                status = issue.message(place: place)
                // Apple's or Google's own words under the plain line (plan rule R6): a screenshot of
                // this screen is then enough to find the cause.
                if case .other(let detail) = issue, !detail.isEmpty { status += "\n" + String(detail.prefix(220)) }
                problem = true
            } else if let last = entry.lastSync {
                status = String(format: "cloudSync.status.synced".localized, relative(last, now: now))
            } else {
                status = "cloudSync.status.waiting".localized
            }
            // Which Google account Drive syncs with: a wrong account would drift apart in silence.
            if isOn, place == .drive, let driveEmail { status = driveEmail + "\n" + status }
            return CloudSyncRow(place: place, connected: isOn, status: status, isProblem: problem,
                                isRunning: running, progress: progress)
        }
    }

    /// "Enviando 400 de 1.240": the phone's language and number format.
    static func progressText(_ phase: SyncActivityState.Phase) -> String {
        switch phase {
        case .starting, .done, .failed:
            return "cloudSync.progress.connecting".localized
        case .downloading(let received):
            return String(format: "cloudSync.progress.receiving".localized, received.formatted())
        case .saving(let saved, let total):
            return String(format: "cloudSync.progress.saving".localized, saved.formatted(), total.formatted())
        case .sending(let sent, let total):
            return String(format: "cloudSync.progress.sending".localized, sent.formatted(), total.formatted())
        }
    }

    /// "2 min ago", "há 2 min": the phone's language.
    static func relative(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 {
            let formatter = RelativeDateTimeFormatter()
            formatter.dateTimeStyle = .named
            return formatter.localizedString(for: now, relativeTo: now)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
