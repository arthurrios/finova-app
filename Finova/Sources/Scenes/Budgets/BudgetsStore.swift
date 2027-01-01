//
//  BudgetsStore.swift
//  Finova
//
//  Where the Budgets screen reads and writes. The main account uses BudgetRepository and
//  BudgetFollowsIncomeService, as before. A wallet currency uses WalletBudgetsStore, so a wallet's
//  budget screen is the same screen with the same features (Arthur, 2026-12-07).
//

import Foundation

/// The month budgets the screen lists, adds, replaces and deletes.
protocol BudgetsStoring: AnyObject {
    /// Nil is the main account. Otherwise the wallet currency, e.g. "USD".
    var currencyCode: String? { get }
    func fetchBudgets() -> [BudgetModel]
    func exists(monthDate: Int) -> Bool
    func insert(budget: BudgetModel) throws
    func update(budget: BudgetModel) throws
    func delete(monthDate: Int) throws
    /// One amount for many months, all or nothing. Returns the months written.
    func saveBudgets(monthDates: [Int], amount: Int, replaceExisting: Bool) throws -> [Int]
    /// The money that came in during a month, for the "use income" hint. Nil: the main rule.
    func suggestedIncome(month: Int) -> Int?
}

/// The "budget follows income" switch and its rules.
protocol FollowIncomeControlling: AnyObject {
    var settings: BudgetFollowsIncomeService.Settings { get }
    func enable(percent: Int, includePastMonths: Bool, today: Date)
    func disable()
    func setPercent(_ percent: Int)
    func optOut(month: Int)
    func optIn(month: Int)
    func link(month: Int)
    func follows(month: Int, today: Date) -> Bool
    @discardableResult func recomputeIfEnabled(today: Date) -> [Int]
    /// The money each month has to budget, the same figure the switch multiplies by its percent.
    func availableIncomeByMonth() -> [Int: Int]
}

extension FollowIncomeControlling {
    func enable(percent: Int, includePastMonths: Bool) {
        enable(percent: percent, includePastMonths: includePastMonths, today: Date())
    }
    func follows(month: Int) -> Bool { follows(month: month, today: Date()) }
    @discardableResult func recomputeIfEnabled() -> [Int] { recomputeIfEnabled(today: Date()) }
}

extension BudgetRepository: BudgetsStoring {
    var currencyCode: String? { nil }

    func saveBudgets(monthDates: [Int], amount: Int, replaceExisting: Bool) throws -> [Int] {
        try upsertBudgets(monthDates: monthDates, amount: amount, replaceExisting: replaceExisting)
    }

    func suggestedIncome(month: Int) -> Int? { nil }
}

extension BudgetFollowsIncomeService: FollowIncomeControlling {
    func availableIncomeByMonth() -> [Int: Int] {
        TransactionRepository.invalidateCache()
        return WalletService.netAvailable(
            inflow: Self.incomeByMonth(countedIncome()), outflow: walletTransfersOutByMonth())
    }
}

// MARK: - A wallet currency

/// One wallet plan's budgets (`currency` is a key of `WalletPlans.swift`) and its "follows income" switch, on WalletService's tables.
final class WalletBudgetsStore: BudgetsStoring, FollowIncomeControlling {
    let currency: String
    private let service: WalletService

    init(currency: String, service: WalletService = .shared) {
        self.currency = currency
        self.service = service
    }

    var currencyCode: String? { service.planCurrency(currency) }

    // MARK: Budgets

    func fetchBudgets() -> [BudgetModel] {
        service.budgetRows(currency: currency).map { BudgetModel(monthDate: $0.month, amount: $0.amount) }
    }

    func exists(monthDate: Int) -> Bool {
        service.budgetRows(currency: currency).contains { $0.month == monthDate }
    }

    func insert(budget: BudgetModel) throws {
        try service.setBudget(currency: currency, month: budget.monthDate, amount: budget.amount)
    }

    func update(budget: BudgetModel) throws {
        try service.setBudget(currency: currency, month: budget.monthDate, amount: budget.amount)
    }

    func delete(monthDate: Int) throws {
        try service.deleteBudget(currency: currency, month: monthDate)
    }

