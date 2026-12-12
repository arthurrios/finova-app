//
//  GroupPersonalCopy.swift
//  Finova
//
//  "Start from my personal data": the owner copies their personal cards, statements, transactions,
//  budgets and allocations into a group that has no transactions yet. It is a COPY, one time: the
//  personal rows do not change, and later personal edits do not reach the group. Every copy gets a
//  new uuid, so the sync triggers send it to the group like any new row.
//
//  Not copied: wallets and other currencies (a group has none), and the adjusted balance, which is a
//  personal setting. The balance is carried by one "starting balance" transaction instead.
//

import Foundation

enum GroupPersonalCopy {
    struct Summary: Equatable {
        var transactions = 0
        var budgets = 0
        var allocations = 0
        var cards = 0
    }

    enum Failure: Error {
        /// The group already has transactions; copying again would double them.
        case groupNotEmpty
        /// The group cannot be made the active space, so nothing was copied.
        case groupNotActive
        /// A row could not be written; the whole copy was undone.
        case writeFailed(String)
    }

    /// Whether the group can still take a starting copy.
    static func isAvailable(groupId: String, db: DBHelper = .shared) -> Bool {
        db.queryRows("""
            SELECT 1 AS ok FROM Transactions
             WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0) LIMIT 1;
            """, [groupId]).isEmpty
    }

    /// The whole flow: switch to the group, copy, then make the balance match the personal one.
    /// The rows and the starting balance are written together or not at all.
    @MainActor
    @discardableResult
    static func run(groupId: String, account: String) throws -> Summary {
        let personalBalance = ActiveSpace.shared.performInPersonalSpace {
            TransactionLedgerService().balanceAsOf()
        }
        guard ActiveSpace.shared.switchTo(.group(groupId)) else { throw Failure.groupNotActive }
        // Ask before writing anything: a group not yet downloaded refuses new rows.
        try GroupWriteGate.checkCreate(.transactions)

        var summary = Summary()
        defer { TransactionRepository.invalidateCache() }
        try DBHelper.shared.inTransaction {
            summary = try insertRows(groupId: groupId, account: account, db: .shared)
            TransactionRepository.invalidateCache()
            let difference = personalBalance - TransactionLedgerService().balanceAsOf()
            if difference != 0 {
                try insertStartingBalance(difference, groupId: groupId)
            }
        }
        let center = NotificationCenter.default
        center.post(name: .transactionDataChanged, object: nil)
        center.post(name: .budgetDataChanged, object: nil)
        center.post(name: .allocationDataChanged, object: nil)
        center.post(name: .creditCardDataChanged, object: nil)
        return summary
    }

    /// The rows only, in one database transaction.
    static func copyRows(groupId: String, account: String, db: DBHelper = .shared) throws -> Summary {
        var summary = Summary()
        try db.inTransaction { summary = try insertRows(groupId: groupId, account: account, db: db) }
        return summary
    }

    private static func insertRows(groupId: String, account: String, db: DBHelper) throws -> Summary {
        guard isAvailable(groupId: groupId, db: db) else { throw Failure.groupNotEmpty }
        // Deleted cards and statements come too (still deleted): old purchases point at them.
        let cards = try copy("CreditCards", groupId: groupId, account: account, db: db, includingDeleted: true)
        let statements = try copy("CreditCardStatements", groupId: groupId, account: account, db: db,
                                  includingDeleted: true, requiring: ("credit_card_id", cards))
        let transactions = try copy("Transactions", groupId: groupId, account: account, db: db)
        let budgets = try copy("Budgets", groupId: groupId, account: account, db: db,
                               skipping: "g.month_date = s.month_date")
        let allocations = try copy("BudgetAllocations", groupId: groupId, account: account, db: db,
                                   skipping: "g.month_date = s.month_date AND g.category_key = s.category_key")

        let maps: [String: [Int: Int]] = [
            "CreditCards": cards, "CreditCardStatements": statements,
            "Transactions": transactions, "BudgetAllocations": allocations,
        ]
        // The copies still point at the personal rows: point them at the copies, or at nothing.
        for rule in DBHelper.uuidFKRules {
            guard let own = maps[rule.table], let target = maps[rule.refTable] else { continue }
            for (oldId, newId) in own {
                let source = db.queryRows(
                    "SELECT \(rule.intCol) AS i, \(rule.uuidCol) AS u FROM \(rule.table) WHERE rowid = ?;",
                    [oldId]).first
                var oldTarget = source?["i"] as? Int
                if oldTarget == nil, let uuid = source?["u"] as? String {
                    oldTarget = db.queryRows("SELECT rowid AS r FROM \(rule.refTable) WHERE uuid = ?;", [uuid])
                        .first?["r"] as? Int
                }
                let newTarget = oldTarget.flatMap { target[$0] }
                let newUuid = newTarget.flatMap {
                    db.queryRows("SELECT uuid FROM \(rule.refTable) WHERE rowid = ?;", [$0]).first?["uuid"] as? String
                }
                guard db.runStatement(
                    "UPDATE \(rule.table) SET \(rule.intCol) = ?, \(rule.uuidCol) = ? WHERE rowid = ?;",
                    [newTarget, newUuid, newId])
                else { throw Failure.writeFailed(rule.table) }
            }
        }
        return Summary(transactions: transactions.count, budgets: budgets.count,
                       allocations: allocations.count, cards: cards.count)
    }

