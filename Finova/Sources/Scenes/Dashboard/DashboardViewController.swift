//
//  DashboardViewController.swift
//  FinanceApp
//
//  Created by Arthur Rios on 09/05/25.
//

import Foundation
import ShimmerView
import UIKit

final class DashboardViewController: UIViewController {
    let contentView: DashboardView
    let viewModel: DashboardViewModel
    let syncedViewModel: SyncedCollectionsViewModel
    var todayMonthIndex: Int
    var isLoadingInitialData: Bool
    private var needsRefresh = false
    private var transactions: [Transaction] = []
    private var currentCellTransactions: [Transaction] = []
    private var transactionsByMonth: [Int: [Transaction]] = [:]
    private var isInitialLoadComplete = false
    private var hasAppearedBefore = false
    private var isDeletionInProgress = false
    private let updateToastContainer = UpdateToastContainer()
    private let updateToastManager = UpdateToastManager.shared
    private var updateToastTimer: Timer?
    
    private var currentCell: MonthCarouselCell?
    private let searchKeeper = CarouselSearchKeeper()
    /// The wallet account's card and list, shown in place of the month card (see `selectAccount`).
    private var walletAccountView: WalletAccountView?
    /// nil = the main balance; otherwise the wallet currency shown in place of the month card.
    private(set) var activeAccount: String?
    /// The account chosen last time opens once, with the screen.
    private var hasRestoredAccount = false
    /// Ads (1.7.0): the dashboard ad the tables last drew, so a repeat notice does not reload them.
    private var shownDashboardAd: AnyObject?
    weak var flowDelegate: DashboardFlowDelegate?

    private func mergeWithStatementTransactions(_ transactions: [Transaction]) -> [Transaction] {
        // Card purchases are listed once, on their purchase day, at full value; a card installment
        // purchase is one "Nx" row, and "Payment received" is not listed (`MonthList`, Arthur's rule
        // 2026-12-12). They never count toward the balance — only their synthetic statement row
        // carries the debt; TransactionLedgerService computes the balance from its own fetch.
        // Installment/recurring parent placeholders are already filtered out upstream by
        // fetchTransactions; the installment parents are read here only for the purchase day.
        let statementTxs = viewModel.getStatementTransactions()
        // A split income shows once, whole; the legs that carry its parts to wallets are not rows
        // (they still count in the balance, which is computed from its own fetch).
        let splitLegs = WalletService.shared.splitLegTransactionIds()
        var rows = splitLegs.isEmpty ? transactions : transactions.filter { !splitLegs.contains($0.id ?? -1) }
        // The main account keeps only what stayed of a split income: the row shows that part, so the
        // list and every sum of listed rows (search, filters) count the same as the balance. Taps and
        // edits use the stored row (`storedTransaction`), which keeps the whole income.
        let totals = WalletService.shared.splitTotals()
        splitOriginals = [:]
        if !totals.isEmpty {
            rows = rows.map { tx in
                guard tx.type == .income, let id = tx.id, let sent = totals[id] else { return tx }
                splitOriginals[id] = tx
                return tx.keepingSplitRest(mainMinor: sent.mainMinor, sourceMinor: sent.sourceMinor)
            }
        }
        let parents = viewModel.transactionRepo.fetchParentInstallmentTransactions()
            .filter { $0.parentTransactionId == nil }
        return MonthList.listed(
            viewModel.transactionRepo.keepingMainAccount(rows + statementTxs),
            installmentParents: parents,
            paymentCreditIds: DBHelper.shared.statementPaymentCreditIds())
    }

    /// Split incomes as stored (whole), by id; the list shows them reduced. See `mergeWithStatementTransactions`.
    private var splitOriginals: [Int: Transaction] = [:]

    private func storedTransaction(_ tx: Transaction) -> Transaction {
        // The whole-purchase row is installment 1 redated and resized for the list; screens get the
        // row as stored.
        if MonthList.isWholePurchase(tx), let id = tx.id,
           let stored = viewModel.transactionRepo.fetchAllTransactions().first(where: { $0.id == id }) {
            return stored
        }
        return tx.id.flatMap { splitOriginals[$0] } ?? tx
    }

    // MARK: - Shimmer State Tracking
    private var cardsWithActiveShimmer: Set<Int> = []

    // MARK: - Scroll Direction Locking
    private enum ScrollDirection {
        case none
        case horizontal
        case vertical
    }
    private var lockedScrollDirection: ScrollDirection = .none
    private var initialContentOffset: CGPoint = .zero
    /// True from the finger touching the month carousel until its scroll comes to rest. The direction
    /// lock is for the finger only: a month picked in the bar scrolls the carousel by code, and a lock
    /// left over from a pull-to-refresh bounce pushed that scroll back to the old month.
    private var isUserScrollingCarousel = false
    /// Set while a scroll by code (a month picked in the bar) reports that it stopped.
    private var carouselStoppedFromCode = false

    // MARK: - Budget View State Tracking
    /// Global state for showing budget view (applies to all months)
    private var isGlobalBudgetViewActive: Bool = false

    // MARK: - Debounce
    private var refreshWorkItem: DispatchWorkItem?

    // MARK: - Global Filter State
    /// Global filters that apply to all months
    private var globalFilters: TransactionFilters = TransactionFilters()
    
    init(
        contentView: DashboardView,
        viewModel: DashboardViewModel,
        flowDelegate: DashboardFlowDelegate
    ) {
        self.contentView = contentView
        self.viewModel = viewModel
        self.syncedViewModel = SyncedCollectionsViewModel()
        self.flowDelegate = flowDelegate
        self.syncedViewModel.saveInitialDate()
        self.todayMonthIndex = UserDefaultsManager.getCurrentMonthIndex()
        self.isLoadingInitialData = true
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        stopUpdateToastTimer()
        removeKeyboardObservers()
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setup()
        // First load of the session: bring "follows income" budgets up to date before reading them.
        BudgetFollowsIncomeService.shared.recomputeIfEnabled()
        loadData()
        setupCollectionViews()
        syncedViewModel.selectMonth(at: todayMonthIndex, animated: false)
        contentView.frame = view.bounds
        setupUpdateToast()
        setupPullToRefresh()
        setupKeyboardObservers()
        setupFxRateHint()
        
#if DEBUG
        setupDebugGesture()
#endif
        
        // Verificar e agendar notificações automaticamente
        checkAndScheduleNotificationsIfNeeded()

        // Setup notification badge
        setupNotificationBadge()

        // Ads (1.7.0): show the dashboard ad row once an ad loads.
        NotificationCenter.default.addObserver(
            self, selector: #selector(adsDidChange), name: AdsManager.didChange, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        // Update notification badge count
        updateNotificationBadge()
        selectAccount(hasRestoredAccount ? activeAccount : savedAccount, animated: false)
        hasRestoredAccount = true

        // Refresh avatar in case it was changed in Profile screen (async to avoid blocking main thread)
        DispatchQueue.global(qos: .userInitiated).async {
            let userImage = ProfileImageManager.shared.loadProfileImage()
            if let image = userImage {
                DispatchQueue.main.async { [weak self] in
                    self?.contentView.avatar.userImage = image
                }
            }
        }

        // Skip refresh on first appearance — loadData() in viewDidLoad already loaded fresh data
        if isInitialLoadComplete && hasAppearedBefore {
            refreshDashboardData()

            // Recalculate current day for day slider when dashboard appears in foreground
            recalculateCurrentDayForVisibleCell()

            // Check for update toast when dashboard appears
            checkForUpdateToastOnForeground()
        }
        hasAppearedBefore = true
    }

    /// A guide started from Settings starts from the same place each time: this month, month face.
    /// View state only.
    /// The account is only shown, not saved: `guideDidEnd` brings the person's own one back.
    func prepareForGuide(showingAllWallets: Bool) {
        // The main account first: a wallet page on its budget side would stay on it.
        selectAccount(nil, animated: false)
        if showingAllWallets { selectAccount(AllWallets.accountId, animated: false) }
        syncedViewModel.selectMonth(at: todayMonthIndex, animated: false)
        if isGlobalBudgetViewActive {
            isGlobalBudgetViewActive = false
            flipAllVisibleCellsToGlobalState()
        }
    }

    func guideDidEnd() {
        if activeAccount != savedAccount { selectAccount(savedAccount, animated: false) }
    }

    /// Restores the budget view state for the currently visible cell if it was showing budget view
    private func restoreBudgetViewStateForCurrentCell() {
        // Get the actual visible cell from the collection view (currentCell might be stale)
        guard let visibleCells = contentView.monthCarousel.visibleCells as? [MonthCarouselCell],
              let cell = visibleCells.first(where: { $0.tag == syncedViewModel.selectedIndex }),
              !cell.isShowingBudgetView else { return }

        // Update currentCell reference
        currentCell = cell

        let monthAnchor = syncedViewModel.monthData[syncedViewModel.selectedIndex].date.monthAnchor
        if isGlobalBudgetViewActive {
            let (allocations, summary) = self.budgetFace(monthAnchor)
            cell.restoreBudgetViewState(allocations: allocations, summary: summary)
        }
    }

    private func setupNotificationBadge() {
        NotificationHistoryManager.shared.onUnreadCountChanged = { [weak self] count in
            DispatchQueue.main.async {
                self?.contentView.updateNotificationBadge(count: count)
            }
        }
        updateNotificationBadge()
    }

    private func updateNotificationBadge() {
        let count = NotificationHistoryManager.shared.unreadCount
        contentView.updateNotificationBadge(count: count)
    }
    
    private func refreshDashboardData() {
        // Debounce rapid calls to coalesce multiple reloads
        refreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.performDashboardRefresh()
        }
        refreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }

    // MARK: - Family groups: a person who sees only a part

    /// The active group's part on this phone, read with the months. Nil for everyone who sees it all.
    private var familySpace: FamilySpace? {
        didSet { applyFamilySpace(changed: familySpace?.person != oldValue?.person || familySpace?.hasArrived != oldValue?.hasArrived) }
    }
    private var familyWaitingNote: UIView?

    /// The months with their numbers. For a limited person only what they may see: the sums of the rows
    /// on this phone would be wrong.
    private func loadMonthData() -> [MonthBudgetCardType] {
        let months = viewModel.loadMonthlyCards()
        let space = FamilySpace.load()
        familySpace = space
        guard let space else { return months }
        return months.map { $0.limited(to: space.card($0.date)) }
    }

    /// The allocations side of a month.
    private func budgetFace(_ monthAnchor: Int) -> (allocations: [BudgetAllocation], summary: UnallocatedBudgetSummary) {
        if let familySpace {
            let face = AllocationsFace(familySpace.view(Date.fromMonthAnchor(monthAnchor)), monthAnchor: monthAnchor)
            return (face.allocations, face.summary)
        }
        let service = BudgetAllocationService()
        return (service.getAllocationsWithUsage(forMonth: monthAnchor, in: .active),
                service.getUnallocatedSummary(forMonth: monthAnchor, in: .active))
    }

    /// Tells the page whose numbers it shows, then refreshes its month card.
    private func refreshCard(of cell: MonthCarouselCell, with month: MonthBudgetCardType) {
        applyFamilySpace(to: cell, month: month)
        cell.monthCard.refresh(with: month)
    }

