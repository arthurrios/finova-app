//
//  FamilyFaces.swift
//  Finova
//
//  One person's part of a group in the dashboard's own types. Used by the real dashboard of a limited
//  person, and by "See as".
//

import UIKit

extension AllocationsFace {
    /// - Parameter whole: the group's allocations, for someone who sees everything.
    init(_ view: FamilyMemberView, whole: [FamilyAllocation]? = nil, monthAnchor: Int) {
        func allocation(_ key: String, _ amount: Int, _ used: Int) -> BudgetAllocation {
            BudgetAllocation(monthDate: monthAnchor, category: TransactionCategory(key: key), allocatedAmount: amount, usedAmount: used)
        }
        let shown = whole.map { items in
            items.map { item in
                allocation(item.key, item.amount, view.entries.filter { $0.categoryKey == item.key && !$0.isIncome }
                    .reduce(0) { $0 + $1.amount })
            }
        } ?? (view.whole + view.limits).compactMap { item in item.key.map { allocation($0, item.limit, item.used) } }
        let total = shown.reduce(0) { $0 + $1.allocatedAmount }
        self.init(
            allocations: shown,
            summary: UnallocatedBudgetSummary(monthDate: monthAnchor, totalBudget: total, totalAllocated: total,
                                              totalUsedInUnallocatedCategories: 0),
            memberRows: view.progress.map { .progress(key: $0.key, name: $0.name, percent: $0.percent) }
                + view.addOnly.map { .addOnly(key: $0.key, name: $0.name) },
            showsTools: whole != nil)
    }
}

extension MonthBudgetCardType {
    /// The same month with only what a limited person may see.
    func limited(to card: FamilyCard, today: Date = Date()) -> MonthBudgetCardType {
        let isCurrent = Calendar.current.isDate(date, equalTo: today, toGranularity: .month)
        return MonthBudgetCardType(date: date, month: month, usedValue: card.used, budgetLimit: card.limit,
                                   finalBalance: card.forecast, currentBalance: isCurrent ? card.balance : nil,
                                   previousBalance: nil)
    }
}

/// The balances the person was given, or none at all. Never the ledger.
struct FamilyDayBalances: MonthBalanceSource {
    let days: [Int]

    func dailyBalances(monthAnchor: Int, days count: Int) -> [Int] { days }
    func balance(day: Int, monthAnchor: Int) -> Int {
        days.isEmpty ? 0 : days[min(max(day, 1), days.count) - 1]
    }
}

extension FamilyUI {
    /// In place of the months while there is nothing to show yet.
    static func addWaitingNote(_ text: String, to dashboard: DashboardView) -> UIView {
        let note = note(text, symbol: "hourglass", color: Colors.warningAmber, background: Colors.lowAmber)
        dashboard.addSubview(note)
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: dashboard.headerContainerView.bottomAnchor, constant: Metrics.spacing4),
            note.leadingAnchor.constraint(equalTo: dashboard.leadingAnchor, constant: Metrics.spacing4),
            note.trailingAnchor.constraint(equalTo: dashboard.trailingAnchor, constant: -Metrics.spacing4),
        ])
        return note
    }
}

// MARK: - Allocation details

extension FamilyAllocationDetail {
    /// The three values of the details screen's summary.
    var summary: (limit: Int, used: Int, kind: AllocationDetailsFace.Summary) {
        switch amounts {
        case .group(let limit, let used): return (limit, used, .group)
        case .own(let limit, let used): return (limit, used, .ownLimit)
        // Only the ring reads these two: no amount reaches the screen.
        case .percent(let percent): return (100, percent, .percent(percent))
        case .spent(let used): return (0, used, .spent)
        }
    }

    func parts(in store: FamilyStore) -> [AllocationDetailsFace.Part] {
        parts.map { part in
            let owner = part.personId.flatMap(store.plan.person)
            return AllocationDetailsFace.Part(
                name: owner?.firstName ?? "family.split.rest".localized,
                face: owner.map { FamilyDashboardViewController.face($0, store: store) },
                limit: max(0, part.limit), used: part.used)
        }
    }
}

extension AllocationDetailsFace {
    /// What the real details of an allocation in the active group add or leave out. Nil when the screen
    /// stays as it is: the personal space, and a group where nobody is limited and nobody can be.
    /// The amounts are nil when the usual ones are right.
    static func source(category: TransactionCategory, monthAnchor: Int) -> (() -> (amounts: BudgetAllocation?, face: AllocationDetailsFace)?)? {
        let month = Date.fromMonthAnchor(monthAnchor), key = category.key
        if FamilySpace.isLimited() {
            return {
                guard let detail = FamilySpace.load()?.detail(key, month: month) else { return nil }
                let (limit, used, kind) = detail.summary
                return (BudgetAllocation(monthDate: monthAnchor, category: category, allocatedAmount: limit, usedAmount: used),
                        AllocationDetailsFace(summary: kind, showsActions: false, showsHistory: false))
            }
        }
        guard let groupId = ActiveSpace.shared.groupId, let account = ActiveSpace.shared.currentAccount,
              let store = GroupFamilyStore(groupId: groupId, account: account),
              store.mayLimit || store.plan.people.contains(where: { $0.access != nil }) else { return nil }
        return {
            store.reload()
            guard let me = store.plan.person(account) else { return nil }
            let detail = FamilyAllocationDetail.make(key, for: me, people: store.plan.people, ledger: store.ledger(in: month))
            return (nil, AllocationDetailsFace(parts: detail?.parts(in: store) ?? [],
                                               managesAccess: store.mayLimit && !store.plan.invited.isEmpty))
        }
    }
}
