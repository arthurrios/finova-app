//
//  BudgetAllocationDetailsViewModel.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import Foundation
import UIKit

// MARK: - Allocation Delete Option

enum AllocationDeleteOption {
    case currentOnly   // Delete only this month's allocation
    case futureOnly    // Delete this month and all future allocations
    case all           // Delete all occurrences (past, present, future)
}

// MARK: - Details Mode

enum AllocationDetailsMode {
    case allocated(BudgetAllocation)
    case unallocated(UnallocatedCategorySpending)
}

/// What the details screen shows for a family member instead of the active ledger's own rows.
struct AllocationDetailsFace {
    enum Summary: Equatable {
        case group, ownLimit
        /// The ring and "About 60% used". No amount.
        case percent(Int)
        /// Only what this person spent.
        case spent

        var showsAmounts: Bool { self == .group || self == .ownLimit }
    }

    /// One person's limit inside the allocation, or the rest that everyone else shares (no face).
    struct Part {
        let name: String
        let face: GroupFace?
        let limit: Int
        let used: Int
        var left: Int { limit - used }
    }

    var summary = Summary.group
    var parts: [Part] = []
    /// Shows "Who sees this" under the parts.
    var managesAccess = false
    /// Edit and Delete at the bottom.
    var showsActions = true
    /// The category's months against their plans: only for someone who sees the plans.
    var showsHistory = true
    /// Nil: the ledger's own rows, as usual.
    var transactions: [Transaction]?
    var row: ((Transaction) -> TransactionCellConfiguration)?
}

final class BudgetAllocationDetailsViewModel {

    // MARK: - Properties

    private let transactionRepository: TransactionRepositoryProtocol
    private let allocationRepository: BudgetAllocationRepositoryProtocol
    private let allocationService: BudgetAllocationService
    private(set) var allocation: BudgetAllocation?
    private(set) var unallocatedSpending: UnallocatedCategorySpending?
    /// Set for a family member's screen.
    var face: AllocationDetailsFace?
    /// Family groups: reads `face` (and the amounts, for a limited person) again at every refresh.
    var faceSource: (() -> (amounts: BudgetAllocation?, face: AllocationDetailsFace)?)? {
        didSet { refreshFace() }
    }
    let mode: AllocationDetailsMode
    /// The ledger this detail screen belongs to. Defaults to the context the user was last in,
    /// which is the one they navigated from; callers that know better should pass it explicitly.
    let ledgerScope: LedgerScope

    /// Returns true if this is an unallocated category (no allocation set yet)
    var isUnallocatedMode: Bool {
        if case .unallocated = mode { return true }
        return false
    }

    /// Set when the screen shows a category of a wallet plan (`WalletPlans.swift`, read through
    /// `WalletTransactionRepository`): its allocations are there (`WalletAllocationPlan`), not in the
    /// main repository, and every amount is in `walletCurrency`.
    var walletPlan: String? { (transactionRepository as? WalletTransactionRepository)?.plan }
    var walletCurrency: String? { (transactionRepository as? WalletTransactionRepository)?.currency }

    // MARK: - Initialization

    /// Initializer for allocated mode (existing allocation)
    init(
        allocation: BudgetAllocation,
        transactionRepository: TransactionRepositoryProtocol = TransactionRepository(),
        allocationRepository: BudgetAllocationRepositoryProtocol = BudgetAllocationRepository(),
        allocationService: BudgetAllocationService = BudgetAllocationService(),
        ledgerScope: LedgerScope = .active
    ) {
        self.mode = .allocated(allocation)
        self.allocation = allocation
        self.unallocatedSpending = nil
        self.transactionRepository = transactionRepository
        self.allocationRepository = allocationRepository
        self.allocationService = allocationService
        self.ledgerScope = ledgerScope
    }

