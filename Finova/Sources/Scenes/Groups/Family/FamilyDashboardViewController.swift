//
//  FamilyDashboardViewController.swift
//  Finova
//
//  The group's dashboard as one person gets it, from made-up data, with the dashboard's own card and
//  rows (`MonthBudgetCard`, `AllocationCell`, `TransactionCell`). A limited member gets only what
//  `FamilyMemberView` gives: what they can still spend, their allocations and their expenses.
//
//  NOT CONNECTED YET: a preview. The real dashboard changes when the split storage is in place.
//

import UIKit

final class FamilyDashboardViewController: UITableViewController {
    private enum Section: Hashable { case card, allocations, progress, places, transactions }

    private let store: FamilyStore
    private let personId: String
    private var data = FamilyMemberView()
    private var sections: [Section] = []
    private let card = MonthBudgetCard()

    init(store: FamilyStore, personId: String) {
        self.store = store
        self.personId = personId
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var person: FamilyPerson? { store.plan.person(personId) }
    private var seesEverything: Bool { person?.seesEverything ?? false }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = store.plan.trimmedName
        tableView.backgroundColor = Colors.gray200
        tableView.separatorColor = Colors.gray300
        tableView.sectionHeaderTopPadding = 0
        tableView.register(AllocationCell.self, forCellReuseIdentifier: AllocationCell.reuseIdentifier)
        tableView.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        card.showsFamilyLimit = !seesEverything
        card.setFlipControlHidden(true)
        card.showsAdjustBalance = false
        card.balanceSource = PreviewBalances(ledger: store.ledger)
        if let person {
            let avatar = GroupAvatarView(size: 32)
            avatar.configure(initials: GroupText.initials(person.name), muted: false)
            avatar.setImage(FamilyPreview.photo(person.photoName))
            avatar.accessibilityLabel = person.name
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: avatar)
        }
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        data = store.view(for: personId)
        data.entries.sort { $0.date > $1.date }
        sections = [.card]
        if data.isSettingUp {
            tableView.reloadData()
            return
        }
        if seesEverything || data.limits.contains(where: { $0.key != nil }) { sections.append(.allocations) }
        if !data.progress.isEmpty { sections.append(.progress) }
        if !data.addOnly.isEmpty { sections.append(.places) }
        sections.append(.transactions)
        configureCard()
        tableView.reloadData()
    }

    private func configureCard() {
        let now = Date()
        let used: Int, limit: Int
        if seesEverything {
            used = data.entries.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount }
            limit = store.ledger.allocations.reduce(0) { $0 + $1.amount }
        } else {
            used = data.totalUsed
            limit = data.totalLimit
        }
        card.configure(data: MonthBudgetCardType(
            date: now, month: DateFormatter.monthFormatter.string(from: now), usedValue: used, budgetLimit: limit,
            finalBalance: data.forecast, currentBalance: data.balance, previousBalance: nil))
    }

    /// The card has nothing to say to a helper, who has no limit and sees no balance.
    private var showsCard: Bool { seesEverything || data.totalLimit > 0 }

    private func allocation(_ row: Int) -> BudgetAllocation {
        if seesEverything {
            let item = store.ledger.allocations[row]
            let used = store.ledger.entries.filter { $0.categoryKey == item.key && !$0.isIncome }.reduce(0) { $0 + $1.amount }
            return BudgetAllocation(monthDate: Date().monthAnchor, category: TransactionCategory(key: item.key),
                                    allocatedAmount: item.amount, usedAmount: used)
        }
        let limit = data.limits.filter { $0.key != nil }[row]
        return BudgetAllocation(monthDate: Date().monthAnchor, category: TransactionCategory(key: limit.key ?? ""),
                                allocatedAmount: limit.limit, usedAmount: limit.used)
    }

    /// Who else sees this allocation, for the people who may change it.
    private func faces(_ key: String) -> [GroupAvatarView] {
        store.plan.invited.filter { !$0.seesEverything && $0.access?.share(key) ?? .hidden != .hidden }.prefix(3).map { person in
            let avatar = GroupAvatarView(size: 22)
            avatar.configure(initials: GroupText.initials(person.name), muted: false)
            avatar.setImage(FamilyPreview.photo(person.photoName))
            return avatar
        }
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .card: return 1
        case .allocations: return seesEverything ? store.ledger.allocations.count : data.limits.filter { $0.key != nil }.count
        case .progress: return data.progress.count
        case .places: return data.addOnly.count
        case .transactions: return max(1, data.entries.count)
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .card: return nil
        case .allocations: return (seesEverything ? "budget.allocations.title" : "family.dash.allocations").localized
        case .progress: return "family.dash.progress".localized
        case .places: return "family.dash.places".localized
        case .transactions: return (seesEverything ? "transactions.header.title" : "family.dash.transactions").localized
        }
    }

    override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.font = Fonts.textXS.font
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = Colors.gray500
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        switch sections[indexPath.section] {
        case .allocations: return 68
        case .transactions where !data.entries.isEmpty: return 67
        default: return UITableView.automaticDimension
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section] {
        case .allocations:
            let cell = tableView.dequeueReusableCell(withIdentifier: AllocationCell.reuseIdentifier, for: indexPath)
            guard let cell = cell as? AllocationCell else { return cell }
            let item = allocation(indexPath.row)
            cell.configure(with: item)
            cell.showFaces(seesEverything ? faces(item.category.key) : [])
            cell.accessibilityHint = seesEverything ? "family.who.title".localized : nil
            return cell
        case .transactions where !data.entries.isEmpty:
            let cell = tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath)
            guard let cell = cell as? TransactionCell else { return cell }
            cell.configure(with: Self.configuration(data.entries[indexPath.row], author: store.plan.person(data.entries[indexPath.row].authorId)))
            cell.accessibilityHint = seesEverything ? "family.who.title".localized : nil
            return cell
        case .card:
            return hosting(showsCard && !data.isSettingUp ? card : message(), at: indexPath, clear: true)
        case .progress:
            let item = data.progress[indexPath.row]
            return hosting(FamilyUI.progressRow(key: item.key, name: item.name, percent: item.percent), at: indexPath)
        case .places:
            let item = data.addOnly[indexPath.row]
            return hosting(FamilyUI.padded([FamilyUI.allocationTitle(key: item.key, name: item.name, detail: "family.share.addOnly".localized)]),
                           at: indexPath)
        case .transactions:
            return hosting(FamilyUI.padded([FamilyUI.label("transactions.emptyState.description".localized, Fonts.textSM, Colors.gray500)]),
                           at: indexPath)
        }
    }

    private func message() -> UIView {
        data.isSettingUp
            ? FamilyUI.note("family.dash.waiting".localized(store.plan.owner.firstName), symbol: "hourglass",
                            color: Colors.warningAmber, background: Colors.lowAmber)
            : FamilyUI.note("family.dash.helper".localized(store.plan.owner.firstName), symbol: "cart.fill",
                            color: Colors.accentText, background: Colors.lowMagenta)
    }

    private func hosting(_ view: UIView, at indexPath: IndexPath, clear: Bool = false) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.backgroundColor = clear ? .clear : Colors.gray100
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        cell.contentView.addSubview(view)
        view.pinToSuperview()
        return cell
    }

    static func configuration(_ entry: FamilyEntry, author: FamilyPerson?) -> TransactionCellConfiguration {
        var configuration = TransactionCellConfiguration(
            category: entry.categoryKey.map(TransactionCategory.init(key:)) ?? .salary, title: entry.title, date: entry.date,
            value: entry.amount, transactionType: entry.isIncome ? .income : .expense, transactionMode: .normal,
            installmentNumber: nil, totalInstallments: nil, isCreditCardStatement: false, statementTransactionCount: nil,
            creditCardId: nil)
        configuration.showsFullDate = false
        configuration.face = author.map {
            GroupFace(name: $0.name, shortName: $0.firstName, initials: GroupText.initials($0.name), isFormer: false,
                      photo: FamilyPreview.photo($0.photoName))
        }
        return configuration
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard seesEverything else { return }
        let item: FamilyWhoSeesViewController.Item
        switch sections[indexPath.section] {
        case .allocations: item = .allocation(store.ledger.allocations[indexPath.row].key)
        case .transactions where !data.entries.isEmpty: item = .transaction(data.entries[indexPath.row].id)
        default: return
        }
        let who = FamilyWhoSeesViewController(store: store, item: item)
        store.onChange = { [weak self] in self?.reload() }
        present(GroupsUI.sheet(who), animated: true)
    }
}

