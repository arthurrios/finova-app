//
//  WalletBudgetHistory.swift
//  Finova
//
//  The budget history of one wallet currency (docs/plans/all-wallets-budget-tab-2.0.md §4.1). It
//  returns the same `BudgetHistory` / `BudgetForecast` models as the main ledger's
//  `BudgetHistoryService`, so the history screen shows it unchanged, in that currency.
//
//  Every figure comes from `WalletBudgets.swift`, which the wallet's budget card reads: a month's
//  budget is `budgetAmount`, its spending `usedTotal`, its categories `categoryLines`. Nothing here
//  computes a budget of its own. Only `expense` entries are spending, so a transfer between the main
//  account and a wallet is never counted in either budget (usd-wallet plan §5, Q3 = A).
//

import Foundation

final class WalletBudgetHistoryService: BudgetHistoryReading {

    let currency: String
    private let wallets: WalletService
    /// The wallet entries behind the rows `expenses` returned, by the row's id. The history screen
    /// lists `Transaction` rows; a tap on one opens the wallet entry it stands for.
    private(set) var entryUuids: [Int: String] = [:]

    init(currency: String, wallets: WalletService = .shared) {
        self.currency = currency
        self.wallets = wallets
    }

    // MARK: - Past months

    func history(in scope: LedgerScope, includeWholeMonth: Bool = true, asOf reference: Date = Date()) -> BudgetHistory {
        let current = reference.monthAnchor
        // Back to the first month that had a plan, as the main history does. Future rows are ignored.
        let firstPlanned = plannedMonths().filter { $0 <= current }.min()
        let count = min(
            max(BudgetHistory.minimumWindowMonths, firstPlanned.map { Self.months(from: $0, to: current) + 1 } ?? 0),
            BudgetHistory.maximumWindowMonths)
        let anchors = (0..<count).reversed().map { reference.monthAnchor(offsetByMonths: -$0) }

        var allocations: [BudgetAllocation] = []
        var spentByCategory: [String: [Int: Int]] = [:]
        var totals: [Int: BudgetHistory.MonthTotal] = [:]
        for anchor in anchors {
            for line in wallets.categoryLines(currency: currency, month: anchor) {
                let category = Self.category(line.categoryKey)
                if line.allocated > 0 {
                    allocations.append(BudgetAllocation(
                        monthDate: anchor, category: category, allocatedAmount: line.allocated,
                        usedAmount: line.used))
                }
                if line.used > 0 {
                    spentByCategory[category.key, default: [:]][anchor, default: 0] += line.used
                }
            }
            if includeWholeMonth {
                totals[anchor] = BudgetHistory.MonthTotal(
                    budget: wallets.budgetAmount(currency: currency, month: anchor),
                    used: wallets.usedTotal(currency: currency, month: anchor))
            }
        }
        return BudgetHistory(
            monthAnchors: anchors, currentAnchor: current, allocations: allocations,
            spentByCategory: spentByCategory, monthTotals: totals)
    }

    /// The currency's `expense` entries as read-only rows, so the screen's lists can show them. Each
    /// row has its own negative id, which never matches a main transaction.
    func expenses(in scope: LedgerScope) -> [Transaction] {
        var ids: [Int: String] = [:]
        let rows = wallets.entries(currency: currency)
            .filter { $0.kind == .expense }
            .enumerated()
            .map { index, entry -> Transaction in
                let id = -(index + 1)
                ids[id] = entry.uuid
                let category = Self.category(entry.category ?? TransactionCategory.miscellaneous.key)
                return Transaction(data: UITransactionData(
                    id: id, title: entry.title ?? category.displayName, amount: entry.amountMinor,
                    dateTimestamp: entry.date, budgetMonthDate: entry.monthAnchor,
                    isRecurring: nil, hasInstallments: nil, parentTransactionId: nil,
                    installmentNumber: nil, totalInstallments: nil, originalAmount: nil,
                    category: category, type: .expense))
            }
        entryUuids = ids
        return rows
    }

    /// The wallet entry a row from `expenses` stands for.
    func entryUuid(for transaction: Transaction) -> String? {
        transaction.id.flatMap { entryUuids[$0] }
    }

    // MARK: - Months ahead

    /// The next months, from the same figures the wallet's budget card shows for them. Wallets have no
    /// cards, so nothing is deferred and no statement falls due. The balance is every wallet of the
    /// currency at the month's last second, future-dated entries included.
    func forecast(in scope: LedgerScope, asOf reference: Date = Date()) -> BudgetForecast {
        let uuids = wallets.wallets(includeArchived: true).filter { $0.currency == currency }.map(\.uuid)
        let months = (1...BudgetForecast.monthsAhead).map { offset -> BudgetForecastMonth in
            let anchor = reference.monthAnchor(offsetByMonths: offset)
            let lines = wallets.categoryLines(currency: currency, month: anchor)
            let allocations = lines.filter { $0.allocated > 0 }.map {
                BudgetAllocation(
                    monthDate: anchor, category: Self.category($0.categoryKey), allocatedAmount: $0.allocated,
                    usedAmount: $0.used)
            }
            let outside = lines.filter { $0.allocated == 0 && $0.used > 0 }.map {
                UnallocatedCategorySpending(
                    category: Self.category($0.categoryKey), spentAmount: $0.used, monthDate: anchor)
            }
            let budget = wallets.budgetAmount(currency: currency, month: anchor) ?? 0
            let summary = UnallocatedBudgetSummary(
                monthDate: anchor, totalBudget: budget,
                totalAllocated: allocations.reduce(0) { $0 + $1.allocatedAmount },
                totalUsedInUnallocatedCategories: outside.reduce(0) { $0 + $1.spentAmount })
            let monthEnd = Date.fromMonthAnchor(reference.monthAnchor(offsetByMonths: offset + 1))
                .addingTimeInterval(-1)
            let closing = uuids.isEmpty
                ? nil : uuids.reduce(0) { $0 + wallets.balance(walletUuid: $1, asOf: monthEnd) }
            return BudgetForecastMonth(
                monthAnchor: anchor, allocations: allocations, summary: summary,
                unallocatedSpending: outside, closingBalance: closing, deferredCardSpending: 0,
                statementsDue: 0)
        }
        return BudgetForecast(months: months)
    }

    // MARK: - Helpers

    /// Months with a budget or an allocation set, and the month follows-income starts.
    private func plannedMonths() -> [Int] {
        let budgets = wallets.budgetRows(currency: currency).filter { $0.amount > 0 }.map(\.month)
        let allocations = wallets.db.queryRows("""
            SELECT DISTINCT month_date FROM CurrencyBudgetAllocations
             WHERE currency = ? AND allocated_amount > 0 AND is_deleted = 0 AND user_id IS ?;
            """, [currency, wallets.user]).compactMap { $0["month_date"] as? Int }
        let follows = wallets.followSettings(currency: currency)
        let start = follows.isEnabled && follows.startMonth > 0 ? [follows.startMonth] : []
        return budgets + allocations + start
    }

    static func category(_ key: String) -> TransactionCategory {
        TransactionCategory.allCases.first { $0.key == key } ?? .miscellaneous
    }

    private static func months(from start: Int, to end: Int) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar.dateComponents(
            [.month], from: Date.fromMonthAnchor(start), to: Date.fromMonthAnchor(end)
        ).month ?? 0
    }
}