    /// Initializer for unallocated mode (category with spending but no allocation)
    init(
        unallocatedSpending: UnallocatedCategorySpending,
        transactionRepository: TransactionRepositoryProtocol = TransactionRepository(),
        allocationRepository: BudgetAllocationRepositoryProtocol = BudgetAllocationRepository(),
        allocationService: BudgetAllocationService = BudgetAllocationService(),
        ledgerScope: LedgerScope = .active
    ) {
        self.mode = .unallocated(unallocatedSpending)
        self.allocation = nil
        self.unallocatedSpending = unallocatedSpending
        self.transactionRepository = transactionRepository
        self.allocationRepository = allocationRepository
        self.allocationService = allocationService
        self.ledgerScope = ledgerScope
    }

    // MARK: - Computed Properties
    // Note: These properties use `self.allocation` when available to support refresh after edits.
    // The `mode` is only used for unallocated mode or as fallback.

    var category: TransactionCategory {
        if let allocation = allocation {
            return allocation.category
        }
        if case .unallocated(let spending) = mode {
            return spending.category
        }
        fatalError("Invalid state: no allocation or unallocated spending")
    }

    var monthDate: Int {
        if let allocation = allocation {
            return allocation.monthDate
        }
        if case .unallocated(let spending) = mode {
            return spending.monthDate
        }
        fatalError("Invalid state: no allocation or unallocated spending")
    }

    var allocatedAmount: Int {
        if let allocation = allocation {
            return allocation.allocatedAmount
        }
        return 0  // Unallocated mode - no allocation set
    }

    var usedAmount: Int {
        if let allocation = allocation {
            return allocation.usedAmount
        }
        if case .unallocated(let spending) = mode {
            return spending.spentAmount
        }
        return 0
    }

    var remainingAmount: Int {
        if let allocation = allocation {
            return allocation.remainingAmount
        }
        if case .unallocated(let spending) = mode {
            return -spending.spentAmount  // All spending is "over" since no budget
        }
        return 0
    }

    var usagePercentage: Int {
        if let allocation = allocation {
            return Int(allocation.usagePercentage)
        }
        return 100  // Unallocated: 100% over budget (or show as full)
    }

    var status: AllocationStatus {
        if let allocation = allocation {
            return allocation.status
        }
        return .overBudget  // Unallocated: always over since no budget set
    }

    /// Returns true if this allocation is part of a recurring series.
    ///
    /// Uses the same check as the edit sheet (`BudgetAllocationService.isPartOfRecurringSeries`), which
    /// also counts a BOUNDED series whose parent has already stopped recurring but still owns
    /// children. With the weaker local check the two screens disagreed: the first month of a bounded
    /// series offered the scope prompt on edit but not on delete, so deleting it silently removed one
    /// occurrence instead of asking.
    var isRecurring: Bool {
        guard let allocation = allocation else { return false }  // Unallocated mode
        if let currency = walletPlan {
            if allocation.repeatRule != nil { return true }
            return WalletService.shared.allocationPlan(currency: currency, categoryKey: allocation.category.key)
                .series(at: allocation.monthDate) != nil
        }
        if let dbId = allocation.dbId {
            return BudgetAllocationService().isPartOfRecurringSeries(allocationId: dbId)
        }
        return allocation.repeats
    }

    // MARK: - Formatted Strings

    var formattedAllocated: String {
        if isUnallocatedMode {
            return "allocation.unallocated.label".localized
        }
        return allocatedAmount.currencyString(in: walletCurrency)
    }

    var formattedUsed: String {
        usedAmount.currencyString(in: walletCurrency)
    }

    var formattedRemaining: String {
        let remaining = remainingAmount
        if remaining < 0 {
            return "-" + abs(remaining).currencyString(in: walletCurrency)
        }
        return remaining.currencyString(in: walletCurrency)
    }

    var formattedPercentage: String {
        "\(usagePercentage)%"
    }

