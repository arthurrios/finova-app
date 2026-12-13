//
//  CloudSyncSettingsViewController.swift
//  Finova
//
//  Settings → Sync. Debug builds only, like the sync.
//

import UIKit

protocol CloudSyncSettingsFlowDelegate: AnyObject {
    func dismissCloudSyncSettings()
}

final class CloudSyncSettingsViewController: UIViewController {
    let contentView: CloudSyncSettingsView
    private let viewModel: CloudSyncSettingsViewModel
    weak var flowDelegate: CloudSyncSettingsFlowDelegate?
    private var connected: Set<SyncPlace> = []

    init(contentView: CloudSyncSettingsView, viewModel: CloudSyncSettingsViewModel,
         flowDelegate: CloudSyncSettingsFlowDelegate) {
        self.contentView = contentView
        self.viewModel = viewModel
        self.flowDelegate = flowDelegate
        super.init(nibName: nil, bundle: nil)
        viewModel.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(contentView)
        setupContentViewToBounds(contentView: contentView, respectingSafeArea: false)
        contentView.delegate = self
        viewModel.load()
        NotificationCenter.default.addObserver(self, selector: #selector(joinChoiceNeeded(_:)),
                                               name: .syncJoinChoiceNeeded, object: nil)
    }

    /// "This device already has data" (2026-12-11). The default keeps the cloud's data: a device
    /// with old data must not bring old rows back to every device.
    @objc private func joinChoiceNeeded(_ note: Notification) {
        guard let raw = note.userInfo?["place"] as? String, let place = SyncPlace(rawValue: raw),
              presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "cloudSync.join.title".localized,
            message: String(format: "cloudSync.join.message".localized, place.displayName),
            preferredStyle: .alert)
        let useCloud = UIAlertAction(
            title: String(format: "cloudSync.join.useCloud".localized, place.displayName), style: .default) { _ in
            SyncController.shared.chooseJoin(.useCloud)
        }
        alert.addAction(useCloud)
        alert.addAction(UIAlertAction(title: "cloudSync.join.addMine".localized, style: .default) { _ in
            SyncController.shared.chooseJoin(.addMine)
        })
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel) { _ in
            SyncController.shared.cancelJoin(place)
        })
        alert.preferredAction = useCloud
        present(alert, animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.refresh()
        if SyncController.shared.status == .needsJoinChoice { SyncController.shared.requestSync(reason: "join question") }
    }
}

extension CloudSyncSettingsViewController: CloudSyncSettingsViewDelegate {
    func handleDidTapBackButton() {
        flowDelegate?.dismissCloudSyncSettings()
    }

    func didTapCloudAction(_ place: SyncPlace) {
        if connected.contains(place) {
            // Disconnecting is always free: it deletes nothing.
            confirmDisconnect(place)
            return
        }
        // Turning sync on needs Nituva Plus. The free one-time download is on the Plus note.
        guard requirePlusForSync() else { return }
        connectCloud(place)
    }

    /// Connects a cloud. Without Plus this is the free restore: one download, then sync pauses
    /// (`SyncPlusGate`); nothing is sent.
    private func connectCloud(_ place: SyncPlace) {
        if !connected.contains(place), !SyncController.shared.loginMaySync {
            // Test builds sync only test logins unless this login is allowed on this device.
            let alert = UIAlertController(
                title: "Allow this login to sync?",
                message: "Test build: your real data will sync with \(place.displayName) on this device.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
            alert.addAction(UIAlertAction(title: "Allow", style: .default) { [weak self] _ in
                SyncController.shared.allowSignedInLogin()
                self?.connectCloud(place)
            })
            present(alert, animated: true)
            return
        }
        if place == .drive {
            // The Google permission for the Drive app folder first, on screen.
            DriveRESTClient.connect(presenting: self) { [weak self] result in
                switch result {
                case .success: self?.viewModel.connect(.drive)
                case .failure(let error): self?.viewModel.driveConnectFailed(error)
                }
            }
        } else {
            viewModel.connect(place)
        }
    }

    func didTapSyncNow() {
        guard requirePlusForSync() else { return }
        viewModel.syncNow()
    }

    func didTapGetPlus() {
        PaywallViewController.present(for: .cloudSync, from: self)
    }

    /// Free for everyone (plan 5f): a Free or lapsed user gets their cloud copy back on this device.
    func didTapRestoreCopy() {
        let free = SyncPlace.allCases.filter { !connected.contains($0) }
        guard free.count > 1 else {
            if let only = free.first { connectCloud(only) }
            return
        }
        let sheet = UIAlertController(title: "cloudSync.plus.restore.title".localized, message: nil,
                                      preferredStyle: .actionSheet)
        for place in free {
            sheet.addAction(UIAlertAction(title: place.displayName, style: .default) { [weak self] _ in
                self?.connectCloud(place)
            })
        }
        sheet.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        sheet.popoverPresentationController?.sourceView = contentView
        sheet.popoverPresentationController?.sourceRect = CGRect(x: contentView.bounds.midX, y: contentView.bounds.midY,
                                                                 width: 1, height: 1)
        present(sheet, animated: true)
    }

    /// Shows the paywall when ongoing sync needs Plus. True when the caller may go on.
    private func requirePlusForSync() -> Bool {
        Entitlements.shared.requirePlus(.cloudSync, allowed: SyncController.shared.plusAllowsSync, from: self)
    }

    /// Two confirmations: it deletes the cloud copy every device syncs with.
    func didTapStartFresh() {
        // It sends this device's data to the cloud: ongoing sync, so Plus.
        guard requirePlusForSync() else { return }
        let alert = UIAlertController(title: "cloudSync.startFresh.title".localized,
                                      message: "cloudSync.startFresh.message".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "cloudSync.startFresh.confirm".localized, style: .destructive) { [weak self] _ in
            self?.confirmStartFreshAgain()
        })
        present(alert, animated: true)
    }

    private func confirmStartFreshAgain() {
        let alert = UIAlertController(title: "cloudSync.startFresh.sureTitle".localized,
                                      message: "cloudSync.startFresh.sureMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "cloudSync.startFresh.confirm".localized, style: .destructive) { [weak self] _ in
            SyncController.shared.startFresh { _, message in
                self?.viewModel.refresh()
                self?.didFail(message)
            }
        })
        present(alert, animated: true)
    }

    private func confirmDisconnect(_ place: SyncPlace) {
        let alert = UIAlertController(
            title: String(format: "cloudSync.disconnect.title".localized, place.displayName),
            message: String(format: "cloudSync.disconnect.message".localized, place.displayName),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "cloudSync.disconnect".localized, style: .destructive) { [weak self] _ in
            self?.viewModel.disconnect(place)
        })
        present(alert, animated: true)
    }
}

extension CloudSyncSettingsViewController: CloudSyncSettingsViewModelDelegate {
    func didUpdate(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool) {
        connected = Set(rows.filter(\.connected).map(\.place))
        contentView.update(rows: rows, canSyncNow: canSyncNow, isSyncing: isSyncing)
    }

    func didUpdatePlusNotice(_ notice: CloudSyncPlusNotice?) {
        contentView.updatePlusNotice(notice)
    }

    func didFail(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
