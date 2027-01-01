//
//  FamilyLedgerReader.swift
//  Finova
//
//  A family group's real months as the family rules read them (`FamilyLedger`): allocations, what
//  counts as spending, and the balance of each day. The same numbers as the dashboard: what counts
//  follows `BudgetAllocationService.calculateUsageByCategory`, the balance `TransactionLedgerService`.
//  Reads the group whatever space is on screen, and never fills the screens' own caches.
//

import Foundation

enum FamilyLedgerReader {
    /// How far back and ahead a limited person's amounts are worked out.
    static let months = -6...12

    private static func scope(_ groupId: String?, _ account: String) -> LedgerScope { LedgerScope(groupId: groupId, localUid: account) }

    static func uuids(groupId: String, db: DBHelper) -> [Int: String] {
        Dictionary(db.queryRows("SELECT id, uuid FROM Transactions WHERE shared_group_id = ?;", [groupId]).compactMap { row in
            guard let id = row["id"] as? Int, let uuid = row["uuid"] as? String else { return nil }
            return (id, uuid)
        }) { first, _ in first }
    }

    /// The group's rows that count as spending or income, by the month they count in.
    static func entries(groupId: String, account: String, db: DBHelper = .shared,
                        visibility: [String: [String: Bool]] = [:]) -> [String: [FamilyEntry]] {
        let uuids = uuids(groupId: groupId, db: db)
        let skip = db.settledInstallmentIds().union(db.statementPaymentDebitIds()).union(db.walletTransferLegIds())
        var result: [String: [FamilyEntry]] = [:]
        for row in (try? db.getTransactions(in: scope(groupId, account))) ?? [] {
            guard let id = row.id, let uuid = uuids[id], !skip.contains(id), row.isCreditCardStatement != true,
                  !((row.isRecurring == true || row.hasInstallments == true) && row.parentTransactionId == nil && row.amount == 0)
            else { continue }
            let month = FamilyPartView.monthKey(Date(timeIntervalSince1970: TimeInterval(row.budgetMonthDate)))
            result[month, default: []].append(FamilyEntry(
                id: uuid, title: row.title, categoryKey: row.category.key, amount: row.amount, isIncome: row.type == .income,
                authorId: row.createdByUid ?? "", date: Date(timeIntervalSince1970: TimeInterval(row.dateTimestamp)),
                visibility: visibility[uuid] ?? [:]))
        }
        return result
    }

    static func ledgers(groupId: String, account: String, withBalance: Bool, db: DBHelper = .shared,
                        today: Date = Date(), visibility: [String: [String: Bool]] = [:]) -> [String: FamilyLedger] {
        let calendar = Calendar.current
        let entries = entries(groupId: groupId, account: account, db: db, visibility: visibility)
        var allocations: [String: [FamilyAllocation]] = [:]
        for item in db.fetchBudgetAllocationsForGroup(groupId: groupId).map(BudgetAllocation.init(from:)) {
            let month = FamilyPartView.monthKey(Date(timeIntervalSince1970: TimeInterval(item.monthDate)))
            allocations[month, default: []].append(FamilyAllocation(key: item.category.key, name: "", amount: item.allocatedAmount))
        }
        let cash = withBalance ? cashByDay(groupId: groupId, account: account, db: db, calendar: calendar) : []
        let offset = withBalance ? GroupSpaceStore.balanceOffset(groupId: groupId, db: db) : 0

        var result: [String: FamilyLedger] = [:]
        let start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        for step in months {
            guard let month = calendar.date(byAdding: .month, value: step, to: start),
                  let days = calendar.range(of: .day, in: .month, for: month)?.count else { continue }
            let key = FamilyPartView.monthKey(month)
            var ledger = FamilyLedger(balance: 0, forecast: 0, allocations: (allocations[key] ?? []).sorted { $0.key < $1.key },
                                      entries: entries[key] ?? [])
            if withBalance {
                ledger.dayBalances = (1...days).map { day in
                    let end = calendar.date(byAdding: .day, value: day, to: month) ?? month
                    return cash.prefix { $0.day < end }.reduce(offset) { $0 + $1.amount }
                }
                ledger.forecast = ledger.dayBalances.last ?? offset
                ledger.balance = step == 0 ? ledger.dayBalances[calendar.component(.day, from: today) - 1] : ledger.forecast
            }
            result[key] = ledger
        }
        return result
    }