    /// Copies this login's personal rows of one table. Returns old rowid → new rowid (`Budgets` has
    /// no `id` column; everywhere else `id` is the rowid).
    private static func copy(_ table: String, groupId: String, account: String, db: DBHelper,
                             includingDeleted: Bool = false,
                             requiring: (column: String, map: [Int: Int])? = nil,
                             skipping: String? = nil) throws -> [Int: Int] {
        let columns = db.queryRows("PRAGMA table_info(\(table));", []).compactMap { $0["name"] as? String }
        let replaced = ["id", "uuid", "shared_group_id", "user_id", "created_by_uid",
                        "sync_status", "import_batch_uuid", "wallet_transfer_uuid"]
        let kept = columns.filter { !replaced.contains($0) && !$0.hasPrefix("ck_") }
        var filter = "s.shared_group_id IS NULL AND s.user_id = ?"
        if !includingDeleted, columns.contains("is_deleted") {
            filter += " AND (s.is_deleted IS NULL OR s.is_deleted = 0)"
        }
        if let skipping {
            // A deleted group row still holds its month: it is not brought back.
            filter += " AND NOT EXISTS (SELECT 1 FROM \(table) g WHERE g.shared_group_id = ? AND \(skipping))"
        }

        let source = db.queryRows("SELECT s.rowid AS id FROM \(table) s WHERE \(filter);",
                                  skipping == nil ? [account] : [account, groupId])
        var map: [Int: Int] = [:]
        for oldId in source.compactMap({ $0["id"] as? Int }) {
            var overrides: [(String, Any?)] = [("uuid", UUID().uuidString), ("shared_group_id", groupId),
                                               ("user_id", account)]
            if columns.contains("created_by_uid") { overrides.append(("created_by_uid", account)) }
            var plain = kept
            if let requiring {
                let old = db.queryRows("SELECT \(requiring.column) AS v FROM \(table) WHERE rowid = ?;", [oldId])
                    .first?["v"] as? Int
                guard let new = old.flatMap({ requiring.map[$0] }) else { continue }
                plain.removeAll { $0 == requiring.column }
                overrides.append((requiring.column, new))
            }
            let names = plain + overrides.map { $0.0 }
            let values = plain + overrides.map { _ in "?" }
            let inserted = db.runStatement("""
                INSERT INTO \(table) (\(names.joined(separator: ", ")))
                SELECT \(values.joined(separator: ", ")) FROM \(table) WHERE rowid = ?;
                """, overrides.map { $0.1 } + [oldId])
            guard inserted, db.lastChangeCount == 1,
                  let newId = db.queryRows("SELECT rowid AS r FROM \(table) WHERE uuid = ?;",
                                           [overrides[0].1]).first?["r"] as? Int
            else { throw Failure.writeFailed(table) }
            map[oldId] = newId
        }
        return map
    }

    /// Dated in the month BEFORE the oldest copied transaction: every real month carries it, and
    /// no real month's income or spending includes it.
    private static func insertStartingBalance(_ difference: Int, groupId: String) throws {
        let now = Int(Date().timeIntervalSince1970)
        let oldest = DBHelper.shared.queryRows("""
            SELECT MIN(date) AS d FROM Transactions
             WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
            """, [groupId]).first?["d"] as? Int
        let first = Date(timeIntervalSince1970: TimeInterval(min(oldest ?? now, now)))
        let calendar = Calendar.current
        let monthStart = calendar.dateInterval(of: .month, for: first)?.start ?? first
        let date = calendar.date(byAdding: .hour, value: -12, to: monthStart) ?? first
        try TransactionRepository().insertTransaction(TransactionModel(
            title: "groups.copy.startingBalance".localized, category: "miscellaneous",
            amount: abs(difference), type: difference > 0 ? "income" : "expense",
            dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    }
}
