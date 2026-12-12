//
//  MemberPermissionsViewController.swift
//  Finova
//
//  One member's switches (plan section 9), owner only: three preset chips (View only, Member
//  default, Full access), then the 15 data switches (3 kinds x create, edit own, edit everyone's,
//  delete own, delete everyone's), invite and remove members, and "Remove member". Saving calls
//  `GroupCloudKitService.updatePermissions`, which also updates the iCloud share (View only =
//  read-only participant).
//

import UIKit

final class MemberPermissionsViewController: UITableViewController {

    private enum Section: Int, CaseIterable { case presets, transactions, budgets, cards, members, remove }

    private let viewModel: MemberPermissionsEditorViewModel
    private let chips = UIStackView()
    private var chipButtons: [MemberPermissionsEditorViewModel.Preset: UIButton] = [:]
    private var saving = false

    init(viewModel: MemberPermissionsEditorViewModel) {
        self.viewModel = viewModel
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = viewModel.memberName
        GroupsUI.styleTable(tableView)
        tableView.register(GroupSwitchCell.self, forCellReuseIdentifier: "switch")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "chips")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "groups.save".localized, primaryAction: UIAction { [weak self] _ in self?.save() })
        setupChips()
        refresh()
    }

    private func setupChips() {
        chips.axis = .horizontal
        chips.spacing = Metrics.spacing2
        chips.distribution = .fillEqually
        for preset in MemberPermissionsEditorViewModel.Preset.allCases {
            var config = UIButton.Configuration.plain()
            config.title = preset.titleKey.localized
            config.titleLineBreakMode = .byTruncatingTail
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = Fonts.buttonSM.font
                return attrs
            }
            let button = UIButton(configuration: config)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.layer.cornerRadius = CornerRadius.large
            button.layer.borderWidth = 1
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                self.viewModel.apply(preset)
                self.refresh()
            }, for: .touchUpInside)
            chipButtons[preset] = button
            chips.addArrangedSubview(button)
        }
    }

    private func refresh() {
        let selected = viewModel.preset
        for (preset, button) in chipButtons {
            let on = preset == selected
            button.configuration?.baseForegroundColor = on ? Colors.textOnColor : Colors.accentText
            button.backgroundColor = on ? Colors.accentFill : Colors.lowMagenta
            button.dynamicBorderColor = on ? Colors.accentFill : Colors.mainMagenta.withAlphaComponent(0.5)
            button.isEnabled = viewModel.canEdit
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
        navigationItem.rightBarButtonItem?.isEnabled = viewModel.canEdit && viewModel.hasChanges && !saving
        tableView.reloadData()
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    private func kind(_ section: Section) -> GroupDataKind? {
        switch section {
        case .transactions: return .transactions
        case .budgets: return .budgets
        case .cards: return .cards
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .presets: return 1
        case .transactions, .budgets, .cards: return GroupDataAction.allCases.count
        case .members: return 2
        case .remove: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let section = Section(rawValue: section)!
        if let kind = kind(section) { return MemberPermissionsEditorViewModel.kindTitle(kind) }
        switch section {
        case .presets: return "groups.permissions.presets".localized
        case .members: return "permissions.section.group".localized
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .presets: return "groups.permissions.presets.footer".localized
        case .cards: return "groups.permissions.cards.footer".localized
        case .remove: return "groups.permissions.remove.footer".localized
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.font = Fonts.textXS.font
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = Colors.gray500
    }

    override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.font = Fonts.textXS.font
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = Colors.gray500
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = Section(rawValue: indexPath.section)!
        if let kind = kind(section) {
            let action = GroupDataAction.allCases[indexPath.row]
            let item = MemberPermissionsEditorViewModel.Switch(kind: kind, action: action)
            let cell = tableView.dequeueReusableCell(withIdentifier: "switch", for: indexPath) as! GroupSwitchCell
            cell.configure(title: MemberPermissionsEditorViewModel.actionTitle(action), detail: nil,
                           isOn: viewModel.isOn(item), enabled: viewModel.canEdit)
            cell.onChange = { [weak self] on in
                self?.viewModel.set(item, on)
                self?.refresh()
            }
            return cell
        }
        switch section {
        case .presets:
            let cell = tableView.dequeueReusableCell(withIdentifier: "chips", for: indexPath)
            cell.backgroundConfiguration = .clear()
            cell.selectionStyle = .none
            guard chips.superview !== cell.contentView else { return cell }
            chips.removeFromSuperview()
            chips.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(chips)
            NSLayoutConstraint.activate([
                chips.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                chips.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
                chips.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                chips.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                chips.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            ])
            return cell
        case .members:
            let cell = tableView.dequeueReusableCell(withIdentifier: "switch", for: indexPath) as! GroupSwitchCell
            if indexPath.row == 0 {
                cell.configure(title: "groups.permissions.invite".localized, detail: nil,
                               isOn: viewModel.canInvite, enabled: viewModel.canEdit)
                cell.onChange = { [weak self] on in self?.viewModel.canInvite = on; self?.refresh() }
            } else {
                cell.configure(title: "groups.permissions.removeMembers".localized, detail: nil,
                               isOn: viewModel.canRemoveMembers, enabled: viewModel.canEdit)
                cell.onChange = { [weak self] on in self?.viewModel.canRemoveMembers = on; self?.refresh() }
            }
            return cell
        default:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            cell.backgroundColor = GroupsUI.cardRow
            var content = cell.defaultContentConfiguration()
            content.text = "permissions.removeMember.button".localized
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.mainRed
            content.image = UIImage(systemName: "person.badge.minus")
            content.imageProperties.tintColor = Colors.mainRed
            cell.contentConfiguration = content
            cell.accessoryView = viewModel.removeDecision.isAllowed ? nil : GroupsUI.lockImage()
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .remove else { return }
        if case .denied(let denial) = viewModel.removeDecision {
            GroupsUI.showDenied(denial, action: .removeMember(uid: viewModel.memberUid),
                                group: GroupSpaceStore.load(groupId: viewModel.groupId, db: .shared), from: self)
            return
        }
        let alert = UIAlertController(title: "permissions.removeMember.confirm.title".localized,
                                      message: "groups.permissions.remove.message".localized(viewModel.memberName),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "permissions.removeMember.button".localized, style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                do {
                    try await self.viewModel.removeMember()
                    self.navigationController?.popViewController(animated: true)
                } catch {
                    GroupsUI.showError(error, from: self)
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: - Save

    private func save() {
        guard !saving else { return }
        saving = true
        refresh()
        Task { @MainActor in
            defer { saving = false; refresh() }
            do {
                try await viewModel.save()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                navigationController?.popViewController(animated: true)
            } catch {
                GroupsUI.showError(error, from: self)
            }
        }
    }
}
