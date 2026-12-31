//
//  DashboardFlowDelegate.swift
//  FinanceApp
//
//  Created by Arthur Rios on 09/05/25.
//

import Foundation

protocol DashboardFlowDelegate: AnyObject {
    func logout()
    func navigateToBudgets(date: Date?)
    func openAddTransactionModal()
    func selectTab(_ index: Int)
    /// The + while a wallet account is shown: the add form for that currency.
    func openAddWalletTransaction(walletUuid: String)
    func openAddAllocationModal(forMonth monthAnchor: Int, preselectedCategory: TransactionCategory?)
    /// The allocation form filled in from a repeating transaction that has no allocation.
    func openAddAllocationModal(draft: AllocationDraft)
    /// The same allocation form for a wallet's budget, in that wallet's currency.
    func openAddWalletAllocationModal(forMonth monthAnchor: Int, currency: String)
    func navigateToProfile()
    func navigateToNotificationHistory()
    func navigateToTransactionDetails(transaction: Transaction)
    func navigateToAllocationDetails(allocation: BudgetAllocation)
    /// Past months of the budget and its allocations against their plans, opened on `filter` with
    /// `monthAnchor` selected.
    func navigateToBudgetHistory(ledgerScope: LedgerScope, filter: BudgetHistoryFilter, monthAnchor: Int?)
    /// The Budgets tab on the main currency's history, with this month selected.
    func openBudgetsTab(monthAnchor: Int?)
    func navigateToUnallocatedDetails(unallocatedSpending: UnallocatedCategorySpending)
    func navigateToStatementDetails(card: CreditCard, statement: CreditCardStatement)
    func openAdjustBalanceModal(currentBalance: Int)
    func navigateToAllocationTags()
    /// Creates a tag from the dashboard and goes straight to linking its categories - the same flow the
    /// Tags list uses, so the two entry points cannot drift apart.
    func presentCreateAllocationTag()
    /// Explains the allocations card's projected balance, itemised, plus what the ledger's closed
    /// months say about the assumption it makes. Takes the projection the card already computed rather
    /// than its inputs, so the sheet cannot disagree with the figure it is explaining.
    func presentProjectionExplainer(
        projection: AllocationBalanceProjection,
        balanceDay: Int,
        allocations: [BudgetAllocation],
        monthAnchor: Int,
        ledgerScope: LedgerScope)
    /// "Create group" in the space switcher (family groups).
    func navigateToCreateGroup()
    /// The info button of a group in the space switcher: the group screen.
    func navigateToGroupDetails(groupId: String)
}

extension DashboardFlowDelegate {
    func navigateToCreateGroup() {}
    func navigateToGroupDetails(groupId: String) {}
}
