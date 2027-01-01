//
//  FamilyDashboardViewController.swift
//  Finova
//
//  The group's dashboard as one person gets it, from made-up data. It is the app's own dashboard: the
//  same `DashboardView` (header, months, tab bar) and the same `MonthCarouselCell` (month card,
//  allocations card, both tables), given only what `FamilyMemberView` allows. Nothing here reads the
//  ledger, and a balance the person may not see is never handed to a view (`FamilyCard`).
//
//  NOT CONNECTED YET: a preview. The real dashboard changes when the split storage is in place.
//

import UIKit

final class FamilyDashboardViewController: UIViewController {
    private let store: FamilyStore
    private(set) var personId: String
    private let months: [Date]
    private var selected: Int
    private var showsAllocations = false
    private let dashboard = DashboardView()
    private var waitingNote: UIView?
    private weak var filteredCell: MonthCarouselCell?

    init(store: FamilyStore, personId: String) {
        self.store = store
        self.personId = personId
        let middle = FamilyPreview.storyMonth()
        months = (-2...2).compactMap { Calendar.current.date(byAdding: .month, value: $0, to: middle) }
        selected = 2
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var person: FamilyPerson? { store.plan.person(personId) }
    private var seesEverything: Bool { person?.seesEverything ?? false }
    /// May open "Who sees this".
    private var managesAccess: Bool { person?.isOwner == true || person?.access?.mayChangeAccess == true }

    override func loadView() { view = dashboard }

    override func viewDidLoad() {
        super.viewDidLoad()
        dashboard.delegate = self
        dashboard.showsWallets = false
        dashboard.updateNotificationBadge(count: 0)
        let selector = dashboard.monthSelectorView
        selector.collectionView.register(MonthCell.self, forCellWithReuseIdentifier: MonthCell.reuseID)
        selector.collectionView.dataSource = self
        selector.collectionView.delegate = self
        selector.delegate = self
        dashboard.monthCarousel.register(MonthCarouselCell.self, forCellWithReuseIdentifier: MonthCarouselCell.reuseID)
        dashboard.monthCarousel.dataSource = self
        dashboard.monthCarousel.delegate = self
        selector.configure(months: months.map(Self.name), selectedIndex: selected)
        UIView.performWithoutAnimation { dashboard.hideShimmerViewsAndShowOriginals() }
        store.observe(self) { [weak self] in self?.reload() }
        reload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didPlaceMonth, dashboard.monthCarousel.bounds.width > 0 else { return }
        didPlaceMonth = true
        dashboard.monthCarousel.layoutIfNeeded()
        dashboard.monthCarousel.contentOffset.x = CGFloat(selected) * dashboard.monthCarousel.bounds.width
    }
    private var didPlaceMonth = false

    /// Another person's dashboard, in the same place.
    func show(personId: String) {
        self.personId = personId
        showsAllocations = false
        reload()
    }

    /// Everything on the screen from the person's current settings.
    private func reload() {
        guard let person else { return }
        dashboard.configure(userName: person.firstName, profileImage: FamilyPreview.photo(person.photoName))
        dashboard.setSpaceTitle(store.plan.trimmedName)
        dashboard.setAddLocked(!canAdd)
        let isWaiting = store.view(for: personId).isSettingUp
        dashboard.monthSelectorView.isHidden = isWaiting
        dashboard.monthCarousel.isHidden = isWaiting
        showWaiting(isWaiting)
        dashboard.monthCarousel.reloadData()
    }

    private var canAdd: Bool { person.map { $0.isOwner || $0.access?.canAdd == true } ?? false }

    private func showWaiting(_ waiting: Bool) {
        waitingNote?.removeFromSuperview()
        waitingNote = nil
        guard waiting else { return }
        let note = FamilyUI.note("family.dash.waiting".localized(store.plan.owner.firstName), symbol: "hourglass",
                                 color: Colors.warningAmber, background: Colors.lowAmber)
        dashboard.addSubview(note)
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: dashboard.headerContainerView.bottomAnchor, constant: Metrics.spacing4),
            note.leadingAnchor.constraint(equalTo: dashboard.leadingAnchor, constant: Metrics.spacing4),
            note.trailingAnchor.constraint(equalTo: dashboard.trailingAnchor, constant: -Metrics.spacing4),
        ])
        waitingNote = note
    }

    // MARK: - One month

    private static func name(_ month: Date) -> String {
        "month.\(DateFormatter.monthFormatter.string(from: month).lowercased())".localized
    }

    private func memberView(in index: Int) -> FamilyMemberView {
        var view = store.view(for: personId, month: months[index])
        view.entries.sort { $0.date > $1.date }
        return view
    }

    private func configure(_ cell: MonthCarouselCell, month index: Int) {
        guard let person else { return }
        let month = months[index], view = memberView(in: index)
        let numbers = FamilyCard.make(for: person, view: view, allocations: store.ledger.allocations)
        let isCurrent = Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month)
        let model = MonthBudgetCardType(
            date: month, month: Self.name(month), usedValue: numbers.used, budgetLimit: numbers.limit,
            finalBalance: numbers.forecast, currentBalance: isCurrent ? numbers.balance : nil, previousBalance: nil)
        let face = allocationsFace(view, month: month)

        cell.tag = index
        cell.setMonthAnchor(month.monthAnchor)
        cell.searchDelegate = self
        cell.transactionTableView.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
        cell.transactionTableView.dataSource = self
        cell.transactionTableView.delegate = self
        cell.allocationsSource = { _ in face }
        // The allocations card says limits and use. The balance stays on the month card, and only for
        // someone who sees the whole group is it projected there too.
        var budget = model
        if !person.seesEverything { (budget.finalBalance, budget.currentBalance) = (nil, nil) }
        cell.monthDataProvider = { _ in budget }
        cell.onAllocationTapped = { [weak self] in self?.openDetails($0.category.key, month: month) }
        cell.onMemberRowTapped = { [weak self] in self?.openDetails($0, month: month) }
        cell.onBudgetsConfigTapped = { [weak self] _ in self?.sayNotConnected() }
        cell.onDefineBudgetTapped = { [weak self] _ in self?.sayNotConnected() }
        cell.onManageTagsTapped = { [weak self] in self?.sayNotConnected() }
        cell.onExplainProjectionTapped = { [weak self] _, _, _, _ in self?.sayNotConnected() }
        cell.onBudgetViewStateChanged = { [weak self] _, isShowing in self?.showsAllocations = isShowing }

        let card = cell.monthCard
        card.delegate = self
        card.showsAdjustBalance = person.isOwner
        card.balanceSource = FamilyDayBalances(days: numbers.dayBalances)
        card.memberKind = person.seesEverything ? nil : numbers.kind
        card.refresh(with: model)
        cell.updateTransactions(view.entries.map { Self.transaction($0, in: store) })
        if showsAllocations, !face.isEmpty {
            cell.restoreBudgetViewState(allocations: face.allocations, summary: face.summary)
        }
        cell.showWideFacesIfNeeded()
    }

    private func allocationsFace(_ view: FamilyMemberView, month: Date) -> AllocationsFace {
        let anchor = month.monthAnchor
        func allocation(_ key: String, _ amount: Int, _ used: Int) -> BudgetAllocation {
            BudgetAllocation(monthDate: anchor, category: TransactionCategory(key: key), allocatedAmount: amount, usedAmount: used)
        }
        let shown: [BudgetAllocation]
        if seesEverything {
            shown = store.ledger.allocations.map { item in
                allocation(item.key, item.amount, view.entries.filter { $0.categoryKey == item.key && !$0.isIncome }
                    .reduce(0) { $0 + $1.amount })
            }
        } else {
            shown = (view.whole + view.limits).compactMap { item in item.key.map { allocation($0, item.limit, item.used) } }
        }
        let total = shown.reduce(0) { $0 + $1.allocatedAmount }
        return AllocationsFace(
            allocations: shown,
            summary: UnallocatedBudgetSummary(monthDate: anchor, totalBudget: total, totalAllocated: total,
                                              totalUsedInUnallocatedCategories: 0),
            memberRows: view.progress.map { .progress(key: $0.key, name: $0.name, percent: $0.percent) }
                + view.addOnly.map { .addOnly(key: $0.key, name: $0.name) },
            showsTools: seesEverything)
    }

    /// The list's own row type. Its id is the place of the expense in the made-up ledger.
    static func transaction(_ entry: FamilyEntry, in store: FamilyStore) -> Transaction {
        Transaction(data: UITransactionData(
            id: store.ledger.entries.firstIndex { $0.id == entry.id }, title: entry.title, amount: entry.amount,
            dateTimestamp: Int(entry.date.timeIntervalSince1970), budgetMonthDate: entry.date.monthAnchor,
            isRecurring: nil, hasInstallments: nil, parentTransactionId: nil, installmentNumber: nil,
            totalInstallments: nil, originalAmount: nil,
            category: entry.categoryKey.map(TransactionCategory.init(key:)) ?? (entry.isIncome ? .salary : .miscellaneous),
            type: entry.isIncome ? .income : .expense))
    }

    static func entry(_ transaction: Transaction, in store: FamilyStore) -> FamilyEntry? {
        transaction.id.flatMap { store.ledger.entries.indices.contains($0) ? store.ledger.entries[$0] : nil }
    }

    // MARK: - Actions

    private func openWhoSees(_ item: FamilyWhoSeesViewController.Item) {
        guard managesAccess else { return }
        present(GroupsUI.sheet(FamilyWhoSeesViewController(store: store, item: item)), animated: true)
    }

    /// The app's allocation details, with what this person may see of them.
    private func openDetails(_ key: String, month: Date) {
        guard let details = FamilyAllocationDetailsViewController(store: store, personId: personId, key: key, month: month) else { return }
        if let navigationController {
            navigationController.pushViewController(details, animated: true)
        } else {
            present(details, animated: true)
        }
    }

    /// The dashboard as the app opens it: full screen, and its details slide in from the side.
    static func screen(store: FamilyStore, personId: String) -> UIViewController {
        let navigation = UINavigationController(rootViewController: FamilyDashboardViewController(store: store, personId: personId))
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.modalPresentationStyle = .fullScreen
        return navigation
    }

    private func say(_ title: String, _ message: String) { Self.say(title, message, on: self) }

    static func say(_ title: String, _ message: String, on screen: UIViewController) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        screen.present(alert, animated: true)
    }

    private func sayNotConnected() { say("family.preview.title".localized, "family.preview.footer".localized) }

    /// The group's name: see it as someone else, change what people see, or leave.
    private func openMenu() {
        let menu = UIAlertController(title: "family.preview.seeAs".localized, message: nil, preferredStyle: .actionSheet)
        for other in store.plan.people where other.id != personId {
            menu.addAction(UIAlertAction(title: "\(other.firstName) (\(other.isOwner ? "family.people.you".localized : FamilyUI.presetName(other.access)))",
                                         style: .default) { [weak self] _ in self?.show(personId: other.id) })
        }
        if managesAccess, let first = store.plan.invited.first(where: { $0.id != personId }) {
            menu.addAction(UIAlertAction(title: "family.access.title".localized, style: .default) { [weak self] _ in
                guard let self else { return }
                let access = FamilyAccessViewController(store: self.store, personId: first.id)
                access.navigationItem.leftBarButtonItem = UIBarButtonItem(
                    systemItem: .close, primaryAction: UIAction { [weak access] _ in access?.dismiss(animated: true) })
                self.present(GroupsUI.sheet(access), animated: true)
            })
        }
        if person?.isOwner == true || person?.access?.canInvite == true {
            menu.addAction(UIAlertAction(title: "family.access.invite".localized, style: .default) { [weak self] _ in
                self?.sayNotConnected()
            })
        }
        menu.addAction(UIAlertAction(title: "family.preview.close".localized, style: .destructive) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        menu.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        menu.popoverPresentationController?.sourceView = dashboard.accountContextLabel
        present(menu, animated: true)
    }

    private func select(_ index: Int) {
        guard months.indices.contains(index) else { return }
        selected = index
        dashboard.monthCarousel.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: true)
        dashboard.monthSelectorView.scrollToMonth(at: index, animated: true)
    }
}