    /// Money the group sent, or a question for this person: opens by itself once.
    private func showWaitingFamilyMoney() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            FamilyMoneyPrompt.showNext(from: self)
        }
    }

    private func applyFamilySpace(to cell: MonthCarouselCell, month: MonthBudgetCardType) {
        let card = cell.monthCard
        guard let familySpace else {
            cell.allocationsSource = nil
            cell.onMemberRowTapped = nil
            card.memberKind = nil
            card.balanceSource = nil
            return
        }
        let numbers = familySpace.card(month.date)
        cell.allocationsSource = { anchor in
            AllocationsFace(familySpace.view(Date.fromMonthAnchor(anchor)), monthAnchor: anchor)
        }
        cell.onMemberRowTapped = { [weak self] key in
            self?.flowDelegate?.navigateToAllocationDetails(allocation: BudgetAllocation(
                monthDate: month.date.monthAnchor, category: TransactionCategory(key: key), allocatedAmount: 0))
        }
        card.balanceSource = FamilyDayBalances(days: numbers.dayBalances)
        card.memberKind = numbers.kind
    }

    /// Header and waiting note. A group that just became a part (or whole again) starts on the month side.
    private func applyFamilySpace(changed: Bool) {
        guard changed else { return }
        contentView.showsWallets = familySpace == nil
        if familySpace == nil {
            contentView.refreshAccountSwitcher(selected: activeAccount)
        } else {
            if activeAccount != nil { selectAccount(nil, animated: false) }
            isGlobalBudgetViewActive = false
        }
        let waits = familySpace?.hasArrived == false
        contentView.monthCarousel.isHidden = waits
        contentView.monthSelectorView.isHidden = waits
        familyWaitingNote?.removeFromSuperview()
        familyWaitingNote = nil
        guard waits, let familySpace else { return }
        let name = familySpace.ownerName.isEmpty ? "groups.denied.theOwner".localized : familySpace.ownerName
        familyWaitingNote = FamilyUI.addWaitingNote("family.space.waiting".localized(name), to: contentView)
    }

    private func performDashboardRefresh() {
        // The wide dashboard's history card reads a cached series; a reload reads it fresh.
        WholeMonthHistoryCache.shared.invalidate()
        // Invalidate caches so we get fresh data
        viewModel.transactionLedger.invalidateCache()
        TransactionRepository.invalidateCache()
        // Months that follow income get their budget from the income just read (no-op when off).
        if !BudgetFollowsIncomeService.shared.recomputeIfEnabled().isEmpty {
            viewModel.transactionLedger.invalidateCache()
        }

        // Load fresh data from repositories
        let monthData = loadMonthData()
        let transactions = viewModel.transactionRepo.fetchTransactions()

        // Update the view models with fresh data
        syncedViewModel.setMonthData(monthData)
        syncedViewModel.setTransactions(mergeWithStatementTransactions(transactions))

        // Schedule notifications for any new transactions in the next 30 days
        scheduleTransactionNotificationsViaManager()

        // Force refresh the current visible cell if it exists
        if let currentCell = currentCell {
            let selectedIndex = syncedViewModel.selectedIndex
            if selectedIndex < monthData.count {
                let currentMonthData = monthData[selectedIndex]
                let monthAnchor = currentMonthData.date.monthAnchor

                // Check if global budget view is active
                let shouldShowBudgetView = isGlobalBudgetViewActive

                if shouldShowBudgetView {
                    let (allocations, summary) = self.budgetFace(monthAnchor)

                    // Restore budget view if not already showing, then refresh
                    if !currentCell.isShowingBudgetView {
                        currentCell.restoreBudgetViewState(allocations: allocations, summary: summary)
                    } else {
                        currentCell.refreshBudgetView(allocations: allocations, summary: summary)
                    }
                } else {
                    // Refresh the month budget card with fresh data (but preserve day slider state)
                    self.refreshCard(of: currentCell, with: currentMonthData)

                    // Update transactions for the current cell
                    let key = DateFormatter.keyFormatter.string(from: currentMonthData.date)
                    let filteredTransactions = transactions.filter { tx in
                        let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                        let txKey = DateFormatter.keyFormatter.string(from: txDate)
                        let matches = txKey == key
                        return matches
                    }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }

                    // Update transactions without reconfiguring the month card (to preserve day slider)
                    currentCell.updateTransactions(filteredTransactions)
                }
            }
        }

        // Also refresh all visible cells in the collection view
        DispatchQueue.main.async {
            self.refreshVisibleCells()

            // Clean up any orphaned per-card shimmer overlays (tag 998)
            // that may have been left active when navigating away mid-load
            self.hideShimmerOnAllCards()
        }
        showWaitingFamilyMoney()
    }
    
    /// Recalculates the current day for the day slider in the visible cell
    private func recalculateCurrentDayForVisibleCell(animated: Bool = false) -> Bool {
        guard let currentCell = currentCell else { return false }

        // Recalculate the current day for the day slider
        let refreshNeeded = currentCell.monthCard.recalculateCurrentDay(animated: animated)

        return refreshNeeded
    }
    
    /// Called specifically when app comes into foreground to refresh with animation
    func refreshOnForegroundWithAnimation() {
        // First check if the day slider needs to be updated
        let sliderRefreshNeeded = recalculateCurrentDayForVisibleCell(animated: false)

        if sliderRefreshNeeded {
            // Only refresh data if slider position changed
            refreshAfterTransactionAdd()

            // Then animate the day slider after a short delay
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.recalculateCurrentDayForVisibleCell(animated: true)
            }
        }

        // Check for update toast when app comes to foreground
        checkForUpdateToastOnForeground()
    }
    
    /// Setup pull-to-refresh functionality
    private func setupPullToRefresh() {
        contentView.delegate = self
    }
    
    private func refreshVisibleCells() {
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        for indexPath in visibleIndexPaths {
            if let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell {
                if indexPath.item < syncedViewModel.monthData.count {
                    let monthData = syncedViewModel.monthData[indexPath.item]
                    let monthAnchor = monthData.date.monthAnchor

                    // Check if global budget view is active
                    let shouldShowBudgetView = isGlobalBudgetViewActive

                    if shouldShowBudgetView {
                        // Refresh budget view data
                        let (allocations, summary) = self.budgetFace(monthAnchor)

                        if !cell.isShowingBudgetView {
                            cell.restoreBudgetViewState(allocations: allocations, summary: summary)
                        } else {
                            cell.refreshBudgetView(allocations: allocations, summary: summary)
                        }
                    } else {
                        // Refresh the month budget card (preserving day slider state)
                        self.refreshCard(of: cell, with: monthData)

                        // Update transactions without reconfiguring the month card
                        let key = DateFormatter.keyFormatter.string(from: monthData.date)
                        let filteredTransactions = syncedViewModel.allTransactions.filter { tx in
                            let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                            let txKey = DateFormatter.keyFormatter.string(from: txDate)
                            return txKey == key
                        }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }

                        cell.updateTransactions(filteredTransactions)
                    }
                }
            }
        }
    }
    
    /// Called when a transaction is added to immediately refresh the dashboard
    /// Moves the carousel to the month holding `date`. Does nothing when the carousel has no card
    /// for that month.
    func showMonth(of date: Date) {
        let anchor = date.monthAnchor
        guard let index = syncedViewModel.monthData.firstIndex(where: { $0.date.monthAnchor == anchor })
        else { return }
        syncedViewModel.selectMonth(at: index, animated: false)
        CoachMarkCenter.shared.post(.dashboardMonthChanged)
    }

    func refreshAfterTransactionAdd() {
        
        // For transaction addition, we need to be more conservative since we don't know
        // which months will be affected (installments/recurring can span many months)
        // Show shimmer only on current card initially, then comprehensive cleanup
        showShimmerOnCurrentCard()
        
        // Read immediately. There used to be a 0.1s delay here "to allow backend processing to
        // complete" — a guess at how long generation would take, which is exactly the race that made
        // a freshly-created series render with months missing. Every CRUD path now completes ALL of
        // its writes (materialization, statement recalculation, notification reconciliation, cache
        // invalidation) before the callback that gets us here, so there is nothing left to wait for.
        let monthData = self.loadMonthData()
        let transactions = self.viewModel.transactionRepo.fetchTransactions()

        // Update the view models
        self.syncedViewModel.setMonthData(monthData)
        self.syncedViewModel.setTransactions(self.mergeWithStatementTransactions(transactions))

        // Schedule notifications for any new transactions in the next 30 days
        self.scheduleTransactionNotificationsViaManager()

        // A new or edited series changes future balances, so re-run the projection alerts. This ran
        // on the delete path only, so adding the transaction that pushed a month negative raised no
        // alert until some unrelated trigger fired one.
        BalanceMonitorManager.shared.forceTriggerBalanceMonitoring()

        // Force refresh the UI with animation
        DispatchQueue.main.async {
            self.refreshVisibleCellsWithAnimation()

            // Use comprehensive cleanup since installments might affect non-visible months
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.hideShimmerOnAllCards()
            }
        }
    }
    
    /// Called when an allocation is added/updated to immediately refresh the budget view
    func refreshAfterAllocationChange() {
        // Ensure global budget view state is active. Phone width only: a wide screen shows both faces
        // and has no flip, so remembering the budget face there would flip the page unasked after an
        // iPhone Duo folds to its outer screen.
        // The open Duo flips like a phone, so it remembers the face too.
        let carouselWidth = contentView.monthCarousel.bounds.width
        if !LayoutMetrics.isWide(carouselWidth)
            || LayoutMetrics.showsOneCard(width: carouselWidth, idiom: traitCollection.userInterfaceIdiom) {
            isGlobalBudgetViewActive = true
        }

        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        // Refresh all visible cells
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            for indexPath in visibleIndexPaths {
                guard let cell = self.contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell else {
                    continue
                }

                let monthAnchor = cell.currentMonthAnchor
                let (allocations, summary) = self.budgetFace(monthAnchor)

                if cell.isShowingBudgetView {
                    // Already showing budget view, just refresh data
                    UIView.transition(with: cell, duration: 0.3, options: .transitionCrossDissolve) {
                        cell.refreshBudgetView(allocations: allocations, summary: summary)
                    }
                } else {
                    // Need to restore budget view state
                    cell.restoreBudgetViewState(allocations: allocations, summary: summary)
                }
            }
        }
    }

    /// Flips all visible cells to match the global budget view state
    private func flipAllVisibleCellsToGlobalState() {
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        for indexPath in visibleIndexPaths {
            guard let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell else {
                continue
            }

            // Skip if cell is already in the correct state
            if cell.isShowingBudgetView == isGlobalBudgetViewActive {
                continue
            }

            let monthAnchor = cell.currentMonthAnchor

            if isGlobalBudgetViewActive {
                // Flip to budget view
                let (allocations, summary) = self.budgetFace(monthAnchor)
                cell.flipToBudgetView(allocations: allocations, summary: summary)
            } else {
                // Flip back to transaction view
                cell.flipToTransactionView()
            }
        }
    }

    private func refreshVisibleCellsWithAnimation() {
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        for indexPath in visibleIndexPaths {
            if let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell {
                if indexPath.item < syncedViewModel.monthData.count {
                    let monthData = syncedViewModel.monthData[indexPath.item]

                    // Animate the refresh
                    UIView.transition(with: cell.monthCard, duration: 0.3, options: .transitionCrossDissolve)
                    {
                        self.refreshCard(of: cell, with: monthData)
                    }
                    
                    // Update transactions with animation
                    let key = DateFormatter.keyFormatter.string(from: monthData.date)
                    let filteredTransactions = syncedViewModel.allTransactions.filter { tx in
                        let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                        let txKey = DateFormatter.keyFormatter.string(from: txDate)
                        return txKey == key
                    }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
                    
                    // Save current scroll position to restore after update
                    let currentContentOffset = cell.transactionTableView.contentOffset
                    
                    // Reset any gesture states that might be causing freezing
                    cell.transactionTableView.isUserInteractionEnabled = false
                    
                    // Reset scroll position and clear any ongoing gestures
                    cell.transactionTableView.setContentOffset(.zero, animated: false)
                    
                    // Animate table view update with proper cleanup
                    UIView.transition(
                        with: cell.transactionTableView, duration: 0.3, options: .transitionCrossDissolve
                    ) {
                        cell.updateTransactions(filteredTransactions)
                    } completion: { _ in
                        // Restore scroll position if it was valid and reasonable
                        if currentContentOffset.y >= 0
                            && currentContentOffset.y <= cell.transactionTableView.contentSize.height
                        {
                            cell.transactionTableView.setContentOffset(currentContentOffset, animated: false)
                        }

                        // Re-enable interaction after animation completes
                        cell.transactionTableView.isUserInteractionEnabled = true
                        cell.transactionTableView.setNeedsLayout()
                        cell.transactionTableView.layoutIfNeeded()

                        // Force recalculate scroll state after layout completes
                        // This fixes the bug where scroll gets locked after batch updates
                        DispatchQueue.main.async {
                            cell.recalculateScrollState()
                        }
                    }
                }
            }
        }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The user is past the login screen: sync runs may start on their own now.
        SyncController.shared.userPassedLogin()
        LoadingManager.shared.hideLoading()

        // Restore budget view state after view is fully visible
        // Use slight delay to ensure collection view layout is complete
        DispatchQueue.main.async { [weak self] in
            self?.restoreBudgetViewStateForCurrentCell()
            self?.restoreKeptSearch()
        }

        // Check if we should show notification success alert
        checkAndShowNotificationSuccessAlert()

        // A backup restore ran at this launch: say so once.
        BackupsViewController.showLastRestoreOutcomeIfNeeded(from: self)

        CoachMarkCenter.shared.dashboardDidAppear()

        // Ads (1.7.0): off unless Remote Config turns them on. The first visit starts the consent
        // flow; every visit asks for an ad, and a fresh one is reused instead of loading another.
        AdsManager.shared.start(from: self)
        AdsManager.shared.request(.dashboard, rootViewController: self)
        // Subscriptions (2.0): once per login, tell existing users they keep everything + get Plus.
        FounderWelcomeViewController.showIfNeeded(from: self)
        showWaitingFamilyMoney()
        refreshSetupReminder()

#if DEBUG
        // Add notification debugging on dashboard appear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.debugNotificationSystem()
        }
#endif
    }
    
    /// Check if we should show notification success alert and show it if needed
    private func checkAndShowNotificationSuccessAlert() {
        let shouldShowAlert = UserDefaults.standard.bool(forKey: "shouldShowNotificationSuccessAlert")
        
        if shouldShowAlert {
            // Clear the flag first
            UserDefaults.standard.set(false, forKey: "shouldShowNotificationSuccessAlert")
            
            // Get the alert type if specified
            let alertType = UserDefaults.standard.string(forKey: "notificationAlertType") ?? "success"
            
            // Show the appropriate alert
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {  // Small delay to ensure dashboard is fully loaded
                let monthlyManager = MonthlyNotificationManager()
                
                switch alertType {
                case "rescheduled":
                    monthlyManager.showRescheduledAlert()
                case "failure":
                    monthlyManager.showFailureAlert()
                case "permission":
                    monthlyManager.showPermissionDeniedAlert()
                default:
                    monthlyManager.showSuccessAlert()
                }
                
                // Clear the alert type
                UserDefaults.standard.removeObject(forKey: "notificationAlertType")
            }
        }
    }
    
