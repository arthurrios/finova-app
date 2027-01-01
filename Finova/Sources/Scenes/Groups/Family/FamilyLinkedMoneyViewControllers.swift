//
//  FamilyLinkedMoneyViewControllers.swift
//  Finova
//
//  An adult's own money, as the family sees it. The adult picks what the owner sees
//  (`FamilyShareMoneyViewController`); the owner finds it in the Wallets tab, one page per person
//  (`FamilyLinkedAccountViewController`) and everyone added up (`FamilyTogetherViewController`). None of
//  it is ever in the group's balance.
//

import UIKit

extension FamilyUI {
    static func avatar(_ name: String, photo: UIImage?, size: CGFloat = Metrics.spacing10) -> GroupAvatarView {
        let avatar = GroupAvatarView(size: size)
        avatar.configure(initials: GroupText.initials(name), muted: false)
        avatar.setImage(photo)
        return avatar
    }

    static func monthTitle(_ date: Date) -> String {
        let text = DateFormatter.monthYearFormatter.string(from: date)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// One choice of a few, each with a line that says what it does.
    static func radioRow(_ title: String, detail: String, isOn: Bool, action: @escaping () -> Void) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: isOn ? "largecircle.fill.circle" : "circle"))
        icon.tintColor = isOn ? Colors.mainMagenta : Colors.gray400
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: Metrics.spacing5).isActive = true
        let row = WalletViews.row(icon: icon, title: title, subtitle: detail, amount: nil, action: action)
        row.accessibilityTraits = isOn ? [.button, .selected] : [.button]
        return row
    }
}

// MARK: - The adult's choice

final class FamilyShareMoneyViewController: WalletFormViewController {
    private let service: FamilyMoneyService
    private let group: FamilyGroup
    private let onDone: () -> Void
    private(set) var level: FamilyShared.Level
    private let asks: Bool
    private let choices = UIStackView(axis: .vertical)

    /// Nil for someone who has no own money to share (`FamilyMoneyService.mayShare`).
    init?(service: FamilyMoneyService? = .current, groupId: String, onDone: @escaping () -> Void = {}) {
        guard let service, service.mayShare(groupId: groupId), let group = GroupSpaceStore.load(groupId: groupId, db: service.db) else { return nil }
        self.service = service
        self.group = group
        self.onDone = onDone
        level = service.shared(groupId: groupId).level
        asks = service.waiting(groupId: groupId).contains { if case .askedToSee = $0 { return true } else { return false } }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let owner = GroupText.ownerName(of: group)
        titleLabel.text = "family.sharing.title".localized
        titleLabel.applyStyle()
        saveButton.setTitle("groups.save".localized, for: .normal)
        if asks {
            stack.addArrangedSubview(FamilyUI.note("family.sharing.asks".localized(owner), symbol: "questionmark.circle.fill",
                                                   color: Colors.accentText, background: Colors.lowMagenta))
        }
        stack.addArrangedSubview(WalletViews.label("family.sharing.sees".localized(owner), Fonts.textSMBold, Colors.gray600))
        stack.addArrangedSubview(choices)
        stack.addArrangedSubview(WalletViews.label("family.sharing.note".localized(owner, group.name), Fonts.textXS, Colors.gray500, lines: 0))
        showChoices()
    }

    private func showChoices() {
        choices.arrangedSubviews.forEach { $0.removeFromSuperview() }
        choices.addArrangedSubview(FamilyUI.card(FamilyShared.Level.allCases.map { option in
            FamilyUI.radioRow("family.sharing.\(option.rawValue)".localized, detail: "family.sharing.\(option.rawValue).detail".localized,
                              isOn: option == level) { [weak self] in
                Haptics.play(.selection)
                self?.level = option
                self?.showChoices()
            }
        }))
    }

    override func didTapSave() {
        do {
            try service.share(level, groupId: group.id)
            finishMoney(onDone)
        } catch {
            showMoneyFailure(error, group: group)
        }
    }
}

// MARK: - The owner's view

