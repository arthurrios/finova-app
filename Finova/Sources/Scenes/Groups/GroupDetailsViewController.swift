//
//  GroupDetailsViewController.swift
//  Finova
//
//  The group screen (family groups step 6b), from the space switcher and from Settings: name,
//  the people as photos (tap one: what they see, owner only; + invites), "Former member" greyed,
//  "Notify me about changes", Transparent Mode (the member's own switch), Leave or Delete group.
//  Actions the user may not do keep their row with a lock; a tap says who did not give access.
//

import CloudKit
import UIKit

final class GroupDetailsViewController: UITableViewController {

    private enum Section: Int, CaseIterable { case backgroundRefresh, money, members, settings, cloud, demo, danger }
    private enum SettingsRow: Int, CaseIterable { case notify, reminders, transparent, share, copyPersonal, mergePersonal }

    /// The rows shown: the starting copy only while the group can take it.
    private var settingsRows: [SettingsRow] {
        // An adult with their own money picks here what the owner sees of it.
        [.notify, .reminders, viewModel.money.mayShare(groupId: viewModel.groupId) ? .share : .transparent] + (viewModel.canCopyPersonal ? [.copyPersonal] : []) + [.mergePersonal]
    }

    private let viewModel: GroupDetailsViewModel
    private let makePermissions: (String) -> UIViewController
    private let headerAvatar = GroupAvatarView(size: 56)
    private let headerName = UILabel()
    private let headerSubtitle = UILabel()
    private let renameButton = UIButton(type: .system)
    private var busy = false
    private let people = FamilyPeopleCarousel()

