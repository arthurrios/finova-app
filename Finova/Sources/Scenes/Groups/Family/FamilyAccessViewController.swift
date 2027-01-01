//
//  FamilyAccessViewController.swift
//  Finova
//
//  Changing what people see after the group is set up: on the person (`FamilyAccessViewController`), or
//  on one allocation or transaction (`FamilyWhoSeesViewController`). Both edit the same setting. In a real
//  group (`GroupFamilyStore`) the change waits for Save.
//

import UIKit

/// The allocations of one person: a chip row each, and the amount when it has an own limit. The Child
/// preset has one amount instead.
final class FamilySharesEditor: UIStackView {
    private let store: FamilyStore
    private let personId: String
    private let onChange: () -> Void

    init(store: FamilyStore, personId: String, onChange: @escaping () -> Void) {
        self.store = store
        self.personId = personId
        self.onChange = onChange
        super.init(frame: .zero)
        axis = .vertical
        translatesAutoresizingMaskIntoConstraints = false
        guard let access = store.plan.person(personId)?.access else { return }
        if access.preset == .child {
            let field = FamilyUI.amountField(access.simpleLimit, label: "family.limits.simple".localized) { [weak self] amount in
                self?.change { $0.setSimpleLimit(amount) }
            }
            addArrangedSubview(FamilyUI.card([FamilyUI.padded([
                FamilyUI.label("family.limits.simple".localized, Fonts.textSMBold), field])]))
        } else {
            addArrangedSubview(FamilyUI.card(store.plan.allocations.map { allocation in
                FamilyShareRow(title: FamilyUI.allocationTitle(key: allocation.key, name: allocation.name, detail: nil),
                               share: access.share(allocation.key), preset: access.preset) { [weak self] share in
                    self?.change { $0.setShare(share, for: allocation.key) }
                }
            }))
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func change(_ change: (inout FamilyAccess) -> Void) {
        store.update { $0.updateAccess(of: personId, change) }
        onChange()
    }
}

/// A title, the choices (Own limit, Progress, Hidden; a Helper has Can add, Hidden; a Partner also has
/// Full) and the limit.
final class FamilyShareRow: UIStackView {
    init(title: UIView, share: FamilyShare, preset: FamilyPreset, onChange: @escaping (FamilyShare) -> Void) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = Metrics.spacing3
        isLayoutMarginsRelativeArrangement = true
        layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing4, bottom: Metrics.spacing4, right: Metrics.spacing4)

        var limit: Int?
        if case .ownLimit(let amount) = share { limit = amount }
        let field = FamilyUI.amountField(limit, label: "family.share.limit".localized) { amount in
            limit = amount
            onChange(.ownLimit(amount ?? 0))
        }
        let keys: [String]
        switch preset {
        case .helper: keys = ["addOnly", "hidden"]
        // A Partner with something turned off still starts from the whole allocation.
        case .partner: keys = ["full", "limit", "progress", "hidden"]
        case .independent, .teen, .child: keys = ["limit", "progress", "hidden"]
        }
        let chips = FamilyChips(titles: keys.map { "family.share.\($0)".localized })
        switch share {
        case .ownLimit: chips.select(keys.firstIndex(of: "limit"))
        case .progress: chips.select(keys.firstIndex(of: "progress"))
        case .addOnly: chips.select(keys.firstIndex(of: "addOnly"))
        case .hidden: chips.select(keys.firstIndex(of: "hidden"))
        case .full: chips.select(keys.firstIndex(of: "full"))
        }
        chips.onSelect = { [weak self] index in
            let key = keys[index]
            if key == "limit" { self?.addArrangedSubview(field) } else { field.removeFromSuperview() }
            switch key {
            case "limit":
                onChange(.ownLimit(limit ?? 0))
                field.textField.becomeFirstResponder()
            case "progress": onChange(.progress)
            case "addOnly": onChange(.addOnly)
            case "full": onChange(.full)
            default: onChange(.hidden)
            }
        }
        addArrangedSubview(title)
        addArrangedSubview(chips)
        if limit != nil { addArrangedSubview(field) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension FamilyUI {
    /// The app's amount field. Empty gives nil.
    static func amountField(_ amount: Int?, label: String, onChange: @escaping (Int?) -> Void) -> Input {
        let field = Input(type: .currency, placeholder: String.zeroAmountPlaceholder())
        if let amount, amount > 0 { field.setCentsValue(amount) }
        field.textField.accessibilityLabel = label
        field.textField.addAction(UIAction { [weak field] _ in
            guard let field else { return }
            onChange(field.centsValue > 0 ? field.centsValue : nil)
        }, for: .editingChanged)
        return field
    }
}

// MARK: - On the person

final class FamilyAccessViewController: FamilyStackViewController {
    private let store: FamilyStore
    private var selected: String
    /// Real group: today's switches, for a person with no choice yet.
    var makeRole: ((String) -> UIViewController)?

    init(store: FamilyStore, personId: String) {
        self.store = store
        selected = personId
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "family.access.title".localized
        setupSave(store) { [weak self] in self?.navigationController?.popViewController(animated: true) }
        carousel.onSelect = { [weak self] id in
            self?.selected = id
            self?.refresh(scrollToTop: true)
        }
        refresh()
    }

    private func refreshCarousel() {
        carousel.configure(FamilyUI.items(store.plan.invited, store: store, caption: store.caption), selected: selected)
    }

    private func refresh(scrollToTop: Bool = false) {
        refreshCarousel()
        guard let person = store.plan.person(selected) else { return }
        let chips = FamilyChips(titles: FamilyPreset.allCases.map(\.title), perRow: 3)
        chips.select(person.access.flatMap { FamilyPreset.allCases.firstIndex(of: $0.preset) })
        chips.onSelect = { [weak self] index in
            self?.store.update { $0.setPreset(FamilyPreset.allCases[index], for: person.id) }
            self?.refresh()
        }
        var sections: [UIView] = [GroupsUI.headerLabel("family.access.preset".localized), chips]
        guard let access = person.access else {
            if store.isReal {
                sections += [FamilyUI.note("family.access.today".localized(person.firstName), symbol: "eye.fill",
                                           color: Colors.accentText, background: Colors.lowMagenta),
                             FamilyUI.card([actionRow("family.access.role".localized, symbol: "slider.horizontal.3") { [weak self] in
                                 guard let self, let role = self.makeRole?(person.id) else { return }
                                 self.navigationController?.pushViewController(role, animated: true)
                             }, removeRow(person)])]
            }
            return show(sections, scrollToTop: scrollToTop)
        }
        sections.append(FamilyUI.label(access.preset.detail, Fonts.textXS, Colors.gray500))

        if !access.seesEverything {
            sections.append(GroupsUI.headerLabel("family.access.allocations".localized))
            if store.plan.allocations.isEmpty, access.preset != .child {
                sections.append(FamilyUI.note("family.access.noAllocations".localized, symbol: "chart.pie.fill",
                                              color: Colors.accentText, background: Colors.lowMagenta))
            }
            sections += [FamilySharesEditor(store: store, personId: person.id) { [weak self] in self?.refreshCarousel() }]
            if !store.cards.isEmpty {
                sections += [GroupsUI.headerLabel("family.access.cards".localized), FamilyUI.card(store.cards.map { card in
                    FamilyUI.switchRow(card.name, detail: "family.access.cards.detail".localized, isOn: access.usesCard(card.id)) { [weak self] on in
                        self?.change { $0.setCard(card.id, on) }
                    }
                })]
            }
        }
        sections += [GroupsUI.headerLabel("family.access.sees".localized), FamilyUI.card([
            toggle("family.access.balance", access.seesBalance) { $0.seesBalance = $1 },
            toggle("family.access.income", access.seesIncome) { $0.seesIncome = $1 },
            toggle("family.access.others", access.seesOthersExpenses, detail: "family.access.others.detail") { $0.seesOthersExpenses = $1 },
        ])]
        if access.nearlyRevealsBalance {
            sections.append(FamilyUI.note("family.access.warning".localized(person.firstName), symbol: "exclamationmark.triangle.fill",
                                          color: Colors.warningAmber, background: Colors.lowAmber))
        }
        let scopes = FamilyChips(titles: FamilyEditScope.allCases.map { "family.access.edits.\($0.rawValue)".localized })
        scopes.select(FamilyEditScope.allCases.firstIndex(of: access.edits))
        scopes.onSelect = { [weak self] index in self?.change { $0.edits = FamilyEditScope.allCases[index] } }
        var does = [
            toggle("family.access.add", access.canAdd) { $0.canAdd = $1 },
            FamilyUI.padded([FamilyUI.label("family.access.edits".localized, Fonts.textSMBold), scopes]),
        ]
        // A real group: only someone with the whole group can hand out its link, and only the owner's
        // phone changes what others see.
        if !store.isReal || access.seesEverything {
            does.append(toggle("family.access.invite", access.canInvite) { $0.canInvite = $1 })
        }
        if !store.isReal {
            does.append(toggle("family.access.change", access.mayChangeAccess, detail: "family.access.change.detail",
                               enabled: FamilyAccessRules.canGrantChangeAccess(actor: store.plan.owner, target: person)) { $0.setChangeAccess($1) })
        }
        sections += [GroupsUI.headerLabel("family.access.does".localized), FamilyUI.card(does)]
        if !access.seesEverything { sections += alertSection(person, access) }
        if store.isReal {
            var rows = [actionRow("family.seeAs.row".localized(person.firstName), symbol: "eye") { [weak self] in
                guard let self else { return }
                self.present(FamilyDashboardViewController.screen(store: self.store, personId: person.id), animated: true)
            }]
            rows += moneyRows(person)
            sections.append(FamilyUI.card(rows + [removeRow(person)]))
        }
        show(sections, scrollToTop: scrollToTop)
    }

    /// Money for this person, and the question to see an adult's own money. Both act at once, so the
    /// question waits until the preset is saved.
    private func moneyRows(_ person: FamilyPerson) -> [UIView] {
        guard let group = store as? GroupFamilyStore else { return [] }
        var rows: [UIView] = []
        if group.money.mayTake(from: group.groupId) {
            rows.append(actionRow("family.transfer.send".localized, symbol: "arrow.left.arrow.right") { [weak self] in
                guard let self, let form = FamilyTransferViewController(service: group.money, groupId: group.groupId, person: person.id) else { return }
                WalletNavigator.present(form, from: self)
            })
        }
        switch group.question(to: person) {
        case .canAsk?:
            rows.append(actionRow("family.sharing.ask".localized(person.firstName), symbol: "questionmark.circle") { [weak self] in
                guard let self else { return }
                do {
                    try group.askToSee(person)
                    Haptics.play(.saved)
                    self.refresh()
                } catch {
                    GroupsUI.showError(error, from: self)
                }
            })
        case .asked?:
            rows.append(FamilyUI.padded([FamilyUI.label("family.sharing.asked".localized(person.firstName), Fonts.textSM, Colors.gray500)]))
        case nil: break
        }
        return rows
    }

    /// On or off for the person, then only the kinds that fit what they see.
    private func alertSection(_ person: FamilyPerson, _ access: FamilyAccess) -> [UIView] {
        let header = GroupsUI.headerLabel("family.alerts.title".localized)
        guard !access.availableAlerts.isEmpty else {
            return [header, FamilyUI.label("family.alerts.none".localized(person.firstName), Fonts.textXS, Colors.gray500)]
        }
        var rows = [FamilyUI.switchRow("family.alerts.on".localized(person.firstName), isOn: access.getsAlerts) { [weak self] on in
            self?.change { $0.setAlerts(on) }
        }]
        if access.getsAlerts {
            rows += access.availableAlerts.map { alert in
                toggle("family.alerts.\(alert.rawValue)", access.gets(alert), detail: "family.alerts.\(alert.rawValue).detail") { $0.setAlert(alert, $1) }
            }
        }
        return [header, FamilyUI.card(rows), FamilyUI.label("family.alerts.note".localized, Fonts.textXS, Colors.gray500)]
    }

    private func actionRow(_ title: String, symbol: String, color: UIColor = Colors.accentText, _ run: @escaping () -> Void) -> UIView {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = Metrics.spacing3
        config.baseForegroundColor = color
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var attrs = attrs
            attrs.font = Fonts.textSMBold.font
            return attrs
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in run() })
        button.contentHorizontalAlignment = .leading
        return button
    }

    private func removeRow(_ person: FamilyPerson) -> UIView {
        actionRow("permissions.removeMember.button".localized, symbol: "person.badge.minus", color: Colors.mainRed) { [weak self] in
            let alert = UIAlertController(title: "permissions.removeMember.confirm.title".localized,
                                          message: "groups.permissions.remove.message".localized(person.name), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
            alert.addAction(UIAlertAction(title: "permissions.removeMember.button".localized, style: .destructive) { _ in
                guard let self, let group = self.store as? GroupFamilyStore else { return }
                Task { @MainActor in
                    do {
                        try await group.removeFromGroup(person)
                        self.navigationController?.popViewController(animated: true)
                    } catch {
                        GroupsUI.showError(error, from: self)
                    }
                }
            })
            self?.present(alert, animated: true)
        }
    }

    private func toggle(_ key: String, _ isOn: Bool, detail: String? = nil, enabled: Bool = true,
                        _ set: @escaping (inout FamilyAccess, Bool) -> Void) -> UIView {
        FamilyUI.switchRow(key.localized, detail: detail?.localized, isOn: isOn, enabled: enabled) { [weak self] on in
            self?.change { set(&$0, on) }
        }
    }

    private func change(_ change: (inout FamilyAccess) -> Void) {
        store.update { $0.updateAccess(of: selected, change) }
        refresh()
    }
}

// MARK: - On one item

/// "Who sees this", opened from an allocation or a transaction.
final class FamilyWhoSeesViewController: FamilyStackViewController {
    enum Item: Equatable {
        case allocation(String)
        case transaction(String)
    }

    private let store: FamilyStore
    private let item: Item
    private var selected: String?

    init(store: FamilyStore, item: Item) {
        self.store = store
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "family.who.title".localized
        setupSave(store) { [weak self] in self?.dismiss(animated: true) }
        carousel.onSelect = { [weak self] id in
            self?.selected = id
            self?.refresh()
        }
        selected = store.plan.invited.first { !$0.seesEverything }?.id ?? store.plan.invited.first?.id
        refresh()
    }

    /// What this person gets of the item, in a word or an amount.
    static func caption(_ person: FamilyPerson, item: Item, store: FamilyStore) -> String {
        if person.seesEverything { return "family.who.everything".localized }
        guard let access = person.access else {
            return (store.isReal ? "family.who.everything" : "family.preset.none").localized
        }
        switch item {
        case .allocation(let key):
            switch access.share(key) {
            case .ownLimit(let amount): return amount.currencyString(in: store.plan.currency)
            case .progress: return "family.share.progress".localized
            case .addOnly: return "family.share.addOnly".localized
            case .hidden: return "family.share.hidden".localized
            case .full: return "family.share.full".localized
            }
        case .transaction(let id):
            guard let entry = store.ledger.entries.first(where: { $0.id == id }) else { return "" }
            return (FamilyMemberView.sees(entry, person: person, access: access) ? "family.who.sees" : "family.share.hidden").localized
        }
    }

    private func refreshCarousel() {
        carousel.configure(FamilyUI.items(store.plan.invited, store: store, caption: { Self.caption($0, item: item, store: store) }), selected: selected)
    }

    private func refresh() {
        refreshCarousel()
        guard let person = selected.flatMap(store.plan.person) else { return show([]) }
        guard !person.seesEverything else {
            return show([FamilyUI.note("family.who.everything.detail".localized(person.firstName), symbol: "eye.fill",
                                       color: Colors.accentText, background: Colors.lowMagenta)])
        }
        guard let access = person.access else {
            if store.isReal {
                return show([FamilyUI.note("family.who.today".localized(person.firstName), symbol: "eye.fill",
                                           color: Colors.accentText, background: Colors.lowMagenta)])
            }
            return show([FamilyUI.note("family.ready.notChosen".localized, symbol: "hourglass",
                                       color: Colors.warningAmber, background: Colors.lowAmber)])
        }
        switch item {
        case .allocation(let key): showAllocation(key, person: person, access: access)
        case .transaction(let id): showTransaction(id, person: person, access: access)
        }
    }

    private func showAllocation(_ key: String, person: FamilyPerson, access: FamilyAccess) {
        guard let allocation = store.plan.allocations.first(where: { $0.key == key }) else { return show([]) }
        let currency = store.plan.currency
        let given = FamilyUI.label("", Fonts.textXS, Colors.gray500)
        func showGiven() {
            let amount = FamilyAccessRules.givenOut(key, people: store.plan.people)
            given.text = "family.who.given".localized(amount.currencyString(in: currency), allocation.amount.currencyString(in: currency))
            given.textColor = amount > allocation.amount ? Colors.mainRed : Colors.gray500
        }
        showGiven()
        if access.preset == .child {
            return show([FamilyUI.note("family.who.child".localized(person.firstName), symbol: "dollarsign.circle.fill",
                                       color: Colors.accentText, background: Colors.lowMagenta)])
        }
        let row = FamilyShareRow(title: FamilyUI.allocationTitle(key: key, name: allocation.name, detail: person.firstName),
                                 share: access.share(key), preset: access.preset) { [weak self] share in
            guard let self else { return }
            self.store.update { $0.updateAccess(of: person.id) { $0.setShare(share, for: key) } }
            self.refreshCarousel()
            showGiven()
        }
        show([FamilyUI.card([row]), given])
    }

    private func showTransaction(_ id: String, person: FamilyPerson, access: FamilyAccess) {
        guard let entry = store.ledger.entries.first(where: { $0.id == id }) else { return show([]) }
        if entry.authorId == person.id {
            return show([FamilyUI.note("family.who.own".localized(person.firstName), symbol: "person.fill.checkmark",
                                       color: Colors.accentText, background: Colors.lowMagenta)])
        }
        let same = entry.categoryKey.map { "family.who.same".localized(TransactionCategory(key: $0).displayName) }
            ?? "family.who.default".localized
        let chips = FamilyChips(titles: [same, "family.who.show".localized, "family.who.hide".localized])
        chips.select(entry.visibility[person.id].map { $0 ? 1 : 2 } ?? 0)
        chips.onSelect = { [weak self] index in
            self?.store.setVisibility(index == 0 ? nil : index == 1, of: id, for: person.id)
            self?.refresh()
        }
        let title = UIStackView(axis: .vertical, spacing: 2, arrangedSubviews: [
            FamilyUI.label(entry.title, Fonts.textSMBold),
            FamilyUI.label(entry.amount.currencyString(in: store.plan.currency), Fonts.textXS, Colors.gray500)])
        show([FamilyUI.card([FamilyUI.padded([title, chips])]),
              FamilyUI.label("family.who.transaction.note".localized(person.firstName), Fonts.textXS, Colors.gray500)])
    }
}

// MARK: - Save

extension FamilyStackViewController {
    /// A real group: a Save button that wakes up with a change, and a question before a change is lost.
    /// Made-up people: nothing to save. Ends with `close`.
    func setupSave(_ store: FamilyStore, close: @escaping () -> Void) {
        bottom.isHidden = !store.isReal
        let leave = UIAction { [weak self, weak store] _ in
            guard let self, let store, !store.changed.isEmpty else { return close() }
            let alert = UIAlertController(title: "family.save.discard.title".localized, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "family.save.discard.stay".localized, style: .cancel))
            alert.addAction(UIAlertAction(title: "family.save.discard.leave".localized, style: .destructive) { _ in
                store.discard()
                close()
            })
            self.present(alert, animated: true)
        }
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: leave)
        } else if store.isReal {
            navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), primaryAction: leave)
        }
        guard store.isReal else { return }

        let button = Button(variant: .base, label: "groups.save".localized)
        button.addAction(UIAction { [weak self, weak store, weak button] _ in
            guard let self, let store, let button else { return }
            self.confirmSave(store, button: button, close: close)
        }, for: .touchUpInside)
        bottom.addArrangedSubview(button)
        let update = { [weak self, weak store, weak button] in
            let waits = store?.changed.isEmpty == false
            button?.isEnabled = waits
            self?.navigationController?.isModalInPresentation = waits
        }
        store.observe(self, update)
        update()
    }

    /// From the tap until everything is sent, nothing else can be tapped: not the screen, not Back, and the
    /// sheet can not be pulled down.
    private func confirmSave(_ store: FamilyStore, button: Button, close: @escaping () -> Void) {
        view.endEditing(true)
        let save = { [weak self] in
            guard let self else { return }
            let screen: UIView = self.navigationController?.view ?? self.view
            screen.isUserInteractionEnabled = false
            self.navigationController?.isModalInPresentation = true
            button.startLoading()
            Task { @MainActor in
                defer {
                    button.stopLoading()
                    screen.isUserInteractionEnabled = true
                }
                do {
                    try await store.save()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.navigationController?.isModalInPresentation = false
                    close()
                } catch {
                    GroupsUI.showError(error, from: self)
                }
            }
        }
        // The first time something is hidden from someone, say when it really happens.
        let people = (store as? GroupFamilyStore)?.newlyLimited ?? []
        guard !people.isEmpty else { return save() }
        let names = ListFormatter.localizedString(byJoining: people.map(\.firstName))
        let alert = UIAlertController(title: "family.save.title".localized(names), message: "family.save.message".localized,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "groups.save".localized, style: .default) { _ in save() })
        present(alert, animated: true)
    }
}