#if DEBUG
    private func debugNotificationSystem() {
        // Run comprehensive notification debugging
        DebugDataManager.shared.debugNotificationSystem()
        
        // Also show current pending notifications
        viewModel.debugPendingNotifications()
    }
    
    private func debugBalanceMonitoring() {
        // Run comprehensive balance monitoring debugging
        BalanceMonitorManager.shared.debugBalanceMonitoring()
    }

    private func forceTriggerBalanceMonitoring() {
        // Force trigger balance monitoring
        BalanceMonitorManager.shared.forceTriggerBalanceMonitoring()
    }

    private func clearBalanceNotifications() {
        // Clear all negative balance notifications
        BalanceMonitorManager.shared.clearAllNegativeBalanceNotifications()
        
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🧹 Notifications Cleared",
            message: "All negative balance notifications have been cleared.",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    
    private func testTomorrowNegativeBalanceAlert() {
        // Test tomorrow's negative balance notification
        BalanceMonitorManager.shared.testTomorrowNegativeBalanceNotification()
        
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🧪 Test Notification Scheduled",
            message: "A test notification for tomorrow's negative balance will appear in 5 seconds.",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    
    private func testNegativeBalanceAlertIn1Minute() {
        // Test negative balance notification in 1 minute
        BalanceMonitorManager.shared.testNegativeBalanceNotificationIn1Minute()
        
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🧪 Test Notification Scheduled",
            message: "A test negative balance notification will appear in 1 minute.",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    
    /// Reset notification state for testing
    private func resetNotificationStateForTesting() {
        // Clear all notification-related UserDefaults
        UserDefaults.standard.removeObject(forKey: "lastScheduledMonthKey")
        UserDefaults.standard.removeObject(forKey: "shouldShowNotificationSuccessAlert")
        UserDefaults.standard.removeObject(forKey: "notificationAlertType")
        
        
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🧪 Notification State Reset",
            message:
                "Notification state has been reset. The next time you open the app, it should trigger the monthly notification setup.",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
#endif
    
    private func setup() {
        view.addSubview(contentView)
        buildHierarchy()

        contentView.delegate = self
        syncedViewModel.delegate = self

        // Refresh dashboard when lazy generation creates new recurring/installment instances
        viewModel.onDataNeedsRefresh = { [weak self] in
            self?.refreshDashboardData()
        }

        // Setup notification observers for transaction data changes
        setupNotificationObservers()
        
#if DEBUG
        setupDebugGestures()
#endif
    }
    
    private func setupNotificationObservers() {
        // Listen for transaction data changes to invalidate ledger cache
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTransactionDataChanged),
            name: .transactionDataChanged,
            object: nil
        )

        // Family groups: the switcher, and group renames.
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleActiveSpaceChanged), name: .activeSpaceChanged, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateSpaceTitle), name: .familyGroupsChanged, object: nil)
        updateSpaceTitle()

        // Listen for currency changes to refresh displayed values
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCurrencyDidChange),
            name: .currencyDidChange,
            object: nil
        )

    }

    @objc private func handleCurrencyDidChange() {
        // Reload the carousel to refresh all currency displays
        logDebug("DashboardViewController received currencyDidChange notification")
        logDebug("Current AppConfig.currencyCode: \(AppConfig.currencyCode)")
        DispatchQueue.main.async { [weak self] in
            self?.reloadCarousel()
        }
    }

    private func setupUpdateToast() {
        updateToastManager.delegate = self
        updateToastContainer.translatesAutoresizingMaskIntoConstraints = false
        
        view.addSubview(updateToastContainer)
        NSLayoutConstraint.activate([
            updateToastContainer.topAnchor.constraint(equalTo: view.topAnchor),
            updateToastContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            updateToastContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            updateToastContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        
#if DEBUG
        // Reset testing state to ensure clean test
        updateToastManager.resetTestingState()
        
        // Comment out mock version for production testing
        // updateToastManager.setMockLatestVersion("2.0.0")
#endif

        // Clear cache to force fresh API call
        VersionService.shared.clearCache()

        // Check for updates from App Store first
        updateToastManager.checkForUpdatesFromAppStore { [weak self] hasNewerVersion in
            // Show toast with delay after dashboard loads (both debug and release)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self?.showUpdateToast()
            }
        }
        
        // Start periodic timer to check for toast reminders
        startUpdateToastTimer()
    }
    
    private func showUpdateToast() {
        // Check if toast should be shown based on version logic
        let shouldShow = updateToastManager.shouldShowUpdateToast()

        if shouldShow {
            updateToastContainer.showUpdateToast(delegate: self)
            // Mark toast as shown for cooldown tracking
            updateToastManager.markToastAsShown()
        }
    }
    
    private func hideUpdateToast() {
        updateToastContainer.hideUpdateToast()
    }
    
    private func startUpdateToastTimer() {
        // Check every 30 minutes for toast reminders (6-hour interval)
        updateToastTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) {
            [weak self] _ in
            self?.checkForUpdateToastReminder()
        }
    }
    
    private func checkForUpdateToastReminder() {
        let shouldShow = updateToastManager.shouldShowUpdateToast()
        if shouldShow {
            showUpdateToast()
        }
    }
    
    /// Check for update toast when app comes to foreground
    private func checkForUpdateToastOnForeground() {
        // Check for updates from App Store first
        updateToastManager.checkForUpdatesFromAppStore { [weak self] hasNewerVersion in
            // Show toast with a small delay to ensure smooth transition
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self?.showUpdateToast()
            }
        }
    }
    
    private func stopUpdateToastTimer() {
        updateToastTimer?.invalidate()
        updateToastTimer = nil
    }
    