/// The balances the person was given, or none at all. Never the ledger.
private struct FamilyDayBalances: MonthBalanceSource {
    let days: [Int]

    func dailyBalances(monthAnchor: Int, days count: Int) -> [Int] { days }
    func balance(day: Int, monthAnchor: Int) -> Int {
        days.isEmpty ? 0 : days[min(max(day, 1), days.count) - 1]
    }
}

// MARK: - Months

extension FamilyDashboardViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, MonthSelectorDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { months.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard collectionView === dashboard.monthCarousel else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MonthCell.reuseID, for: indexPath)
            (cell as? MonthCell)?.configure(title: Self.name(months[indexPath.item]))
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MonthCarouselCell.reuseID, for: indexPath)
        if let cell = cell as? MonthCarouselCell { configure(cell, month: indexPath.item) }
        return cell
    }

    /// The same sizes as the dashboard: a page each, and five months in the bar.
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let size = collectionView.bounds.size
        guard collectionView !== dashboard.monthCarousel else { return size }
        let spacing = (collectionViewLayout as? UICollectionViewFlowLayout)?.minimumInteritemSpacing ?? 0
        return CGSize(width: max(0, (size.width - spacing * 4) / 5), height: size.height)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if collectionView !== dashboard.monthCarousel { select(indexPath.item) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === dashboard.monthCarousel, scrollView.bounds.width > 0 else { return }
        let page = Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())
        if page != selected { select(page) }
    }

    func didTapPrev() { select(selected - 1) }
    func didTapNext() { select(selected + 1) }
    func didSelectMonth(at index: Int) { select(index) }
}

