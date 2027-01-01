//
//  FamilyTransferViewController.swift
//  Finova
//
//  Money between a Personal and a family group, in the app's transfer sheet (`TransferFormViewController`'s
//  look): send it, change it, or ask for it when this person may not take money out. And the two sheets
//  that answer: money that came, and someone who asks. The rules are in `FamilyMoneyService`.
//

import UIKit

final class FamilyTransferViewController: WalletFormViewController {
    enum Side: Equatable {
        /// This login's own Personal.
        case personal
        case group(String)
        /// Someone else's Personal, by login.
        case person(String)
    }

    /// What Save does.
    enum Act: Equatable { case give, take, send(String), ask }

    private let service: FamilyMoneyService
    private let groups: [FamilyGroup]
    private(set) var from: Side
    private(set) var to: Side
    private let editedLink: FamilyTransferLink?
    private let onDone: () -> Void

    private let fromBox = UIButton(type: .system)
    private let toBox = UIButton(type: .system)
    private let amountLabel = WalletViews.label("", Fonts.textSMBold, Colors.gray600)
    private let amountInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
    private lazy var dateField = dateInput()
    private let noteInput = Input(placeholder: "family.transfer.note.placeholder".localized)
    private let hint = WalletViews.label("", Fonts.textXS, Colors.gray500, lines: 0)

    /// Nil when this login is in no group it can move money with.
    /// - Parameter person: send to this member of the group.
    init?(service: FamilyMoneyService? = .current, groupId: String? = ActiveSpace.shared.groupId, person: String? = nil,
          onDone: @escaping () -> Void = {}) {
        guard let service else { return nil }
        let groups = service.groups
        guard let group = groups.first(where: { $0.id == groupId }) ?? groups.first else { return nil }
        self.service = service
        self.groups = groups
        self.onDone = onDone
        editedLink = nil
        if let person, person != service.account {
            from = .group(group.id)
            to = .person(person)
        } else if group.id == groupId, service.mayTake(from: group.id) {
            from = .group(group.id)
            to = .personal
        } else {
            from = .personal
            to = .group(group.id)
        }
        super.init(nibName: nil, bundle: nil)
    }

    /// Changes both rows of a transfer. Nil when its group is not on this phone.
    init?(service: FamilyMoneyService? = .current, editing link: FamilyTransferLink, onDone: @escaping () -> Void = {}) {
        guard let service, let group = GroupSpaceStore.load(groupId: link.groupId, db: service.db) else { return nil }
        self.service = service
        self.onDone = onDone
        groups = [group]
        editedLink = link
        let person: Side = link.person.map { $0 == service.account ? .personal : .person($0) } ?? .personal
        from = link.from == nil ? .group(group.id) : person
        to = link.from == nil ? person : .group(group.id)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Opens the form over `vc`. False when there is no group to move money with.
    @discardableResult
    static func present(from vc: UIViewController, groupId: String? = ActiveSpace.shared.groupId, person: String? = nil,
                        onDone: @escaping () -> Void = {}) -> Bool {
        guard let form = FamilyTransferViewController(groupId: groupId, person: person, onDone: onDone) else { return false }
        WalletNavigator.present(form, from: vc)
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for box in [fromBox, toBox] { WalletViews.styleSide(box) }
        let swap = WalletViews.swapButton(target: self, action: #selector(didTapSwap))
        swap.isHidden = editedLink != nil
        let sides = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [fromBox, swap, toBox])
        sides.alignment = .center
        fromBox.widthAnchor.constraint(equalTo: toBox.widthAnchor).isActive = true
        amountInput.addDoneButtonToolbar()
        stack.addArrangedSubview(sides)
        stack.addArrangedSubview(UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [amountLabel, amountInput]))
        stack.addArrangedSubview(field("wallet.transfer.date".localized, dateField))
        stack.addArrangedSubview(field("family.transfer.note".localized, noteInput))
        stack.addArrangedSubview(hint)
        if let editedLink, let held = service.transfer(editedLink) {
            amountInput.setCentsValue(held.amount)
            dateField.textField.text = WalletText.fullDate(held.date)
            noteInput.textField.text = held.link.note
        }
        refresh()
    }

    // MARK: - From and To

    var group: FamilyGroup {
        for side in [from, to] { if case .group(let id) = side, let group = groups.first(where: { $0.id == id }) { return group } }
        return groups[0]
    }

    var act: Act {
        switch (from, to) {
        case (.personal, _): return .give
        case (_, .person(let uid)): return .send(uid)
        default: return editedLink != nil || service.mayTake(from: group.id) ? .take : .ask
        }
    }

    func name(of side: Side) -> String {
        switch side {
        case .personal: return "dashboard.context.personal".localized
        case .group(let id): return groups.first { $0.id == id }?.name ?? ""
        case .person(let uid): return group.members.first { $0.uid == uid }.map(GroupText.displayName) ?? ""
        }
    }

    func set(from: Side, to: Side) {
        self.from = from
        self.to = to
        refresh()
    }