#if DEBUG
    private func setupDebugGesture() {
        let tripleTapGesture = UITapGestureRecognizer(
            target: self, action: #selector(handleTripleTap))
        tripleTapGesture.numberOfTapsRequired = 3
        view.addGestureRecognizer(tripleTapGesture)
    }
    
    @objc private func handleTripleTap() {
        UpdateToastDebugManager.shared.showDebugMenu(from: self)
    }
#endif
    
    @objc private func handleTransactionDataChanged() {
        // Only refresh if we're not currently in the middle of a deletion operation
        // to prevent race conditions and double refreshes
        if !isDeletionInProgress {
            // Force refresh current month balance to ensure immediate update
            viewModel.forceRefreshCurrentMonthBalance()
        }

        DispatchQueue.main.async {
            self.refreshDashboardData()
        }
    }
    
#if DEBUG
    private func setupDebugGestures() {
        // Add long press gesture to trigger notification debugging
        let longPressGesture = UILongPressGestureRecognizer(
            target: self, action: #selector(handleLongPress))
        longPressGesture.minimumPressDuration = 2.0
        view.addGestureRecognizer(longPressGesture)
    }
    
    @objc private func handleLongPress() {
        let alertController = UIAlertController(
            title: "🔔 Debug Notifications",
            message: "Choose a debugging action:",
            preferredStyle: .actionSheet
        )
        
        let debugAction = UIAlertAction(title: "🔍 Run Full Debug", style: .default) { _ in
            self.debugNotificationSystem()
        }
        
        let balanceDebugAction = UIAlertAction(title: "💰 Debug Balance Monitoring", style: .default) {
            _ in
            self.debugBalanceMonitoring()
        }
        
        let forceBalanceAction = UIAlertAction(title: "⚡ Force Balance Monitoring", style: .default) {
            _ in
            self.forceTriggerBalanceMonitoring()
        }
        
        let clearNotificationsAction = UIAlertAction(
            title: "🧹 Clear Balance Notifications", style: .default
        ) { _ in
            self.clearBalanceNotifications()
        }
        
        let testTomorrowAction = UIAlertAction(title: "🧪 Test Tomorrow's Alert (5s)", style: .default)
        { _ in
            self.testTomorrowNegativeBalanceAlert()
        }
        
        let test1MinAction = UIAlertAction(title: "🧪 Test Alert in 1 Minute", style: .default) { _ in
            self.testNegativeBalanceAlertIn1Minute()
        }
        
        let testAction = UIAlertAction(title: "📡 Test Notification (5s)", style: .default) { _ in
            DebugDataManager.shared.testNotificationNow()
        }
        
        let rescheduleAction = UIAlertAction(title: "🔄 Force Reschedule All", style: .default) { _ in
            DebugDataManager.shared.forceRescheduleNotifications()
        }
        
        let resetAction = UIAlertAction(title: "🧪 Reset Notification State", style: .default) { _ in
            self.resetNotificationStateForTesting()
        }
        
        let duplicateAnalysisAction = UIAlertAction(title: "🔍 Analyze Duplicates", style: .default) {
            _ in
            self.analyzeDuplicateTransactions()
        }
        
        let duplicateCleanupAction = UIAlertAction(title: "🧹 Clean Duplicates", style: .default) {
            _ in
            self.cleanupDuplicateTransactions()
        }
        
        let forceRefreshBalanceAction = UIAlertAction(
            title: "💰 Force Refresh Balance", style: .default
        ) {
            _ in
            self.forceRefreshCurrentMonthBalance()
        }
        
        let migrateBudgetsAction = UIAlertAction(title: "🔄 Migrate Budgets", style: .default) {
            _ in
            self.migrateBudgetsToNewTimezone()
        }
        
        let migrateAllDataAction = UIAlertAction(title: "🌍 Migrate All Data", style: .default) {
            _ in
            self.migrateAllDataToNewTimezone()
        }

        let repairStatementsAction = UIAlertAction(title: "🔧 Repair Missing Statements", style: .default) {
            _ in
            self.repairMissingStatements()
        }

        let cancelAction = UIAlertAction(title: "Cancel", style: .cancel)

        alertController.addAction(debugAction)
        alertController.addAction(balanceDebugAction)
        alertController.addAction(forceBalanceAction)
        alertController.addAction(clearNotificationsAction)
        alertController.addAction(testTomorrowAction)
        alertController.addAction(test1MinAction)
        alertController.addAction(testAction)
        alertController.addAction(rescheduleAction)
        alertController.addAction(resetAction)
        alertController.addAction(duplicateAnalysisAction)
        alertController.addAction(duplicateCleanupAction)
        alertController.addAction(forceRefreshBalanceAction)
        alertController.addAction(migrateBudgetsAction)
        alertController.addAction(migrateAllDataAction)
        alertController.addAction(repairStatementsAction)
        alertController.addAction(cancelAction)
        
        present(alertController, animated: true)
    }
#endif
    
    // MARK: - Duplicate Transaction Management
    
    private func analyzeDuplicateTransactions() {
        let analysis = viewModel.analyzeDuplicateTransactions()
        
        let alert = UIAlertController(
            title: "🔍 Duplicate Analysis",
            message: analysis,
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    
    private func cleanupDuplicateTransactions() {
        let alert = UIAlertController(
            title: "🧹 Clean Duplicates",
            message: "This will remove all duplicate transactions. Are you sure?",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "Clean", style: .destructive) { _ in
                self.viewModel.cleanupExistingDuplicates()
                
                // Show completion alert
                let completionAlert = UIAlertController(
                    title: "✅ Cleanup Complete",
                    message:
                        "Duplicate transactions have been removed. The dashboard will refresh automatically.",
                    preferredStyle: .alert
                )
                completionAlert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(completionAlert, animated: true)
            })

        present(alert, animated: true)
    }

    private func repairMissingStatements() {
        guard GroupWriteGate.mayGenerateRows() else { return }
        let stmtRepo = StatementRepository()
        let cardRepo = CreditCardRepository()
        let txRepo = TransactionRepository()
        let ccService = CreditCardService()
        let calendar = Calendar.current
        let userId = UIDUserDefaultsManager.shared.currentUserUID ?? ""

        // Build set of all existing statement IDs
        let allCards = cardRepo.fetchAllCards(userId: userId)
        var existingStmtIds = Set<Int>()
        for card in allCards {
            guard let cardId = card.id else { continue }
            let stmts = stmtRepo.fetchStatements(forCardId: cardId)
            for stmt in stmts {
                if let id = stmt.id { existingStmtIds.insert(id) }
            }
        }

        // Find transactions whose statementId points to a missing statement
        let allTx = txRepo.fetchAllTransactions()
        let orphaned = allTx.filter { tx in
            guard let stmtId = tx.statementId else { return false }
            return !existingStmtIds.contains(stmtId)
        }

        guard !orphaned.isEmpty else {
            let alert = UIAlertController(
                title: "No Missing Statements",
                message: "All transactions reference existing statements.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }

        // Group by (creditCardId, old statementId) — same old ID = same new statement
        var groups: [String: [Transaction]] = [:]
        for tx in orphaned {
            guard let cardId = tx.creditCardId, let stmtId = tx.statementId else { continue }
            groups["\(cardId)-\(stmtId)", default: []].append(tx)
        }

        var statementsCreated = 0
        var transactionsRelinked = 0

        for (_, txGroup) in groups {
            guard let firstTx = txGroup.first,
                  let cardId = firstTx.creditCardId,
                  let card = cardRepo.fetchCard(byId: cardId) else { continue }

            var statement: CreditCardStatement?

            // Prefer a non-installment tx (its dateTimestamp is the real purchase date)
            if let normalTx = txGroup.first(where: { $0.installmentNumber == nil }) {
                let txDate = Date(timeIntervalSince1970: TimeInterval(normalTx.dateTimestamp))
                statement = ccService.getOrCreateStatement(for: card, transactionDate: txDate, userId: userId)
            } else {
                // All installments — dateTimestamp has been remapped to the statement due date.
                // Reverse-compute the closing date from the due date + card config.
                let dueDate = Date(timeIntervalSince1970: TimeInterval(firstTx.dateTimestamp))
                let dueMonth = calendar.component(.month, from: dueDate)
                let dueYear = calendar.component(.year, from: dueDate)

                let closingMonth: Int
                let closingYear: Int
                if card.dueDay > card.closingDay {
                    // Due and closing fall in the same month
                    closingMonth = dueMonth
                    closingYear = dueYear
                } else {
                    // Closing is the previous month
                    if dueMonth == 1 {
                        closingMonth = 12
                        closingYear = dueYear - 1
                    } else {
                        closingMonth = dueMonth - 1
                        closingYear = dueYear
                    }
                }

                let closingDay = min(card.closingDay, ccService.daysInMonth(month: closingMonth, year: closingYear))
                guard let closingDate = calendar.date(from: DateComponents(
                    year: closingYear, month: closingMonth, day: closingDay
                )) else { continue }

                // Check if statement already exists for this closing date
                if let existingId = stmtRepo.findStatement(creditCardId: cardId, closingDate: closingDate) {
                    let stmts = stmtRepo.fetchStatements(forCardId: cardId)
                    statement = stmts.first { $0.id == existingId }
                } else {
                    let newStmt = CreditCardStatement(
                        id: nil,
                        creditCardId: cardId,
                        closingDate: closingDate,
                        dueDate: dueDate,
                        totalAmount: 0,
                        isPaid: false,
                        paidDate: nil,
                        paidAmount: nil,
                        isDatesOverridden: false,
                        userId: userId,
                        createdAt: Date(),
                        updatedAt: Date()
                    )
                    if let newId = stmtRepo.insertStatement(newStmt) {
                        var created = newStmt
                        created.id = newId
                        statement = created
                        statementsCreated += 1
                    }
                }
            }

            guard let stmt = statement, let stmtId = stmt.id else { continue }

            for tx in txGroup {
                guard let txId = tx.id else { continue }
                try? txRepo.updateCreditCardFields(
                    transactionId: txId,
                    creditCardId: cardId,
                    statementId: stmtId,
                    isCreditCardStatement: tx.isCreditCardStatement ?? false
                )
                transactionsRelinked += 1
            }

            stmtRepo.recalculateTotal(statementId: stmtId)
        }

        logWarning("[RepairStatements] Created \(statementsCreated) statements, relinked \(transactionsRelinked) transactions")

        refreshDashboardData()

        let alert = UIAlertController(
            title: "Repair Complete",
            message: "Created: \(statementsCreated) statements\nRelinked: \(transactionsRelinked) transactions",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func forceRefreshCurrentMonthBalance() {
        // Force refresh the balance
        viewModel.forceRefreshCurrentMonthBalance()
        
        // Refresh the dashboard to show the updated balance
        refreshDashboardData()
        
        // Show completion alert
        let alert = UIAlertController(
            title: "✅ Balance Refreshed",
            message:
                "Current month balance has been force refreshed. Check the console for detailed logs.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func migrateBudgetsToNewTimezone() {
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🔄 Migrate Budgets",
            message:
                "This will migrate existing budgets to use the new timezone-based month anchors. This is needed after the timezone fix. Continue?",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "Migrate", style: .destructive) { _ in
                // Run the migration
                self.viewModel.migrateBudgetsToNewTimezone()
                
                // Refresh the dashboard to show the updated data
                self.refreshDashboardData()
                
                // Show completion alert
                let completionAlert = UIAlertController(
                    title: "✅ Migration Complete",
                    message:
                        "Budgets have been migrated to use new timezone-based month anchors. The dashboard will refresh automatically.",
                    preferredStyle: .alert
                )
                completionAlert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(completionAlert, animated: true)
            })
        
        present(alert, animated: true)
    }
    
    private func migrateAllDataToNewTimezone() {
        // Show confirmation alert
        let alert = UIAlertController(
            title: "🌍 Migrate All Data",
            message:
                "This will migrate BOTH budgets AND transactions to use the new timezone-based month anchors. This is needed to fix the 0 balance issue. Continue?",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "Migrate All", style: .destructive) { _ in
                // Run the comprehensive migration
                self.viewModel.migrateAllDataToNewTimezone()
                
                // Refresh the dashboard to show the updated data
                self.refreshDashboardData()
                
                // Show completion alert
                let completionAlert = UIAlertController(
                    title: "✅ Migration Complete",
                    message:
                        "All data has been migrated to use new timezone-based month anchors. The dashboard will refresh automatically.",
                    preferredStyle: .alert
                )
                completionAlert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(completionAlert, animated: true)
            })
        
        present(alert, animated: true)
    }
    
    private func checkAndRunBudgetMigrationIfNeeded() {
        // Check if migration has already been run for this user
        let migrationKey = "budgetMigrationCompleted"
        if UserDefaults.standard.bool(forKey: migrationKey) {
            return
        }

        // Check if there are any budgets that need migration
        let budgetRepo = BudgetRepository()
        let allBudgets = budgetRepo.fetchBudgets()

        if allBudgets.isEmpty {
            UserDefaults.standard.set(true, forKey: migrationKey)
            return
        }

        // Check if any budget has the old UTC-based month anchor
        let needsMigration = allBudgets.contains { budget in
            let oldDate = Date(timeIntervalSince1970: TimeInterval(budget.monthDate))
            let newMonthAnchor = oldDate.monthAnchor
            return newMonthAnchor != budget.monthDate
        }

        if needsMigration {
            // Run the comprehensive migration (budgets + transactions)
            viewModel.migrateAllDataToNewTimezone()

            // Mark migration as completed
            UserDefaults.standard.set(true, forKey: migrationKey)
        } else {
            UserDefaults.standard.set(true, forKey: migrationKey)
        }
    }
    
    private func checkAndRunTransactionMigrationIfNeeded() {
        // Check if transaction migration has already been run for this user
        let migrationKey = "transactionMigrationCompleted"
        if UserDefaults.standard.bool(forKey: migrationKey) {
            return
        }

        // Check if there are any transactions that need migration
        let allTransactions = viewModel.transactionRepo.fetchAllTransactions()

        if allTransactions.isEmpty {
            UserDefaults.standard.set(true, forKey: migrationKey)
            return
        }

        // Check if any transaction has the old UTC-based month anchor
        let needsMigration = allTransactions.contains { transaction in
            let oldDate = Date(timeIntervalSince1970: TimeInterval(transaction.dateTimestamp))
            let newMonthAnchor = oldDate.monthAnchor
            return newMonthAnchor != transaction.budgetMonthDate
        }

        if needsMigration {
            // Run the migration
            viewModel.migrateAllDataToNewTimezone()

            // Mark migration as completed
            UserDefaults.standard.set(true, forKey: migrationKey)
        } else {
            UserDefaults.standard.set(true, forKey: migrationKey)
        }
    }
    
    private func buildHierarchy() {
        setupContentViewToBounds(
            contentView: contentView, respectingSafeArea: false, respectingSideSafeArea: false)
    }
    
    func loadData() {
        // Get user from UID-based settings first, fallback to global UserDefaults
        var displayUser: User?
        
        // First try to get Firebase user and set current UID if needed
        if let firebaseUser = AuthenticationManager.shared.currentUser {
            // Ensure current UID is set
            UIDUserDefaultsManager.shared.currentUserUID = firebaseUser.uid
            DBHelper.shared.backfillUserIds(uid: firebaseUser.uid)

            // Try to get UID-based settings
            if let uidSettings = UIDUserDefaultsManager.shared.getUserSettings(for: firebaseUser.uid) {
                displayUser = User(
                    firebaseUID: firebaseUser.uid,
                    name: uidSettings.name,
                    email: uidSettings.email,
                    isUserSaved: uidSettings.isUserSaved,
                    hasFaceIdEnabled: uidSettings.hasFaceIdEnabled
                )
            } else {
                // No UID settings found, check global and migrate
                if let globalUser = UserDefaultsManager.getUserWithUID() {
                    displayUser = globalUser

                    // Migrate to UID-based system if same user
                    if globalUser.firebaseUID == firebaseUser.uid {
                        let userSettings = UserSettings(
                            name: globalUser.name,
                            email: globalUser.email,
                            hasFaceIdEnabled: globalUser.hasFaceIdEnabled,
                            isUserSaved: globalUser.isUserSaved
                        )
                        UIDUserDefaultsManager.shared.saveUserSettings(
                            for: firebaseUser.uid, settings: userSettings)
                    }
                } else {
                    // Create basic user from Firebase
                    displayUser = User(
                        firebaseUID: firebaseUser.uid,
                        name: firebaseUser.displayName ?? "User",
                        email: firebaseUser.email ?? "",
                        isUserSaved: true,
                        hasFaceIdEnabled: false
                    )
                }
            }
        }
        // Fallback to UID-based settings with stored current UID
        else if let currentUID = UIDUserDefaultsManager.shared.currentUserUID,
                let uidSettings = UIDUserDefaultsManager.shared.getUserSettings(for: currentUID)
        {
            displayUser = User(
                firebaseUID: currentUID,
                name: uidSettings.name,
                email: uidSettings.email,
                isUserSaved: uidSettings.isUserSaved,
                hasFaceIdEnabled: uidSettings.hasFaceIdEnabled
            )
        }
        // Final fallback to global UserDefaults
        else if let globalUser = UserDefaultsManager.getUserWithUID() {
            displayUser = globalUser
        }
        
        if let user = displayUser {
            if let firebaseUID = user.firebaseUID {
                // Ensure user settings are properly created in UID-based system
                if UIDUserDefaultsManager.shared.getUserSettings(for: firebaseUID) == nil {
                    UserDefaultsManager.updateCurrentUserSavedStatus(saved: user.isUserSaved)
                    if user.hasFaceIdEnabled {
                        UserDefaultsManager.updateCurrentUserFaceID(enabled: true)
                    }
                }
            }

            contentView.welcomeTitleLabel.text = "dashboard.welcomeTitle".localized + "\(user.name)!"
            contentView.welcomeTitleLabel.applyStyle()
        } else {
            logError("Dashboard: No user found in any UserDefaults system")
            contentView.welcomeTitleLabel.text = "dashboard.welcomeTitle".localized + "User!"
        }
        
        // Check if budget migration is needed (run once)
        checkAndRunBudgetMigrationIfNeeded()
        AuthenticationManager.shared.fetchMissingProfileImage()

        DispatchQueue.global(qos: .userInitiated).async {
            let userImage = ProfileImageManager.shared.loadProfileImage()
            if let image = userImage {
                DispatchQueue.main.async { [weak self] in
                    self?.contentView.avatar.userImage = image
                }
            }
        }

        // Safely load transactions with authentication check
        transactions = viewModel.transactionRepo.fetchTransactions()

        // Safely load monthly cards data
        let monthData = loadMonthData()
        
        syncedViewModel.setMonthData(monthData)
        syncedViewModel.setTransactions(mergeWithStatementTransactions(transactions))

        contentView.monthCarousel.layoutIfNeeded()

        // Marcar que o carregamento inicial foi concluído
        // Note: isLoadingInitialData is set to false in didUpdateMonthData/didUpdateSelectedIndex
        // after shimmer is hidden, not here
        isInitialLoadComplete = true
    }
    
    private func setupCollectionViews() {
        // Verificar se já foi configurado
        guard contentView.monthSelectorView.collectionView.delegate == nil else {
            return
        }
        
        contentView.monthSelectorView.collectionView.delegate = self
        contentView.monthSelectorView.collectionView.dataSource = self
        contentView.monthSelectorView.collectionView.register(
            MonthCell.self, forCellWithReuseIdentifier: MonthCell.reuseID)
        contentView.monthSelectorView.delegate = self
        
        contentView.monthCarousel.delegate = self
        contentView.monthCarousel.dataSource = self
        contentView.monthCarousel.register(
            MonthCarouselCell.self, forCellWithReuseIdentifier: MonthCarouselCell.reuseID)
        
        // Don't configure month selector here - let it be configured through didUpdateMonthData
        // This ensures consistency between month data and month selector
        
        contentView.monthCarousel.reloadData()
        
        contentView.monthSelectorView.layoutIfNeeded()
        contentView.monthCarousel.layoutIfNeeded()
    }
}

extension DashboardViewController: DashboardViewDelegate {
    func didTapProfile() {
        self.flowDelegate?.navigateToProfile()
    }

    func didTapSpaceSwitcher() {
        SpaceSwitcherViewController.present(from: self, onCreateGroup: { [weak self] in
            self?.flowDelegate?.navigateToCreateGroup()
        }, onOpenGroup: { [weak self] groupId in
            self?.flowDelegate?.navigateToGroupDetails(groupId: groupId)
        })
    }

    /// The active space changed (switcher, or the group went away): new title, main balance, and
    /// every card and list read again.
    @objc private func handleActiveSpaceChanged() {
        updateSpaceTitle()
        selectAccount(savedAccount, animated: false)
        refreshDashboardData()
        // The setup guides and their reminder belong to Personal, so a switch can start or hide them.
        refreshSetupReminder()
        CoachMarkCenter.shared.dashboardDidAppear()
    }

    @objc private func updateSpaceTitle() {
        contentView.setSpaceTitle(SpaceSwitcherViewController.title(of: ActiveSpace.shared.current))
        contentView.setAddLocked(!GroupWriteGate.allows(.create(.transactions)))
        // What the owner lets this person see may have changed, or arrived.
        if isInitialLoadComplete, familySpace != nil || FamilySpace.isLimited() { refreshDashboardData() }
    }

    func didSelectTab(_ index: Int) {
        flowDelegate?.selectTab(index)
    }

    func didSelectAccount(_ walletUuid: String?) {
        didSelectAccount(walletUuid, animated: true)
    }

    /// The person's own choice, kept on this phone for the space on screen (Personal, or one group).
    func didSelectAccount(_ walletUuid: String?, animated: Bool) {
        selectAccount(walletUuid, animated: animated)
        UserDefaults.standard.set(activeAccount, forKey: savedAccountKey)
    }

    private var savedAccountKey: String {
        "dashboardAccount.\(UIDUserDefaultsManager.shared.currentUserUID ?? "local").\(ActiveSpace.shared.groupId ?? "personal")"
    }

    /// Nil, a wallet, or "All wallets". A wallet that is gone falls back to the main account.
    private var savedAccount: String? { UserDefaults.standard.string(forKey: savedAccountKey) }

    // MARK: - Accounts (main balance / wallet currencies)


    private var selectedMonthAnchor: Int {
        let i = syncedViewModel.selectedIndex
        guard syncedViewModel.monthData.indices.contains(i) else { return Date().monthAnchor }
        return syncedViewModel.monthData[i].date.monthAnchor
    }

    /// Switches the dashboard in place: the header, month selector and tab bar stay; only the card
    /// and the list change (a cross-fade), with a selection haptic.
    /// `walletUuid`: nil = the main balance; `AllWallets.accountId` = every account added up. An
    /// unknown or archived wallet falls back to the main one, and so does "all" with no wallet left. A
    /// person's own view (`WalletView.id`) that is gone falls back to "All wallets".
    func selectAccount(_ walletUuid: String?, animated: Bool) {
        // Someone who sees only a part of a group has no accounts to pick from.
        let wallets = walletUuid == nil || familySpace != nil ? [] : WalletService.shared.wallets()
        let account: String?
        if let walletUuid, BudgetKey.viewUuid(walletUuid) != nil {
            account = wallets.isEmpty ? nil : WalletService.shared.view(id: walletUuid)?.id ?? AllWallets.accountId
        } else if walletUuid == AllWallets.accountId {
            account = wallets.isEmpty ? nil : walletUuid
        } else {
            account = wallets.first { $0.uuid == walletUuid }?.uuid
        }
        activeAccount = account
        contentView.refreshAccountSwitcher(selected: account)
        guard let account else {
            contentView.showAccountView(nil, animated: animated)
            walletAccountView = nil
            return
        }
        if let view = walletAccountView {
            view.setWallet(account)
            view.month = selectedMonthAnchor
            if animated { view.crossFade() }
        } else {
            let view = WalletAccountView(walletUuid: account, month: selectedMonthAnchor)
            view.host = self
            // The wallet page swipes between months like the main carousel.
            view.canChangeMonth = { [weak self] delta in
                guard let self else { return false }
                return self.syncedViewModel.monthData.indices.contains(self.syncedViewModel.selectedIndex + delta)
            }
            view.changeMonth = { [weak self] delta in
                guard let self else { return }
                self.syncedViewModel.selectMonth(at: self.syncedViewModel.selectedIndex + delta)
            }
            walletAccountView = view
            contentView.showAccountView(view, animated: animated)
        }
        walletAccountView?.matchCardHeight(currentCell?.monthCard.bounds.height ?? 0)
    }

    func didTapAddTransaction() {
        if let walletView = walletAccountView, walletView.isAll {
            // "All wallets" and a person's own view hold nothing of their own: pick where it goes first.
            if walletView.isShowingBudget { walletView.splitPlan(nil) }
            else {
                guard GroupLockedAction.ensure(.create(.transactions), from: self) else { return }
                AccountChoice.showAccounts("allWallets.choose.add".localized, in: walletView.ownView, from: self) { [weak self] id in
                    if let id { self?.flowDelegate?.openAddWalletTransaction(walletUuid: id) }
                    else { self?.flowDelegate?.openAddTransactionModal() }
                }
            }
            return
        }
        if let activeAccount {
            // Like the main card: on the budget side the + adds an allocation, in the wallet's currency.
            if let walletView = walletAccountView, walletView.isShowingBudget {
                let month = walletView.month
                WalletNavigator.choosePlan(of: activeAccount, month: month, from: self) { [weak self] plan in
                    self?.flowDelegate?.openAddWalletAllocationModal(forMonth: month, currency: plan)
                }
            } else {
                flowDelegate?.openAddWalletTransaction(walletUuid: activeAccount)
            }
            return
        }
        // If budget view is showing, open add allocation modal instead. A limited person adds no allocations.
        if familySpace == nil, let currentCell = currentCell, currentCell.isShowingBudgetView {
            guard GroupLockedAction.ensure(.create(.budgets), from: self) else { return }
            let monthAnchor = syncedViewModel.monthData[syncedViewModel.selectedIndex].date.monthAnchor
            // Track that budget view is active before opening modal
            isGlobalBudgetViewActive = true
            self.flowDelegate?.openAddAllocationModal(forMonth: monthAnchor, preselectedCategory: nil)
        } else {
            // Family groups (layer 1): a member without "add transactions" gets the reason.
            guard GroupLockedAction.ensure(.create(.transactions), from: self) else { return }
            self.flowDelegate?.openAddTransactionModal()
        }
    }
    
    func didTapNotifications() {
        self.flowDelegate?.navigateToNotificationHistory()
    }

    func dashboardViewDidRequestRefresh(_ dashboardView: DashboardView) {
        // Refresh dashboard data and recalculate current day with animation
        refreshDashboardData()
        
        // Add a small delay to ensure data is refreshed before animating
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.recalculateCurrentDayForVisibleCell(animated: true)
        }
        
        // Check for update toast on pull-to-refresh
        checkForUpdateToastOnForeground()
        
        // The pull goes back up at once: the sync toast shows the sync, so the spinner and the gap
        // under the month bar never stay on screen (Arthur, 2026-12-14). Pull to refresh also syncs
        // (personal space and every group) when sync is on; the screen reloads when the run ends.
        dashboardView.endRefreshing()
        guard SyncController.shared.isEnabled else { return }
        SyncController.shared.syncNow { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshDashboardData() }
        }
    }
}

// MARK: - Setup reminder

private extension DashboardViewController {
    func refreshSetupReminder() {
        guard let guide = CoachMarkCenter.shared.setupReminder() else {
            return contentView.hideSetupReminder()
        }
        contentView.showSetupReminder(
            title: String(format: "coachMarks.reminder.title".localized, guide.titleKey.localized),
            onOpen: { [weak self] in
                self?.contentView.hideSetupReminder()
                CoachMarkCenter.shared.startReplay(guide)
            },
            onDismiss: { [weak self] in
                self?.contentView.hideSetupReminder()
                CoachMarkCenter.shared.dismissSetupReminder()
            })
    }
}

extension DashboardViewController: MonthSelectorDelegate {
    func didTapPrev() {
        syncedViewModel.moveToPreviousMonth()
        CoachMarkCenter.shared.post(.dashboardMonthChanged)
    }
    
    func didTapNext() {
        syncedViewModel.moveToNextMonth()
        CoachMarkCenter.shared.post(.dashboardMonthChanged)
    }
    
    func didSelectMonth(at index: Int) {
        syncedViewModel.selectMonth(at: index)
        CoachMarkCenter.shared.post(.dashboardMonthChanged)
    }
}

extension DashboardViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
    -> Int
    {
        return syncedViewModel.monthData.count
    }
    
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
    -> UICollectionViewCell
    {
        if collectionView == contentView.monthCarousel {
            let model = syncedViewModel.monthData[indexPath.item]
            
            guard
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: MonthCarouselCell.reuseID, for: indexPath) as? MonthCarouselCell
            else {
                fatalError("Could not dequeue cell")
            }
            
            cell.monthCard.delegate = self
            cell.searchDelegate = self
            cell.onAllocationTapped = { [weak self] allocation in
                self?.flowDelegate?.navigateToAllocationDetails(allocation: allocation)
            }
            cell.onUnallocatedSpendingTapped = { [weak self] unallocatedSpending in
                // Navigate to unallocated details screen where user can see transactions and create allocation
                self?.flowDelegate?.navigateToUnallocatedDetails(unallocatedSpending: unallocatedSpending)
            }
            cell.onMissingAllocationTapped = { [weak self] draft in
                self?.flowDelegate?.openAddAllocationModal(draft: draft)
            }
            cell.onBudgetsConfigTapped = { [weak self] monthAnchor in
                // Budget view is already active since config button is only visible in budget view
                let date = Date.fromMonthAnchor(monthAnchor)
                self?.flowDelegate?.navigateToBudgets(date: date)
            }
            cell.onBudgetHistoryTapped = { [weak self] monthAnchor in
                // The month card shows the main account, so the tab opens on the main currency.
                self?.flowDelegate?.openBudgetsTab(monthAnchor: monthAnchor)
            }
            cell.onDefineBudgetTapped = { [weak self] monthAnchor in
                let date = Date.fromMonthAnchor(monthAnchor)
                self?.flowDelegate?.navigateToBudgets(date: date)
            }
            cell.onBudgetViewStateChanged = { [weak self] _, isShowingBudget in
                guard let self = self else { return }
                self.isGlobalBudgetViewActive = isShowingBudget
                // Flip all visible cells to match the global state
                self.flipAllVisibleCellsToGlobalState()
            }
            cell.onManageTagsTapped = { [weak self] in
                self?.flowDelegate?.navigateToAllocationTags()
            }
            cell.onCreateTagTapped = { [weak self] in
                self?.flowDelegate?.presentCreateAllocationTag()
            }
            cell.onExplainProjectionTapped = {
                [weak self] projection, balanceDay, allocations, monthAnchor in
                guard let self else { return }
                self.flowDelegate?.presentProjectionExplainer(
                    projection: projection,
                    balanceDay: balanceDay,
                    allocations: allocations,
                    monthAnchor: monthAnchor,
                    // The same expression the cell's own `ledgerScope` is set from, so the history
                    // in the sheet is read from the ledger whose allocations it lists.
                    ledgerScope: .active)
            }

            cell.transactionTableView.dataSource = self
            cell.transactionTableView.delegate = self
            cell.transactionTableView.register(
                TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
            cell.transactionTableView.register(
                NativeAdTableCell.self, forCellReuseIdentifier: NativeAdTableCell.reuseID)
            
            let key = DateFormatter.keyFormatter.string(from: model.date)
            let txs = syncedViewModel.allTransactions.filter { tx in
                let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                let txKey = DateFormatter.keyFormatter.string(from: txDate)
                return txKey == key
            }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
            
            if indexPath.item == syncedViewModel.selectedIndex {
                currentCellTransactions = txs
                currentCell = cell
            }
            
            cell.tag = indexPath.item
            cell.transactions = txs
            cell.allMonthsSource = { [weak self] in self?.syncedViewModel.allTransactions ?? [] }

            // Set the month anchor for budget view operations
            let monthAnchor = model.date.monthAnchor
            cell.setMonthAnchor(monthAnchor)

            cell.monthCard.ledgerService = viewModel.transactionLedger
            // Same scope the card displays, so its budget view can't read a different ledger.
            cell.ledgerScope = .active
            // Read the balance live from the synced month data rather than handing over a
            // snapshot: this array is the only cumulative, scope-aware source of finalBalance,
            // and it is refreshed on paths that deliberately skip monthCard.refresh(with:).
            cell.monthDataProvider = { [weak self] anchor in
                guard let self, var month = self.syncedViewModel.monthData.first(where: { $0.date.monthAnchor == anchor }) else { return nil }
                // A limited person's allocations side says limits and use, never a projected balance.
                if self.familySpace != nil { (month.finalBalance, month.currentBalance) = (nil, nil) }
                return month
            }
            self.refreshCard(of: cell, with: model)

            cell.setFiltersWithoutApplying(globalFilters)
            cell.updateTransactions(txs)

            // Restore budget view state if global budget view is active
            if isGlobalBudgetViewActive {
                let (allocations, summary) = self.budgetFace(monthAnchor)
                cell.restoreBudgetViewState(allocations: allocations, summary: summary)
            }
            // A reused page was reset to the phone's transaction face; on a wide screen show both
            // cards again, for this month (no-op on a phone).
            cell.showWideFacesIfNeeded()

            return cell
        } else {
            guard
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: MonthCell.reuseID, for: indexPath) as? MonthCell
            else {
                fatalError("Could not dequeue month cell")
            }
            
            let monthName = syncedViewModel.monthData[indexPath.item].month
            cell.configure(title: monthName)
            return cell
        }
    }
}