    /// This category's last six months for the history preview, ending at the month on screen when it
    /// is in the window. Nil when the category had no plan anywhere in the window.
    func historyPreviewSeries(service: BudgetHistoryService = BudgetHistoryService()) -> BudgetHistorySeries? {
        // Budget history reads the main ledger only; a wallet currency has none yet.
        if walletCurrency != nil || face?.showsHistory == false { return nil }
        let history = service.history(in: ledgerScope, includeWholeMonth: false)
        guard let series = history.series(for: .category(category)) else { return nil }
        // A past month shows the six months up to it, so the month being read is the last bar.
        let end = series.months.firstIndex { $0.monthAnchor == monthDate } ?? (series.months.count - 1)
        let months = series.months.prefix(through: end).suffix(6)
        return BudgetHistorySeries(filter: series.filter, months: Array(months))
            .trimmingLeadingEmptyMonths()
    }

    var monthYearString: String {
        let date = Date(timeIntervalSince1970: TimeInterval(monthDate))
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }

    var overBudgetWarningMessage: String? {
        // For unallocated mode, show a different message
        if isUnallocatedMode {
            return "allocation.details.unallocated.warning".localized
        }
        if let face, !face.summary.showsAmounts { return nil }
        guard status == .overBudget else { return nil }
        let overAmount = abs(remainingAmount)
        return String(
            format: "allocation.details.summary.warning.over".localized,
            overAmount.currencyString(in: walletCurrency)
        )
    }

    /// Family groups: who added this allocation and who changed it. Nil in the personal space, and for a
    /// category with no allocation.
    func groupHistory(db: DBHelper = .shared) -> GroupRowHistory? {
        guard let allocation else { return nil }
        let me = UIDUserDefaultsManager.shared.currentUserUID
        if let currency = walletPlan {
            // The row that gives this month its amount: its own, else the repeating one that covers it
            // (`WalletAllocationPlan`).
            guard let groupId = ActiveSpace.shared.groupId, let uuid = db.queryRows("""
                SELECT uuid FROM CurrencyBudgetAllocations
                 WHERE shared_group_id = ? AND currency = ? AND category_key = ? AND is_deleted = 0
                   AND (month_date = ? OR (is_recurring = 1 AND month_date < ?))
                 ORDER BY (month_date = ? AND is_recurring = 0) DESC, month_date DESC, id DESC LIMIT 1;
                """, [groupId, currency, allocation.category.key, monthDate, monthDate, monthDate])
                .first?["uuid"] as? String else { return nil }
            return GroupRowHistoryReader.load(table: "currency_budget_allocations", localTable: "CurrencyBudgetAllocations",
                                              uuid: uuid, me: me, db: db)
        }
        guard let id = allocation.dbId,
              let uuid = db.queryRows("SELECT uuid FROM BudgetAllocations WHERE id = ?;", [id]).first?["uuid"] as? String
        else { return nil }
        return GroupRowHistoryReader.load(table: "budget_allocations", localTable: "BudgetAllocations", uuid: uuid,
                                          me: me, db: db)
    }

    // MARK: - Transactions

    func getFilteredTransactions() -> [Transaction] {
        if let rows = face?.transactions { return rows }
        // Installment/recurring parent templates are zero-amount group rows that
        // should never appear in the per-category list. Exclude them explicitly
        // (fetchTransactions also hides them, but we defend against any path that
        // reintroduces a parent — e.g. the installment edit flow).
        var transactions = transactionRepository.fetchTransactions()
        // The main account's category: a purchase on a wallet's card is in that wallet's.
        if let main = transactionRepository as? TransactionRepository { transactions = main.keepingMainAccount(transactions) }

        return transactions.filter { transaction in
            let isParentTemplate =
                transaction.parentTransactionId == nil &&
                (transaction.hasInstallments == true || transaction.isRecurring == true)
            if isParentTemplate { return false }

            return transaction.category == category &&
                transaction.type == .expense &&
                transaction.budgetMonthDate == monthDate
        }
        .excludingStatementPayments(transactionRepository.statementPaymentDebitIds())
        .sorted { $0.date > $1.date } // Most recent first
    }

    var transactionCount: Int {
        getFilteredTransactions().count
    }

    // MARK: - Transaction Deletion

