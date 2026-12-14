//
//  CategoriesListViewController.swift
//  Finova
//
//  Settings → Categories. Shown and hidden categories; tap to edit, swipe to hide/show (and to
//  delete a custom one nothing uses), Edit to reorder, + to add.
//

import UIKit

final class CategoriesListViewController: UITableViewController {

    private let catalog: CategoryCatalog
    private var shown: [CategoryEntry] = []
    private var hidden: [CategoryEntry] = []

    init(catalog: CategoryCatalog = .shared) {
        self.catalog = catalog
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the list as a sheet with its own navigation bar.
    static func present(from presenter: UIViewController) {
        let nav = UINavigationController(rootViewController: CategoriesListViewController())
        nav.view.tintColor = Colors.mainMagenta
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "categories.title".localized
        tableView.backgroundColor = Colors.sheetSurface
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.allowsSelectionDuringEditing = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.addTapped() })
        add.accessibilityLabel = "categories.new".localized
        navigationItem.rightBarButtonItems = [add, editButtonItem]
        NotificationCenter.default.addObserver(
            self, selector: #selector(reload), name: .categoriesDidChange, object: nil)
        reload()
    }

    @objc private func reload() {
        let entries = catalog.allEntries
        shown = entries.filter { !$0.isHidden }
        hidden = entries.filter { $0.isHidden }
        tableView.reloadData()
    }

    private func addTapped() {
        // Subscriptions (2.0): Free has a few own categories (defaults never count); Plus has no limit.
        guard Entitlements.shared.requirePlusForNewCategory(from: self) else { return }
        let editor = CategoryEditViewController(mode: .create)
        navigationController?.pushViewController(editor, animated: true)
    }

    private func entry(at indexPath: IndexPath) -> CategoryEntry {
        indexPath.section == 0 ? shown[indexPath.row] : hidden[indexPath.row]
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { hidden.isEmpty ? 1 : 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? shown.count : hidden.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "categories.section.shown".localized : "categories.section.hidden".localized
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == numberOfSections(in: tableView) - 1 else { return nil }
        return catalog.allEntries.contains(where: { !$0.isBuiltIn })
            ? "categories.footer".localized : "categories.footer.empty".localized
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let entry = entry(at: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = entry.category.displayName
        content.textProperties.font = Fonts.textSM.font
        content.textProperties.color = entry.isHidden ? Colors.gray500 : Colors.gray700
        content.textProperties.adjustsFontForContentSizeCategory = true
        if let builtIn = entry.builtIn, entry.customName != nil {
            content.secondaryText = String(format: "categories.defaultName.format".localized, builtIn.localizedName)
            content.secondaryTextProperties.font = Fonts.textXS.font
            content.secondaryTextProperties.color = Colors.gray500
        }
        content.image = CategoryIconImage.image(entry.category.iconName(for: .expense))?.withRenderingMode(.alwaysTemplate)
        content.imageProperties.tintColor = entry.isHidden ? Colors.controlMuted : entry.category.color
        content.imageProperties.maximumSize = CGSize(width: 24, height: 24)
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = Colors.sheetRow
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let editor = CategoryEditViewController(mode: .edit(entry(at: indexPath).category))
        navigationController?.pushViewController(editor, animated: true)
    }

    // MARK: - Swipe: hide, show, delete

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        let entry = entry(at: indexPath)
        var actions: [UIContextualAction] = []
        if !entry.isBuiltIn {
            let delete = UIContextualAction(style: .destructive, title: "categories.delete".localized) {
                [weak self] _, _, done in
                self?.delete(entry.category)
                done(true)
            }
            actions.append(delete)
        }
        if entry.isHidden {
            let show = UIContextualAction(style: .normal, title: "categories.show".localized) {
                [weak self] _, _, done in
                try? self?.catalog.setHidden(entry.category, false)
                done(true)
            }
            show.backgroundColor = Colors.accentFill
            actions.append(show)
        } else if !CategoryCatalog.neverHidden.contains(entry.category) {
            let hide = UIContextualAction(style: .normal, title: "categories.hide".localized) {
                [weak self] _, _, done in
                try? self?.catalog.setHidden(entry.category, true)
                done(true)
            }
            hide.backgroundColor = Colors.gray500
            actions.append(hide)
        }
        let config = UISwipeActionsConfiguration(actions: actions)
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    private func delete(_ category: TransactionCategory) {
        do {
            try catalog.delete(category)
        } catch CategoryError.inUse(let count) {
            let alert = UIAlertController(
                title: String(format: "categories.delete.inUse.title".localized, category.displayName, count),
                message: "categories.delete.inUse.body".localized, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "categories.hide".localized, style: .default) { [weak self] _ in
                try? self?.catalog.setHidden(category, true)
            })
            alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
            present(alert, animated: true)
        } catch CategoryError.groupDenied(let denied) {
            GroupLockedAction.showDenied(denied, from: self)
        } catch {
            let alert = UIAlertController(title: "categories.error.save".localized, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
            present(alert, animated: true)
        }
    }

    // MARK: - Reorder (Edit mode)

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath)
        -> UITableViewCell.EditingStyle { .none }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 0
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath,
                            toProposedIndexPath proposed: IndexPath) -> IndexPath {
        proposed.section == 0 ? proposed : IndexPath(row: shown.count - 1, section: 0)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let moved = shown.remove(at: source.row)
        shown.insert(moved, at: destination.row)
        try? catalog.reorder((shown + hidden).map(\.category))
    }
}