extension DashboardViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if collectionView == contentView.monthSelectorView.collectionView {
            syncedViewModel.selectMonth(at: indexPath.item)
            CoachMarkCenter.shared.post(.dashboardMonthChanged)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard collectionView == contentView.monthCarousel,
              let monthCell = cell as? MonthCarouselCell else { return }

        // Ensure budget view state is synchronized before the cell is displayed
        let monthAnchor = syncedViewModel.monthData[indexPath.item].date.monthAnchor
        if isGlobalBudgetViewActive && !monthCell.isShowingBudgetView {
            let (allocations, summary) = self.budgetFace(monthAnchor)
            monthCell.restoreBudgetViewState(allocations: allocations, summary: summary)
        } else if !isGlobalBudgetViewActive && monthCell.isShowingBudgetView {
            monthCell.flipToTransactionView()
        }

        // Ensure filter state is synchronized with global filters
        // Always reapply filters when displaying a cell to ensure consistency
        // This handles cell reuse, async timing issues, and monthCard state resets
        if !globalFilters.isEmpty {
            monthCell.applyFilters(globalFilters)
        } else if !monthCell.currentFilters.isEmpty {
            // Global filters are empty but cell has filters - clear them
            monthCell.clearFilters()
        }

        // A search kept from before a reload that ran while this screen was away.
        DispatchQueue.main.async { [weak self] in self?.restoreKeptSearch() }

        // Recalculate scroll state after cell is displayed to fix any stale scroll locks
        if !isGlobalBudgetViewActive {
            DispatchQueue.main.async {
                monthCell.recalculateScrollState()
            }
        }
    }
}

extension DashboardViewController: UICollectionViewDelegateFlowLayout {
    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        if collectionView == contentView.monthCarousel {
            return CGSize(width: collectionView.bounds.width, height: collectionView.bounds.height)
        } else if collectionView == contentView.monthSelectorView.collectionView {
            
            let spacing =
            (collectionView.collectionViewLayout as? UICollectionViewFlowLayout)?
                .minimumInteritemSpacing ?? 0
            let totalSpacing = spacing * 4
            let availableWidth = collectionView.bounds.width - totalSpacing
            let cellWidth = availableWidth / 5
            
            return CGSize(width: cellWidth, height: collectionView.bounds.height)
        } else {
            return CGSize(width: collectionView.bounds.width, height: collectionView.bounds.height)
        }
    }
}

