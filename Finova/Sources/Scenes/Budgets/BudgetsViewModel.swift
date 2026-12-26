//
//  BudgetsViewModel.swift
//  FinanceApp
//
//  Created by Arthur Rios on 16/05/25.
//

import Foundation

final class BudgetsViewModel {
    let budgetRepo: BudgetsStoring
    let selectedDate: Date?
    
    enum BudgetError: Error {
        case invalidDateFormat
        case budgetAlreadyExists
    }
    
    let followIncome: FollowIncomeControlling
    /// Nil is the main account; otherwise the wallet currency this screen edits.
    var currencyCode: String? { budgetRepo.currencyCode }

    init(
        budgetRepo: BudgetsStoring = BudgetRepository(), initialDate: Date? = nil,
        followIncome: FollowIncomeControlling = BudgetFollowsIncomeService.shared
    ) {
        self.budgetRepo = budgetRepo
        selectedDate = initialDate
        self.followIncome = followIncome
    }

    /// The note under a month in the list: its percent of income, or the hint when it has none.
    func note(forMonth anchor: Int, amount: Int) -> String? {
        guard followIncome.follows(month: anchor) else { return nil }
        if amount == 0 { return "budgets.followIncome.noIncome".localized }
        return String(format: "budgets.followIncome.rowNote".localized, followIncome.settings.percent(forMonth: anchor))
    }

    /// A budget typed by hand while the switch is on keeps that month fixed.
    func keepFixed(months: [Int]) {
        months.forEach { followIncome.optOut(month: $0) }
    }

    /// After a save: the months keep the amount as typed, except the picked month when its amount
    /// came from "Use income": that one stays linked to its income.
    func settle(months: [Int], pickedMonth: Int?, usesIncome: Bool) {
        keepFixed(months: months)
        if usesIncome, let pickedMonth, months.contains(pickedMonth) { followIncome.link(month: pickedMonth) }
    }

    static func monthAnchor(of monthYearDate: String) -> Int? {
        DateFormatter.monthYearFormatter.date(from: monthYearDate)?.monthAnchor
    }
    
    /// What comes in during a month: the amount a budget is suggested to match. Card rows are left
    /// out because a card refund is not money received. Callers pass rows without the early-paid
    /// installments, as the ledger does, so this cannot disagree with the month the user sees.
    static func monthlyIncome(of transactions: [Transaction], monthAnchor: Int) -> Int {
        transactions
            .filter { $0.budgetMonthDate == monthAnchor && $0.type == .income && $0.creditCardId == nil }
            .reduce(0) { $0 + $1.amount }
    }

    func suggestedBudget(monthYearDate: String) -> Int {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else { return 0 }
        let anchor = date.monthAnchor
        if let walletIncome = budgetRepo.suggestedIncome(month: anchor) { return walletIncome }
        let income = Self.monthlyIncome(
            of: TransactionRepository().fetchAllTransactions().excludingEarlyPaidInstallments(),
            monthAnchor: anchor)
        // Money sent to wallets (a split income's parts included) is not the main account's to
        // spend, as for "follows income".
        return max(0, income - (BudgetFollowsIncomeService.shared.walletTransfersOutByMonth()[anchor] ?? 0))
    }

    func loadMonthTableViewData() -> [DisplayBudgetModel] {
        return budgetRepo.fetchBudgets().map { entry in
            let date = Date(timeIntervalSince1970: TimeInterval(entry.monthDate))
            return DisplayBudgetModel(date: date, amount: entry.amount)
        }
    }
    