/// Made-up balances for the card's days, so it never reads the real ledger.
private struct PreviewBalances: MonthBalanceSource {
    let ledger: FamilyLedger

    func dailyBalances(monthAnchor: Int, days: Int) -> [Int] {
        (1...max(1, days)).map { balance(day: $0, monthAnchor: monthAnchor) }
    }

    /// Today's balance, moving to the forecast on the last day.
    func balance(day: Int, monthAnchor: Int) -> Int {
        let calendar = Calendar.current
        let today = calendar.component(.day, from: Date())
        let last = calendar.range(of: .day, in: .month, for: Date())?.count ?? 30
        guard day > today, last > today else { return ledger.balance }
        return ledger.balance + (ledger.forecast - ledger.balance) * (day - today) / (last - today)
    }
}

/// The list of preview screens: internal builds only, opened by holding the version in Settings.
final class FamilyPreviewMenuViewController: UITableViewController {
    private let store = FamilyPreview.family()

    static func present(from presenter: UIViewController) {
        presenter.present(GroupsUI.sheet(FamilyPreviewMenuViewController(style: .insetGrouped)), animated: true)
    }

    private lazy var rows: [(title: String, open: (FamilyPreviewMenuViewController) -> Void)] = [
        ("family.preview.setup".localized, { menu in
            let plan = FamilyPreview.newPlan(filled: false)
            let setup = FamilySetupViewController(store: FamilyStore(plan: plan, ledger: FamilyLedger(
                balance: 0, forecast: 0, allocations: plan.allocations, entries: [])))
            setup.onFinish = { [weak setup] _ in setup?.dismiss(animated: true) }
            menu.present(GroupsUI.sheet(setup), animated: true)
        }),
        ("family.access.title".localized, { menu in
            menu.show(FamilyAccessViewController(store: menu.store, personId: FamilyPreview.ana), sender: nil)
        }),
    ] + store.plan.people.map { person in
        ("family.preview.dashboard".localized(person.firstName), { menu in
            menu.show(FamilyDashboardViewController(store: menu.store, personId: person.id), sender: nil)
        })
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "family.preview.title".localized
        GroupsUI.styleTable(tableView)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "family.preview.footer".localized
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = GroupsUI.cardRow
        var content = cell.defaultContentConfiguration()
        content.text = rows[indexPath.row].title
        content.textProperties.font = Fonts.textSMBold.font
        content.textProperties.color = Colors.gray700
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        rows[indexPath.row].open(self)
    }
}
