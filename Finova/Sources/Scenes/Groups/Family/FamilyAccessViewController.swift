//
//  FamilyAccessViewController.swift
//  Finova
//
//  Changing what people see after the group is set up: on the person (`FamilyAccessViewController`), or
//  on one allocation or transaction (`FamilyWhoSeesViewController`). Both edit the same setting.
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
        case .teen, .child: keys = ["limit", "progress", "hidden"]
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

    init(store: FamilyStore, personId: String) {
        self.store = store
        selected = personId
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "family.access.title".localized
        bottom.isHidden = true
        carousel.onSelect = { [weak self] id in
            self?.selected = id
            self?.refresh(scrollToTop: true)
        }
        refresh()
    }

    private func refreshCarousel() {
        carousel.configure(FamilyUI.items(store.plan.invited, caption: { FamilyUI.presetName($0.access) }), selected: selected)
    }

    private func refresh(scrollToTop: Bool = false) {
        refreshCarousel()
        guard let person = store.plan.person(selected) else { return }
        let chips = FamilyChips(titles: FamilyPreset.allCases.map(\.title))
        chips.select(person.access.flatMap { FamilyPreset.allCases.firstIndex(of: $0.preset) })
        chips.onSelect = { [weak self] index in
            self?.store.update { $0.setPreset(FamilyPreset.allCases[index], for: person.id) }
            self?.refresh()
        }
        var sections: [UIView] = [GroupsUI.headerLabel("family.access.preset".localized), chips]
        guard let access = person.access else { return show(sections, scrollToTop: scrollToTop) }
        sections.append(FamilyUI.label(access.preset.detail, Fonts.textXS, Colors.gray500))

        if !access.seesEverything {
            sections += [GroupsUI.headerLabel("family.access.allocations".localized),
                         FamilySharesEditor(store: store, personId: person.id) { [weak self] in self?.refreshCarousel() }]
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
        sections += [GroupsUI.headerLabel("family.access.does".localized), FamilyUI.card([
            toggle("family.access.add", access.canAdd) { $0.canAdd = $1 },
            FamilyUI.padded([FamilyUI.label("family.access.edits".localized, Fonts.textSMBold), scopes]),
            toggle("family.access.invite", access.canInvite) { $0.canInvite = $1 },
            toggle("family.access.change", access.mayChangeAccess, detail: "family.access.change.detail",
                   enabled: FamilyAccessRules.canGrantChangeAccess(actor: store.plan.owner, target: person)) { $0.setChangeAccess($1) },
        ])]
        show(sections, scrollToTop: scrollToTop)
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
        bottom.isHidden = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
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
        guard let access = person.access else { return "family.preset.none".localized }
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
        carousel.configure(FamilyUI.items(store.plan.invited, caption: { Self.caption($0, item: item, store: store) }), selected: selected)
    }

    private func refresh() {
        refreshCarousel()
        guard let person = selected.flatMap(store.plan.person) else { return show([]) }
        guard !person.seesEverything else {
            return show([FamilyUI.note("family.who.everything.detail".localized(person.firstName), symbol: "eye.fill",
                                       color: Colors.accentText, background: Colors.lowMagenta)])
        }
        guard let access = person.access else {
            return show([FamilyUI.note("family.ready.notChosen".localized, symbol: "hourglass",
                                       color: Colors.warningAmber, background: Colors.lowAmber)])
        }
        switch item {
        case .allocation(let key): showAllocation(key, person: person, access: access)
        case .transaction(let id): showTransaction(id, person: person, access: access)
        }
    }

    private func showAllocation(_ key: String, person: FamilyPerson, access: FamilyAccess) {
        guard let allocation = store.ledger.allocations.first(where: { $0.key == key }) else { return show([]) }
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
