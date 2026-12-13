//
//  CategoryPickerViewController.swift
//  Finova
//
//  The sheet a category field opens. Replaces the wheel: "New category…" first, then the user's
//  own categories, then the defaults, with a search field, so a custom category is one tap away
//  instead of somewhere in a 27-row wheel.
//

import UIKit

final class CategoryPickerViewController: UITableViewController, UISearchResultsUpdating {

    /// The categories this field offers, in order (already filtered by the caller).
    private var candidates: [TransactionCategory]
    private let selected: TransactionCategory?
    private let transactionType: TransactionType
    private let allowsCreate: Bool
    private let onPick: (TransactionCategory, _ created: Bool) -> Void

    private var custom: [TransactionCategory] = []
    private var defaults: [TransactionCategory] = []
    private var query = ""

    private enum Section { case create, custom, defaults }
    private var sections: [Section] = []

    init(candidates: [TransactionCategory], selected: TransactionCategory?, transactionType: TransactionType = .expense,
         allowsCreate: Bool = true, onPick: @escaping (TransactionCategory, Bool) -> Void) {
        self.candidates = candidates
        self.selected = selected
        self.transactionType = transactionType
        self.allowsCreate = allowsCreate
        self.onPick = onPick
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "categories.picker.title".localized
        tableView.backgroundColor = Colors.sheetSurface
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })

        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "categories.picker.search".localized
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        rebuild()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scrollToSelected()
    }

    private func rebuild() {
        let folded = CategoryCatalog.fold(query)
        let matches = candidates.filter {
            folded.isEmpty || CategoryCatalog.fold($0.displayName).contains(folded)
        }
        custom = matches.filter { !$0.isBuiltIn }
        defaults = matches.filter { $0.isBuiltIn }
        sections = []
        if allowsCreate && query.isEmpty { sections.append(.create) }
        if !custom.isEmpty { sections.append(.custom) }
        if !defaults.isEmpty { sections.append(.defaults) }
        tableView.reloadData()
    }

    private func scrollToSelected() {
        guard let selected, query.isEmpty else { return }
        for (sectionIndex, section) in sections.enumerated() {
            if let row = rows(in: section).firstIndex(of: selected) {
                tableView.scrollToRow(at: IndexPath(row: row, section: sectionIndex), at: .middle, animated: false)
                return
            }
        }
    }

    private func rows(in section: Section) -> [TransactionCategory] {
        switch section {
        case .create: return []
        case .custom: return custom
        case .defaults: return defaults
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        rebuild()
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section] == .create ? 1 : rows(in: sections[section]).count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .create: return nil
        case .custom: return "categories.section.yours".localized
        case .defaults: return "categories.section.defaults".localized
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.textProperties.font = Fonts.textSM.font
        content.textProperties.adjustsFontForContentSizeCategory = true
        cell.accessoryType = .none
        cell.backgroundColor = Colors.sheetRow
        switch sections[indexPath.section] {
        case .create:
            content.text = "categories.new".localized
            content.textProperties.color = Colors.accentText
            content.image = UIImage(systemName: "plus.circle")
            content.imageProperties.tintColor = Colors.mainMagenta
        case .custom, .defaults:
            let category = rows(in: sections[indexPath.section])[indexPath.row]
            content.text = category.displayName
            content.textProperties.color = Colors.gray700
            content.image = CategoryIconImage.image(category.iconName(for: transactionType))?.withRenderingMode(.alwaysTemplate)
            content.imageProperties.tintColor = category.color
            content.imageProperties.maximumSize = CGSize(width: 24, height: 24)
            cell.accessoryType = category == selected ? .checkmark : .none
            cell.tintColor = Colors.mainMagenta
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .create:
            guard Entitlements.shared.requirePlusForNewCategory(from: self) else { return }
            let editor = CategoryEditViewController(mode: .create) { [weak self] category in
                guard let self else { return }
                self.onPick(category, true)
                self.presentingViewController?.dismiss(animated: true)
            }
            navigationController?.pushViewController(editor, animated: true)
        case .custom, .defaults:
            let category = rows(in: sections[indexPath.section])[indexPath.row]
            onPick(category, false)
            dismiss(animated: true)
        }
    }

    // MARK: - Presenting

    /// Shows the picker as a sheet over `presenter`.
    static func present(from presenter: UIViewController, candidates: [TransactionCategory],
                        selected: TransactionCategory?, transactionType: TransactionType = .expense,
                        allowsCreate: Bool = true, onPick: @escaping (TransactionCategory, Bool) -> Void) {
        let picker = CategoryPickerViewController(
            candidates: candidates, selected: selected, transactionType: transactionType,
            allowsCreate: allowsCreate, onPick: onPick)
        let nav = UINavigationController(rootViewController: picker)
        nav.view.tintColor = Colors.mainMagenta
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: true)
    }
}

extension UIView {
    /// The view controller at the top of this view's window, for presenting a sheet from a view.
    var topPresenter: UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