// MARK: - Transactions

extension FamilyDashboardViewController: UITableViewDataSource, UITableViewDelegate {
    private func rows(_ tableView: UITableView) -> [Transaction] {
        tableView.superview(of: MonthCarouselCell.self)?.getDisplayedTransactions() ?? []
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows(tableView).count }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 67 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath)
        cell.selectionStyle = .none
        guard let cell = cell as? TransactionCell, let person,
              let entry = Self.entry(rows(tableView)[indexPath.row], in: store) else { return cell }
        let canDelete = FamilyAccessRules.canEdit(entry, person: person)
        cell.configure(with: Self.configuration(entry, author: store.plan.person(entry.authorId), canDelete: canDelete))
        cell.onDelete = !canDelete ? nil : { [weak self] completion in
            self?.showConfirmation(
                title: "transaction.delete.title".localized, message: "delete.confirmation".localized,
                okTitle: "alert.delete".localized,
                onOk: {
                    // The row goes back to normal first: the list is read again without it.
                    completion(false)
                    self?.store.remove(entry.id)
                }, onCancel: { completion(false) })
        }
        return cell
    }

    static func configuration(_ entry: FamilyEntry, author: FamilyPerson?, canDelete: Bool) -> TransactionCellConfiguration {
        var configuration = TransactionCellConfiguration(
            category: entry.categoryKey.map(TransactionCategory.init(key:)) ?? (entry.isIncome ? .salary : .miscellaneous),
            title: entry.title, date: entry.date, value: entry.amount,
            transactionType: entry.isIncome ? .income : .expense, transactionMode: .normal,
            installmentNumber: nil, totalInstallments: nil, isCreditCardStatement: false, statementTransactionCount: nil,
            creditCardId: nil)
        configuration.showsFullDate = false
        configuration.canDelete = canDelete
        configuration.face = author.map(face)
        return configuration
    }

    static func face(_ person: FamilyPerson) -> GroupFace {
        GroupFace(name: person.name, initials: GroupText.initials(person.name), isFormer: false,
                  photo: FamilyPreview.photo(person.photoName))
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let entry = Self.entry(rows(tableView)[indexPath.row], in: store) { openWhoSees(.transaction(entry.id)) }
    }
}

