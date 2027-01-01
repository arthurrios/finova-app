//
//  BackupsViewController.swift
//  Finova
//
//  Settings → Backups (docs/cloud-sync-plan.md section 4): make a backup, see every backup on the
//  phone, restore one, share one to Files, delete the ones no longer needed, or import a backup file.
//

import UIKit
import UniformTypeIdentifiers

final class BackupsViewController: UITableViewController {

    private let service: BackupService
    private var backups: [BackupInfo] = []
    /// The backup a staged restore will use. It can not be deleted until that restore is cancelled.
    private var pendingName: String?
    /// True while the user picks several backups to delete.
    private var isSelecting = false

    private lazy var importItem = UIBarButtonItem(
        title: "backups.action.import".localized, primaryAction: UIAction { [weak self] _ in self?.importTapped() })
    private lazy var selectItem = UIBarButtonItem(
        title: "backups.action.select".localized, primaryAction: UIAction { [weak self] _ in self?.setSelecting(true) })
    private lazy var cancelItem = UIBarButtonItem(
        title: "common.cancel".localized, primaryAction: UIAction { [weak self] _ in self?.setSelecting(false) })
    private lazy var closeItem = UIBarButtonItem(
        systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    private lazy var selectAllItem = UIBarButtonItem(
        title: "earlyPayment.selectAll".localized, primaryAction: UIAction { [weak self] _ in self?.selectAllTapped() })
    private lazy var deleteItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: nil, primaryAction: UIAction { [weak self] _ in self?.deleteSelectedTapped() })
        item.tintColor = Colors.mainRed
        return item
    }()

    private enum Section: Int, CaseIterable { case actions, pending, list }

    static func present(from presenter: UIViewController) {
        let nav = UINavigationController(rootViewController: BackupsViewController())
        nav.view.tintColor = Colors.mainMagenta
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: true)
    }

    init(service: BackupService = .shared) {
        self.service = service
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "backups.title".localized
        tableView.backgroundColor = Colors.gray100
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "action")
        tableView.allowsMultipleSelectionDuringEditing = true
        toolbarItems = [.flexibleSpace(), deleteItem, .flexibleSpace()]
        reload()
    }

    private func reload() {
        backups = service.list()
        pendingName = service.pendingRestoreBackupName
        tableView.reloadData()
        updateBars()
    }

    private func canDelete(_ backup: BackupInfo) -> Bool { backup.url.lastPathComponent != pendingName }

    // MARK: - Selecting several

    private func setSelecting(_ selecting: Bool) {
        isSelecting = selecting
        // A row left open by a swipe also counts as editing; close it first.
        if tableView.isEditing { tableView.setEditing(false, animated: false) }
        tableView.setEditing(selecting, animated: true)
        navigationController?.setToolbarHidden(!selecting, animated: true)
        updateBars()
    }

    private var selectedBackups: [BackupInfo] {
        (tableView.indexPathsForSelectedRows ?? [])
            .filter { Section(rawValue: $0.section) == .list }
            .compactMap { backups[safe: $0.row] }
    }

    private func updateBars() {
        navigationItem.leftBarButtonItem = isSelecting ? selectAllItem : closeItem
        if isSelecting {
            navigationItem.rightBarButtonItems = [cancelItem]
        } else {
            navigationItem.rightBarButtonItems = backups.contains(where: canDelete) ? [importItem, selectItem] : [importItem]
        }
        let count = selectedBackups.count
        deleteItem.title = count == 0
            ? "common.delete".localized : String(format: "backups.delete.selected".localized, count)
        deleteItem.isEnabled = count > 0
    }

    private func selectAllTapped() {
        for (row, backup) in backups.enumerated() where canDelete(backup) {
            tableView.selectRow(
                at: IndexPath(row: row, section: Section.list.rawValue), animated: false, scrollPosition: .none)
        }
        updateBars()
    }

    private func deleteSelectedTapped() {
        let chosen = selectedBackups
        guard !chosen.isEmpty else { return }
        confirmDelete(chosen)
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .actions: return 1
        case .pending: return service.hasPendingRestore ? 1 : 0
        case .list: return max(backups.count, 1)
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .list ? "backups.section.list".localized : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .pending: return service.hasPendingRestore ? "backups.pending".localized : nil
        case .list: return "backups.footer".localized
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .actions:
            let cell = tableView.dequeueReusableCell(withIdentifier: "action", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = "backups.backupNow".localized
            content.textProperties.color = Colors.mainMagenta
            content.image = UIImage(systemName: "externaldrive.badge.plus")
            cell.contentConfiguration = content
            cell.accessibilityTraits = .button
            return cell
        case .pending:
            let cell = tableView.dequeueReusableCell(withIdentifier: "action", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = "backups.pending.cancel".localized
            content.textProperties.color = Colors.mainRed
            cell.contentConfiguration = content
            cell.accessibilityTraits = .button
            return cell
        default:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            guard let backup = backups[safe: indexPath.row] else {
                content.text = "backups.empty".localized
                content.textProperties.color = Colors.gray500
                cell.contentConfiguration = content
                cell.selectionStyle = .none
                return cell
            }
            content.text = Self.reasonLabel(for: backup.tag)
            content.secondaryText = Self.detailLine(for: backup)
            content.secondaryTextProperties.color = Colors.gray500
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard Section(rawValue: indexPath.section) == .list, let backup = backups[safe: indexPath.row] else { return false }
        return canDelete(backup)
    }

    override func tableView(
        _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard Section(rawValue: indexPath.section) == .list,
              let backup = backups[safe: indexPath.row], canDelete(backup) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "common.delete".localized) { [weak self] _, _, done in
            self?.confirmDelete([backup])
            done(false)   // the row goes only after the user confirms
        }
        let configuration = UISwipeActionsConfiguration(actions: [delete])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    /// While picking backups to delete, only the backups themselves can be tapped.
    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        guard isSelecting else { return indexPath }
        return self.tableView(tableView, canEditRowAt: indexPath) ? indexPath : nil
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if isSelecting { updateBars() }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isSelecting { return updateBars() }
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .actions: backupNowTapped()
        case .pending:
            service.cancelPendingRestore()
            reload()
        case .list:
            guard let backup = backups[safe: indexPath.row],
                  let cell = tableView.cellForRow(at: indexPath) else { return }
            showActions(for: backup, from: cell)
        case nil: break
        }
    }

    // MARK: - Actions

    private func backupNowTapped() {
        if service.createBackup() != nil {
            reload()
            showAlert(title: "backups.done.title".localized, message: nil)
        } else {
            showAlert(title: "backups.failed".localized, message: nil)
        }
    }

    private func showActions(for backup: BackupInfo, from cell: UIView) {
        let sheet = UIAlertController(
            title: Self.reasonLabel(for: backup.tag), message: Self.detailLine(for: backup), preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "backups.action.restore".localized, style: .destructive) { [weak self] _ in
            self?.confirmRestore(backup)
        })
        sheet.addAction(UIAlertAction(title: "backups.action.share".localized, style: .default) { [weak self] _ in
            self?.share(backup, from: cell)
        })
        if canDelete(backup) {
            sheet.addAction(UIAlertAction(title: "common.delete".localized, style: .destructive) { [weak self] _ in
                self?.confirmDelete([backup])
            })
        }
        sheet.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        sheet.popoverPresentationController?.sourceView = cell
        sheet.popoverPresentationController?.sourceRect = cell.bounds
        present(sheet, animated: true)
    }

    private func confirmDelete(_ chosen: [BackupInfo]) {
        let title = chosen.count == 1
            ? "backups.delete.title.one".localized
            : String(format: "backups.delete.title.many".localized, chosen.count)
        let alert = UIAlertController(title: title, message: Self.deleteMessage(for: chosen), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "common.delete".localized, style: .destructive) { [weak self] _ in
            self?.delete(chosen)
        })
        present(alert, animated: true)
    }

    private func delete(_ chosen: [BackupInfo]) {
        let failed = chosen.filter { (try? service.delete($0)) == nil }
        setSelecting(false)
        reload()
        if !failed.isEmpty { showAlert(title: "backups.delete.failed".localized, message: nil) }
    }

    private func confirmRestore(_ backup: BackupInfo) {
        let alert = UIAlertController(
            title: "backups.restore.title".localized, message: "backups.restore.message".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "backups.action.restore".localized, style: .destructive) { [weak self] _ in
            self?.stageRestore(backup)
        })
        present(alert, animated: true)
    }

    private func stageRestore(_ backup: BackupInfo) {
        do {
            try service.stageRestore(backup)
            reload()
            showAlert(title: "backups.restore.staged.title".localized, message: "backups.restore.staged.message".localized)
        } catch {
            showAlert(title: Self.message(for: error), message: nil)
        }
    }

    private func share(_ backup: BackupInfo, from source: UIView) {
        var items: [Any] = [backup.url]
        let sidecar = BackupService.sidecarURL(for: backup.url)
        if FileManager.default.fileExists(atPath: sidecar.path) { items.append(sidecar) }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = source
        activity.popoverPresentationController?.sourceRect = source.bounds
        present(activity, animated: true)
    }

    private func importTapped() {
        let types = [UTType(filenameExtension: "sqlite"), UTType.database, UTType.data].compactMap { $0 }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func showAlert(title: String, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        present(alert, animated: true)
    }

    // MARK: - Labels

    static func reasonLabel(for tag: String) -> String {
        switch tag {
        case "manual": return "backups.reason.manual".localized
        case "pre-restore": return "backups.reason.preRestore".localized
        case "imported": return "backups.reason.imported".localized
        case "pre-import": return "backups.reason.preImport".localized
        case let tag where tag.hasPrefix("pre-group-"): return "backups.reason.preGroup".localized
        case "pre-manual-repair", "pre-consolidate", "pre-installment-parent-repair":
            return "backups.reason.preRepair".localized
        default: return "backups.reason.preUpdate".localized
        }
    }

    /// Says which backup goes (when it is one), that it is final, and when some were made by the app.
    static func deleteMessage(for chosen: [BackupInfo]) -> String {
        var lines: [String] = []
        if chosen.count == 1, let only = chosen.first {
            lines.append("\(reasonLabel(for: only.tag)) · \(detailLine(for: only))")
        }
        if chosen.contains(where: { $0.tag != "manual" && $0.tag != "imported" }) {
            lines.append("backups.delete.automatic".localized)
        }
        lines.append("backups.delete.message".localized)
        return lines.joined(separator: "\n\n")
    }

    static func detailLine(for backup: BackupInfo) -> String {
        let date = DateFormatter.localizedString(from: backup.date, dateStyle: .medium, timeStyle: .short)
        var parts = [date]
        if let count = backup.transactionCount {
            parts.append(String(format: "backups.count".localized, count))
        }
        parts.append(ByteCountFormatter.string(fromByteCount: backup.sizeBytes, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    static func message(for error: Error) -> String {
        switch error as? BackupError {
        case .madeByNewerApp: return "backups.import.newer".localized
        case .notADatabase, .damaged, .missingTables: return "backups.import.failed".localized
        default: return "backups.failed".localized
        }
    }

    /// Shown once, on the first dashboard after a launch that applied a restore.
    static func showLastRestoreOutcomeIfNeeded(from presenter: UIViewController) {
        guard let outcome = BackupService.shared.takeLastRestoreOutcome() else { return }
        let title: String
        let message: String
        switch outcome {
        case .restored:
            title = "backups.restored.title".localized
            message = "backups.restored.message".localized
        case .failedKeptCurrent:
            title = "backups.restoreFailed.title".localized
            message = "backups.restoreFailed.message".localized
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        presenter.present(alert, animated: true)
    }
}

extension BackupsViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            try service.importBackup(from: url)
            reload()
        } catch {
            showAlert(title: Self.message(for: error), message: nil)
        }
    }
}