extension DashboardViewController: UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView == contentView.monthCarousel else { return }
        // Reset direction lock and store initial offset
        lockedScrollDirection = .none
        initialContentOffset = scrollView.contentOffset
        isUserScrollingCarousel = true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView == contentView.monthCarousel, isUserScrollingCarousel else { return }

        // Determine scroll direction if not yet locked
        if lockedScrollDirection == .none {
            let deltaX = abs(scrollView.contentOffset.x - initialContentOffset.x)
            let deltaY = abs(scrollView.contentOffset.y - initialContentOffset.y)

            // Only lock direction after a minimum movement threshold (5 points)
            let threshold: CGFloat = 5.0
            if deltaX > threshold || deltaY > threshold {
                if deltaX > deltaY {
                    lockedScrollDirection = .horizontal
                } else {
                    lockedScrollDirection = .vertical
                }
            }
        }

        // Enforce direction lock
        switch lockedScrollDirection {
        case .horizontal:
            // Lock to horizontal - prevent vertical movement
            if scrollView.contentOffset.y != initialContentOffset.y {
                scrollView.contentOffset.y = initialContentOffset.y
            }
        case .vertical:
            // Lock to vertical (for pull-to-refresh) - prevent horizontal movement
            if scrollView.contentOffset.x != initialContentOffset.x {
                scrollView.contentOffset.x = initialContentOffset.x
            }
        case .none:
            break
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView == contentView.monthCarousel else { return }
        if !decelerate {
            // Reset direction lock when scrolling ends without deceleration
            lockedScrollDirection = .none
            isUserScrollingCarousel = false
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // Only a finger paging the carousel sideways picks the month from where it stopped. A month picked
        // in the bar is already chosen when its scroll starts; a scroll sent during a pull-to-refresh
        // bounce can stop before it moved, and reading the month there undid the pick.
        let pagedByFinger = lockedScrollDirection == .horizontal
        let stoppedFromCode = carouselStoppedFromCode
        carouselStoppedFromCode = false
        // Reset direction lock when scrolling ends
        lockedScrollDirection = .none
        if scrollView == contentView.monthCarousel {
            isUserScrollingCarousel = false
            if !pagedByFinger {
                // The bounce itself never changes the month.
                guard stoppedFromCode else { return }
                // A scroll by code that stopped short is sent on to the chosen month.
                let pageWidth = scrollView.frame.width
                let page = Int(floor((scrollView.contentOffset.x - pageWidth / 2) / pageWidth) + 1)
                let chosen = syncedViewModel.selectedIndex
                if page != chosen, chosen < contentView.monthCarousel.numberOfItems(inSection: 0) {
                    contentView.monthCarousel.scrollToItem(
                        at: IndexPath(item: chosen, section: 0), at: .centeredHorizontally, animated: true)
                    return
                }
            }
        }
        if scrollView == contentView.monthCarousel {
            let pageWidth = scrollView.frame.width
            let page = Int(floor((scrollView.contentOffset.x - pageWidth / 2) / pageWidth) + 1)
            syncedViewModel.selectMonth(at: page, animated: true)
            CoachMarkCenter.shared.post(.dashboardMonthChanged)
            
            if let visibleCells = contentView.monthCarousel.visibleCells as? [MonthCarouselCell],
               let firstCell = visibleCells.first
            {
                currentCell = firstCell

                let index = firstCell.tag
                if index < syncedViewModel.monthData.count {
                    let model = syncedViewModel.monthData[index]
                    let key = DateFormatter.keyFormatter.string(from: model.date)
                    let txs = syncedViewModel.allTransactions.filter { tx in
                        let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                        let txKey = DateFormatter.keyFormatter.string(from: txDate)
                        return txKey == key
                    }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
                    currentCellTransactions = txs

                    // Ensure budget view state is synchronized after scroll ends
                    let monthAnchor = model.date.monthAnchor
                    if isGlobalBudgetViewActive && !firstCell.isShowingBudgetView {
                        let (allocations, summary) = self.budgetFace(monthAnchor)
                        firstCell.restoreBudgetViewState(allocations: allocations, summary: summary)
                    } else if !isGlobalBudgetViewActive && firstCell.isShowingBudgetView {
                        firstCell.flipToTransactionView()
                    }
                }
            }
            
            // Clean up any lingering shimmer when user scrolls to new month
            if !cardsWithActiveShimmer.isEmpty {
                hideShimmerOnAllCards()
            }

            // Only run emergency cleanup occasionally to avoid interference
            // Check if there are any visible shimmer views that shouldn't be there
            let hasOrphanedShimmer = contentView.monthCarousel.visibleCells.contains { cell in
                if let monthCell = cell as? MonthCarouselCell {
                    return monthCell.monthCard.viewWithTag(998) != nil
                }
                return false
            }

            if hasOrphanedShimmer {
                emergencyShimmerCleanup()
            }
        }
    }
    
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if scrollView == contentView.monthCarousel { carouselStoppedFromCode = true }
        scrollViewDidEndDecelerating(scrollView)
    }
}

extension DashboardViewController: SyncedCollectionsViewModelDelegate {
    /// Reads the month pages anew. A search on screen stays there, with its text and its place.
    private func reloadCarousel() {
        searchKeeper.reload(contentView.monthCarousel, selected: syncedViewModel.selectedIndex)
    }

    private func restoreKeptSearch() {
        searchKeeper.restore(contentView.monthCarousel, selected: syncedViewModel.selectedIndex)
    }

    func didUpdateSelectedIndex(_ index: Int, animated: Bool) {
        searchKeeper.monthChanged(contentView.monthCarousel, selected: index, month: selectedMonthAnchor)
        walletAccountView?.month = selectedMonthAnchor
        let ip = IndexPath(item: index, section: 0)
        // The scroll below is by code: no finger lock may hold it on the old month.
        lockedScrollDirection = .none
        isUserScrollingCarousel = false
        
        if index < syncedViewModel.monthData.count {
            let model = syncedViewModel.monthData[index]
            let key = DateFormatter.keyFormatter.string(from: model.date)
            let txs = syncedViewModel.allTransactions.filter { tx in
                let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                let txKey = DateFormatter.keyFormatter.string(from: txDate)
                return txKey == key
            }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
            currentCellTransactions = txs
        }
        
        contentView.monthCarousel.performBatchUpdates(nil) { _ in
            self.contentView.monthCarousel.scrollToItem(
                at: ip,
                at: .centeredHorizontally,
                animated: animated
            )
            self.contentView.monthSelectorView.scrollToMonth(
                at: index,
                animated: animated
            )

            // Hide shimmer after cells are configured
            if self.isLoadingInitialData {
                // Force layout to ensure cells are rendered
                self.contentView.monthCarousel.layoutIfNeeded()

                // Small delay to ensure cells finish configuring before hiding shimmer
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.contentView.hideShimmerViewsAndShowOriginals()
                    self.isLoadingInitialData = false
                }
            }
        }
    }
    
    func didUpdateMonthData(_ data: [MonthBudgetCardType]) {
        let currentSelectedIndex = syncedViewModel.selectedIndex

        // Verificar se os dados realmente mudaram antes de reconfigurar
        let currentMonths = contentView.monthSelectorView.months
        let newMonths = data.map { $0.month }
        let monthsChanged = currentMonths != newMonths

        if monthsChanged {
            contentView.monthSelectorView.configure(
                months: newMonths, selectedIndex: currentSelectedIndex)
        }

        DispatchQueue.main.async {
            self.reloadCarousel()

            // Read the month again: one picked in the bar since this reload began (a pull-to-refresh
            // runs while the bar is still usable) must not be put back to the old one.
            let currentSelectedIndex = self.syncedViewModel.selectedIndex

            // Handle month selection
            if currentSelectedIndex == 0 && data.isEmpty {
                let todayKey = DateFormatter.keyFormatter.string(from: Date())
                if let currentIndex = self.syncedViewModel.monthData.firstIndex(where: {
                    DateFormatter.keyFormatter.string(from: $0.date) == todayKey
                }) {
                    self.syncedViewModel.selectMonth(at: currentIndex, animated: !self.isLoadingInitialData)
                }
            } else if currentSelectedIndex > 0 {
                self.syncedViewModel.selectMonth(
                    at: currentSelectedIndex, animated: !self.isLoadingInitialData)
            }

            // Hide shimmer after cells are configured
            if self.isLoadingInitialData {
                // Force layout pass to ensure cells are rendered
                self.contentView.monthCarousel.layoutIfNeeded()

                // Small delay to ensure cells finish configuring before hiding shimmer
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.contentView.hideShimmerViewsAndShowOriginals()
                    self.isLoadingInitialData = false
                }
            }
        }
    }
    
    func didUpdateTransactions(_ transactions: [Transaction]) {
        DispatchQueue.main.async {
            // "All wallets" lists the main account's rows too.
            self.walletAccountView?.mainAccountChanged()
            self.reloadCarousel()
        }
        if currentCell != nil {
            let index = syncedViewModel.selectedIndex
            if index < syncedViewModel.monthData.count {
                let model = syncedViewModel.monthData[index]
                let key = DateFormatter.keyFormatter.string(from: model.date)
                let txs = syncedViewModel.allTransactions.filter { tx in
                    let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                    let txKey = DateFormatter.keyFormatter.string(from: txDate)
                    return txKey == key
                }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
                currentCellTransactions = txs
            }
        }
    }
}

extension DashboardViewController: MonthBudgetCardDelegate {
    func didTapConfigButton() {
        flowDelegate?.navigateToBudgets(date: nil)
    }
    
    func didTapDefineBudgetButton(budgetDate: Date) {
        flowDelegate?.navigateToBudgets(date: budgetDate)
    }
    
    func didRequestBalanceAdjustment() {
        let selectedIndex = syncedViewModel.selectedIndex
        guard selectedIndex < syncedViewModel.monthData.count else { return }
        let monthData = syncedViewModel.monthData[selectedIndex]
        let currentBalance = monthData.currentBalance ?? monthData.finalBalance ?? 0
        flowDelegate?.openAdjustBalanceModal(currentBalance: currentBalance)
    }

    func refreshAfterBalanceAdjustment() {
        viewModel.transactionLedger.invalidateCache()
        refreshAfterTransactionAdd()
    }
    
}

// MARK: - Transaction Table View Management
extension DashboardViewController: UITableViewDataSource, UITableViewDelegate {
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard
            let parentCell = tableView.superview(of: MonthCarouselCell.self),
            parentCell.tag < syncedViewModel.monthData.count
        else { return 0 }
        
        let parts = parentCell.listParts
        guard parts.indices.contains(section) else { return 0 }
        return parts[section].rows.count + (dashboardAdRow(in: parts, section: section) == nil ? 0 : 1)
    }

    /// One section for a month, one for each part of a search.
    func numberOfSections(in tableView: UITableView) -> Int {
        tableView.superview(of: MonthCarouselCell.self)?.listParts.count ?? 1
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        heading(tableView, section) == nil ? 0 : SearchHeading.height
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        heading(tableView, section).map(SearchHeading.view)
    }

    private func heading(_ tableView: UITableView, _ section: Int) -> String? {
        guard let parts = tableView.superview(of: MonthCarouselCell.self)?.listParts,
              parts.indices.contains(section) else { return nil }
        return parts[section].heading
    }

    /// Ads (1.7.0): the row the dashboard ad takes in this table, or nil (ads off, none loaded, or
    /// fewer than three transactions). Every row-to-transaction lookup goes through this.
    /// A search shows it in its first part only.
    private func dashboardAdRow(in parts: [(heading: String?, rows: [Transaction])], section: Int) -> Int? {
        guard section == 0, let first = parts.first else { return nil }
        return AdsPolicy.dashboardAdRow(
            transactionCount: first.rows.count,
            adLoaded: AdsManager.shared.ad(for: .dashboard) != nil)
    }

    /// The transaction a table row shows, or nil for the ad row.
    private func transaction(
        at indexPath: IndexPath, in parts: [(heading: String?, rows: [Transaction])]
    ) -> Transaction? {
        guard parts.indices.contains(indexPath.section) else { return nil }
        let txs = parts[indexPath.section].rows
        guard let index = AdsPolicy.transactionIndex(
            forRow: indexPath.row, adRow: dashboardAdRow(in: parts, section: indexPath.section)),
              index < txs.count
        else { return nil }
        return txs[index]
    }

    @objc private func adsDidChange() {
        // The SDK can become ready after this screen appeared: ask for the ad then.
        if AdsManager.shared.isReady, viewIfLoaded?.window != nil {
            AdsManager.shared.request(.dashboard, rootViewController: self)
        }
        let ad = AdsManager.shared.ad(for: .dashboard)
        guard ad !== shownDashboardAd else { return }
        shownDashboardAd = ad
        for case let cell as MonthCarouselCell in contentView.monthCarousel.visibleCells {
            cell.transactionTableView.reloadData()
        }
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard
            let parentCell = tableView.superview(of: MonthCarouselCell.self),
            parentCell.tag < syncedViewModel.monthData.count
        else {
            return tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath)
        }
        
        let parts = parentCell.listParts
        if indexPath.row == dashboardAdRow(in: parts, section: indexPath.section),
           let ad = AdsManager.shared.ad(for: .dashboard) {
            let adCell = tableView.dequeueReusableCell(
                withIdentifier: NativeAdTableCell.reuseID, for: indexPath) as! NativeAdTableCell
            adCell.configure(with: ad)
            return adCell
        }

        let cell =
        tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath)
        as! TransactionCell
        guard let tx = transaction(at: indexPath, in: parts) else { return cell }
        
        let configuration = cellConfiguration(tx)
        cell.configure(with: parts[indexPath.section].heading == nil ? configuration : configuration.inSearch)

        // Credit card statement rows are not directly deletable
        guard tx.isCreditCardStatement != true else {
            cell.onDelete = nil
            cell.selectionStyle = .none
            return cell
        }

        cell.onDelete = { [weak self] completion in
            self?.confirmDelete(tx, at: indexPath, completion: completion)
        }
        cell.selectionStyle = .none
        
        return cell
    }
    
    private func cellConfiguration(_ tx: Transaction) -> TransactionCellConfiguration {
        let txCount: Int? = {
            guard tx.isCreditCardStatement == true else { return nil }
            // Use the count embedded in the synthetic transaction (from secure store)
            // to avoid stale DB vs secure store mismatch
            return tx.totalInstallments ?? 0
        }()

        return TransactionCellConfiguration(
            category: tx.category,
            title: tx.title,
            date: tx.date,
            value: tx.amount,
            transactionType: tx.type,
            transactionMode: tx.mode,
            installmentNumber: tx.installmentNumber,
            totalInstallments: tx.totalInstallments,
            isCreditCardStatement: tx.isCreditCardStatement ?? false,
            statementTransactionCount: txCount,
            creditCardId: tx.creditCardId,
            // A primary-key lookup per visible cell. Only the cells on screen are configured, and the
            // column is indexed, so this is cheaper than threading a settled-id set through the
            // carousel's data plumbing — and it cannot go stale between a reload and a scroll.
            // The whole-purchase row (`MonthList`) is never dimmed: one paid-early installment is not the purchase.
            isSettledEarly: MonthList.showsSettledEarly(tx) {
                DBHelper.shared.settledByTransactionId(transactionId: $0) != nil
            },
            foreign: tx.foreign,
            showsFullDate: false,
            isSplit: tx.id.map { splitOriginals[$0] != nil } ?? false,
            addedByUid: tx.createdByUid
        )
    }

    /// Asks, then deletes a row of the main account. `completion(true)` keeps the row's delete look
    /// until the list is read again.
    private func confirmDelete(_ tx: Transaction, at indexPath: IndexPath, completion: @escaping (Bool) -> Void) {
        // Family groups: a refused delete says why, before any question.
        guard GroupLockedAction.ensure(.transactions, id: tx.id, delete: true, from: self) else {
            completion(false)
            return
        }

        let transactionType = self.viewModel.getTransactionType(id: tx.id!)
        
        if transactionType == .simple {
            // A split income asks what to do with its parts instead.
            if SplitDeleteAlert.askIfSplit(incomeId: tx.id, from: self, proceed: {
                self.showShimmerOnCurrentCard()
                switch self.viewModel.deleteTransaction(id: tx.id!) {
                case .success:
                    self.handleTransactionDeletionSuccess(at: indexPath, transactionId: tx.id!)
                    completion(true)
                case .failure:
                    self.hideShimmerOnAllCards()
                    completion(false)
                }
            }, cancel: { completion(false) }) {
                return
            }
            // Handle simple transactions with basic confirmation
            showConfirmation(
                title: "transaction.delete.title".localized,
                message: "delete.confirmation".localized,
                okTitle: "alert.delete".localized
            ) {
                // For simple transactions, only show shimmer on the current month card
                self.showShimmerOnCurrentCard()
                
                switch self.viewModel.deleteTransaction(id: tx.id!) {
                case .success:
                    self.handleTransactionDeletionSuccess(at: indexPath, transactionId: tx.id!)
                    completion(true)
                case .failure(let error):
                    logError("Failed to delete transaction: \(error)")
                    // Hide shimmer on error
                    self.hideShimmerOnAllCards()
                    completion(false)
                }
            } onCancel: {
                completion(false)
            }
        } else {
            // Handle complex transactions with user choice
            self.showTransactionDeletionOptions(
                transactionId: tx.id!,
                transactionType: transactionType,
                indexPath: indexPath,
                completion: completion
            )
        }
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return 67
    }
    
    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        // The ad handles its own taps.
        if let parentCell = tableView.superview(of: MonthCarouselCell.self),
           indexPath.row == dashboardAdRow(in: parentCell.listParts, section: indexPath.section) {
            return nil
        }
        return indexPath
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        
        guard let parentCell = tableView.superview(of: MonthCarouselCell.self),
              parentCell.tag < syncedViewModel.monthData.count
        else { return }
        
        guard let selectedTransaction = transaction(at: indexPath, in: parentCell.listParts) else { return }

        openRow(selectedTransaction)
    }

    private func openRow(_ selectedTransaction: Transaction) {
        // Credit card statement rows navigate to Statement Details
        if selectedTransaction.isCreditCardStatement == true,
           let cardId = selectedTransaction.creditCardId,
           let stmtId = selectedTransaction.statementId {
            let cardRepo = CreditCardRepository()
            let stmtRepo = StatementRepository()
            if let card = cardRepo.fetchCard(byId: cardId) {
                let statements = stmtRepo.fetchStatements(forCardId: cardId)
                if let statement = statements.first(where: { $0.id == stmtId }) {
                    flowDelegate?.navigateToStatementDetails(card: card, statement: statement)
                    return
                }
            }
        }

        flowDelegate?.navigateToTransactionDetails(transaction: storedTransaction(selectedTransaction))
    }
}

