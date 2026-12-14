//
//  GroupsListViewController.swift
//  Finova
//
//  Settings → Family groups (step 6b): every group this login is an active member of, each opening
//  the group screen, and "Create group".
//

import UIKit

final class GroupsListViewController: UITableViewController {

    private enum Section: Int, CaseIterable { case groups, create, demo }

    private let account: String?
    private let makeDetails: (String) -> UIViewController
    private let makeCreate: () -> UIViewController
    private var groups: [FamilyGroup] = []

    init(account: String? = ActiveSpace.shared.currentAccount,
         makeDetails: @escaping (String) -> UIViewController,
         makeCreate: @escaping () -> UIViewController) {
        self.account = account
        self.makeDetails = makeDetails
        self.makeCreate = makeCreate
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var showsDemo: Bool {
        #if DEBUG || DEMO
        return GroupsDemo.isOn
        #else
        return false
        #endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "groups.settings.title".localized
        GroupsUI.styleTable(tableView)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .familyGroupsChanged, object: nil)
        reload()
    }

    @objc private func reload() {
        guard let account else { groups = []; tableView.reloadData(); return }
        groups = GroupSpaceStore.allGroups(db: .shared).filter { $0.activeMember(account) != nil }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .groups: return groups.count
        case .create: return 1
        case .demo: return showsDemo ? 1 : 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .groups: return groups.isEmpty ? "budgetGroups.empty.subtitle".localized : nil
        case .create: return "groups.settings.footer".localized
        case .demo: return showsDemo ? "groups.demo.footer".localized : nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .demo && showsDemo ? "groups.demo.section".localized : nil
    }

    override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.font = Fonts.textXS.font
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = Colors.gray500
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "cell")
        cell.backgroundColor = GroupsUI.cardRow
        var content = cell.defaultContentConfiguration()
        switch Section(rawValue: indexPath.section)! {
        case .groups:
            let group = groups[indexPath.row]
            content.text = group.name
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.gray700
            let role = group.isOwner(account ?? "") ? "groups.role.owner".localized : "groups.role.member".localized
            content.secondaryText = SpaceSwitcherViewController.subtitle(memberCount: group.activeMembers.count,
                                                                           place: GroupText.placeLabel(groupId: group.id)) + " · " + role
            content.secondaryTextProperties.font = Fonts.textXS.font
            content.secondaryTextProperties.color = Colors.gray500
            content.image = UIImage(systemName: "person.3.fill")
            content.imageProperties.tintColor = Colors.iconAccent
            cell.accessoryType = .disclosureIndicator
        case .create:
            content.text = "groups.switcher.create".localized
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.accentText
            content.image = UIImage(systemName: "plus.circle.fill")
            content.imageProperties.tintColor = Colors.iconAccent
        case .demo:
            content.text = "groups.demo.invite".localized
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.accentText
            content.image = UIImage(systemName: "envelope.open")
            content.imageProperties.tintColor = Colors.iconAccent
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section)! {
        case .groups:
            navigationController?.pushViewController(makeDetails(groups[indexPath.row].id), animated: true)
        case .create:
            navigationController?.pushViewController(makeCreate(), animated: true)
        case .demo:
            #if DEBUG || DEMO
            GroupsDemoActions.simulateInvite(from: self)
            #endif
        }
    }
}
