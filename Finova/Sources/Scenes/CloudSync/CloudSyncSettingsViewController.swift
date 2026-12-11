//
//  CloudSyncSettingsViewController.swift
//  Finova
//
//  Settings → Sync. Debug builds only, like the sync.
//

#if DEBUG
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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.refresh()
    }
}

extension CloudSyncSettingsViewController: CloudSyncSettingsViewDelegate {
    func handleDidTapBackButton() {
        flowDelegate?.dismissCloudSyncSettings()
    }

    func didTapCloudAction(_ place: SyncPlace) {
        if connected.contains(place) {
            confirmDisconnect(place)
        } else if place == .drive {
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
        viewModel.syncNow()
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

    func didFail(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
#endif