    func saveBudgets(monthDates: [Int], amount: Int, replaceExisting: Bool) throws -> [Int] {
        let taken = Set(service.budgetRows(currency: currency).map(\.month))
        let months = monthDates.filter { replaceExisting || !taken.contains($0) }
        for month in months { try service.setBudget(currency: currency, month: month, amount: amount) }
        return months
    }

    /// Money that arrived in this currency that month (income and transfers in, less transfers out).
    func suggestedIncome(month: Int) -> Int? {
        max(0, service.availableByMonth(currency: currency)[month] ?? 0)
    }

    // MARK: Follows income

    var settings: BudgetFollowsIncomeService.Settings {
        let s = service.followSettings(currency: currency)
        return .init(
            isEnabled: s.isEnabled, percent: s.percent, startMonth: s.startMonth,
            optedOutMonths: s.optedOutMonths, linkedMonths: s.linkedMonths)
    }

    private func update(_ change: (inout WalletService.FollowSettings) -> Void) {
        var s = service.followSettings(currency: currency)
        change(&s)
        service.setFollowSettings(s, currency: currency)
    }

    func enable(percent: Int, includePastMonths: Bool, today: Date) {
        let current = today.monthAnchor
        let first = service.availableByMonth(currency: currency).filter { $0.value > 0 }.keys.min() ?? current
        update {
            $0.isEnabled = true
            $0.percent = percent
            $0.startMonth = includePastMonths ? min(current, first) : current
            let start = $0.startMonth
            $0.optedOutMonths = $0.optedOutMonths.filter { $0 >= start }
            let fixed = $0.optedOutMonths
            $0.linkedMonths = $0.linkedMonths.filter { $0 < start || fixed.contains($0) }
        }
        recomputeIfEnabled(today: today)
    }

    func disable() { update { $0.isEnabled = false } }

    func setPercent(_ percent: Int) {
        update { $0.percent = percent }
        recomputeIfEnabled(today: Date())
    }

    func optOut(month: Int) {
        update {
            $0.linkedMonths.remove(month)
            if $0.isEnabled { $0.optedOutMonths.insert(month) }
        }
    }

    func link(month: Int) {
        update {
            $0.linkedMonths.insert(month)
            $0.optedOutMonths.remove(month)
        }
        recomputeIfEnabled(today: Date())
    }

    func optIn(month: Int) {
        update {
            $0.optedOutMonths.remove(month)
            $0.linkedMonths.remove(month)
        }
        recomputeIfEnabled(today: Date())
    }

    func follows(month: Int, today: Date) -> Bool {
        let s = settings
        guard s.linkedMonths.contains(month) || s.switchCovers(month) else { return false }
        return BudgetFollowsIncomeService.follows(
            month: month, incomeByMonth: service.availableByMonth(currency: currency),
            currentMonth: today.monthAnchor)
    }

    func availableIncomeByMonth() -> [Int: Int] { service.availableByMonth(currency: currency) }

    /// Writes each following month's budget (percent × money in), like the main switch does, so the
    /// months show in the list. Returns the months changed.
    @discardableResult
    func recomputeIfEnabled(today: Date) -> [Int] {
        let s = settings
        guard s.isEnabled || !s.linkedMonths.isEmpty else { return [] }
        let available = service.availableByMonth(currency: currency)
        let current = today.monthAnchor
        let last = max(current, available.keys.max() ?? current)
        let start = s.startMonth > 0 ? s.startMonth : current
        let stored = Dictionary(
            service.budgetRows(currency: currency).map { ($0.month, $0.amount) }, uniquingKeysWith: { a, _ in a })
        var changed: [Int] = []
        let covered = s.isEnabled ? BudgetsViewModel.monthAnchors(from: start, through: last) : []
        for month in s.linkedMonths.union(covered).sorted()
        where follows(month: month, today: today) {
            let amount = BudgetFollowsIncomeService.budget(income: available[month] ?? 0, percent: s.percent(forMonth: month))
            guard stored[month] != amount else { continue }
            guard (try? service.setBudget(currency: currency, month: month, amount: amount)) != nil else { break }
            changed.append(month)
        }
        return changed
    }
}
