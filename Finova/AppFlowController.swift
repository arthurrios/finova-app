//
//  AppFlowController.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

class AppFlowController {
    // MARK: - Properties
    private var navigationController: UINavigationController?
    private let viewControllersFactory: ViewControllersFactoryProtocol
    // MARK: - init
    public init() {
        viewControllersFactory = ViewControllersFactory()
        setupAppRefreshObserver()
        CoachMarkCenter.shared.navigator = self
        // The signed-in account was deleted on another device (its cloud "deleted" marker): sync is
        // already off; sign out here too. This device's local data stays.
        NotificationCenter.default.addObserver(
            forName: .syncAccountDeletedElsewhere, object: nil, queue: .main
        ) { [weak self] note in
            guard let account = note.userInfo?["account"] as? String,
                  UIDUserDefaultsManager.shared.currentUserUID == account else { return }
            AuthenticationManager.shared.signOut()
            self?.logout()
        }
    }
    
    /// This process showed home (a signed-in screen) and did not go back to the login since. A new
    /// scene in the same process may then open home at once (`LaunchRoute`). Main thread only.
    private(set) static var homeShownInProcess = false

    // MARK: - startFlow
    func startFlow() -> UINavigationController? {
        makeRoot(decidesLaunch: true)
    }

    /// A new scene in a live process that already showed home: home at once, no splash, no login.
    /// The splash stays under it, still, as after a normal start.
    func resumeHomeFlow() -> UINavigationController? {
        let nav = makeRoot(decidesLaunch: false)
        navigateDirectlyToDashboard(animated: false)
        return nav
    }

    private func makeRoot(decidesLaunch: Bool) -> UINavigationController? {
        let viewController = viewControllersFactory.makeSplashViewController(flowDelegate: self)
        viewController.decidesLaunch = decidesLaunch
        let nav = AppNavigationController(rootViewController: viewController)
        nav.onSelectTab = { [weak self] index in self?.selectTab(index) }
        nav.onPlus = { [weak self] in self?.openAddTransactionModal() }
        navigationController = nav
        return navigationController
    }
    
    // MARK: - App Refresh on Foreground
    
