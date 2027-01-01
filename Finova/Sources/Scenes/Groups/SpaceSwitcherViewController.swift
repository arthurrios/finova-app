//
//  SpaceSwitcherViewController.swift
//  Finova
//
//  The space switcher (Arthur's pick, 2026-12-11): a sheet from the Dashboard title. Personal,
//  every group this login is an active member of (member count, cloud), and "Create group".
//  Picking a space switches the whole app (`ActiveSpace`); the tab bar does not change.
//

import UIKit

final class SpaceSwitcherViewController: UITableViewController {

    struct Row: Equatable {
        let space: SyncSpace
        let title: String
        let subtitle: String?
    }

    private let account: String?
    private let onCreateGroup: () -> Void
    private let onOpenGroup: (String) -> Void
    private var rows: [Row] = []
    private var current: SyncSpace = .personal

    private enum Section: Int, CaseIterable { case backgroundRefresh, spaces, create }

    init(account: String? = ActiveSpace.shared.currentAccount, onCreateGroup: @escaping () -> Void,
         onOpenGroup: @escaping (String) -> Void = { _ in }) {
        self.account = account
        self.onCreateGroup = onCreateGroup
        self.onOpenGroup = onOpenGroup
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Presents the switcher as a sheet (medium and large), like the app's other pickers.
    static func present(from presenter: UIViewController, onCreateGroup: @escaping () -> Void,
                        onOpenGroup: @escaping (String) -> Void = { _ in }) {
        let switcher = SpaceSwitcherViewController(onCreateGroup: onCreateGroup, onOpenGroup: onOpenGroup)
        let nav = UINavigationController(rootViewController: switcher)
        nav.view.tintColor = Colors.mainMagenta
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = CornerRadius.bottomSheet
        }
        presenter.present(nav, animated: true)
    }

    // MARK: - Rows

    /// Personal first, then every group this login is an active member of, by name.
    static func rows(account: String?, db: DBHelper = .shared) -> [Row] {
        var rows = [Row(space: .personal, title: "dashboard.context.personal".localized, subtitle: nil)]
        guard let account else { return rows }
        for group in GroupSpaceStore.allGroups(db: db) where group.activeMember(account) != nil {
            rows.append(Row(space: .group(group.id), title: group.name,
                            subtitle: subtitle(memberCount: group.activeMembers.count,
                                              place: GroupText.placeLabel(groupId: group.id, account: account, db: db))))
        }
        return rows
    }

    /// "3 members · iCloud" or "3 members · Google Drive".
    static func subtitle(memberCount: Int, place: String?) -> String {
        let members = memberCount == 1
            ? "groups.switcher.members.one".localized
            : String(format: "groups.switcher.members.other".localized, memberCount)
        return place.map { members + " · " + $0 } ?? members
    }

    /// The name the Dashboard title shows for the active space.
    static func title(of space: SyncSpace, db: DBHelper = .shared) -> String {
        guard let groupId = space.groupId,
              let group = GroupSpaceStore.load(groupId: groupId, db: db) else {
            return "dashboard.context.personal".localized
        }
        return group.name
    }

    // MARK: - View

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "groups.switcher.title".localized
        tableView.backgroundColor = Colors.sheetSurface
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .familyGroupsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: BackgroundRefreshWarning.didChange, object: nil)
    }

    /// Background App Refresh is off and this login has a group: group changes come late.
    static func showsBackgroundRefreshWarning(rows: [Row], status: UIBackgroundRefreshStatus) -> Bool {
        rows.contains { $0.space.groupId != nil } && BackgroundRefreshWarning.shows(status)
    }

    private var showsWarning = false

    @objc private func reload() {
        rows = Self.rows(account: account)
        current = ActiveSpace.shared.current
        showsWarning = Self.showsBackgroundRefreshWarning(rows: rows, status: UIApplication.shared.backgroundRefreshStatus)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .backgroundRefresh: return showsWarning ? 1 : 0
        case .spaces: return rows.count
        default: return 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "cell")
        cell.backgroundColor = GroupsUI.cardRow
        if Section(rawValue: indexPath.section) == .backgroundRefresh {
            BackgroundRefreshWarning.configure(cell)
            return cell
        }
        var content = cell.defaultContentConfiguration()
        switch Section(rawValue: indexPath.section) {
        case .spaces:
            let row = rows[indexPath.row]
            content.text = row.title
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.gray700
            content.secondaryText = row.subtitle
            content.secondaryTextProperties.font = Fonts.textXS.font
            content.secondaryTextProperties.color = Colors.gray500
            content.image = UIImage(systemName: row.space == .personal ? "person.fill" : "person.3.fill")
            content.imageProperties.tintColor = Colors.mainMagenta
            cell.accessoryType = .none
            cell.tintColor = Colors.mainMagenta
            cell.accessoryView = accessory(groupId: row.space.groupId, selected: row.space == current)
            cell.accessibilityTraits = row.space == current ? [.button, .selected] : [.button]
            if row.space == .personal { cell.accessibilityIdentifier = CoachMarkTarget.spacesList.rawValue }
        default:
            cell.accessibilityIdentifier = CoachMarkTarget.spacesCreate.rawValue
            content.text = "groups.switcher.create".localized
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.accentText
            content.image = UIImage(systemName: "plus.circle.fill")
            content.imageProperties.tintColor = Colors.mainMagenta
        }
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing2, leading: Metrics.spacing3, bottom: Metrics.spacing2, trailing: Metrics.spacing3)
        cell.contentConfiguration = content
        return cell
    }

    /// An info button that opens the group screen (groups only), then the checkmark of the active
    /// space. Both columns keep a fixed width so every row lines up, selected or not.
    private func accessory(groupId: String?, selected: Bool) -> UIView {
        let info = UIButton(type: .system)
        info.setImage(UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)), for: .normal)
        info.tintColor = Colors.iconAccent
        info.accessibilityLabel = "groupDetails.header.title".localized
        if let groupId {
            if groupId == rows.first(where: { $0.space.groupId != nil })?.space.groupId {
                info.accessibilityIdentifier = CoachMarkTarget.spacesInfo.rawValue
            }
            info.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let open = self.onOpenGroup
                self.dismiss(animated: true) { open(groupId) }
            }, for: .touchUpInside)
        } else {
            info.alpha = 0
            info.isUserInteractionEnabled = false
            info.isAccessibilityElement = false
        }
        let check = UIImageView(image: UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        check.tintColor = Colors.mainMagenta
        check.contentMode = .center
        check.alpha = selected ? 1 : 0
        check.isAccessibilityElement = false
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 72, height: 32))
        info.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        check.frame = CGRect(x: 48, y: 4, width: 24, height: 24)
        container.addSubview(info)
        container.addSubview(check)
        return container
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .backgroundRefresh:
            BackgroundRefreshWarning.openSettings()
        case .spaces:
            let space = rows[indexPath.row].space
            UISelectionFeedbackGenerator().selectionChanged()
            ActiveSpace.shared.switchTo(space)
            dismiss(animated: true)
        default:
            let create = onCreateGroup
            dismiss(animated: true) { create() }
        }
    }
}