extension FamilyDashboardViewController: MonthCarouselCellDelegate, TransactionFilterModalDelegate {
    func monthCarouselCell(_ cell: MonthCarouselCell, didChangeSearchText text: String) {}

    func monthCarouselCellDidTapFilter(_ cell: MonthCarouselCell) {
        filteredCell = cell
        let modal = TransactionFilterModalViewController(currentFilters: cell.currentFilters, monthDate: months[cell.tag])
        modal.delegate = self
        present(modal, animated: false)
    }

    func transactionFilterModal(_ modal: TransactionFilterModalViewController, didApplyFilters filters: TransactionFilters) {
        filteredCell?.applyFilters(filters)
    }

    func transactionFilterModalDidClear(_ modal: TransactionFilterModalViewController) { filteredCell?.clearFilters() }
}

// MARK: - Header, card and tab bar

extension FamilyDashboardViewController: DashboardViewDelegate, MonthBudgetCardDelegate {
    func didTapSpaceSwitcher() { openMenu() }
    func didTapProfile() { openMenu() }

    func didTapAddTransaction() {
        guard canAdd else {
            return say("groups.denied.title".localized, String(
                format: "groups.denied.noPermission".localized, store.plan.owner.firstName,
                "groups.action.create.transactions".localized))
        }
        sayNotConnected()
    }

    func didSelectTab(_ index: Int) { sayNotConnected() }
    func didSelectAccount(_ walletUuid: String?) {}
    func didTapNotifications() { sayNotConnected() }
    func dashboardViewDidRequestRefresh(_ dashboardView: DashboardView) { dashboardView.endRefreshing() }

    func didTapConfigButton() { sayNotConnected() }
    func didTapDefineBudgetButton(budgetDate: Date) { sayNotConnected() }
    func didRequestBalanceAdjustment() { sayNotConnected() }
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
            // The group opens with what was just chosen.
            setup.onFinish = { [weak setup, weak menu] plan in
                setup?.dismiss(animated: true) {
                    menu?.present(FamilyDashboardViewController.screen(store: FamilyPreview.open(plan), personId: plan.owner.id), animated: true)
                }
            }
            menu.present(GroupsUI.sheet(setup), animated: true)
        }),
        ("family.access.title".localized, { menu in
            menu.show(FamilyAccessViewController(store: menu.store, personId: FamilyPreview.ana), sender: nil)
        }),
    ] + store.plan.people.map { person in
        ("family.preview.dashboard".localized(person.firstName), { menu in
            menu.present(FamilyDashboardViewController.screen(store: menu.store, personId: person.id), animated: true)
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