    private func refresh() {
        let asks = act == .ask
        titleLabel.text = (editedLink != nil ? "wallet.transfer.editTitle" : asks ? "family.transfer.ask" : "wallet.transfer.title").localized
        titleLabel.applyStyle()
        saveButton.setTitle((editedLink != nil ? "groups.save" : asks ? "family.transfer.ask" : "wallet.transfer.save").localized, for: .normal)
        for (box, side, caption) in [(fromBox, from, "wallet.transfer.from"), (toBox, to, "wallet.transfer.to")] {
            WalletViews.setSide(box, caption: caption.localized, name: name(of: side))
        }
        amountLabel.text = (asks ? "family.transfer.amount" : "wallet.transfer.youSend").localized
        amountInput.setCurrency(group.currency)
        hint.text = hintText
        fromBox.menu = editedLink == nil ? fromMenu : nil
        toBox.menu = editedLink == nil ? toMenu : nil
    }

    private var hintText: String {
        let house = group.name
        if editedLink != nil { return "family.transfer.hint.edit".localized }
        switch act {
        case .give: return "family.transfer.hint.give".localized(house)
        case .take: return "family.transfer.hint.take".localized(house)
        case .send: return "family.transfer.hint.send".localized(house, name(of: to), name(of: to))
        case .ask: return "family.transfer.hint.ask".localized(GroupText.ownerName(of: group))
        }
    }

    private func action(_ title: String, on: Bool, _ pick: @escaping () -> Void) -> UIAction {
        UIAction(title: title, state: on ? .on : .off) { _ in pick() }
    }

    private var fromMenu: UIMenu {
        var items: [UIMenuElement] = [action(name(of: .personal), on: from == .personal) { [weak self] in
            guard let self else { return }
            self.set(from: .personal, to: .group(self.group.id))
        }]
        items += groups.map { group in
            action(group.name, on: from == .group(group.id)) { [weak self] in
                guard let self else { return }
                // The person goes with the group they are in.
                let stays = self.group.id == group.id && self.from != .personal
                self.set(from: .group(group.id), to: stays ? self.to : .personal)
            }
        }
        if WalletService.shared.hasWallets {
            items.append(UIMenu(options: .displayInline, children: [UIAction(title: "family.transfer.wallets".localized) { [weak self] _ in
                guard let first = WalletService.shared.wallets().first else { return }
                self?.navigationController?.setViewControllers([TransferFormViewController(from: .main, to: .wallet(first.uuid))], animated: false)
            }]))
        }
        return UIMenu(children: items)
    }

    private var toMenu: UIMenu {
        if from == .personal {
            return UIMenu(children: groups.map { group in
                action(group.name, on: to == .group(group.id)) { [weak self] in self?.set(from: .personal, to: .group(group.id)) }
            })
        }
        let source = from
        var items = [action(name(of: .personal), on: to == .personal) { [weak self] in self?.set(from: source, to: .personal) }]
        if service.mayTake(from: group.id) {
            items += group.activeMembers.filter { $0.uid != service.account }.map { member in
                action(GroupText.displayName(member), on: to == .person(member.uid)) { [weak self] in self?.set(from: source, to: .person(member.uid)) }
            }
        }
        return UIMenu(children: items)
    }

    @objc private func didTapSwap() {
        // Nobody sends from someone else's Personal: the other way starts from one's own.
        let other: Side = { if case .person = to { return .personal } else { return to } }()
        set(from: other, to: from)
    }

    // MARK: - Save

    override func didTapSave() {
        view.endEditing(true)
        let amount = amountInput.centsValue, date = noon(date(from: dateField)), note = noteInput.textField.text
        guard amount > 0 else { return showError("wallet.transfer.amountsMissing".localized) }
        do {
            if let editedLink {
                try service.change(editedLink, amount: amount, date: date, note: note)
            } else {
                switch act {
                case .give: try service.move(.personalToGroup, groupId: group.id, amount: amount, date: date, note: note)
                case .take: try service.move(.groupTo(service.account), groupId: group.id, amount: amount, date: date, note: note)
                case .send(let uid): try service.move(.groupTo(uid), groupId: group.id, amount: amount, date: date, note: note)
                case .ask: try service.ask(groupId: group.id, amount: amount, date: date, note: note)
                }
            }
            finishMoney(onDone)
        } catch {
            showMoneyFailure(error, group: group)
        }
    }
}

extension WalletFormViewController {
    func finishMoney(_ done: @escaping () -> Void) {
        Haptics.play(.saved)
        FamilyMoneyService.tellTheApp()
        dismiss(animated: true, completion: done)
    }

    func showMoneyFailure(_ error: Error, group: FamilyGroup) {
        switch error as? FamilyMoneyService.Failure {
        case .notAllowed?: showError("family.transfer.error.notAllowed".localized(GroupText.ownerName(of: group)))
        case .otherCurrency?: showError("family.transfer.error.currency".localized(group.name, group.currency, AppConfig.currencyCode))
        default: showFailure(error)
        }
    }
}

