//
//  CoachMarkDataProvider.swift
//  Finova
//

import Foundation

protocol CoachMarkDataProviding {
    func currentFacts() -> CoachMarkFacts
}

/// Reads through the repositories, so it sees the current user's rows and nothing else.
/// Read-only: this type and everything above it never write to the ledger.
struct CoachMarkDataProvider: CoachMarkDataProviding {
    func currentFacts() -> CoachMarkFacts {
        let thisMonth = Date().monthAnchor
        let budgets = BudgetRepository().fetchBudgets()
        let allocations = BudgetAllocationRepository().fetchAllAllocations()
        let transactionRepository = TransactionRepository()
        let transactions = transactionRepository.fetchAllTransactions()
        let uid = UserDefaultsManager.getUser()?.firebaseUID
            ?? UIDUserDefaultsManager.shared.currentUserUID

        return CoachMarkFacts(
            hasAnyBudget: !budgets.isEmpty,
            hasBudgetThisMonth: budgets.contains { $0.monthDate == thisMonth },
            hasAnyAllocation: !allocations.isEmpty,
            hasAllocationThisMonth: allocations.contains { $0.monthDate == thisMonth },
            hasRecurringTransaction: !transactionRepository.fetchRecurringTransactions().isEmpty,
            hasAnyTransaction: !transactionRepository.fetchAllTransactions().isEmpty,
            hasCreditCard: uid.map { !CreditCardRepository().fetchAllCards(userId: $0).isEmpty } ?? false,
            hasIncomeThisMonth: BudgetsViewModel.monthlyIncome(
                of: transactions.excludingEarlyPaidInstallments(), monthAnchor: thisMonth) > 0,
            hasOtherWallets: WalletService.shared.hasWallets,
            group: groupFact(),
            canCreateGroup: GroupOwnershipGate.canOwnGroup(),
            canAddInGroup: GroupWriteGate.allows(.create(.transactions))
        )
    }

    private func groupFact() -> CoachMarkGroupFact {
        if FamilySpace.isLimited() { return .limited }
        let hasGroup = SpaceSwitcherViewController.rows(account: ActiveSpace.shared.currentAccount)
            .contains { $0.space.groupId != nil }
        return hasGroup ? .member : .none
    }
}