    func getTransactionType(for transaction: Transaction) -> TransactionComplexityType {
        guard let transactionId = transaction.id else { return .simple }

        // Check if this is a recurring transaction instance
        if let parentId = transaction.parentTransactionId {
            // Special case: if parentTransactionId points to itself, treat it as a parent transaction
            if parentId == transactionId {
                // Continue to parent transaction checks below
            } else {
                let allTransactions = transactionRepository.fetchAllTransactions()
                let parentTransaction = allTransactions.first(where: { $0.id == parentId })

                if let parentTransaction {
                    return .instance(of: transaction, parent: parentTransaction)
                }
                return .installmentInstance
            }
        }

        // Check if this is a parent recurring transaction
        if transaction.isRecurring == true {
            return .recurringParent
        }

        // Special case: if mode is recurring but isRecurring is false (data corruption), treat as recurring parent
        if transaction.mode == .recurring && transaction.isRecurring != true {
            return .recurringParent
        }

        // Check if this is a parent installment transaction (only if not recurring)
        if transaction.hasInstallments == true && transaction.isRecurring != true {
            return .installmentParent
        }

        return .simple
    }

    func deleteTransaction(_ transaction: Transaction) -> Result<Void, Error> {
        guard let transactionId = transaction.id else {
            return .failure(
                NSError(
                    domain: "BudgetAllocationDetails", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid transaction ID"]))
        }

        do {
            try transactionRepository.deleteTransactionAndRelated(id: transactionId)
            refreshAllocation()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Async variants of the deletes above.
    ///
    /// Both are batch operations - "all occurrences" removes tens of rows, each with its own
    /// statement recalculation and CloudKit soft-delete - so running them inline blocked the main
    /// thread for the whole series.
    func deleteTransactionAsync(
        _ transaction: Transaction, completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.deleteTransaction(transaction)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func deleteTransactionWithOptionAsync(
        transactionId: Int,
        option: RecurringCleanupOption,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.deleteTransactionWithOption(
                transactionId: transactionId, option: option)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func deleteTransactionWithOption(
        transactionId: Int,
        option: RecurringCleanupOption
    ) -> Result<Void, Error> {
        do {
            let allTransactions = transactionRepository.fetchAllTransactions()
            guard let transaction = allTransactions.first(where: { $0.id == transactionId }) else {
                return .failure(TransactionError.transactionNotFound)
            }

            // Handle simple transactions directly
            if transaction.isRecurring != true && transaction.parentTransactionId == nil
                && transaction.hasInstallments != true
            {
                try transactionRepository.delete(id: transactionId)
                refreshAllocation()
                return .success(())
            }

            // For complex transactions, use the repository method that handles cleanup properly
            try transactionRepository.deleteTransactionWithOption(id: transactionId, option: option)
            refreshAllocation()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Allocation Actions

    func deleteAllocation() -> Result<Void, Error> {
        if let currency = walletPlan {
            return deleteWalletAllocation(currency: currency, option: .currentOnly)
        }
        guard let allocation = allocation, let dbId = allocation.dbId else {
            return .failure(BudgetAllocationError.allocationNotFound)
        }

        do {
            try allocationRepository.deleteAllocation(id: dbId)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func deleteWalletAllocation(currency: String, option: AllocationDeleteOption) -> Result<Void, Error> {
        let month = monthDate, key = category.key
        return Result {
            try WalletLedger.onMain {
                try WalletService.shared.deleteAllocation(
                    currency: currency, month: month, categoryKey: key, option: option)
            }
        }
    }

    func deleteRecurringAllocation(option: AllocationDeleteOption) -> Result<Void, Error> {
        if let currency = walletPlan { return deleteWalletAllocation(currency: currency, option: option) }
        guard let allocation = allocation, let dbId = allocation.dbId else {
            logError("BudgetAllocationDetailsVM: Cannot delete - allocation is nil or dbId is nil")
            return .failure(BudgetAllocationError.allocationNotFound)
        }

        logDebug("BudgetAllocationDetailsVM: Deleting allocation with dbId: \(dbId), option: \(option), isRecurring: \(allocation.isRecurring), parentId: \(String(describing: allocation.parentAllocationId))")

        do {
            // Re-attach orphaned occurrences before a SCOPED delete, or rows whose parent pointer is
            // broken survive it and reappear as strays. Not for `.currentOnly`, which is one row.
            if option != .currentOnly {
                RecurringSeriesLinker(allocationRepo: allocationRepository)
                    .repairAllocationSeries(around: allocation.parentAllocationId ?? dbId)
            }

            switch option {
            case .currentOnly:
                // Delete only this specific allocation
                logDebug("BudgetAllocationDetailsVM: Calling deleteAllocation for id: \(dbId)")
                try allocationRepository.deleteAllocation(id: dbId)
            case .futureOnly:
                // Delete this and all future recurring allocations
                logDebug("BudgetAllocationDetailsVM: Calling deleteRecurringAllocationAndFuture for id: \(dbId)")
                try allocationRepository.deleteRecurringAllocationAndFuture(id: dbId)
            case .all:
                // Delete all allocations in this recurring series (past, present, future)
                logDebug("BudgetAllocationDetailsVM: Calling deleteAllRecurringAllocations for id: \(dbId)")
                try allocationRepository.deleteAllRecurringAllocations(id: dbId)
            }
            logDebug("BudgetAllocationDetailsVM: Deletion successful for option: \(option)")
            return .success(())
        } catch {
            logError("BudgetAllocationDetailsVM: Deletion failed with error: \(error)")
            return .failure(error)
        }
    }

    /// Async variants of the two allocation deletes, mirroring `deleteTransactionAsync` above.
    ///
    /// These ran inline on the main thread and the view controller navigated away immediately —
    /// "delete all" can touch 37+ rows, each with a CloudKit soft-delete, so the screen popped while
    /// the writes were still landing and the dashboard behind it rendered the pre-delete state.
    func deleteAllocationAsync(completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.deleteAllocation()
            DispatchQueue.main.async { completion(result) }
        }
    }

    func deleteRecurringAllocationAsync(
        option: AllocationDeleteOption, completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.deleteRecurringAllocation(option: option)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func refreshFace() {
        guard let fresh = faceSource?() else { return }
        face = fresh.face
        if let amounts = fresh.amounts { allocation = amounts }
    }

    func refreshAllocation() {
        defer { refreshFace() }
        if let currency = walletPlan {
            refreshWalletAllocation(currency: currency)
            return
        }
        // For unallocated mode, recalculate the spent amount
        if case .unallocated(var spending) = mode {
            // Recalculate spent amount from transactions
            let transactions = getFilteredTransactions()
            let newSpentAmount = transactions.reduce(0) { $0 + $1.amount }
            // Note: We can't mutate the mode directly, but the transactions will be refetched
            // The spending amount is derived from transactions anyway
            return
        }

        // Reload allocation data from service (which calculates usage amounts)
        guard let allocation = allocation, let dbId = allocation.dbId else { return }

        // Use the service to get allocations with usage calculated
        let allocations = allocationService.getAllocationsWithUsage(
            forMonth: allocation.monthDate,
            in: ledgerScope
        )

        if let updatedAllocation = allocations.first(where: { $0.dbId == dbId }) {
            self.allocation = updatedAllocation
        }
    }

    /// A wallet plan: read again from that currency's allocations and usage.
    private func refreshWalletAllocation(currency: String) {
        guard allocation != nil else { return }
        let line = WalletService.shared.categoryLines(currency: currency, month: monthDate)
            .first { $0.categoryKey == category.key }
        let used = WalletService.shared.usage(currency: currency, month: monthDate)[category.key] ?? 0
        allocation = BudgetAllocation(
            monthDate: monthDate, category: category, allocatedAmount: line?.allocated ?? allocatedAmount,
            repeatRule: WalletService.shared.allocationRule(
                currency: currency, month: monthDate, categoryKey: category.key),
            usedAmount: line?.used ?? used)
    }
}