// MARK: - All wallets

/// The main account's side of "All wallets" (`AllWallets`): what this screen already has, and its screens.
extension DashboardViewController: AllWalletsHost {
    func allWalletsViewIsGone() { didSelectAccount(AllWallets.accountId, animated: false) }

    func allWalletsMainRows(month: Int?) -> [Transaction] {
        let key = month.map { DateFormatter.keyFormatter.string(from: Date.fromMonthAnchor($0)) }
        return syncedViewModel.allTransactions
            .filter { key == nil || DateFormatter.keyFormatter.string(from: $0.date) == key }
            .sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
            // A split income counts whole here: its parts are in the other accounts.
            .map { tx in tx.id.flatMap { splitOriginals[$0] } ?? tx }
    }

    func allWalletsMainCard(month: Int) -> MonthBudgetCardType? {
        syncedViewModel.monthData.first { $0.date.monthAnchor == month }
    }

    func allWalletsMainCell(_ transaction: Transaction) -> TransactionCellConfiguration { cellConfiguration(transaction) }

    func allWalletsOpenMain(_ transaction: Transaction) { openRow(transaction) }

    func allWalletsDeleteMain(_ transaction: Transaction, completion: @escaping (Bool) -> Void) {
        confirmDelete(transaction, at: IndexPath(row: 0, section: 0), completion: completion)
    }

    func allWalletsOpenMain(_ allocation: BudgetAllocation) {
        // The stored one: its details screen edits it.
        let stored = BudgetAllocationService().getAllocationsWithUsage(forMonth: allocation.monthDate, in: .active)
            .first { $0.category == allocation.category }
        flowDelegate?.navigateToAllocationDetails(allocation: stored ?? allocation)
    }

    func allWalletsOpenMain(_ spending: UnallocatedCategorySpending) {
        flowDelegate?.navigateToUnallocatedDetails(unallocatedSpending: spending)
    }

    func allWalletsAdjustMainBalance() { didRequestBalanceAdjustment() }
}

private struct DeletionPromptContent {
    let title: String
    let message: String
    let currentTitle: String
    let futureTitle: String
    let allTitle: String
}

// MARK: - Loading State Management
extension DashboardViewController {
    private func showDeletionLoadingOverlay() {
        // Reuse existing shimmer views from the dashboard for consistent UX
        guard let currentCell = currentCell else { return }
        
        // Create a subtle overlay to indicate deletion is in progress
        let overlay = UIView()
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.1)
        overlay.tag = 999  // Unique tag for removal
        overlay.translatesAutoresizingMaskIntoConstraints = false
        
        currentCell.transactionTableView.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: currentCell.transactionTableView.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: currentCell.transactionTableView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: currentCell.transactionTableView.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: currentCell.transactionTableView.bottomAnchor),
        ])
        
        // Disable table view interaction during deletion
        currentCell.transactionTableView.isUserInteractionEnabled = false
        
        // Add a subtle fade animation
        overlay.alpha = 0
        UIView.animate(withDuration: 0.3) {
            overlay.alpha = 1
        }
    }
    
    private func hideDeletionLoadingOverlay() {
        guard let currentCell = currentCell else { return }
        
        // Re-enable table view interaction
        currentCell.transactionTableView.isUserInteractionEnabled = true
        
        // Remove the overlay with animation
        if let overlay = currentCell.transactionTableView.viewWithTag(999) {
            UIView.animate(
                withDuration: 0.3,
                animations: {
                    overlay.alpha = 0
                }
            ) { _ in
                overlay.removeFromSuperview()
            }
        }
    }
    
    // MARK: - Shimmer Loading for Budget Cards
    
    private func showShimmerLoadingOnCard(_ card: MonthBudgetCard) {
        // Prevent multiple shimmer views
        if card.viewWithTag(998) != nil {
            return
        }
        
        // Create a shimmer overlay that matches the card design
        let shimmerView = ShimmerView()
        shimmerView.style = ShimmerViewStyle(
            baseColor: Colors.gray700.withAlphaComponent(0.3),
            highlightColor: Colors.gray400.withAlphaComponent(0.6),
            duration: 1.0,
            interval: 0.3,
            effectSpan: .points(120),
            effectAngle: 0 * CGFloat.pi
        )
        
        shimmerView.layer.cornerRadius = CornerRadius.extraLarge
        shimmerView.clipsToBounds = true
        shimmerView.tag = 998  // Unique tag for removal
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        
        card.addSubview(shimmerView)
        NSLayoutConstraint.activate([
            shimmerView.topAnchor.constraint(equalTo: card.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        
        shimmerView.startAnimating()
        
        // Fade in the shimmer
        shimmerView.alpha = 0
        UIView.animate(withDuration: 0.2) {
            shimmerView.alpha = 1
        }
    }
    
    private func hideShimmerLoadingOnCard(_ card: MonthBudgetCard) {
        guard let shimmerView = card.viewWithTag(998) as? ShimmerView else {
            return
        }

        // Ensure we're on the main queue
        DispatchQueue.main.async {
            UIView.animate(
                withDuration: 0.3,
                animations: {
                    shimmerView.alpha = 0
                }
            ) { _ in
                shimmerView.stopAnimating()
                shimmerView.removeFromSuperview()
            }
        }
    }

    private func showShimmerLoadingOnTable(_ tableView: UITableView) {
        if tableView.viewWithTag(997) != nil {
            return
        }

        let shimmerView = ShimmerView()
        shimmerView.style = ShimmerViewStyle(
            baseColor: Colors.gray100.withAlphaComponent(0.4),
            highlightColor: UIColor.white.withAlphaComponent(0.6),
            duration: 1.0,
            interval: 0.3,
            effectSpan: .points(120),
            effectAngle: 0 * CGFloat.pi
        )

        shimmerView.layer.cornerRadius = CornerRadius.extraLarge
        shimmerView.clipsToBounds = true
        shimmerView.tag = 997
        shimmerView.translatesAutoresizingMaskIntoConstraints = false

        tableView.addSubview(shimmerView)
        NSLayoutConstraint.activate([
            shimmerView.topAnchor.constraint(equalTo: tableView.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: tableView.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: tableView.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: tableView.bottomAnchor),
        ])

        shimmerView.startAnimating()

        shimmerView.alpha = 0
        UIView.animate(withDuration: 0.2) {
            shimmerView.alpha = 1
        }
    }

    private func hideShimmerLoadingOnTable(_ tableView: UITableView) {
        guard let shimmerView = tableView.viewWithTag(997) as? ShimmerView else {
            return
        }

        DispatchQueue.main.async {
            UIView.animate(
                withDuration: 0.3,
                animations: {
                    shimmerView.alpha = 0
                }
            ) { _ in
                shimmerView.stopAnimating()
                shimmerView.removeFromSuperview()
            }
        }
    }

    // MARK: - Multi-Card Shimmer Management
    
    private func showShimmerOnCurrentCard() {
        guard let currentCell = currentCell else { return }
        
        // Get the current month index
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems
        if let currentIndexPath = visibleIndexPaths.first {
            showShimmerLoadingOnCard(currentCell.monthCard)
            cardsWithActiveShimmer.insert(currentIndexPath.item)
        }
        
        // Safety mechanism for single card
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.hideShimmerOnAllCards()
        }
    }

    private func showShimmerOnAllVisibleCards() {
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        for indexPath in visibleIndexPaths {
            if let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell {
                showShimmerLoadingOnCard(cell.monthCard)
                cardsWithActiveShimmer.insert(indexPath.item)
            }
        }

        // Safety mechanism: ensure shimmer doesn't get stuck for more than 3 seconds
        // This is only a fallback - normal operation should hide shimmer immediately after data updates
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.hideShimmerOnAllCards()
        }
    }
    
    private func hideShimmerOnAllVisibleCards() {
        let visibleIndexPaths = contentView.monthCarousel.indexPathsForVisibleItems

        for indexPath in visibleIndexPaths {
            // Only try to hide shimmer on cards that we know have shimmer
            if cardsWithActiveShimmer.contains(indexPath.item),
               let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell
            {
                hideShimmerLoadingOnCard(cell.monthCard)
                hideShimmerLoadingOnTable(cell.transactionTableView)
                cardsWithActiveShimmer.remove(indexPath.item)
            }
        }
    }
    
    private func hideShimmerOnAllCards() {
        // Hide shimmer on all cards that might have it, not just visible ones

        // First try visible cards
        hideShimmerOnAllVisibleCards()

        // For comprehensive cleanup, we need a different approach for non-visible cells
        // We'll schedule a cleanup that triggers when users scroll to affected months
        if !cardsWithActiveShimmer.isEmpty {
            // Force cleanup by trying to access cells that might exist
            for cardIndex in cardsWithActiveShimmer {
                let indexPath = IndexPath(item: cardIndex, section: 0)
                if let cell = contentView.monthCarousel.cellForItem(at: indexPath) as? MonthCarouselCell {
                    hideShimmerLoadingOnCard(cell.monthCard)
                    hideShimmerLoadingOnTable(cell.transactionTableView)
                }
            }
        }
        
        // Clear all tracking regardless
        cardsWithActiveShimmer.removeAll()
        
        // Add an additional safety mechanism: clean up any shimmer views that might be orphaned
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.emergencyShimmerCleanup()
        }
    }
    
    private func emergencyShimmerCleanup() {
        // Last resort cleanup - remove any shimmer views that might be stuck

        // Check all currently loaded cells for shimmer views
        for case let cell as MonthCarouselCell in contentView.monthCarousel.visibleCells {
            if let shimmerView = cell.monthCard.viewWithTag(998) {
                shimmerView.removeFromSuperview()
            }
            if let shimmerView = cell.transactionTableView.viewWithTag(997) {
                shimmerView.removeFromSuperview()
            }
        }
    }
}

extension DashboardViewController {
    func cleanupWithUserPrompt() {
        viewModel.cleanupRecurringTransactionsWithUserPrompt { [weak self] completion in
            let alertController = UIAlertController(
                title: "recurring.cleanup.title".localized,
                message: "recurring.cleanup.message".localized,
                preferredStyle: .alert
            )
            
            let cleanAllAction = UIAlertAction(
                title: "recurring.cleanup.all".localized,
                style: .destructive
            ) { _ in
                completion(.all)
                self?.loadData()
            }
            
            let cleanFutureAction = UIAlertAction(
                title: "recurring.cleanup.future".localized,
                style: .default
            ) { _ in
                completion(.futureOnly)
                self?.loadData()
            }
            
            let cancelAction = UIAlertAction(
                title: "alert.cancel".localized,
                style: .cancel
            )
            
            alertController.addAction(cleanAllAction)
            alertController.addAction(cleanFutureAction)
            alertController.addAction(cancelAction)
            
            self?.present(alertController, animated: true)
        }
    }
    