/// The "Linked accounts" card of the Wallets tab. Nil when nobody shares, and for everyone but the owner.
enum FamilyLinkedAccounts {
    static func card(service: FamilyMoneyService? = .current, groupId: String? = ActiveSpace.shared.groupId,
                     open: @escaping (UIViewController) -> Void, total: @escaping () -> Int) -> UIView? {
        guard let service, let groupId, let group = GroupSpaceStore.load(groupId: groupId, db: service.db) else { return nil }
        let people = service.sharedWithMe(groupId: groupId)
        guard !people.isEmpty else { return nil }
        let now = FamilyPartView.monthKey(Date())
        var rows = people.map { item in
            row(item, groupId: groupId, month: now, note: "family.linked.notInTotal".localized) {
                guard let screen = FamilyLinkedAccountViewController(service: service, groupId: groupId, uid: item.person.uid) else { return }
                open(screen)
            }
        }
        rows.append(WalletViews.row(icon: nil, title: "family.linked.together".localized, subtitle: nil, amount: nil, chevron: true) {
            open(FamilyTogetherViewController(service: service, group: group, groupBalance: total()))
        })
        let card = WalletViews.listCard(title: "family.linked.title".localized, count: people.count, rows: rows)
        return UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [
            card, WalletViews.label("family.linked.note".localized, Fonts.textXS, Colors.gray500, lines: 0)])
    }

    static func row(_ item: (person: GroupMember, shared: FamilyShared), groupId: String, month: String, note: String? = nil,
                    action: (() -> Void)? = nil) -> UIView {
        let name = GroupText.displayName(item.person)
        let shares = "family.linked.\(item.shared.level.rawValue)".localized
        return WalletViews.row(
            icon: FamilyUI.avatar(name, photo: GroupFaces.shared.photo(of: item.person.uid, groupId: groupId)), title: name,
            subtitle: [shares, note].compactMap { $0 }.joined(separator: " · "),
            // Nothing from this month yet: no number, not a zero.
            amount: item.shared.months?[month].map { WalletText.shown(WalletText.money($0.balance, item.shared.currency ?? AppConfig.currencyCode)) },
            chevron: action != nil, action: action)
    }
}

final class FamilyLinkedAccountViewController: WalletScreenViewController {
    private let service: FamilyMoneyService
    private let groupId: String
    private let uid: String

