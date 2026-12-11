//
//  CloudSyncSettingsViewModel.swift
//  Finova
//
//  Settings → Sync (both-at-once sync, 2026-12-11): one row per cloud with its state, connect and
//  disconnect, and "Sync now". The sync itself runs in `SyncController`, off the main thread; this
//  screen only reads its state and asks it to act. Debug builds only, like the sync.
//

#if DEBUG
import Foundation

/// What the screen needs from the sync. `SyncController` in the app, a fake in tests.
protocol CloudSyncService: AnyObject {
    var connectedPlaces: [SyncPlace] { get }
    var cloudHealth: [SyncPlace: SyncCloudHealth] { get }
    /// The Google account Drive syncs with, when connected.
    var driveAccountEmail: String? { get }
    func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void)
    func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void)
    func syncNow(done: @escaping (Bool, String) -> Void)
}

extension SyncController: CloudSyncService {
    var connectedPlaces: [SyncPlace] { places }
    var cloudHealth: [SyncPlace: SyncCloudHealth] { healthSnapshot }
    var driveAccountEmail: String? { DriveRESTClient.connectedEmail }
}

/// One cloud's row.
struct CloudSyncRow: Equatable {
    let place: SyncPlace
    let connected: Bool
    let status: String
    let isProblem: Bool
    let isRunning: Bool
    var actionTitle: String { connected ? "cloudSync.disconnect".localized : "cloudSync.connect".localized }
}

protocol CloudSyncSettingsViewModelDelegate: AnyObject {
    func didUpdate(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool)
    func didFail(_ message: String)
}

final class CloudSyncSettingsViewModel {
    weak var delegate: CloudSyncSettingsViewModelDelegate?
    private let service: CloudSyncService
    private let now: () -> Date
    private var syncing = false
    private var observer: NSObjectProtocol?

    init(service: CloudSyncService = SyncController.shared, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.now = now
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func load() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .syncStatusChanged, object: nil, queue: .main) {
                [weak self] _ in self?.refresh()
            }
        }
        refresh()
    }

    func refresh() {
        let rows = Self.rows(connected: service.connectedPlaces, health: service.cloudHealth,
                             driveEmail: service.driveAccountEmail, now: now())
        let running = syncing || rows.contains(where: \.isRunning)
        delegate?.didUpdate(rows: rows, canSyncNow: rows.contains(where: \.connected) && !running, isSyncing: running)
    }

    /// Connects a cloud. Google Drive: the screen asks the Google permission before this.
    func connect(_ place: SyncPlace) {
        syncing = true
        refresh()
        service.connect(place) { [weak self] ok, message in
            guard let self else { return }
            self.syncing = false
            self.refresh()
            if !ok { logWarning("[Sync] Connect \(place.rawValue): \(message)") }
        }
    }

    func disconnect(_ place: SyncPlace) {
        service.disconnect(place) { [weak self] _, _ in self?.refresh() }
    }

    func syncNow() {
        syncing = true
        refresh()
        service.syncNow { [weak self] _, _ in
            self?.syncing = false
            self?.refresh()
        }
    }

    func driveConnectFailed(_ error: Error) {
        logWarning("[Sync] Google Drive not connected: \(error)")
        delegate?.didFail(String(format: "cloudSync.connectFailed".localized, SyncPlace.drive.displayName))
    }

    // MARK: - Rows (pure)

    static func rows(connected: [SyncPlace], health: [SyncPlace: SyncCloudHealth], driveEmail: String?,
                     now: Date) -> [CloudSyncRow] {
        SyncPlace.allCases.map { place in
            let isOn = connected.contains(place)
            let entry = health[place] ?? SyncCloudHealth()
            var status: String
            var problem = false
            if !isOn {
                status = "cloudSync.status.notConnected".localized
            } else if entry.running {
                status = "cloudSync.status.syncing".localized
            } else if let issue = entry.problem {
                status = issue.message(place: place)
                problem = true
            } else if let last = entry.lastSync {
                status = String(format: "cloudSync.status.synced".localized, relative(last, now: now))
            } else {
                status = "cloudSync.status.waiting".localized
            }
            // Which Google account Drive syncs with: a wrong account would drift apart in silence.
            if isOn, place == .drive, let driveEmail { status = driveEmail + "\n" + status }
            return CloudSyncRow(place: place, connected: isOn, status: status, isProblem: problem,
                                isRunning: isOn && entry.running)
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
#endif