    init(viewModel: GroupDetailsViewModel, makePermissions: @escaping (String) -> UIViewController) {
        self.viewModel = viewModel
        self.makePermissions = makePermissions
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

    // MARK: - View

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "groupDetails.header.title".localized
        GroupsUI.styleTable(tableView)
        tableView.register(GroupMemberCell.self, forCellReuseIdentifier: GroupMemberCell.reuseId)
        tableView.register(GroupSwitchCell.self, forCellReuseIdentifier: "switch")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "people")
        tableView.register(GroupCopyProgressCell.self, forCellReuseIdentifier: GroupCopyProgressCell.reuseId)
        people.onSelect = { [weak self] uid in self?.open(uid) }
        people.onAdd = { [weak self] in self?.invite() }
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }
        setupHeader()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .familyGroupsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(driveCopyMoved), name: .driveCopyStepChanged, object: nil)
        // Background App Refresh changed in Settings (or Low Power Mode): the warning row follows.
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: BackgroundRefreshWarning.didChange, object: nil)
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keepScreenOn(false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        keepScreenOn(viewModel.driveCopyStep != nil)
    }

    /// The iPhone does not lock by itself while the person watches the copy: a locked iPhone stops it.
    private func keepScreenOn(_ on: Bool) { UIApplication.shared.isIdleTimerDisabled = on }

    /// The copy to Google Drive took a step: the row moves in place, without drawing the table again.
    @objc private func driveCopyMoved(_ note: Notification) {
        guard note.object as? String == viewModel.groupId else { return }
        let step = viewModel.driveCopyStep
        keepScreenOn(step != nil && viewIfLoaded?.window != nil)
        guard let step, let row = driveCopyRows.firstIndex(of: .progress) else { return reload() }
        let cell = tableView.cellForRow(at: IndexPath(row: row, section: Section.cloud.rawValue)) as? GroupCopyProgressCell
        cell?.show(GroupDetailsViewModel.progressText(step))
    }

    /// Background App Refresh is off: iOS does not wake the app for group changes, so they come late.
    private var showsBackgroundRefreshWarning = false

    @objc private func reload() {
        viewModel.reload()
        guard viewModel.exists else {
            // Left, removed or deleted (here or on another phone): nothing to show.
            if presentedViewController == nil { close() }
            return
        }
        headerName.text = viewModel.name
        headerSubtitle.text = viewModel.subtitle
        headerAvatar.configure(initials: GroupText.initials(viewModel.name), muted: false)
        renameButton.isHidden = !viewModel.isOwner
        moneyRows = viewModel.moneyRows
        showsBackgroundRefreshWarning = BackgroundRefreshWarning.showsNow
        myAlertsCode = viewModel.myAlertsCode()
        driveCopyRows = viewModel.driveCopyRows
        cloudRow = viewModel.cloudRow
        tableView.reloadData()
        askAboutNextAlertsPhone()
    }

    /// Read once per reload, so a tap is on the row that was drawn.
    private var moneyRows: [GroupDetailsViewModel.MoneyRow] = []

    private var driveCopyRows: [GroupDetailsViewModel.DriveCopyRow] = []
    private var cloudRow: GroupDetailsViewModel.CloudRow?

    /// A View only member's phone waiting for the owner: the code it shows (members footer).
    private var myAlertsCode: String?

    /// Owner: one member phone at a time asks for alerts; trust it only when the codes match.
    private func askAboutNextAlertsPhone() {
        guard presentedViewController == nil, let request = viewModel.addressRequests.first else { return }
        let name = viewModel.memberName(request.uid)
        let alert = UIAlertController(title: "groups.alerts.confirm.title".localized,
                                      message: "groups.alerts.confirm.message".localized(name, request.code),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "groups.alerts.confirm.ok".localized, style: .default) { [weak self] _ in
            self?.viewModel.confirm(request)
            self?.reload()
        })
        alert.addAction(UIAlertAction(title: "groups.alerts.confirm.no".localized, style: .destructive) { [weak self] _ in
            self?.viewModel.refuse(request)
            self?.reload()
        })
        alert.addAction(UIAlertAction(title: "groups.alerts.confirm.later".localized, style: .cancel))
        present(alert, animated: true)
    }

    private func close() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    private func setupHeader() {
        headerName.font = Fonts.titleLG.font
        headerName.textColor = Colors.gray700
        headerName.adjustsFontSizeToFitWidth = true
        headerName.minimumScaleFactor = 0.6
        headerSubtitle.font = Fonts.textXS.font
        headerSubtitle.textColor = Colors.gray500
        headerSubtitle.numberOfLines = 2
        renameButton.setImage(UIImage(systemName: "pencil", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        renameButton.tintColor = Colors.iconAccent
        renameButton.accessibilityLabel = "groupDetails.rename.title".localized
        renameButton.addAction(UIAction { [weak self] _ in self?.rename() }, for: .touchUpInside)

        let nameRow = UIStackView(arrangedSubviews: [headerName, renameButton])
        nameRow.spacing = Metrics.spacing2
        nameRow.alignment = .center
        let text = UIStackView(arrangedSubviews: [nameRow, headerSubtitle])
        text.axis = .vertical
        text.spacing = Metrics.spacing1
        text.alignment = .leading
        let row = UIStackView(arrangedSubviews: [headerAvatar, text])
        row.spacing = Metrics.spacing4
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 104))
        header.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Metrics.spacing5),
            row.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -Metrics.spacing5),
            row.centerYAnchor.constraint(equalTo: header.centerYAnchor, constant: Metrics.spacing1),
        ])
        tableView.tableHeaderView = header
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .backgroundRefresh: return showsBackgroundRefreshWarning ? 1 : 0
        case .money: return moneyRows.count
        // The people as photos, then who left.
        case .members: return 1 + formerRows.count
        case .settings: return settingsRows.count
        case .cloud: return driveCopyRows.count + (cloudRow == nil ? 0 : 1)
        case .demo: return showsDemo ? demoRows.count : 0
        case .danger: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .backgroundRefresh: return nil
        case .money: return moneyRows.isEmpty ? nil : "family.money.waiting".localized
        case .members: return "groupDetails.members.title".localized
        case .settings: return "groups.details.section.you".localized
        case .cloud: return driveCopyRows.isEmpty && cloudRow == nil ? nil : "groups.move.section".localized
        case .demo: return showsDemo ? "groups.demo.section".localized : nil
        case .danger: return "groupDetails.dangerZone.title".localized
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .settings: return settingsRows.contains(.share) ? nil : "groups.transparent.footer".localized
        case .cloud:
            if viewModel.keepsInDrive, !driveCopyRows.isEmpty { return "groups.both.footer.on".localized }
            switch cloudRow {
            case .moveToDrive?: return "groups.both.footer.off".localized + "\n\n" + "groups.move.footer".localized
            case .moveToICloud?: return "groups.moveICloud.footer".localized
            case .updateDrive?: return "groups.update.footer".localized
            default: return driveCopyRows.isEmpty ? nil : "groups.both.footer.off".localized
            }
        case .danger:
            return viewModel.isOwner ? "groups.delete.footer".localized : "groups.leave.footer".localized
        case .demo: return showsDemo ? "groups.demo.footer".localized : nil
        case .members:
            return [viewModel.isOwner && viewModel.memberRows.contains(where: \.opensPermissions) ? "family.details.footer".localized : nil,
                    "groups.members.photoNote".localized, myAlertsCode.map { "groups.alerts.code.member".localized($0) }]
                .compactMap { $0 }.joined(separator: "\n\n")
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
        switch Section(rawValue: indexPath.section)! {
        case .backgroundRefresh:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            BackgroundRefreshWarning.configure(cell)
            return cell
        case .money:
            let row = moneyRows[indexPath.row]
            let image: String
            switch row {
            case .answer(.incoming): image = "tray.and.arrow.down"
            case .answer(.asked), .answer(.askedToSee): image = "questionmark.circle"
            case .mine: image = "hourglass"
            }
            return actionCell(indexPath, title: viewModel.moneyText(row), image: image, locked: false)
        case .members:
            guard indexPath.row > 0 else { return peopleCell(indexPath) }
            let cell = tableView.dequeueReusableCell(withIdentifier: GroupMemberCell.reuseId, for: indexPath) as! GroupMemberCell
            cell.configure(formerRows[indexPath.row - 1], photo: nil, locked: false)
            return cell
        case .settings:
            let settingsRow = settingsRows[indexPath.row]
            if settingsRow == .copyPersonal {
                return actionCell(indexPath, title: "groups.copy.row".localized, image: "doc.on.doc", locked: false)
            }
            if settingsRow == .mergePersonal {
                return actionCell(indexPath, title: "groups.merge.row".localized, image: "arrow.down.doc", locked: false)
            }
            if settingsRow == .share {
                let level = viewModel.money.shared(groupId: viewModel.groupId).level
                return actionCell(indexPath, title: "family.sharing.row".localized("family.sharing.\(level.rawValue)".localized),
                                  image: "eye", locked: false)
            }
            let cell = tableView.dequeueReusableCell(withIdentifier: "switch", for: indexPath) as! GroupSwitchCell
            switch settingsRow {
            case .notify:
                cell.configure(title: "groups.notify.title".localized, detail: "groups.notify.detail".localized,
                               isOn: viewModel.notifyEnabled, image: "bell.badge")
                cell.onChange = { [weak self] on in self?.viewModel.notifyEnabled = on }
            case .reminders:
                cell.configure(title: "groups.reminders.title".localized, detail: "groups.reminders.detail".localized,
                               isOn: viewModel.remindersEnabled, image: "calendar.badge.clock")
                cell.onChange = { [weak self] on in self?.viewModel.remindersEnabled = on }
            case .transparent:
                let available = GroupDetailsViewModel.transparentModeAvailable
                cell.configure(title: "groups.transparent.title".localized,
                               detail: available ? "groups.transparent.detail".localized : "groups.transparent.soon".localized,
                               isOn: viewModel.transparentModeOn, enabled: available, image: "eye")
                cell.onChange = nil
            case .share, .copyPersonal, .mergePersonal:
                break
            }
            return cell
        case .cloud:
            if indexPath.row < driveCopyRows.count { return driveCopyCell(indexPath, driveCopyRows[indexPath.row]) }
            switch cloudRow {
            case .moveToDrive?:
                return actionCell(indexPath, title: "groups.move.row".localized, image: "arrow.right.doc.on.clipboard",
                                  locked: !viewModel.moveDecision.isAllowed)
            case .moveToICloud?:
                return actionCell(indexPath, title: "groups.moveICloud.row".localized, image: "icloud",
                                  locked: !viewModel.moveDecision.isAllowed)
            case .updateDrive?:
                return actionCell(indexPath, title: "groups.update.row".localized, image: "arrow.triangle.2.circlepath",
                                  locked: !viewModel.moveDecision.isAllowed)
            case .chooseFiles?:
                return actionCell(indexPath, title: "groups.files.row".localized, image: "checklist", locked: false)
            case .connect(.icloud)?:
                return actionCell(indexPath, title: "groups.moveICloud.connect".localized, image: "icloud", locked: false)
            case .connect?:
                return actionCell(indexPath, title: "groups.move.connect".localized, image: "link.badge.plus", locked: false)
            case .moving(.icloud, let moved, let total)?:
                return infoCell(indexPath, text: "groups.moveICloud.progress".localized(moved, total), image: "arrow.triangle.2.circlepath")
            case .moving(_, let moved, let total)?:
                return infoCell(indexPath, text: "groups.move.progress".localized(moved, total), image: "arrow.triangle.2.circlepath")
            case .waitingForOwner(.icloud)?:
                return infoCell(indexPath, text: "groups.moveICloud.waiting".localized, image: "hourglass")
            case .waitingForOwner?, nil:
                return infoCell(indexPath, text: "groups.move.waiting".localized, image: "hourglass")
            }
        case .demo:
            let item = demoRows[indexPath.row]
            return actionCell(indexPath, title: item.title, image: item.image, locked: false)
        case .danger:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            cell.backgroundColor = GroupsUI.cardRow
            var content = cell.defaultContentConfiguration()
            content.text = viewModel.isOwner ? "groupDetails.delete.button".localized : "groupDetails.leave.button".localized
            content.textProperties.font = Fonts.textSMBold.font
            content.textProperties.color = Colors.mainRed
            content.image = UIImage(systemName: viewModel.isOwner ? "trash" : "rectangle.portrait.and.arrow.right")
            content.imageProperties.tintColor = Colors.mainRed
            cell.contentConfiguration = content
            cell.accessoryView = nil
            return cell
        }
    }

    private var formerRows: [GroupDetailsViewModel.MemberRow] { viewModel.memberRows.filter(\.isFormer) }

    private func peopleCell(_ indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "people", for: indexPath)
        cell.backgroundColor = GroupsUI.cardRow
        cell.selectionStyle = .none
        people.accessibilityIdentifier = CoachMarkTarget.groupPeople.rawValue
        if people.superview !== cell.contentView {
            people.removeFromSuperview()
            cell.contentView.addSubview(people)
            let height = people.heightAnchor.constraint(equalToConstant: 122)
            height.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([
                height,
                people.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: Metrics.spacing3),
                people.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -Metrics.spacing2),
                people.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                people.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            ])
        }
        people.configure(viewModel.memberRows.filter { !$0.isFormer }.map { row in
            FamilyPeopleCarousel.Item(id: row.uid, name: row.isMe ? "family.people.you".localized : row.firstName,
                                      caption: row.subtitle, photo: GroupFaces.shared.photo(of: row.uid, groupId: viewModel.groupId))
        }, selected: nil)
        return cell
    }

    /// The owner opens what this person sees; anyone else is told who may.
    private func open(_ uid: String) {
        guard !busy, let row = viewModel.memberRows.first(where: { $0.uid == uid }), !row.isMe, !row.isOwner else { return }
        if case .denied(let denial) = viewModel.memberTapDecision(uid) {
            // A Partner does not change what others see, but may send them money.
            if let form = FamilyTransferViewController(service: viewModel.money, groupId: viewModel.groupId, person: uid),
               viewModel.money.mayTake(from: viewModel.groupId) {
                return WalletNavigator.present(form, from: self)
            }
            GroupsUI.showDenied(denial, action: .editPermissions(memberUid: uid), group: viewModel.group, from: self)
            return
        }
        navigationController?.pushViewController(makePermissions(uid), animated: true)
    }

    private func open(_ row: GroupDetailsViewModel.MoneyRow) {
        switch row {
        case .answer(let item):
            guard let screen = FamilyMoneyPrompt.screen(item, service: viewModel.money) else { return }
            WalletNavigator.present(screen, from: self)
        case .mine(let request):
            let alert = UIAlertController(title: viewModel.moneyText(row), message: request.note, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "family.money.mine.keep".localized, style: .cancel))
            alert.addAction(UIAlertAction(title: "family.money.mine.cancel".localized, style: .destructive) { [weak self] _ in
                guard let self else { return }
                do {
                    try self.viewModel.money.cancel(request, groupId: self.viewModel.groupId)
                    FamilyMoneyService.tellTheApp()
                } catch {
                    GroupsUI.showError(error, from: self)
                }
            })
            present(alert, animated: true)
        }
    }

    private func infoCell(_ indexPath: IndexPath, text: String, image: String) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = GroupsUI.cardRow
        var content = cell.defaultContentConfiguration()
        content.text = text
        content.textProperties.font = Fonts.textSM.font
        content.textProperties.color = Colors.gray500
        content.image = UIImage(systemName: image)
        content.imageProperties.tintColor = Colors.gray400
        cell.contentConfiguration = content
        cell.accessoryView = nil
        cell.selectionStyle = .none
        return cell
    }

    private func actionCell(_ indexPath: IndexPath, title: String, image: String, locked: Bool) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = GroupsUI.cardRow
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.font = Fonts.textSMBold.font
        content.textProperties.color = locked ? Colors.gray500 : Colors.accentText
        content.image = UIImage(systemName: image)
        content.imageProperties.tintColor = locked ? Colors.gray400 : Colors.iconAccent
        cell.contentConfiguration = content
        cell.accessoryView = locked ? GroupsUI.lockImage() : nil
        cell.accessibilityHint = locked ? "groups.denied.title".localized : nil
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !busy else { return }
        switch Section(rawValue: indexPath.section)! {
        case .backgroundRefresh:
            BackgroundRefreshWarning.openSettings()
        case .money:
            open(moneyRows[indexPath.row])
        case .members:
            break  // the photos take their own taps
        case .settings:
            let settingsRow = settingsRows[indexPath.row]
            if settingsRow == .copyPersonal {
                confirmCopyPersonal()
            } else if settingsRow == .mergePersonal {
                confirmMerge()
            } else if settingsRow == .share {
                guard let screen = FamilyShareMoneyViewController(service: viewModel.money, groupId: viewModel.groupId) else { return }
                WalletNavigator.present(screen, from: self)
            } else if settingsRow == .transparent, !GroupDetailsViewModel.transparentModeAvailable {
                let alert = UIAlertController(title: "groups.transparent.title".localized,
                                              message: "groups.transparent.soonMessage".localized, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
        case .cloud:
            if indexPath.row < driveCopyRows.count { return openDriveCopy(driveCopyRows[indexPath.row]) }
            switch cloudRow {
            case .moveToDrive?: confirmMoveToDrive()
            case .moveToICloud?: confirmMoveToICloud()
            case .updateDrive?: confirmUpdateDrive()
            case .connect(.icloud)?: run { try await $0.requestICloudAccess() }
            case .chooseFiles?: withGoogle { [weak self] _ in self?.run { try await $0.chooseFiles() } }
            case .connect?: connectGoogleForMove()
            default: break
            }
        case .demo:
            demoRows[indexPath.row].run()
        case .danger:
            // Before the group goes: offer to bring its data into personal (Arthur, 2026-12-14).
            askMergeFirst { [weak self] in
                guard let self else { return }
                self.viewModel.isOwner ? self.confirmDelete() : self.confirmLeave()
            }
        }
    }

    // MARK: - In iCloud and in Google Drive (`GroupDriveCopy`)

    private func driveCopyCell(_ indexPath: IndexPath, _ row: GroupDetailsViewModel.DriveCopyRow) -> UITableViewCell {
        switch row {
        case .toggle:
            let cell = tableView.dequeueReusableCell(withIdentifier: "switch", for: indexPath) as! GroupSwitchCell
            let isOn = viewModel.keepsInDrive
            let copying = viewModel.driveCopyStep != nil
            let detail: String
            switch viewModel.driveCopyState {
            case _ where copying: detail = "groups.both.detail.copying"
            case _ where !isOn: detail = "groups.both.detail.off"
            case .waiting: detail = "groups.both.detail.waiting"
            case .inStep: detail = "groups.both.detail.inStep"
            case .needsGoogle: detail = "groups.both.detail.needsGoogle"
            case .needsKey: detail = "groups.both.detail.needsKey"
            case .gone: detail = "groups.both.detail.gone"
            case .failed: detail = GroupDetailsViewModel.stoppedText(viewModel.driveCopyProblem)
            }
            cell.configure(title: "groups.both.title".localized, detail: detail.localized, isOn: isOn || copying, enabled: !copying, image: "externaldrive.badge.icloud")
            cell.onChange = { [weak self] on in
                guard let self else { return }
                // The switch shows what is true: it moves when the work is done.
                self.tableView.reloadData()
                guard !self.busy else { return }
                on ? self.confirmKeepInDrive() : self.confirmStopDriveCopy()
            }
            return cell
        case .progress:
            let cell = tableView.dequeueReusableCell(withIdentifier: GroupCopyProgressCell.reuseId, for: indexPath) as! GroupCopyProgressCell
            if let step = viewModel.driveCopyStep { cell.show(GroupDetailsViewModel.progressText(step)) }
            return cell
        case .fix(let state):
            let key: String
            switch state {
            case .needsGoogle: key = "groups.both.fix.google"
            case .gone: key = "groups.both.fix.gone"
            default: key = "groups.both.fix.retry"
            }
            return actionCell(indexPath, title: key.localized, image: "arrow.clockwise", locked: false)
        case .invite:
            return actionCell(indexPath, title: "groups.both.invite".localized, image: "person.badge.plus",
                              locked: !viewModel.inviteDecision.isAllowed)
        }
    }

    private func openDriveCopy(_ row: GroupDetailsViewModel.DriveCopyRow) {
        switch row {
        case .toggle, .progress: break  // the switch takes its own taps
        case .fix(.gone): confirmNewDriveFiles()
        case .fix: keepInDrive()
        case .invite:
            if case .denied(let denial) = viewModel.inviteDecision {
                return GroupsUI.showDenied(denial, action: .invite, group: viewModel.group, from: self)
            }
            inviteOnDrive()
        }
    }

    private func confirmKeepInDrive() {
        if case .denied(let denial) = viewModel.moveDecision {
            return GroupsUI.showDenied(denial, action: .moveCloud, group: viewModel.group, from: self)
        }
        confirm("groups.both.on.title", "groups.both.on.message", button: "groups.both.on.button") { [weak self] in self?.keepInDrive() }
    }

    private func confirmStopDriveCopy() {
        confirm("groups.both.stop.title", "groups.both.stop.message", button: "groups.both.stop.button", style: .destructive) { [weak self] in
            self?.withGoogle { _ in
                self?.run(usesGoogle: true, closes: false) { try await $0.stopKeepingInDrive() }
            }
        }
    }

    /// The files are not in the connected Google account: the wrong account, or they were deleted.
    private func confirmNewDriveFiles() {
        let alert = UIAlertController(title: "groups.both.gone.title".localized, message: "groups.both.gone.message".localized,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "groups.both.gone.account".localized, style: .default) { [weak self] _ in
            guard let self else { return }
            DriveRESTClient.reconnectGroups(presenting: self) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: SyncController.shared.requestSync(reason: "another Google account", delay: 0)
                case .failure(let error): GroupsUI.showError(error, from: self)
                }
            }
        })
        alert.addAction(UIAlertAction(title: "groups.both.gone.new".localized, style: .default) { [weak self] _ in self?.keepInDrive() })
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        present(alert, animated: true)
    }

    private func keepInDrive() {
        withGoogle { [weak self] _ in
            // The row in the Cloud section shows how far it is.
            self?.run(usesGoogle: true, closes: false, spins: false) { try await $0.keepInDriveToo() }
        }
    }

    private func confirm(_ title: String, _ message: String, button: String, style: UIAlertAction.Style = .default,
                         then work: @escaping () -> Void) {
        let alert = UIAlertController(title: title.localized, message: message.localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: button.localized, style: style) { _ in work() })
        present(alert, animated: true)
    }

    // MARK: - Move to the other cloud (`GroupCloudMove`)

    private func confirmMoveToDrive() {
        if case .denied(let denial) = viewModel.moveDecision {
            GroupsUI.showDenied(denial, action: .moveCloud, group: viewModel.group, from: self)
            return
        }
        let alert = UIAlertController(title: "groups.move.confirmTitle".localized,
                                      message: "groups.move.confirmMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.move.confirmButton".localized, style: .default) { [weak self] _ in
            self?.withGoogle { _ in self?.run { try await $0.moveToDrive() } }
        })
        present(alert, animated: true)
    }

    private func confirmUpdateDrive() {
        if case .denied(let denial) = viewModel.moveDecision {
            GroupsUI.showDenied(denial, action: .moveCloud, group: viewModel.group, from: self)
            return
        }
        let alert = UIAlertController(title: "groups.update.confirmTitle".localized,
                                      message: "groups.update.confirmMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.update.confirmButton".localized, style: .default) { [weak self] _ in
            self?.withGoogle { _ in self?.run { try await $0.updateDrive() } }
        })
        present(alert, animated: true)
    }

    private func confirmMoveToICloud() {
        if case .denied(let denial) = viewModel.moveDecision {
            GroupsUI.showDenied(denial, action: .moveCloud, group: viewModel.group, from: self)
            return
        }
        let alert = UIAlertController(title: "groups.moveICloud.confirmTitle".localized,
                                      message: "groups.moveICloud.confirmMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.move.confirmButton".localized, style: .default) { [weak self] _ in
            self?.run { try await $0.moveToICloud() }
        })
        present(alert, animated: true)
    }

    private func connectGoogleForMove() {
        withGoogle { [weak self] email in self?.run { try await $0.requestDriveAccess(email: email) } }
    }

    /// Nituva's Drive access for groups on this phone, then `next` with the Google email.
    private func withGoogle(_ next: @escaping (String) -> Void) {
        if let email = DriveRESTClient.groupsEmail { return next(email) }
        DriveRESTClient.connectGroups(presenting: self) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                guard let email = DriveRESTClient.groupsEmail else {
                    return GroupsUI.showError(DriveSyncError.notConnected, from: self)
                }
                next(email)
            case .failure(let error):
                GroupsUI.showError(error, from: self)
            }
        }
    }

    // MARK: - Starting copy

    private func confirmCopyPersonal() {
        let alert = UIAlertController(title: "groups.copy.confirmTitle".localized,
                                      message: "groups.copy.confirmMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.copy.confirm".localized, style: .default) { [weak self] _ in
            self?.copyPersonal()
        })
        present(alert, animated: true)
    }

    private func copyPersonal() {
        Task { @MainActor in
            do {
                let summary = try GroupPersonalCopy.run(groupId: viewModel.groupId, account: viewModel.account)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                tableView.reloadData()
                let done = UIAlertController(
                    title: nil, message: String(format: "groups.copy.done".localized, summary.transactions),
                    preferredStyle: .alert)
                done.addAction(UIAlertAction(title: "OK", style: .default))
                present(done, animated: true)
            } catch {
                GroupsUI.showError(error, from: self)
            }
        }
    }

    // MARK: - Copy back to personal

    private func confirmMerge() {
        let alert = UIAlertController(title: "groups.merge.confirmTitle".localized,
                                      message: "groups.merge.confirmMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.merge.confirm".localized, style: .default) { [weak self] _ in
            self?.merge(then: nil)
        })
        present(alert, animated: true)
    }

    /// Delete or leave: first the choice to copy the group's data into personal.
    private func askMergeFirst(then next: @escaping () -> Void) {
        let alert = UIAlertController(title: "groups.merge.beforeTitle".localized,
                                      message: "groups.merge.beforeMessage".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "groups.merge.beforeCopy".localized, style: .default) { [weak self] _ in
            self?.merge(then: next)
        })
        alert.addAction(UIAlertAction(title: "groups.merge.beforeSkip".localized, style: .default) { _ in next() })
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        present(alert, animated: true)
    }

    private func merge(then next: (() -> Void)?) {
        Task { @MainActor in
            do {
                let summary = try GroupPersonalMerge.run(groupId: viewModel.groupId, account: viewModel.account)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                tableView.reloadData()
                let done = UIAlertController(
                    title: nil, message: "groups.merge.done".localized(summary.updated, summary.added),
                    preferredStyle: .alert)
                done.addAction(UIAlertAction(title: "OK", style: .default) { _ in next?() })
                present(done, animated: true)
            } catch {
                GroupsUI.showError(error, from: self)
            }
        }
    }

    // MARK: - Invite

    private func invite() {
        guard !busy else { return }
        if case .denied(let denial) = viewModel.inviteDecision {
            GroupsUI.showDenied(denial, action: .invite, group: viewModel.group, from: self)
            return
        }
        #if DEBUG || DEMO
        if GroupsDemo.isOn {
            let sheet = GroupsDemoInviteViewController(groupId: viewModel.groupId, groupName: viewModel.name,
                                                      account: viewModel.account)
            present(GroupsUI.sheet(sheet, medium: true), animated: true)
            return
        }
        #endif
        if GroupLocalStore.zone(groupId: viewModel.groupId, account: viewModel.account, db: .shared)?.isDrive == true {
            inviteOnDrive()
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let share = try await GroupCloudKitService.shared.share(groupId: viewModel.groupId, account: viewModel.account)
                let controller = UICloudSharingController(share: share, container: GroupCloudKitService.shared.container)
                controller.availablePermissions = [.allowPrivate, .allowReadWrite]
                controller.modalPresentationStyle = .formSheet
                controller.view.tintColor = Colors.mainMagenta
                present(controller, animated: true)
            } catch {
                GroupsUI.showError(error, from: self)
            }
        }
    }

    /// Drive group: the member's Google e-mail gets folder access, then the share sheet sends the
    /// private link (it holds the group key, so it goes only to that person).
    private func inviteOnDrive() {
        let alert = UIAlertController(title: "groups.invite.drive.title".localized,
                                      message: "groups.invite.drive.message".localized, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "groups.invite.drive.placeholder".localized
            field.keyboardType = .emailAddress
            field.textContentType = .emailAddress
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.invite.drive.next".localized, style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let email = alert?.textFields?.first?.text ?? ""
            self.busy = true
            Task { @MainActor in
                defer { self.busy = false }
                do {
                    let invite = try await GroupDriveService.shared.invite(groupId: self.viewModel.groupId, email: email,
                                                                           account: self.viewModel.account)
                    let sheet = UIActivityViewController(activityItems: [invite.url], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = self.view
                    self.present(sheet, animated: true)
                } catch {
                    GroupsUI.showError(error, from: self)
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: - Rename, leave, delete

    private func rename() {
        if case .denied(let denial) = viewModel.decision(.rename) {
            GroupsUI.showDenied(denial, action: .rename, group: viewModel.group, from: self)
            return
        }
        let alert = UIAlertController(title: "groupDetails.rename.title".localized, message: nil, preferredStyle: .alert)
        alert.addTextField { [name = viewModel.name] field in
            field.text = name
            field.autocapitalizationType = .words
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.save".localized, style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            do { try self.viewModel.rename(to: text) } catch { GroupsUI.showError(error, from: self) }
        })
        present(alert, animated: true)
    }

    private func confirmLeave() {
        if case .denied(let denial) = viewModel.decision(.leave) {
            GroupsUI.showDenied(denial, action: .leave, group: viewModel.group, from: self)
            return
        }
        let alert = UIAlertController(title: "groupDetails.leave.button".localized,
                                      message: "groups.leave.message".localized(viewModel.name), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.leave.confirm".localized, style: .destructive) { [weak self] _ in
            self?.run { try await $0.leave() }
        })
        present(alert, animated: true)
    }

    private func confirmDelete() {
        if case .denied(let denial) = viewModel.decision(.deleteGroup) {
            GroupsUI.showDenied(denial, action: .deleteGroup, group: viewModel.group, from: self)
            return
        }
        let others = (viewModel.group?.activeMembers.count ?? 1) - 1
        let message = "groups.delete.message".localized(viewModel.name, others, viewModel.name)
        let alert = UIAlertController(title: "groupDetails.delete.button".localized, message: message, preferredStyle: .alert)
        let delete = UIAlertAction(title: "groups.delete.confirm".localized, style: .destructive) { [weak self] _ in
            self?.run { try await $0.deleteGroup() }
        }
        delete.isEnabled = false
        alert.addTextField { [weak self] field in
            field.placeholder = self?.viewModel.name
            field.autocapitalizationType = .words
            field.addAction(UIAction { [weak self, weak field] _ in
                delete.isEnabled = self?.viewModel.deleteConfirmationMatches(field?.text ?? "") ?? false
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(delete)
        present(alert, animated: true)
    }

    /// `usesGoogle`: an iCloud group's work that needs Google too. `closes`: leaves the screen when done.
    /// `spins`: the small spinner at the top; off for work that shows its steps on the screen.
    private func run(usesGoogle: Bool = false, closes: Bool = true, spins: Bool = true, afterReconnect: Bool = false,
                     _ work: @escaping (GroupDetailsViewModel) async throws -> Void) {
        // A Drive group needs Nituva's Drive access on this device first (asked again after the
        // access changed).
        let isDrive = usesGoogle
            || GroupLocalStore.zone(groupId: viewModel.groupId, account: viewModel.account, db: .shared)?.isDrive == true
        if isDrive, !DriveRESTClient.groupsConnected {
            DriveRESTClient.connectGroups(presenting: self) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: self.run(usesGoogle: usesGoogle, closes: closes, spins: spins, work)
                case .failure(let error): GroupsUI.showError(error, from: self)
                }
            }
            return
        }
        busy = true
        if spins {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
        }
        Task { @MainActor in
            defer {
                busy = false
                navigationItem.rightBarButtonItem = nil
            }
            do {
                try await work(viewModel)
                closes ? close() : reload()
            } catch {
                // Google refused the saved login (access taken back): Google's sheet, then once more.
                if isDrive, !afterReconnect, DriveRESTClient.needsReconnect(error) {
                    DriveRESTClient.reconnectGroups(presenting: self) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .success: self.run(usesGoogle: usesGoogle, closes: closes, spins: spins, afterReconnect: true, work)
                        case .failure(let error): GroupsUI.showError(error, from: self)
                        }
                    }
                    return
                }
                GroupsUI.showError(error, from: self)
            }
        }
    }

    // MARK: - Demo (DEBUG / DEMO builds with -GroupsDemo only)

    private struct DemoRow {
        let title: String
        let image: String
        let run: () -> Void
    }

    private var demoRows: [DemoRow] {
        #if DEBUG || DEMO
        guard GroupsDemo.isOn else { return [] }
        var rows: [DemoRow] = []
        if viewModel.groupId == GroupsDemo.casaId {
            rows.append(DemoRow(title: "groups.demo.anaChange".localized, image: "bolt.horizontal.circle") { [weak self] in
                self?.simulateAnaChange()
            })
        }
        rows.append(DemoRow(title: "groups.demo.invite".localized, image: "envelope.open") { [weak self] in
            guard let self else { return }
            GroupsDemoActions.simulateInvite(from: self)
        })
        return rows
        #else
        return []
        #endif
    }

    #if DEBUG || DEMO
    private func simulateAnaChange() {
        let account = viewModel.account
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GroupsDemo.simulateAnaChange(account: account) }
            DispatchQueue.main.async {
                self.busy = false
                if case .failure(let error) = result { GroupsUI.showError(error, from: self) }
                self.reload()
            }
        }
    }
    #endif
}