    /// A login's own Personal, for what they share with the owner (`FamilyShared`). Its main balance: wallets
    /// in other currencies are not in it.
    static func personal(account: String, withEntries: Bool, db: DBHelper = .shared, today: Date = Date()) -> [String: FamilyShared.Month] {
        let calendar = Calendar.current, scope = scope(nil, account)
        let offset = UserDefaults.standard.integer(forKey: "balanceOffset_\(account)")
        let first = BalanceHistoryStart.anchor(uid: account, offset: offset, now: today, canDecide: LegacySyncState.canRunHydratedOnlyPasses)
        let cash = cashByDay(groupId: nil, account: account, db: db, calendar: calendar)
            .filter { BalanceHistoryStart.counts(transactionMonthAnchor: $0.day.monthAnchor, from: first) }
        // Between wallets, a card bill and its payment: not income and not spending.
        let skip = db.settledInstallmentIds().union(db.statementPaymentDebitIds()).union(db.walletTransferLegIds())
        var rows: [String: [Transaction]] = [:]
        for row in (try? db.getTransactions(in: scope)) ?? [] {
            guard let id = row.id, !skip.contains(id), row.isCreditCardStatement != true,
                  !((row.isRecurring == true || row.hasInstallments == true) && row.parentTransactionId == nil && row.amount == 0) else { continue }
            rows[FamilyPartView.monthKey(Date(timeIntervalSince1970: TimeInterval(row.budgetMonthDate))), default: []].append(row)
        }
        var result: [String: FamilyShared.Month] = [:]
        let start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        for step in -2...1 {
            guard let month = calendar.date(byAdding: .month, value: step, to: start),
                  let next = calendar.date(byAdding: .month, value: 1, to: month) else { continue }
            let end = step == 0 ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)) ?? next : next
            let mine = rows[FamilyPartView.monthKey(month)] ?? []
            var value = FamilyShared.Month()
            value.income = mine.filter { $0.type == .income }.reduce(0) { $0 + $1.amount }
            value.expenses = mine.filter { $0.type == .expense }.reduce(0) { $0 + $1.amount }
            value.balance = cash.prefix { $0.day < end }.reduce(offset) { $0 + $1.amount }
            if withEntries {
                // No more than one iCloud record holds.
                value.entries = mine.sorted { $0.dateTimestamp > $1.dateTimestamp }.prefix(300).map { row in
                    FamilyEntry(id: "\(row.id ?? 0)", title: row.title, categoryKey: row.category.key, amount: row.amount,
                                isIncome: row.type == .income, authorId: account, date: row.date)
                }
            }
            result[FamilyPartView.monthKey(month)] = value
        }
        return result
    }

    /// What moves the balance, by day, oldest first: a card purchase only through its statement.
    private static func cashByDay(groupId: String?, account: String, db: DBHelper, calendar: Calendar) -> [(day: Date, amount: Int)] {
        let scope = scope(groupId, account)
        var rows = ((try? db.getTransactions(in: scope)) ?? []).excludingEarlyPaidInstallments(settled: db.settledInstallmentIds())
            .filter { $0.creditCardId == nil || $0.isCreditCardStatement == true }
        let cards = CreditCardService()
        let live = CreditCardRepository(db: db).fetchAllCards(userId: account, scope: scope)
        for card in live + cards.deletedCards(chargedBy: (try? db.getTransactions(in: scope)) ?? [], liveCards: live, userId: account) {
            rows += cards.generateStatementTransactions(forCard: card, in: scope)
        }
        var days: [Date: Int] = [:]
        for row in rows {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(row.dateTimestamp)))
            days[day, default: 0] += row.type == .income ? row.amount : -row.amount
        }
        return days.map { ($0.key, $0.value) }.sorted { $0.day < $1.day }
    }
}
