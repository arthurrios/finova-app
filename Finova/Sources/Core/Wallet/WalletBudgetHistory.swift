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
    /// Wallets whose spending does not count ("All wallets" shows only some).
    private let leavingOut: Set<String>
    /// The wallet entries behind the rows `expenses` returned, by the row's id. The history screen
    /// lists `Transaction` rows; a tap on one opens the wallet entry it stands for.
    private(set) var entryUuids: [Int: String] = [:]

    /// `currency` is a plan key (`WalletPlans.swift`): a currency code, or one wallet's own plan.
    init(currency: String, wallets: WalletService = .shared, leavingOut: Set<String> = []) {
        self.currency = currency
        self.leavingOut = leavingOut
        self.wallets = wallets
    }

    /// A plan counts in a month when an open wallet shown follows it, as in `AllWallets`.
    private func isShown(_ month: Int) -> Bool {
        leavingOut.isEmpty || wallets.planWallets(currency, month: month)
            .contains { !leavingOut.contains($0.uuid) }
    }

    private func budget(_ month: Int) -> Int? {
        isShown(month) ? wallets.budgetAmount(currency: currency, month: month) : nil
    }

    private func lines(_ month: Int) -> [WalletService.CategoryLine] {
        isShown(month) ? wallets.categoryLines(currency: currency, month: month, leavingOut: leavingOut) : []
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
        let rescues = includeWholeMonth
            ? wallets.planEntries(currency, leavingOut: leavingOut)
                .filter { $0.kind == .income && $0.category == TransactionCategory.investments.key }
                .reduce(into: [Int: Int]()) { $0[$1.monthAnchor, default: 0] += $1.amountMinor }
            : [:]
        let available = rescues.isEmpty ? [:] : wallets.availableByMonth(currency: currency, leavingOut: leavingOut)
        for anchor in anchors {
            for line in lines(anchor) {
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
                let budget = self.budget(anchor)
                totals[anchor] = BudgetHistory.MonthTotal(
                    budget: budget,
                    used: wallets.usedTotal(currency: currency, month: anchor, leavingOut: leavingOut),
                    invested: spentByCategory[TransactionCategory.investments.key]?[anchor] ?? 0,
                    rescued: BudgetHistory.rescueInBudget(
                        budget: budget, income: available[anchor] ?? 0, rescued: rescues[anchor] ?? 0))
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
        let rows = wallets.planEntries(currency, leavingOut: leavingOut)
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

    /// The next months, from the same figures the wallet's budget card shows for them. The balance is every wallet of the
    /// currency at the month's last second, future-dated entries included.
    func forecast(in scope: LedgerScope, asOf reference: Date = Date()) -> BudgetForecast {
        let commitments = commitments(
            through: reference.monthAnchor(offsetByMonths: BudgetForecast.monthsAhead), asOf: reference)
        let months = (1...BudgetForecast.monthsAhead).map { offset -> BudgetForecastMonth in
            let anchor = reference.monthAnchor(offsetByMonths: offset)
            let lines = self.lines(anchor)
            let allocations = lines.filter { $0.allocated > 0 }.map {
                BudgetAllocation(
                    monthDate: anchor, category: Self.category($0.categoryKey), allocatedAmount: $0.allocated,
                    usedAmount: $0.used)
            }
            let outside = lines.filter { $0.allocated == 0 && $0.used > 0 }.map {
                UnallocatedCategorySpending(
                    category: Self.category($0.categoryKey), spentAmount: $0.used, monthDate: anchor)
            }
            let budget = self.budget(anchor) ?? 0
            let summary = UnallocatedBudgetSummary(
                monthDate: anchor, totalBudget: budget,
                totalAllocated: allocations.reduce(0) { $0 + $1.allocatedAmount },
                totalUsedInUnallocatedCategories: outside.reduce(0) { $0 + $1.spentAmount })
            return BudgetForecastMonth(
                monthAnchor: anchor, allocations: allocations, summary: summary,
                unallocatedSpending: outside, closingBalance: closingBalance(month: anchor),
                deferredCardSpending: commitments[anchor]?.outstandingCard ?? 0,
                statementsDue: wallets.cards.commitments(
                    of: Set(wallets.planWallets(currency, month: anchor, includeArchived: true).map(\.uuid))
                        .subtracting(leavingOut)).bills[anchor] ?? 0,
                reservedPlan: commitments[anchor]?.reservedPlan)
        }
        return BudgetForecast(months: months)
    }

    // MARK: - The card's projection

    /// The balance at the end of `month` of every wallet that follows the plan: a shared plan's
    /// projection starts from all the money it is for, not from one wallet's.
    func closingBalance(month: Int) -> Int? {
        let uuids = wallets.planWallets(currency, month: month, includeArchived: true).map(\.uuid)
            .filter { !leavingOut.contains($0) }
        guard !uuids.isEmpty else { return nil }
        let monthEnd = Date.fromMonthAnchor(BudgetsViewModel.monthAnchor(month, plusMonths: 1)).addingTimeInterval(-1)
        return uuids.reduce(0) { $0 + wallets.balance(walletUuid: $1, asOf: monthEnd) }
    }

    /// What the currency's plan takes off its balance, for every month from the current one through
    /// `last`: like the main account, a month ahead carries the plans of the months before it.
    /// The wallets' own cards count as in the main account. No entry for a closed month.
    func commitments(through last: Int, asOf reference: Date = Date()) -> BalanceCommitments {
        let current = reference.monthAnchor
        guard last >= current else { return .none }
        let anchors = (0...Self.months(from: current, to: last)).map { reference.monthAnchor(offsetByMonths: $0) }
        let allocations = Dictionary(uniqueKeysWithValues: anchors.map { anchor in
            (anchor, wallets.categoryLines(currency: currency, month: anchor, leavingOut: leavingOut).filter { $0.allocated > 0 }.map {
                BudgetAllocation(
                    monthDate: anchor, category: Self.category($0.categoryKey), allocatedAmount: $0.allocated,
                    usedAmount: $0.used)
            })
        })
        let followers = Set(wallets.planWallets(currency, month: current, includeArchived: true).map(\.uuid))
            .subtracting(leavingOut)
        let cards = wallets.cards.commitments(of: followers)
        return BalanceCommitments(
            anchors: anchors, cardRows: cards.rows, allocations: allocations, statementsDue: cards.bills)
    }

    /// Used / allocated per category over the closed months before `month`, by category key: what
    /// `BudgetAllocationService.spendHistories` reads for the main account's explainer.
    func spendHistories(before month: Int, asOf reference: Date = Date()) -> [String: CategorySpendHistory] {
        let closed = DateUtils.closedMonthAnchors(count: CategorySpendHistory.sampleWindow, asOf: reference)
            .filter { $0 < month }
        var ratios: [String: [Int: Double]] = [:]
        for anchor in closed {
            for line in wallets.categoryLines(currency: currency, month: anchor) where line.allocated > 0 {
                ratios[Self.category(line.categoryKey).key, default: [:]][anchor] =
                    Double(line.used) / Double(line.allocated)
            }
        }
        return ratios.mapValues(CategorySpendHistory.init(ratiosByMonth:))
    }

    // MARK: - Helpers

    /// Months with a budget or an allocation set, and the month follows-income starts.
    private func plannedMonths() -> [Int] {
        let budgets = wallets.budgetRows(currency: currency).filter { $0.amount > 0 }.map(\.month)
        let allocations = wallets.db.queryRows("""
            SELECT DISTINCT month_date FROM CurrencyBudgetAllocations
             WHERE currency = ? AND allocated_amount > 0 AND is_deleted = 0 AND \(wallets.inSpace.sql);
            """, [currency] + wallets.inSpace.args).compactMap { $0["month_date"] as? Int }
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

// MARK: - Which currencies have a budget

extension WalletService {
    /// The wallet budgets the Budgets tab lists, A→Z, as `BudgetKey`s: every live wallet's currency,
    /// plus an archived wallet's currency that still has a budget, or spending since `since` (plan §8).
    /// Wallets in the main currency give `BudgetKey.mainWallets`: their budget is apart from the main one.
    /// A wallet with its own plan has its own key, and its currency stays while something follows it.
    func budgetCurrencies(since: Int) -> [String] {
        var codes = Set(wallets().map(\.currency))
        for code in Set(wallets(includeArchived: true).map(\.currency)).subtracting(codes) {
            let hasBudget = !budgetRows(currency: code).filter { $0.amount > 0 }.isEmpty
            let hasSpending = entries(currency: code).contains { $0.kind == .expense && $0.monthAnchor >= since }
            if hasBudget || hasSpending { codes.insert(code) }
        }
        let plans = ownPlans()
        let own = wallets(includeArchived: true).filter { plans.wallets.contains($0.uuid) }
        for code in Set(own.map(\.currency)).intersection(codes)
        where wallets().filter({ $0.currency == code }).allSatisfy({ plans.has($0.uuid, month: nowDate.monthAnchor) }) {
            let hasBudget = !budgetRows(currency: code).filter { $0.amount > 0 }.isEmpty
            let hasSpending = entries(currency: code).contains { $0.kind == .expense && $0.monthAnchor >= since }
            if !hasBudget && !hasSpending { codes.remove(code) }
        }
        codes.formUnion(own.map { BudgetKey.wallet($0.uuid) })
        if codes.remove(mainCurrency) != nil { codes.insert(BudgetKey.mainWallets(mainCurrency)) }
        return codes.sorted()
    }
}

// MARK: - Loading "All wallets"

/// Reads every currency's history and the rates for the "All wallets" chart (plan §4.2). Reads the
/// database once per screen load, on the caller's thread, like the history screen does; the rate
/// downloads are async.
final class AllCurrenciesBudgetLoader {

    private let wallets: WalletService
    private let fx: ForeignCurrencyService
    private let makeMainReader: () -> BudgetHistoryReading
    private let reference: () -> Date
    /// Only the accounts of a person's own view. Nil: everything.
    let view: WalletView?

    init(
        wallets: WalletService = .shared,
        fx: ForeignCurrencyService = .shared,
        makeMainReader: @escaping () -> BudgetHistoryReading = { BudgetHistoryService() },
        reference: @escaping () -> Date = Date.init,
        view: WalletView? = nil
    ) {
        self.view = view
        self.wallets = wallets
        self.fx = fx
        self.makeMainReader = makeMainReader
        self.reference = reference
    }

    var mainCurrency: String { wallets.mainCurrency }

    /// Main first, then the wallet budgets A→Z (`BudgetKey`s).
    func currencies() -> [String] {
        let since = reference().monthAnchor(offsetByMonths: -(BudgetHistory.minimumWindowMonths - 1))
        let all = [mainCurrency] + wallets.budgetCurrencies(since: since)
        guard let view else { return all }
        let out = wallets.accountsLeftOut(of: view), month = reference().monthAnchor
        return all.filter { key in
            if key == mainCurrency { return view.accounts.contains(WalletService.mainAccountId) }
            if let uuid = BudgetKey.walletUuid(key) { return view.accounts.contains(uuid) }
            // A shared plan: while an open wallet of the view follows it, or with spending from one of its wallets.
            let plan = BudgetKey.currency(key)
            return wallets.planWallets(plan, month: month).contains { view.accounts.contains($0.uuid) }
                || wallets.planEntries(plan, leavingOut: out).contains { $0.kind == .expense && $0.monthAnchor >= since }
        }
    }

    func reader(for key: String) -> BudgetHistoryReading {
        key == mainCurrency
            ? makeMainReader() : WalletBudgetHistoryService(
                currency: BudgetKey.currency(key), wallets: wallets,
                leavingOut: view.map(wallets.accountsLeftOut(of:)) ?? [])
    }

    func histories() -> [CurrencyBudgetHistory] {
        let now = reference()
        return currencies().map { code in
            let reader = reader(for: code)
            let currency = wallets.planCurrency(code)
            return CurrencyBudgetHistory(
                currency: currency,
                history: reader.history(in: .personal, includeWholeMonth: true, asOf: now),
                forecast: reader.forecast(in: .personal, asOf: now),
                key: code == currency ? nil : code)
        }
    }

    /// What was set for every account together (or a view's), in the months the chart can show.
    func totals() -> [Int: Int] {
        guard let key = AllWallets(service: wallets, view: view).totalKey else { return [:] }
        let now = reference()
        return (-(BudgetHistory.maximumWindowMonths - 1)...BudgetForecast.monthsAhead)
            .reduce(into: [:]) { totals, offset in
                let month = now.monthAnchor(offsetByMonths: offset)
                if let total = wallets.budgetAmount(currency: key, month: month), total > 0 {
                    totals[month] = total
                }
            }
    }

    /// The rates already saved on the phone. Never the network.
    func cachedRates(for histories: [CurrencyBudgetHistory]) -> RateBook {
        var book = RateBook(mainCurrency: mainCurrency, currentAnchor: reference().monthAnchor)
        for item in histories where item.currency != mainCurrency {
            if let quote = fx.cachedLatest(for: item.currency) { book.today[item.currency] = quote.rateMicros }
            for month in pastMonthsWithFigures(item) {
                if let close = fx.cachedClose(for: item.currency, day: RateBook.closeDay(of: month)) {
                    book.closes[item.currency, default: [:]][month] = close.rateMicros
                }
            }
        }
        return book
    }

    /// Downloads today's rate and every missing month close, then returns the full book. Offline it
    /// returns what it has.
    func refreshedRates(for histories: [CurrencyBudgetHistory], from book: RateBook) async -> RateBook {
        var book = book
        for item in histories where item.currency != mainCurrency {
            if let quote = await fx.latest(for: item.currency) { book.today[item.currency] = quote.rateMicros }
            for month in pastMonthsWithFigures(item) where book.closes[item.currency]?[month] == nil {
                if let close = await fx.historical(for: item.currency, day: RateBook.closeDay(of: month)) {
                    book.closes[item.currency, default: [:]][month] = close.rateMicros
                }
            }
        }
        return book
    }

    /// The newest saved quote of a currency, for the rate line under the chart.
    func todayQuote(for currency: String) -> FxQuote? { fx.cachedLatest(for: currency) }

    /// Past months (before the open one) where the currency has a budget or spending: the ones whose
    /// close is needed.
    private func pastMonthsWithFigures(_ item: CurrencyBudgetHistory) -> [Int] {
        let current = reference().monthAnchor
        return item.history.wholeMonth.months
            .filter { $0.monthAnchor < current && ($0.planned > 0 || $0.spent > 0) }
            .map(\.monthAnchor)
    }
}