    init?(service: FamilyMoneyService? = .current, groupId: String, uid: String) {
        guard let service else { return nil }
        self.service = service
        self.groupId = groupId
        self.uid = uid
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .familyGroupsChanged, object: nil)
    }

    @objc private func changed() { reload() }

    override func reload() {
        guard let group = GroupSpaceStore.load(groupId: groupId, db: service.db),
              let item = service.sharedWithMe(groupId: groupId).first(where: { $0.person.uid == uid }) else {
            // They stopped sharing, or left.
            if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
            return
        }
        let today = Date(), currency = item.shared.currency ?? group.currency
        func money(_ amount: Int) -> String { WalletText.shown(WalletText.money(amount, currency)) }
        titleLabel.text = GroupText.displayName(item.person)
        titleLabel.applyStyle()
        subtitleLabel.text = "family.linked.subtitle".localized(FamilyUI.monthTitle(today))
        clear()

        let month = item.shared.months?[FamilyPartView.monthKey(today)]
        if let month {
            stack.addArrangedSubview(WalletViews.card([
                WalletViews.caption("family.linked.balance".localized),
                WalletViews.big(money(month.balance)),
                WalletViews.divider(),
                WalletViews.keyValue("family.linked.income".localized, money(month.income)),
                WalletViews.keyValue("family.linked.expenses".localized, money(month.expenses)),
                WalletViews.keyValue("family.linked.left".localized, money(month.income - month.expenses)),
            ]))
        } else {
            stack.addArrangedSubview(WalletViews.card([
                WalletViews.label("family.linked.old".localized(GroupText.displayName(item.person)), Fonts.textSM, Colors.gray500, lines: 0)]))
        }

        let moved = service.moved(with: uid, groupId: groupId).prefix(12)
        if !moved.isEmpty {
            stack.addArrangedSubview(WalletViews.listCard(title: "family.linked.with".localized(group.name), count: moved.count, rows: moved.map { transfer in
                let sent = transfer.link.to == nil
                return WalletViews.row(
                    icon: WalletViews.icon(UIImage(named: sent ? "lucide_iconTransferDown" : "lucide_iconTransferUp")?.withRenderingMode(.alwaysTemplate)),
                    title: (sent ? "family.linked.sent" : "family.linked.received").localized(group.name),
                    subtitle: [WalletText.fullDate(transfer.date), transfer.link.note, service.isWaiting(transfer.link) ? "family.linked.waiting".localized : nil]
                        .compactMap { $0 }.joined(separator: " · "),
                    amount: WalletText.shown(WalletText.money(transfer.amount, group.currency)))
            }))
        }

        if let entries = month?.entries {
            stack.addArrangedSubview(WalletViews.listCard(title: "family.linked.entries".localized, count: entries.count, rows: entries.map { entry in
                WalletViews.row(
                    icon: WalletViews.icon(WalletText.categoryIcon(entry.categoryKey, type: entry.isIncome ? .income : .expense)),
                    title: entry.title, subtitle: WalletText.fullDate(entry.date),
                    amount: WalletText.shown(WalletText.signed(entry.isIncome ? entry.amount : -entry.amount, currency)),
                    amountColor: entry.isIncome ? Colors.mainGreen : Colors.gray700)
            }))
        } else if item.shared.level == .totals {
            stack.addArrangedSubview(WalletViews.label("family.linked.totalsOnly".localized(GroupText.displayName(item.person)),
                                                       Fonts.textXS, Colors.gray500, lines: 0))
        }
        if service.mayTake(from: groupId) {
            stack.addArrangedSubview(WalletViews.ghostButton("family.transfer.send".localized, target: self, action: #selector(send)))
        }
    }

    @objc private func send() {
        FamilyTransferViewController.present(from: self, groupId: groupId, person: uid) { [weak self] in self?.reload() }
    }
}

/// The group and everyone who shares, added up. Says that it is not an account.
final class FamilyTogetherViewController: WalletScreenViewController {
    private let service: FamilyMoneyService
    private let group: FamilyGroup
    private let groupBalance: Int

    init(service: FamilyMoneyService, group: FamilyGroup, groupBalance: Int) {
        self.service = service
        self.group = group
        self.groupBalance = groupBalance
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func reload() {
        let today = Date(), key = FamilyPartView.monthKey(today)
        func money(_ amount: Int) -> String { WalletText.shown(WalletText.money(amount, group.currency)) }
        titleLabel.text = "family.together.title".localized
        titleLabel.applyStyle()
        subtitleLabel.text = FamilyUI.monthTitle(today)
        clear()
        let people = service.sharedWithMe(groupId: group.id)
        let sum = FamilyTogether.make(groupBalance: groupBalance, currency: group.currency, shared: people.map { ($0.person.uid, $0.shared) }, month: key)
        let counted = Set(sum.parts.compactMap(\.personId))
        stack.addArrangedSubview(WalletViews.card([
            WalletViews.caption("family.together.everyone".localized),
            WalletViews.big(money(sum.total)),
            WalletViews.label("family.together.note".localized(group.name, money(groupBalance)), Fonts.textXS, Colors.gray500, lines: 0),
        ]))
        let house = WalletViews.row(icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: group.currency)), title: group.name,
                                    subtitle: "family.together.group".localized, amount: money(groupBalance))
        stack.addArrangedSubview(WalletViews.listCard(
            title: "family.together.parts".localized, count: counted.count + 1,
            rows: [house] + people.filter { counted.contains($0.person.uid) }.map { FamilyLinkedAccounts.row($0, groupId: group.id, month: key) }))
        let left = people.filter { !counted.contains($0.person.uid) }.map { GroupText.displayName($0.person) }
        if !left.isEmpty {
            stack.addArrangedSubview(WalletViews.label("family.together.left".localized(ListFormatter.localizedString(byJoining: left)),
                                                       Fonts.textXS, Colors.gray500, lines: 0))
        }
    }
}