    private func showTransactionDeletionOptions(
        transactionId: Int,
        transactionType: TransactionComplexityType,
        indexPath: IndexPath,
        completion: @escaping (Bool) -> Void
    ) {
        let content = getDeletionPromptContent(for: transactionType)
        
        let alertController = UIAlertController(
            title: content.title,
            message: content.message,
            preferredStyle: .alert
        )
        
        let deleteCurrentAction = UIAlertAction(
            title: content.currentTitle,
            style: .default
        ) { [weak self] _ in
            self?.performComplexTransactionDeletion(
                transactionId: transactionId,
                cleanupOption: .currentSelection,
                indexPath: indexPath,
                completion: completion
            )
        }
        
        let deleteFutureAction = UIAlertAction(
            title: content.futureTitle,
            style: .default
        ) { [weak self] _ in
            self?.performComplexTransactionDeletion(
                transactionId: transactionId,
                cleanupOption: .futureOnly,
                indexPath: indexPath,
                completion: completion
            )
        }
        
        let deleteAllAction = UIAlertAction(
            title: content.allTitle,
            style: .destructive
        ) { [weak self] _ in
            self?.performComplexTransactionDeletion(
                transactionId: transactionId,
                cleanupOption: .all,
                indexPath: indexPath,
                completion: completion
            )
        }
        
        let cancelAction = UIAlertAction(
            title: "alert.cancel".localized,
            style: .cancel
        ) { _ in
            completion(false)
        }
        
        alertController.addAction(deleteCurrentAction)
        if let title = RepeatSeries.oneDayTitle(for: transactionId, deleting: true) {
            alertController.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.performComplexTransactionDeletion(
                    transactionId: transactionId, cleanupOption: .futureThisDay, indexPath: indexPath, completion: completion)
            })
        }
        alertController.addAction(deleteFutureAction)
        alertController.addAction(deleteAllAction)
        alertController.addAction(cancelAction)
        
        present(alertController, animated: true)
    }
    
    private func getDeletionPromptContent(for transactionType: TransactionComplexityType)
    -> DeletionPromptContent
    {
        switch transactionType {
        case .recurringParent, .recurringInstance:
            return DeletionPromptContent(
                title: "recurring.delete.title".localized,
                message: "recurring.delete.message".localized,
                currentTitle: "recurring.delete.current".localized,
                futureTitle: "recurring.delete.future".localized,
                allTitle: "recurring.delete.all".localized
            )
        case .installmentParent, .installmentInstance:
            return DeletionPromptContent(
                title: "installment.delete.title".localized,
                message: "installment.delete.message".localized,
                currentTitle: "installment.delete.current".localized,
                futureTitle: "installment.delete.remaining".localized,
                allTitle: "installment.delete.all".localized
            )
        case .simple:
            return DeletionPromptContent(
                title: "transaction.delete.title".localized,
                message: "delete.confirmation".localized,
                currentTitle: "alert.delete".localized,
                futureTitle: "alert.delete".localized,
                allTitle: "alert.delete".localized
            )
        }
    }
    
    private func performComplexTransactionDeletion(
        transactionId: Int,
        cleanupOption: RecurringCleanupOption,
        indexPath: IndexPath,
        completion: @escaping (Bool) -> Void
    ) {
        // Set deletion flag to prevent race conditions
        isDeletionInProgress = true
        
        // Show loading state for complex deletions that might affect multiple transactions
        showDeletionLoadingOverlay()
        
        // Complex transactions (recurring/installments) can affect multiple months
        showShimmerOnAllVisibleCards()
        
        viewModel.deleteComplexTransaction(
            transactionId: transactionId,
            cleanupOption: cleanupOption
        ) { [weak self] result in
            DispatchQueue.main.async {
                self?.hideDeletionLoadingOverlay()
                
                switch result {
                case .success:
                    self?.handleTransactionDeletionSuccess(at: indexPath, transactionId: transactionId)
                    completion(true)
                case .failure(let error):
                    logError("Error deleting complex transaction: \(error)")
                    // Hide shimmer on error
                    self?.hideShimmerOnAllCards()
                    // Reset deletion flag on error
                    self?.isDeletionInProgress = false
                    completion(false)
                }
            }
        }
    }
    
    private func handleTransactionDeletionSuccess(at indexPath: IndexPath, transactionId: Int) {
        // Ensure we're on main queue for UI updates
        DispatchQueue.main.async {
            guard self.currentCell != nil else {
                self.loadData()
                return
            }
            
            // Shimmer is already shown before deletion starts - no need to show again
            // For recurring transactions, multiple rows might be affected
            // Instead of trying to manually sync, reload the fresh data and update safely
            self.refreshAfterTransactionDeletion()
            
            // Hide shimmer after a brief moment to let users see the data has updated
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.hideShimmerOnAllCards()
                // Reset deletion flag after operation completes
                self.isDeletionInProgress = false
            }
        }
    }
    
    private func refreshAfterTransactionDeletion() {
        // Add a small delay to ensure all async deletion operations have completed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self = self else { return }
            
            // Load fresh data
            let monthData = self.loadMonthData()
            let transactions = self.viewModel.transactionRepo.fetchTransactions()
            
            // Update the view models
            self.syncedViewModel.setMonthData(monthData)
            self.syncedViewModel.setTransactions(self.mergeWithStatementTransactions(transactions))

            // Update current cell data safely first
            if let currentCell = self.currentCell {
                let currentIndex = self.contentView.monthCarousel.indexPathsForVisibleItems.first?.item ?? 0
                
                if currentIndex < self.syncedViewModel.monthData.count {
                    let monthData = self.syncedViewModel.monthData[currentIndex]
                    let key = DateFormatter.keyFormatter.string(from: monthData.date)
                    
                    let filteredTransactions = self.syncedViewModel.allTransactions.filter { tx in
                        let txDate = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
                        let txKey = DateFormatter.keyFormatter.string(from: txDate)
                        return txKey == key
                    }.sorted { $0.date != $1.date ? $0.date > $1.date : ($0.id ?? 0) > ($1.id ?? 0) }
                    
                    // Safely update the current cell with new transaction data (preserving day slider)
                    self.refreshCard(of: currentCell, with: monthData)
                    currentCell.updateTransactions(filteredTransactions)
                }
            }
            
            // Add a small delay before updating other cells to prevent conflicts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                // Force refresh visible cells with animation for any other visible cells
                self.refreshVisibleCellsWithAnimation()
            }
        }
    }
    
    // MARK: - Automatic Notification Scheduling

    private func checkAndScheduleNotificationsIfNeeded() {
        let status = viewModel.checkMonthlyNotificationsStatus()
        switch status {
        case .notConfigured, .outdated:
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.scheduleTransactionNotificationsViaManager()
            }
        case .configured:
            break
        }
    }

    private func scheduleTransactionNotificationsViaManager() {
        guard UserDefaultsManager.getUser()?.firebaseUID != nil else { return }
        let allTxs = viewModel.transactionRepo.fetchAllTransactions()
        TransactionNotificationManager.shared.scheduleAllTransactionNotifications(
            transactions: allTxs, clearExisting: false, limit: 50)
        NotificationDebugManager.shared.removeDuplicateNotifications()
    }
    
}

// MARK: - UpdateToastManagerDelegate
extension DashboardViewController: UpdateToastManagerDelegate {
    func updateToastManager(_ manager: UpdateToastManager, shouldShowToast: Bool) {
        if shouldShowToast {
            showUpdateToast()
        }
    }
    
    func updateToastManager(_ manager: UpdateToastManager, didDismissToast: Bool) {
        // Handle toast dismissal if needed
    }
}

// MARK: - UpdateToastViewDelegate
extension DashboardViewController: UpdateToastViewDelegate {
    func updateToastViewDidTapUpdate(_ toastView: UpdateToastView) {
        updateToastManager.openAppStore()
        hideUpdateToast()
    }
    
    func updateToastViewDidTapDismiss(_ toastView: UpdateToastView) {
        updateToastManager.markToastAsDismissed()
        hideUpdateToast()
    }
}


// MARK: - MonthCarouselCellDelegate
extension DashboardViewController: MonthCarouselCellDelegate {
    func monthCarouselCell(_ cell: MonthCarouselCell, didChangeSearchText text: String) {
        // The results are of every month, so a swipe may not change the month under them. On a phone
        // the open search holds the pages already.
        let holdsPages = !text.isEmpty || (cell.foldsCardOnScroll && cell.isSearchOpen)
        contentView.monthCarousel.isScrollEnabled = !holdsPages
    }
    
    func monthCarouselCellDidTapFilter(_ cell: MonthCarouselCell) {
        // Store reference to the cell that opened the filter modal
        // This ensures filters are applied to the correct cell when the modal is dismissed
        currentCell = cell

        // Get the month date from the current month data
        let monthDate: Date
        let currentIndex = syncedViewModel.selectedIndex
        if currentIndex < syncedViewModel.monthData.count {
            monthDate = syncedViewModel.monthData[currentIndex].date
        } else {
            // Fallback to current date if we can't find the month
            monthDate = Date()
        }

        let filterModal = TransactionFilterModalViewController(
            currentFilters: TransactionFilters.toEdit(cellFilters: cell.currentFilters, global: globalFilters),
            monthDate: monthDate)
        filterModal.delegate = self
        present(filterModal, animated: false)
    }
}

// MARK: - Keyboard Handling
extension DashboardViewController {
    private func setupKeyboardObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardKeyboardWillShow(notification:)),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardKeyboardWillHide(notification:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }
    
    private func removeKeyboardObservers() {
        NotificationCenter.default.removeObserver(
            self,
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(
            self,
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }
    
    @objc private func dashboardKeyboardWillShow(notification: Notification) {
        guard let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let animationDuration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              let currentCell = currentCell,
              currentCell.searchInput.textField.isFirstResponder else {
            return
        }
        
        let keyboardHeight = keyboardFrame.height

        // On a short screen (the iPhone Duo's outer one) the open card pushes the search below the
        // keyboard's top. Folding the card brings the search up under the slim bar, in view.
        if currentCell.foldsCardOnScroll {
            currentCell.setCardCollapsed(true, animated: true)
        }

        // Scroll collection view to ensure cell is visible above keyboard
        if let indexPath = contentView.monthCarousel.indexPath(for: currentCell) {
            contentView.monthCarousel.scrollToItem(
                at: indexPath,
                at: .centeredVertically,
                animated: true
            )
        }
        
        // Wait a bit for the scroll animation, then adjust table
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // Convert table frame to view coordinates to see how much is covered by keyboard
            guard let tableFrame = currentCell.transactionTableView.superview?.convert(
                currentCell.transactionTableView.frame, to: self.view) else {
                return
            }
            
            let viewHeight = self.view.bounds.height
            let keyboardTopY = viewHeight - keyboardHeight
            let tableBottomY = tableFrame.maxY
            
            // Calculate how much of the table is below the keyboard
            if tableBottomY > keyboardTopY {
                let overlap = tableBottomY - keyboardTopY
                // Add padding to ensure content is visible above keyboard
                let inset = overlap + 40
                
                // Adjust table content inset to account for keyboard
                currentCell.adjustTableForKeyboard(keyboardHeight: inset, animationDuration: animationDuration)
                
                // Scroll to show first result if there are filtered transactions
                if !currentCell.filteredTransactions.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + animationDuration) {
                        currentCell.transactionTableView.scrollToRow(
                            at: IndexPath(row: 0, section: 0),
                            at: .top,
                            animated: true
                        )
                    }
                }
            } else {
                // Table might still need some inset for better scrolling
                currentCell.adjustTableForKeyboard(keyboardHeight: 20, animationDuration: animationDuration)
            }
        }
    }
    
    @objc private func dashboardKeyboardWillHide(notification: Notification) {
        guard let animationDuration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              let currentCell = currentCell else {
            return
        }
        
        currentCell.adjustTableForKeyboard(keyboardHeight: 0, animationDuration: animationDuration)
    }
}

// MARK: - TransactionFilterModalDelegate
extension DashboardViewController: TransactionFilterModalDelegate {
    func transactionFilterModal(_ modal: TransactionFilterModalViewController, didApplyFilters filters: TransactionFilters) {
        // Store global filters WITHOUT day range - day filters are date-specific
        // and don't make sense across different months
        globalFilters = filters.withoutDayFilter()

        // Apply full filters (including day range) to current cell only
        if let currentCell = findSelectedCell() {
            currentCell.applyFilters(filters)
        }

        // Apply global filters (without day range) to other visible cells
        applyGlobalFiltersToOtherCells()
    }

    func transactionFilterModalDidClear(_ modal: TransactionFilterModalViewController) {
        // Clear global filters
        globalFilters.clear()

        // Clear filters on all visible cells
        clearFiltersOnAllCells()
    }

    /// Applies global filters to all visible month carousel cells except the current one
    /// (current cell gets full filters including day range)
    private func applyGlobalFiltersToOtherCells() {
        guard let visibleCells = contentView.monthCarousel.visibleCells as? [MonthCarouselCell] else { return }
        let selectedIndex = syncedViewModel.selectedIndex
        for cell in visibleCells {
            if cell.tag != selectedIndex {
                cell.applyFilters(globalFilters)
            }
        }
    }

    /// Clears filters on all visible month carousel cells
    private func clearFiltersOnAllCells() {
        guard let visibleCells = contentView.monthCarousel.visibleCells as? [MonthCarouselCell] else { return }
        for cell in visibleCells {
            cell.clearFilters()
        }
    }

    /// Finds the currently selected month carousel cell
    private func findSelectedCell() -> MonthCarouselCell? {
        let visibleCells = contentView.monthCarousel.visibleCells as? [MonthCarouselCell]
        return visibleCells?.first(where: { $0.tag == syncedViewModel.selectedIndex })
    }
}

// MARK: - Foreign-currency income

extension DashboardViewController {
    /// "Rate updated: US$ 1 = R$ 5,77" — once, only when a refresh really moved live income.
    fileprivate func setupFxRateHint() {
        NotificationCenter.default.addObserver(
            forName: .fxRateUpdated, object: nil, queue: .main
        ) { [weak self] note in
            guard let message = note.userInfo?["message"] as? String else { return }
            self?.showFxRateHint(message)
        }
    }

    private func showFxRateHint(_ message: String) {
        guard viewIfLoaded?.window != nil else { return }
        let label = FxBadgeLabel()
        label.font = Fonts.textXS.font
        label.text = message
        label.textColor = Colors.textOnColor
        label.backgroundColor = Colors.inverseSurface.withAlphaComponent(0.92)
        label.layer.cornerRadius = CornerRadius.large
        label.insets = UIEdgeInsets(
            top: Metrics.spacing2, left: Metrics.spacing3, bottom: Metrics.spacing2, right: Metrics.spacing3)
        label.numberOfLines = 1
        label.alpha = 0
        label.accessibilityLabel = message
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing17 - Metrics.spacing4),
            label.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: Metrics.spacing4),
        ])
        UIAccessibility.post(notification: .announcement, argument: message)
        UIView.animate(withDuration: 0.25, animations: { label.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.25, delay: 3, options: [], animations: { label.alpha = 0 }) { _ in
                label.removeFromSuperview()
            }
        }
    }
}