// MARK: - An answer

/// "Dad sent you $200" (add it, or send it back) and "Lucas asks for $100" (send it, or say no).
final class FamilyMoneyAnswerViewController: WalletFormViewController {
    private let service: FamilyMoneyService
    private let item: FamilyMoneyItem
    private let group: FamilyGroup
    private let photo: UIImage?
    private let onDone: () -> Void

    /// Nil for `askedToSee`, which opens `FamilyShareMoneyViewController`.
    init?(service: FamilyMoneyService? = .current, item: FamilyMoneyItem, photo: UIImage? = nil, onDone: @escaping () -> Void = {}) {
        guard let service, let group = GroupSpaceStore.load(groupId: item.groupId, db: service.db) else { return nil }
        if case .askedToSee = item { return nil }
        self.service = service
        self.item = item
        self.group = group
        self.onDone = onDone
        self.photo = photo ?? GroupFaces.shared.photo(of: Self.person(item), groupId: group.id)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func person(_ item: FamilyMoneyItem) -> String {
        switch item {
        case .incoming(let transfer): return transfer.maker
        case .asked(let asked): return asked.uid
        case .askedToSee: return ""
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let name = group.members.first { $0.uid == Self.person(item) }.map(GroupText.displayName) ?? ""
        let title: String, line: String, amount: Int, date: Date, note: String?, no: String, explains: String
        switch item {
        case .incoming(let transfer):
            title = "family.money.incoming.title".localized(group.name)
            line = "family.money.incoming.line".localized(name)
            (amount, date, note) = (transfer.amount, transfer.date, transfer.link.note)
            saveButton.setTitle("family.money.incoming.add".localized, for: .normal)
            no = "family.money.incoming.back".localized
            explains = "family.money.incoming.note".localized(group.name)
        case .asked(let asked):
            title = "family.money.asked.title".localized(name)
            line = "family.money.asked.line".localized(name)
            (amount, note) = (asked.request.amount, asked.request.note)
            date = Date(timeIntervalSince1970: TimeInterval(asked.request.date))
            saveButton.setTitle("family.money.asked.send".localized(WalletText.money(amount, group.currency)), for: .normal)
            no = "family.money.asked.no".localized
            explains = "family.money.asked.note".localized(group.name, name)
        case .askedToSee: return
        }
        titleLabel.text = title
        titleLabel.applyStyle()

        let avatar = GroupAvatarView(size: 72)
        avatar.configure(initials: GroupText.initials(name), muted: false)
        avatar.setImage(photo)
        let who = WalletViews.label(line, Fonts.textSM, Colors.gray500)
        let big = WalletViews.big(WalletText.money(amount, group.currency))
        let detail = WalletViews.label([note, WalletText.fullDate(date)].compactMap { $0 }.joined(separator: " · "), Fonts.textSM, Colors.gray500, lines: 0)
        for label in [who, big, detail] { label.textAlignment = .center }
        let head = UIStackView(axis: .vertical, spacing: Metrics.spacing2, alignment: .center, arrangedSubviews: [avatar, who, big, detail])
        stack.addArrangedSubview(head)
        stack.addArrangedSubview(WalletViews.label(explains, Fonts.textXS, Colors.gray500, lines: 0))
        let refuse = Button(variant: .outlined, label: no)
        refuse.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight).isActive = true
        refuse.addAction(UIAction { [weak self] _ in self?.answer(false) }, for: .touchUpInside)
        stack.addArrangedSubview(refuse)
    }

    override func didTapSave() { answer(true) }

    private func answer(_ yes: Bool) {
        do {
            switch item {
            case .incoming(let transfer): try service.answer(transfer, add: yes)
            case .asked(let asked):
                if yes { try service.approve(asked) } else { try service.refuse(asked) }
            case .askedToSee: break
            }
            finishMoney(onDone)
        } catch {
            showMoneyFailure(error, group: group)
        }
    }
}

enum FamilyMoneyPrompt {
    static func screen(_ item: FamilyMoneyItem, service: FamilyMoneyService? = .current, onDone: @escaping () -> Void = {}) -> UIViewController? {
        if case .askedToSee(let groupId, _) = item { return FamilyShareMoneyViewController(service: service, groupId: groupId, onDone: onDone) }
        return FamilyMoneyAnswerViewController(service: service, item: item, onDone: onDone)
    }

    /// The dashboard, when nothing is over it: what waits for an answer opens by itself once. It stays in
    /// the group's screen until it is answered.
    static func showNext(from vc: UIViewController) {
        guard vc.viewIfLoaded?.window != nil, vc.navigationController?.topViewController === vc,
              (vc.navigationController ?? vc).presentedViewController == nil,
              let service = FamilyMoneyService.current, let item = service.takeUnseen(), let screen = screen(item, service: service) else { return }
        WalletNavigator.present(screen, from: vc)
    }
}