    /// Sets up observer for app foreground refresh notifications
    private func setupAppRefreshObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidEnterForeground),
            name: .appDidEnterForeground,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleNavigateToTransactionDetails(_:)),
            name: .navigateToTransactionDetails,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenTransactionDetails(_:)),
            name: .openTransactionDetails,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleNavigateToStatementDetails(_:)),
            name: .navigateToStatementDetails,
            object: nil
        )
    }
    
    /// A split part's "Parte de …" link: the income's details, pushed on the current stack.
    @objc private func handleOpenTransactionDetails(_ notification: Notification) {
        guard let id = notification.userInfo?["transactionId"] as? Int,
              let transaction = TransactionRepository().fetchAllTransactions().first(where: { $0.id == id })
        else { return }
        let viewController = viewControllersFactory.makeTransactionDetailsViewController(
            flowDelegate: self, transaction: transaction)
        navigationController?.pushViewController(viewController, animated: true)
    }

    /// Handles navigation to transaction details from notification tap
    @objc private func handleNavigateToTransactionDetails(_ notification: Notification) {
        guard let transactionId = notification.userInfo?["transactionId"] as? Int else {
            logWarning("AppFlowController: No transactionId found in navigation notification")
            return
        }
        
        logDebug("AppFlowController: Navigating to transaction details for ID: \(transactionId)")
        
        // Find the transaction by ID
        let transactionRepo = TransactionRepository()
        let allTransactions = transactionRepo.fetchAllTransactions()
        
        guard let transaction = allTransactions.first(where: { $0.id == transactionId }) else {
            logWarning("AppFlowController: Could not find transaction with ID: \(transactionId)")
            return
        }
        
        // Navigate to transaction details
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            
            // Make sure we're on the dashboard first
            self.navigationController?.dismiss(animated: false)
            
            // Check if we need to navigate to dashboard first
            if !(self.navigationController?.topViewController is DashboardViewController) {
                // Pop to root and then push dashboard if needed
                self.navigationController?.popToRootViewController(animated: false)
                let dashboardViewController = self.viewControllersFactory.makeDashboardViewController(
                    flowDelegate: self)
                self.navigationController?.pushViewController(dashboardViewController, animated: false)
            }
            
            // Navigate to transaction details
            let viewController = self.viewControllersFactory.makeTransactionDetailsViewController(
                flowDelegate: self, transaction: transaction)
            self.navigationController?.pushViewController(viewController, animated: true)
        }
    }
    
    /// Handles navigation to statement details from notification tap
    @objc private func handleNavigateToStatementDetails(_ notification: Notification) {
        guard let statementId = notification.userInfo?["statementId"] as? Int,
              let cardId = notification.userInfo?["cardId"] as? Int else {
            logWarning("AppFlowController: Missing statementId or cardId in navigation notification")
            return
        }

        logDebug("AppFlowController: Navigating to statement details for ID: \(statementId)")

        let cardRepo = CreditCardRepository()
        let statementRepo = StatementRepository()

        guard let card = cardRepo.fetchCard(byId: cardId) else {
            logWarning("AppFlowController: Could not find card with ID: \(cardId)")
            return
        }

        let statements = statementRepo.fetchStatements(forCardId: cardId)
        guard let statement = statements.first(where: { $0.id == statementId }) else {
            logWarning("AppFlowController: Could not find statement with ID: \(statementId)")
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            self.navigationController?.dismiss(animated: false)

            if !(self.navigationController?.topViewController is DashboardViewController) {
                self.navigationController?.popToRootViewController(animated: false)
                let dashboardViewController = self.viewControllersFactory.makeDashboardViewController(
                    flowDelegate: self)
                self.navigationController?.pushViewController(dashboardViewController, animated: false)
            }

            self.navigateToStatementDetails(card: card, statement: statement)
        }
    }

    /// Handles app foreground refresh notification
    @objc private func handleAppDidEnterForeground() {
        logDebug("AppFlowController: Handling app foreground refresh")
        
        // Refresh the current visible view controller if it's the dashboard
        refreshCurrentViewControllerIfNeeded()
    }
    
    /// Refreshes the current view controller if it supports refresh
    private func refreshCurrentViewControllerIfNeeded() {
        guard let navigationController = navigationController else {
            logWarning("AppFlowController: No navigation controller available for refresh")
            return
        }
        
        // Check if the top view controller is the dashboard
        if let dashboardViewController = navigationController.topViewController
            as? DashboardViewController
        {
            logDebug("AppFlowController: Refreshing dashboard on foreground with animation")
            dashboardViewController.refreshOnForegroundWithAnimation()
        } else {
            logDebug("AppFlowController: Current view controller doesn't support refresh")
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

// MARK: - Common Navigation
extension AppFlowController: CommonFlowDelegate {
    func navigateToDashboard() {
        Self.homeShownInProcess = true
        SyncController.shared.sessionOpen = true
        SyncToastWindow.shared.onTap = { [weak self] in self?.openSyncFromToast() }
        navigationController?.dismiss(animated: false)
        let dashboardViewController = viewControllersFactory.makeDashboardViewController(
            flowDelegate: self)
        navigationController?.pushViewController(dashboardViewController, animated: true)
    }
}

// MARK: - Splash
extension AppFlowController: SplashFlowDelegate {
    func navigateToLogin() {
        Self.homeShownInProcess = false
        SyncController.shared.sessionOpen = false
        SyncToastWindow.shared.onTap = nil
        let viewController = viewControllersFactory.makeLoginViewController(flowDelegate: self)
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }
    
    func navigateDirectlyToDashboard() {
        navigateDirectlyToDashboard(animated: true)
    }

    private func navigateDirectlyToDashboard(animated: Bool) {
        Self.homeShownInProcess = true
        SyncController.shared.sessionOpen = true
        SyncToastWindow.shared.onTap = { [weak self] in self?.openSyncFromToast() }
        navigationController?.dismiss(animated: false)
        let viewController = viewControllersFactory.makeDashboardViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: animated)
    }
}

// MARK: - Login Flow
extension AppFlowController: LoginFlowDelegate {
    func navigateToRegister() {
        navigationController?.dismiss(animated: false)
        let viewController = viewControllersFactory.makeRegisterViewController(flowDelegate: self)
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }
}

// MARK: - Register Flow
extension AppFlowController: RegisterFlowDelegate {
    func navigateBackToLogin() {
        navigationController?.dismiss(animated: false)
        let viewController = viewControllersFactory.makeLoginViewController(flowDelegate: self)
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }
}

// MARK: - Dashboard Flow
extension AppFlowController: DashboardFlowDelegate, SettingsFlowDelegate, ProfileFlowDelegate, NotificationSettingsFlowDelegate, NotificationHistoryFlowDelegate {
    func navigateToAllocationDetails(allocation: BudgetAllocation) {
        let viewController = ViewControllersFactory.makeBudgetAllocationDetailsViewController(allocation: allocation)
        viewController.flowDelegate = self
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToUnallocatedDetails(unallocatedSpending: UnallocatedCategorySpending) {
        let viewController = ViewControllersFactory.makeBudgetAllocationDetailsViewController(
            unallocatedSpending: unallocatedSpending
        )
        viewController.flowDelegate = self
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToProfile() {
        navigationController?.dismiss(animated: false)
        let viewController = viewControllersFactory.makeProfileViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func dismissProfile() {
        navigationController?.popViewController(animated: true)
    }

    /// "Create group" from the space switcher: name and currency, `GroupCloudKitService.createGroup`,
    /// then the new group is the active space.
    func navigateToCreateGroup() {
        let viewController = viewControllersFactory.makeCreateGroupViewController { [weak self] _ in
            self?.navigationController?.dismiss(animated: true)
        }
        navigationController?.present(GroupsUI.sheet(viewController), animated: true)
    }

    /// The group screen (members, invite, permissions, notify, leave or delete), from the switcher.
    func navigateToGroupDetails(groupId: String) {
        guard let viewController = viewControllersFactory.makeGroupDetailsViewController(groupId: groupId) else { return }
        navigationController?.present(GroupsUI.sheet(viewController), animated: true)
    }

    /// Settings → Family groups.
    func navigateToFamilyGroups() {
        let viewController = viewControllersFactory.makeGroupsListViewController()
        navigationController?.present(GroupsUI.sheet(viewController), animated: true)
    }

    /// An invite was opened (iCloud share link): "Join Casa? Ana invited you" before anything is
    /// accepted. Over whatever is on screen.
    /// Waits while a screen is still closing (Google's sign-in sheet right after Continue):
    /// presenting on it then does nothing, and the Join screen never showed (2026-12-14).
    func presentGroupJoin(invite: GroupInvite, join: @escaping () throws -> Void, tries: Int = 0) {
        var top: UIViewController? = navigationController
        while let presented = top?.presentedViewController { top = presented }
        if let top, tries < 20, top.isBeingDismissed || top.isBeingPresented || top.transitionCoordinator != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.presentGroupJoin(invite: invite, join: join, tries: tries + 1)
            }
            return
        }
        let viewController = viewControllersFactory.makeGroupJoinViewController(invite: invite, join: join)
        top?.present(viewController, animated: true)
    }

    func navigateToSettings() {
        let viewController = viewControllersFactory.makeSettingsViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }
    
    func navigateToNotificationSettings() {
        let viewController = viewControllersFactory.makeNotificationSettingsViewController(
            flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }
    
    func dismissNotificationSettings() {
        navigationController?.popViewController(animated: true)
    }
    
    func navigateToNotificationHistory() {
        navigationController?.dismiss(animated: false)
        let viewController = viewControllersFactory.makeNotificationHistoryViewController(
            flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }
    
    func dismissNotificationHistory() {
        navigationController?.popViewController(animated: true)
    }
    
    func openAppStoreFromNotificationHistory() {
        // Pop back to dashboard first, then open App Store
        navigationController?.popViewController(animated: true)
        UpdateToastManager.shared.openAppStore()
    }
    
    func navigateToStatementDetailsFromNotificationHistory(statementId: Int) {
        let statementRepo = StatementRepository()
        let cardRepo = CreditCardRepository()

        // Look up the card from the statement's creditCardId
        // We need to search all cards' statements to find the one with this statementId
        guard let user = UserDefaultsManager.getUser(),
              let firebaseUID = user.firebaseUID else {
            logWarning("AppFlowController: Cannot navigate to statement - user not authenticated")
            return
        }

        let cards = cardRepo.fetchAllCards(userId: firebaseUID)
        var foundCard: CreditCard?
        var foundStatement: CreditCardStatement?

        for card in cards {
            guard let cardId = card.id else { continue }
            let statements = statementRepo.fetchStatements(forCardId: cardId)
            if let statement = statements.first(where: { $0.id == statementId }) {
                foundCard = card
                foundStatement = statement
                break
            }
        }

        guard let card = foundCard, let statement = foundStatement else {
            logWarning("AppFlowController: Could not find statement with ID: \(statementId)")
            return
        }

        navigationController?.popViewController(animated: false)
        navigateToStatementDetails(card: card, statement: statement)
    }

    func navigateToTransactionDetailsFromNotificationHistory(transactionId: Int) {
        // Find the transaction by ID
        let transactionRepo = TransactionRepository()
        let allTransactions = transactionRepo.fetchAllTransactions()
        
        guard let transaction = allTransactions.first(where: { $0.id == transactionId }) else {
            logWarning("AppFlowController: Could not find transaction with ID: \(transactionId)")
            return
        }
        
        // Pop notification history and navigate to transaction details
        navigationController?.popViewController(animated: false)
        let viewController = viewControllersFactory.makeTransactionDetailsViewController(
            flowDelegate: self, transaction: transaction)
        navigationController?.pushViewController(viewController, animated: true)
    }
    
    /// Bottom menu: 0 Início (the dashboard), 1 Orçamentos, 2 Carteiras (Balances), 3 Perfil. A tab
    /// screen sits right above the dashboard, so its back button and swipe go to Início.
    func selectTab(_ index: Int) {
        // Budgets and balances read the whole group, which is not on this phone.
        if index == 1 || index == 2, !ensureWholeGroup() { return }
        guard let nav = navigationController as? AppNavigationController else { return }
        nav.dismiss(animated: false)
        guard let dashboardIndex = nav.viewControllers.lastIndex(where: { $0 is DashboardViewController }) else {
            return
        }
        let base = Array(nav.viewControllers[...dashboardIndex])
        let target: UIViewController
        switch index {
        case 1:
            let budgets = BudgetsTabViewController()
            budgets.flowDelegate = self
            target = budgets
        case 2: target = BalancesViewController()
        case 3: target = viewControllersFactory.makeProfileViewController(flowDelegate: self)
        default:
            nav.setViewControllers(base, animated: false)
            return
        }
        nav.markTabRoot(target, index: index)
        nav.setViewControllers(base + [target], animated: false)
    }

    func openAddWalletTransaction(walletUuid: String) {
        let viewController = viewControllersFactory.makeAddTransactionModalViewController(
            flowDelegate: self)
        viewController.contentView.lockToWallet(walletUuid: walletUuid)
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }

    func openAddTransactionModal() {
        let viewController = viewControllersFactory.makeAddTransactionModalViewController(
            flowDelegate: self)
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }

    func openAdjustBalanceModal(currentBalance: Int) {
        let viewController = AdjustBalanceModalViewController(currentBalance: currentBalance)
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }

    func openAddAllocationModal(forMonth monthAnchor: Int, preselectedCategory: TransactionCategory?) {
        let viewController = AddAllocationModalViewController(
            monthAnchor: monthAnchor,
            preselectedCategory: preselectedCategory
        )
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }

    func openAddAllocationModal(draft: AllocationDraft) {
        let viewController = AddAllocationModalViewController(monthAnchor: draft.month, draft: draft)
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }

    func openAddWalletAllocationModal(forMonth monthAnchor: Int, currency: String) {
        let viewController = AddAllocationModalViewController(monthAnchor: monthAnchor, walletCurrency: currency)
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }

    /// Family groups: true unless this person sees only a part of the active group. Then says so.
    private func ensureWholeGroup() -> Bool {
        guard FamilySpace.isLimited() else { return true }
        let owner = FamilySpace.load()?.ownerName ?? ""
        let alert = UIAlertController(
            title: "family.space.part.title".localized,
            message: "family.space.part.message".localized(owner.isEmpty ? "groups.denied.theOwner".localized : owner),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        (navigationController?.topViewController ?? navigationController)?.present(alert, animated: true)
        return false
    }

    func navigateToBudgets(date: Date?) {
        guard ensureWholeGroup() else { return }
        navigationController?.dismiss(animated: false)
        let budgetsViewController = viewControllersFactory.makeBudgetsViewController(
            flowDelegate: self, date: date)
        navigationController?.pushViewController(budgetsViewController, animated: true)
    }
    
    func logout() {
        Self.homeShownInProcess = false
        SyncController.shared.sessionOpen = false
        SyncToastWindow.shared.onTap = nil
        CoachMarkCenter.shared.stop()
        navigationController?.dismiss(animated: false)
        
        let viewController = viewControllersFactory.makeLoginViewController(flowDelegate: self)
        
        let transition = CATransition()
        transition.duration = 0.3
        transition.type = .push
        transition.subtype = .fromLeft
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        
        navigationController?.setNavigationBarHidden(true, animated: false)
        navigationController?.view.backgroundColor = Colors.gray100
        UIApplication.shared.delegate?.window??.backgroundColor = Colors.gray100
        navigationController?.view.layer.add(transition, forKey: kCATransition)
        navigationController?.pushViewController(viewController, animated: false)
        viewController.contentView.containerView.alpha = 1
    }
    
    func navigateToCreditCards() {
        let viewController = viewControllersFactory.makeCreditCardsViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func dismissSettings() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToImportData() {
        let viewController = viewControllersFactory.makeImportHistoryViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToGuides() {
        let viewController = CoachMarkGuidesViewController()
        viewController.flowDelegate = self
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToCloudSyncSettings() {
        let viewController = viewControllersFactory.makeCloudSyncSettingsViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }

    /// A tap on the sync toast opens Settings → Sync (Arthur, 2026-12-11). Not when it is already
    /// open, and not over an open sheet: closing a sheet could lose what the user typed in it.
    private func openSyncFromToast() {
        guard let nav = navigationController, nav.presentedViewController == nil,
              !(nav.topViewController is CloudSyncSettingsViewController) else { return }
        navigateToCloudSyncSettings()
    }
}

// MARK: - Settings → Sync
extension AppFlowController: CloudSyncSettingsFlowDelegate {
    func dismissCloudSyncSettings() {
        navigationController?.popViewController(animated: true)
    }
}

// MARK: - Guides
extension AppFlowController: CoachMarkGuidesFlowDelegate, CoachMarkNavigating {
    func dismissGuides() {
        navigationController?.popViewController(animated: true)
    }

    var isDashboardOnTop: Bool {
        navigationController?.topViewController is DashboardViewController
            && navigationController?.presentedViewController == nil
    }

    private var guideDashboard: DashboardViewController? {
        navigationController?.viewControllers.compactMap { $0 as? DashboardViewController }.last
    }

    func prepareDashboardForGuide(showingAllWallets: Bool) {
        guard let dashboard = guideDashboard else { return }
        navigationController?.popToViewController(dashboard, animated: true)
        dashboard.prepareForGuide(showingAllWallets: showingAllWallets)
    }

    func guideDidEnd() { guideDashboard?.guideDidEnd() }
}

// MARK: - Budgets Flow
extension AppFlowController: BudgetsFlowDelegate {
    func navBackToDashboard() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToAllocationTags() {
        let viewController = viewControllersFactory.makeAllocationTagsViewController(flowDelegate: self)
        navigationController?.pushViewController(viewController, animated: true)
    }
}

// MARK: - Allocation Tags Flow
extension AppFlowController {
    /// Reached from the `+` chip at the end of the dashboard's tag strip. Uses the same prompt as the
    /// Tags list and lands in the same place - the edit screen - because a tag with no linked categories
    /// changes nothing on the card the user just tapped from.
    func presentCreateAllocationTag() {
        guard let presenter = navigationController?.topViewController else { return }
        AllocationTagCreationPrompt.present(from: presenter) { [weak self] tag in
            self?.navigateToAllocationTagEdit(tag: tag)
        }
    }

    func presentProjectionExplainer(
        projection: AllocationBalanceProjection,
        balanceDay: Int,
        allocations: [BudgetAllocation],
        monthAnchor: Int,
        ledgerScope: LedgerScope
    ) {
        guard let presenter = navigationController?.topViewController else { return }
        let viewController = ViewControllersFactory.makeProjectionExplainerViewController(
            projection: projection,
            balanceDay: balanceDay,
            allocations: allocations,
            monthAnchor: monthAnchor,
            ledgerScope: ledgerScope)
        // A sheet rather than a push: it explains what is on screen behind it, and dismissing it should
        // return the user to that card without a navigation animation.
        viewController.modalPresentationStyle = .pageSheet
        presenter.present(viewController, animated: true)
    }
}

extension AppFlowController: AllocationTagsFlowDelegate {
    func dismissAllocationTags() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToAllocationTagEdit(tag: AllocationTag) {
        let viewController = viewControllersFactory.makeAllocationTagEditViewController(
            flowDelegate: self, tag: tag)
        navigationController?.pushViewController(viewController, animated: true)
    }
}

extension AppFlowController: AllocationTagEditFlowDelegate {
    func dismissAllocationTagEdit() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToAllocationTagCategories(tag: AllocationTag) {
        let viewController = viewControllersFactory.makeAllocationTagCategoriesViewController(
            flowDelegate: self, tag: tag)
        navigationController?.pushViewController(viewController, animated: true)
    }
}

extension AppFlowController: AllocationTagCategoriesFlowDelegate {
    func dismissAllocationTagCategories() {
        navigationController?.popViewController(animated: true)
    }
}

// MARK: - Add Transaction Modal Flow
extension AppFlowController: AddTransactionModalFlowDelegate {
    func didAddTransaction() {
        CoachMarkCenter.shared.post(.transactionSaved)
        navigationController?.dismiss(animated: false)
        
        // Trigger immediate dashboard refresh
        DispatchQueue.main.async {
            if let dashboardViewController = self.navigationController?
                .viewControllers
                .compactMap({ $0 as? DashboardViewController })
                .last
            {
                dashboardViewController.refreshAfterTransactionAdd()
            }
        }
    }
    
    func didUpdateTransaction() {
        navigationController?.dismiss(animated: false)

        // Refresh both Dashboard and Transaction Details after updating a transaction
        DispatchQueue.main.async {
            // Refresh Dashboard
            if let dashboardViewController = self.navigationController?
                .viewControllers
                .compactMap({ $0 as? DashboardViewController })
                .last
            {
                dashboardViewController.refreshAfterTransactionAdd()
            }

            // Refresh Transaction Details if it's currently displayed
            if let transactionDetailsViewController = self.navigationController?
                .viewControllers
                .compactMap({ $0 as? TransactionDetailsViewController })
                .last
            {
                transactionDetailsViewController.refreshTransactionData()
            }
        }
    }
}

extension AppFlowController: TransactionDetailsFlowDelegate {
    func dismissTransactionDetails() {
        navigationController?.popViewController(animated: true)
    }
    
    func editTransaction(_ transaction: Transaction) {
        let viewController = viewControllersFactory.makeEditTransactionModalViewController(
            transaction: transaction,
            flowDelegate: self
        )
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: false) {
            viewController.animateShow()
        }
    }
    
    func didDeleteTransaction() {
        navigationController?.popViewController(animated: true)
        
        // Refresh Dashboard after deletion
        DispatchQueue.main.async {
            if let dashboardViewController = self.navigationController?
                .viewControllers
                .compactMap({ $0 as? DashboardViewController })
                .last
            {
                dashboardViewController.refreshAfterTransactionAdd()
            }
        }
    }
    
    func navigateToTransactionDetails(transaction: Transaction) {
        let viewController = viewControllersFactory.makeTransactionDetailsViewController(
            flowDelegate: self, transaction: transaction)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToStatementDetails(card: CreditCard, statement: CreditCardStatement) {
        // A limited person has only their own purchases: a bill made of them would be wrong.
        if FamilySpace.isLimited() {
            navigationController?.pushViewController(FamilyCardViewController(card: card), animated: true)
            return
        }
        let viewController = viewControllersFactory.makeStatementDetailsViewController(
            flowDelegate: self, statement: statement, card: card)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func payInstallmentsEarly(for transaction: Transaction) {
        let viewController = viewControllersFactory.makeEarlyPaymentViewController(
            flowDelegate: self, transaction: transaction)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func didCancelInstallmentPurchase(refundId: Int) {
        // Push the credit that was created so the user can see what was refunded and which
        // installments it covers. The installment they came from stays behind them in the stack.
        if let refund = TransactionRepository().fetchAllTransactions().first(where: {
            $0.id == refundId
        }) {
            navigationController?.pushViewController(
                viewControllersFactory.makeTransactionDetailsViewController(
                    flowDelegate: self, transaction: refund),
                animated: true)
        }

        DispatchQueue.main.async {
            self.navigationController?.viewControllers
                .compactMap { $0 as? DashboardViewController }
                .last?
                .refreshAfterTransactionAdd()
        }
    }
}

// MARK: - EarlyPaymentFlowDelegate

extension AppFlowController: EarlyPaymentFlowDelegate {
    func dismissEarlyPayment() {
        navigationController?.popViewController(animated: true)
    }

    func didCompleteEarlyPayment(paymentId: Int) {
        guard let navigationController = navigationController else { return }

        // Replace the selection screen with the debit that was just created, rather than pushing on
        // top of it: going "back" from the result should return to the transaction the user started
        // from, not to a selection list whose installments are now settled.
        var stack = navigationController.viewControllers
        if stack.last is EarlyPaymentViewController { stack.removeLast() }

        if let payment = TransactionRepository().fetchAllTransactions().first(where: {
            $0.id == paymentId
        }) {
            stack.append(
                viewControllersFactory.makeTransactionDetailsViewController(
                    flowDelegate: self, transaction: payment))
        }

        navigationController.setViewControllers(stack, animated: true)

        // The dashboard behind this stack is showing pre-payment balances.
        DispatchQueue.main.async {
            navigationController.viewControllers
                .compactMap { $0 as? DashboardViewController }
                .last?
                .refreshAfterTransactionAdd()
        }
    }
}

// MARK: - StatementPaymentFlowDelegate

extension AppFlowController: StatementPaymentFlowDelegate {
    func dismissStatementPayment() {
        navigationController?.popViewController(animated: true)
    }

    func didCompleteStatementPayment(paymentId: Int) {
        // Back to the invoice rather than on to the debit that was created — unlike an early payment,
        // the question the user is answering here is "did my statement go down?", and the statement
        // screen reloads itself in `viewWillAppear`. The debit is one tap away in the ledger.
        navigationController?.popViewController(animated: true)

        // The dashboard behind this stack is showing pre-payment balances.
        DispatchQueue.main.async {
            self.navigationController?.viewControllers
                .compactMap { $0 as? DashboardViewController }
                .last?
                .refreshAfterTransactionAdd()
        }
    }
}

// MARK: - Budget History

extension AppFlowController: BudgetHistoryFlowDelegate {
    func navigateToBudgetHistory(
        ledgerScope: LedgerScope, filter: BudgetHistoryFilter, monthAnchor: Int?
    ) {
        guard ensureWholeGroup() else { return }
        let contextName = "dashboard.context.personal".localized
        let viewController = ViewControllersFactory.makeBudgetHistoryViewController(
            ledgerScope: ledgerScope, filter: filter, monthAnchor: monthAnchor,
            contextName: contextName)
        viewController.flowDelegate = self
        navigationController?.pushViewController(viewController, animated: true)
    }

    func dismissBudgetHistory() {
        navigationController?.popViewController(animated: true)
    }
}

// MARK: - BudgetAllocationDetailsFlowDelegate

extension AppFlowController: BudgetAllocationDetailsFlowDelegate {
    func dismissAllocationDetails() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToBudgetHistory(category: TransactionCategory, monthAnchor: Int, ledgerScope: LedgerScope) {
        navigateToBudgetHistory(
            ledgerScope: ledgerScope, filter: .category(category), monthAnchor: monthAnchor)
    }

    func editAllocation(_ allocation: BudgetAllocation) {
        let viewController = AddAllocationModalViewController(
            monthAnchor: allocation.monthDate,
            allocationToEdit: allocation
        )
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }

    func didUpdateAllocation() {
        // Refresh the allocation details view if it's visible
        if let allocationDetailsVC = navigationController?.topViewController
            as? BudgetAllocationDetailsViewController {
            allocationDetailsVC.refreshAfterEdit()
        }

        // Also refresh the dashboard
        if let dashboardViewController = navigationController?
            .viewControllers
            .compactMap({ $0 as? DashboardViewController })
            .last
        {
            dashboardViewController.refreshAfterAllocationChange()
        }
    }

    func didDeleteAllocation() {
        navigationController?.popViewController(animated: true)

        // Refresh the dashboard after deletion
        DispatchQueue.main.async { [weak self] in
            if let dashboardViewController = self?.navigationController?
                .viewControllers
                .compactMap({ $0 as? DashboardViewController })
                .last
            {
                dashboardViewController.refreshAfterAllocationChange()
            }
        }
    }

    func createAllocation(forCategory category: TransactionCategory, monthAnchor: Int) {
        // Verify the category is still available for allocation in this month
        // (handles race conditions or if a recurring allocation now covers this month)
        let allocationService = BudgetAllocationService()
        let availableCategories = allocationService.getAvailableCategoriesForAllocation(monthAnchor: monthAnchor)

        guard availableCategories.contains(where: { $0.key == category.key }) else {
            // Category already has an allocation - show alert and go back to dashboard
            let alert = UIAlertController(
                title: "allocation.already.exists.title".localized,
                message: String(
                    format: "allocation.already.exists.message".localized,
                    category.displayName
                ),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
                // Pop back to dashboard and refresh
                self?.navigationController?.popViewController(animated: true)
                DispatchQueue.main.async {
                    if let dashboardViewController = self?.navigationController?
                        .viewControllers
                        .compactMap({ $0 as? DashboardViewController })
                        .last
                    {
                        dashboardViewController.refreshAfterAllocationChange()
                    }
                }
            })
            navigationController?.topViewController?.present(alert, animated: true)
            return
        }

        // Open the add allocation modal with the category pre-selected
        let viewController = AddAllocationModalViewController(
            monthAnchor: monthAnchor,
            preselectedCategory: category
        )
        viewController.flowDelegate = self
        viewController.modalPresentationStyle = .overCurrentContext
        viewController.modalTransitionStyle = .crossDissolve
        navigationController?.present(viewController, animated: true)
    }
}

// MARK: - Credit Cards Flow
extension AppFlowController: CreditCardsFlowDelegate {
    func dismissCreditCards() {
        navigationController?.popViewController(animated: true)
    }

    func navigateToAddCreditCard() {
        let viewController = viewControllersFactory.makeAddCreditCardViewController(flowDelegate: self, cardToEdit: nil)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func navigateToEditCreditCard(_ card: CreditCard) {
        let viewController = viewControllersFactory.makeAddCreditCardViewController(flowDelegate: self, cardToEdit: card)
        navigationController?.pushViewController(viewController, animated: true)
    }
}

// MARK: - Add Credit Card Flow
extension AppFlowController: AddCreditCardFlowDelegate {
    func dismissAddCreditCard() {
        navigationController?.popViewController(animated: true)
    }

    func didSaveCreditCard() {
        CoachMarkCenter.shared.post(.creditCardSaved)
        navigationController?.popViewController(animated: true)
    }
}

// MARK: - Statement Details Flow
extension AppFlowController: StatementDetailsFlowDelegate {
    func dismissStatementDetails() {
        navigationController?.popViewController(animated: true)
    }

    func payStatement(card: CreditCard, statement: CreditCardStatement) {
        let viewController = viewControllersFactory.makeStatementPaymentViewController(
            flowDelegate: self, statement: statement, card: card)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func didMarkStatementAsPaid() {
        // Pop back and refresh dashboard
        navigationController?.popViewController(animated: true)
        refreshDashboard()
    }

    func didDeleteTransactionInStatement() {
        // Refresh dashboard to reflect updated statement totals
        refreshDashboard()
    }

    private func refreshDashboard() {
        DispatchQueue.main.async {
            if let dashboardViewController = self.navigationController?
                .viewControllers
                .compactMap({ $0 as? DashboardViewController })
                .last
            {
                dashboardViewController.refreshAfterTransactionAdd()
            }
        }
    }
}

// MARK: - AdjustBalanceModalFlowDelegate

extension AppFlowController: AdjustBalanceModalFlowDelegate {
    func dismissAdjustBalanceModal() {
        navigationController?.dismiss(animated: true)
    }

    func didAdjustBalance() {
        navigationController?.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if let dashboardViewController = self.navigationController?
                    .viewControllers
                    .compactMap({ $0 as? DashboardViewController })
                    .last
                {
                    dashboardViewController.refreshAfterBalanceAdjustment()
                }
            }
        }
    }
}

// MARK: - AddAllocationModalFlowDelegate

extension AppFlowController: AddAllocationModalFlowDelegate {
    func dismissAllocationModal() {
        navigationController?.dismiss(animated: true)
    }

    func didSaveAllocation() {
        CoachMarkCenter.shared.post(.allocationSaved)
        navigationController?.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }

            // Check if we're on the unallocated details screen (creating new allocation)
            // In that case, pop back to dashboard since the unallocated category is now allocated
            if let allocationDetailsVC = self.navigationController?.topViewController
                as? BudgetAllocationDetailsViewController,
               allocationDetailsVC.isUnallocatedMode {
                // Pop back to dashboard after creating allocation
                // Use CATransaction to properly sequence the refresh after pop completes
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self] in
                    // Refresh dashboard after pop animation completes
                    DispatchQueue.main.async {
                        if let dashboardViewController = self?.navigationController?
                            .viewControllers
                            .compactMap({ $0 as? DashboardViewController })
                            .last
                        {
                            dashboardViewController.refreshAfterAllocationChange()
                        }
                    }
                }
                self.navigationController?.popViewController(animated: true)
                CATransaction.commit()
            } else {
                // Editing existing allocation or regular add from dashboard
                DispatchQueue.main.async {
                    // Refresh allocation details if it's visible (for edit case)
                    if let allocationDetailsVC = self.navigationController?.topViewController
                        as? BudgetAllocationDetailsViewController {
                        allocationDetailsVC.refreshAfterEdit()
                    }

                    // Also refresh the dashboard
                    if let dashboardViewController = self.navigationController?
                        .viewControllers
                        .compactMap({ $0 as? DashboardViewController })
                        .last
                    {
                        dashboardViewController.refreshAfterAllocationChange()
                    }
                }
            }
        }
    }
}

// MARK: - Import Flow

extension AppFlowController: ImportFlowDelegate {

    func navigateToAddCreditCardFromImport() {
        navigateToAddCreditCard()
    }

    func navigateToImportReview(file: LoadedFile, plan: ImportPlan) {
        let viewController = viewControllersFactory.makeImportReviewViewController(
            flowDelegate: self, file: file, plan: plan)
        viewController.queuePosition = importHistory?.importQueue.queuePosition
        navigationController?.pushViewController(viewController, animated: true)
    }

    /// The import history in the stack: it holds the files of a multi-file pick.
    private var importHistory: ImportHistoryViewController? {
        navigationController?.viewControllers.compactMap { $0 as? ImportHistoryViewController }.last
    }

    func navigateToImportMapping(file: LoadedFile, plan: ImportPlan) {
        let viewController = viewControllersFactory.makeImportMappingViewController(
            flowDelegate: self, file: file, plan: plan)
        navigationController?.pushViewController(viewController, animated: true)
    }

    /// Replaces the mapping screen rather than stacking on top of it: once the schema is confirmed,
    /// going "back" from the diff should return to the history, not to a form the user has already
    /// answered. Same idiom as `didCompleteEarlyPayment`.
    func didConfirmImportMapping(file: LoadedFile, plan: ImportPlan) {
        guard let navigationController else { return }
        var stack = navigationController.viewControllers
        if stack.last is ImportMappingViewController { stack.removeLast() }
        let review = viewControllersFactory.makeImportReviewViewController(
            flowDelegate: self, file: file, plan: plan)
        review.queuePosition = importHistory?.importQueue.queuePosition
        stack.append(review)
        navigationController.setViewControllers(stack, animated: true)
    }

    /// Opens the dashboard on the month of the newest added row, so the user sees what was added.
    /// When the dashboard has no card for that month (a statement older than its range), unwinds
    /// to the history instead, which will refresh and show the new batch.
    func didFinishImport(showingMonthOf month: Date?) {
        guard let navigationController else { return }
        // A multi-file pick: back to the history, which opens the next file. After the last one,
        // the dashboard opens on the newest row over all the files.
        var month = month
        if let queue = importHistory?.importQueue {
            queue.noteAdded(newest: month)
            month = queue.newestAddedDate
            if queue.hasQueuedFiles, let history = importHistory {
                navigationController.popToViewController(history, animated: true)
                return
            }
        }
        if let month, ImportReviewViewModel.dashboardShows(month),
           let dashboard = navigationController.viewControllers
            .compactMap({ $0 as? DashboardViewController }).last {
            navigationController.popToViewController(dashboard, animated: true)
            dashboard.refreshAfterTransactionAdd()
            dashboard.showMonth(of: month)
            return
        }
        if let history = navigationController.viewControllers
            .compactMap({ $0 as? ImportHistoryViewController }).last {
            navigationController.popToViewController(history, animated: true)
        } else {
            navigationController.popToRootViewController(animated: true)
        }

        // The ledger changed underneath whatever the user goes back to.
        if let dashboard = navigationController.viewControllers
            .compactMap({ $0 as? DashboardViewController }).last {
            dashboard.refreshAfterTransactionAdd()
        }
    }

    func dismissImport() {
        // The last file of a multi-file pick was discarded, but earlier files were added:
        // still open the dashboard on their newest month.
        if let queue = importHistory?.importQueue, !queue.hasQueuedFiles, queue.newestAddedDate != nil {
            didFinishImport(showingMonthOf: nil)
            return
        }
        navigationController?.popViewController(animated: true)
    }
}

extension AppFlowController: BudgetsTabFlowDelegate {
    func openMainBudgetSettings() {
        navigateToBudgets(date: nil)
    }

    func openWalletsTab() {
        selectTab(2)
    }

    func openBudgetsTab(monthAnchor: Int?) {
        guard !FamilySpace.isLimited() else { return selectTab(1) }
        selectTab(1)
        guard let tab = navigationController?.topViewController as? BudgetsTabViewController else { return }
        tab.loadViewIfNeeded()
        tab.show(.currency(WalletService.shared.mainCurrency), month: monthAnchor)
    }
}