    func addBudget(amount: Int, monthYearDate: String) -> Result<Void, Error> {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else {
            return .failure(BudgetError.invalidDateFormat)
        }
        
        let anchor = date.monthAnchor
        let model = BudgetModel(monthDate: anchor, amount: amount)
        
        do {
            if budgetRepo.exists(monthDate: anchor) {
                return .failure(BudgetError.budgetAlreadyExists)
            } else {
                try budgetRepo.insert(budget: model)
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
    
    // MARK: - Many months at once

    /// Month anchors from `start` through `end`, both included, one per calendar month. Empty when
    /// `end` is before `start`.
    static func monthAnchors(from start: Int, through end: Int) -> [Int] {
        guard end >= start else { return [] }
        let cal = Calendar.current
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        var anchors: [Int] = []
        var offset = 0
        while let date = cal.date(byAdding: .month, value: offset, to: startDate) {
            let anchor = date.monthAnchor
            if anchor > end { break }
            anchors.append(anchor)
            offset += 1
        }
        return anchors
    }

    /// The month anchor `count` months after `start` (0 is `start` itself).
    static func monthAnchor(_ start: Int, plusMonths count: Int) -> Int {
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        return Calendar.current.date(byAdding: .month, value: count, to: startDate)?.monthAnchor ?? start
    }

    /// The months in the range that already hold a budget, in calendar order.
    func existingBudgetMonths(monthYearDate: String, endMonth: Int) -> [Int] {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else { return [] }
        let taken = Set(budgetRepo.fetchBudgets().map(\.monthDate))
        return Self.monthAnchors(from: date.monthAnchor, through: endMonth).filter(taken.contains)
    }

    /// Writes `amount` to every month from the typed month through `endMonth`, all or nothing.
    /// `replaceExisting` false keeps the months that already have a budget.
    func addBudgets(
        amount: Int, monthYearDate: String, endMonth: Int, replaceExisting: Bool
    ) -> Result<[Int], Error> {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else {
            return .failure(BudgetError.invalidDateFormat)
        }
        let months = Self.monthAnchors(from: date.monthAnchor, through: endMonth)
        do {
            let written = try budgetRepo.saveBudgets(
                monthDates: months, amount: amount, replaceExisting: replaceExisting)
            return .success(written)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Adding months while the budget follows income
    //
    // Arthur, 2026-12-11: with the switch on, the amount is not typed. The form shows income ×
    // percent for the picked month, and Add saves that. A month with no income is not saved as 0.

    /// What one "Add" writes while the switch is on.
    struct FollowIncomeSave: Equatable {
        /// Month anchor → income × percent, only for months with income.
        var amounts: [Int: Int]
        /// Months in `amounts` that already hold a different budget: the user picks replace or keep.
        var conflicts: [Int]
        /// False when the picked (first) month has no income: nothing is saved.
        var firstMonthHasIncome: Bool
    }

    /// The pure rule behind `followIncomeSave(monthYearDate:endMonth:)`. A month with no income
    /// is left out, so nothing is saved as 0. A month that already holds this same amount is no
    /// conflict.
    static func followIncomeSave(
        months: [Int], percent: Int, income: [Int: Int], existing: [Int: Int]
    ) -> FollowIncomeSave {
        var amounts: [Int: Int] = [:]
        for month in months {
            let amount = BudgetFollowsIncomeService.budget(income: income[month] ?? 0, percent: percent)
            if amount > 0 { amounts[month] = amount }
        }
        let conflicts = amounts.keys.sorted().filter { month in
            existing[month].map { $0 != amounts[month] } ?? false
        }
        return FollowIncomeSave(
            amounts: amounts, conflicts: conflicts,
            firstMonthHasIncome: months.first.map { amounts[$0] != nil } ?? false)
    }

    /// The amount the form shows for a month while the switch is on: income × percent. 0 when the
    /// month has no income yet, or the date is not a month.
    func followIncomeAmount(monthYearDate: String) -> Int {
        guard let anchor = Self.monthAnchor(of: monthYearDate) else { return 0 }
        let income = followIncome.availableIncomeByMonth()[anchor] ?? 0
        return BudgetFollowsIncomeService.budget(income: income, percent: followIncome.settings.percent)
    }

    /// What "Add" writes while the switch is on, from the picked month through `endMonth` (or the
    /// picked month alone). Nil when the date is not a month.
    func followIncomeSave(monthYearDate: String, endMonth: Int?) -> FollowIncomeSave? {
        guard let start = Self.monthAnchor(of: monthYearDate) else { return nil }
        let months = endMonth.map { Self.monthAnchors(from: start, through: $0) } ?? [start]
        let existing = Dictionary(
            budgetRepo.fetchBudgets().map { ($0.monthDate, $0.amount) }, uniquingKeysWith: { a, _ in a })
        return Self.followIncomeSave(
            months: months, percent: followIncome.settings.percent,
            income: followIncome.availableIncomeByMonth(), existing: existing)
    }

    /// Writes the planned amounts. `replaceExisting` false keeps the conflicting months as they
    /// are. A written month inside the switch's range follows income again, so it keeps up with
    /// later income. Returns the months written.
    func saveFollowingIncome(_ plan: FollowIncomeSave, replaceExisting: Bool) -> Result<[Int], Error> {
        let skipped = replaceExisting ? [] : Set(plan.conflicts)
        let months = plan.amounts.keys.sorted().filter { !skipped.contains($0) }
        do {
            for month in months {
                let model = BudgetModel(monthDate: month, amount: plan.amounts[month] ?? 0)
                if budgetRepo.exists(monthDate: month) {
                    try budgetRepo.update(budget: model)
                } else {
                    try budgetRepo.insert(budget: model)
                }
            }
        } catch {
            return .failure(error)
        }
        let settings = followIncome.settings
        for month in months where month >= settings.startMonth && settings.optedOutMonths.contains(month) {
            followIncome.optIn(month: month)
        }
        return .success(months)
    }

    func forceUpdateBudget(amount: Int, monthYearDate: String) -> Result<Void, Error> {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else {
            return .failure(BudgetError.invalidDateFormat)
        }
        
        let anchor = date.monthAnchor
        let model = BudgetModel(monthDate: anchor, amount: amount)
        
        do {
            try budgetRepo.update(budget: model)
            return .success(())
        } catch {
            return .failure(error)
        }
    }
    
    func deleteBudget(monthYearDate: String) -> Result<Void, Error> {
        guard let date = DateFormatter.monthYearFormatter.date(from: monthYearDate) else {
            return .failure(BudgetError.invalidDateFormat)
        }
        
        let anchor = date.monthAnchor
        
        do {
            try budgetRepo.delete(monthDate: anchor)
            
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
