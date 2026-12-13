//
//  GroupPersonalCopy.swift
//  Finova
//
//  "Start from my personal data": the owner copies their personal cards, statements, transactions,
//  budgets and allocations into a group that has no transactions yet. It is a COPY, one time: the
//  personal rows do not change, and later personal edits do not reach the group. Every copy gets a
//  new uuid, so the sync triggers send it to the group like any new row.
//
//  Not copied: wallets and other currencies (a group has none). Money the owner moved to a wallet
//  still left the main account, so the group shows it the way the personal list does: a split part
//  stays inside its income (the income is copied as what was left of it), and any other transfer is
//  a transfer row, not spending. The balance is matched by setting
//  the group's own adjusted balance, so no made-up income or expense appears.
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
        /// Only the owner starts a group: the balance it sets is the owner's to set.
        case notOwner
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

    /// The whole flow: copy, switch to the group, then make the balance match the personal one.
    ///
    /// The group is not on screen while the rows are written: background passes work on the active
    /// space and share this database connection, so they could read a half-written copy.
    @MainActor
    @discardableResult
    static func run(groupId: String, account: String) throws -> Summary {
        guard ActiveSpace.shared.isHydrated(groupId, account) else { throw Failure.groupNotActive }
        guard ActiveSpace.shared.switchTo(.personal) else { throw Failure.groupNotActive }
        let personalBalance = TransactionLedgerService().balanceAsOf()

        var summary = Summary()
        defer { TransactionRepository.invalidateCache() }
        summary = try copyRows(groupId: groupId, account: account, db: .shared)
        TransactionRepository.invalidateCache()

        guard ActiveSpace.shared.switchTo(.group(groupId)) else { throw Failure.groupNotActive }
        let difference = personalBalance - TransactionLedgerService().balanceAsOf()
        if difference != 0 {
            let old = GroupSpaceStore.balanceOffset(groupId: groupId, db: .shared)
            guard GroupSpaceStore.setBalanceOffset(old + difference, groupId: groupId, db: .shared)
            else { throw Failure.writeFailed("balance") }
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
        guard GroupSpaceStore.load(groupId: groupId, db: db)?.isOwner(account) == true
        else { throw Failure.notOwner }
        guard isAvailable(groupId: groupId, db: db) else { throw Failure.groupNotEmpty }
        // Deleted cards and statements come too (still deleted): old purchases point at them.
        let cards = try copy("CreditCards", groupId: groupId, account: account, db: db, includingDeleted: true)
        let statements = try copy("CreditCardStatements", groupId: groupId, account: account, db: db,
                                  includingDeleted: true, requiring: ("credit_card_id", cards))
        // The main-account side of each wallet transfer, and the income it is a part of, if any.
        let legs = db.queryRows("""
            SELECT t.id AS id, t.amount AS main, i.id AS income, e.split_source_minor AS source
              FROM Transactions t
              LEFT JOIN WalletEntries e ON e.transfer_uuid = t.wallet_transfer_uuid AND e.is_deleted = 0
              LEFT JOIN Transactions i ON i.id = e.split_of_tx_id AND i.shared_group_id IS NULL
                   AND i.user_id = t.user_id AND (i.is_deleted IS NULL OR i.is_deleted = 0)
             WHERE t.shared_group_id IS NULL AND t.user_id = ? AND t.wallet_transfer_uuid IS NOT NULL
               AND (t.is_deleted IS NULL OR t.is_deleted = 0);
            """, [account])
        let splitLegs = legs.filter { $0["income"] as? Int != nil }
        // Deleted rows come too (still deleted): they tell the series maker not to make them again.
        let transactions = try copy("Transactions", groupId: groupId, account: account, db: db,
                                    includingDeleted: true,
                                    excluding: Set(splitLegs.compactMap { $0["id"] as? Int }))
        // A split part stays inside its income, as the personal list shows it.
        for leg in splitLegs {
            guard let income = (leg["income"] as? Int).flatMap({ transactions[$0] }) else { continue }
            guard db.runStatement("""
                UPDATE Transactions SET amount = MAX(0, amount - ?), fx_amount = MAX(0, fx_amount - ?)
                 WHERE rowid = ?;
                """, [leg["main"] as? Int ?? 0, leg["source"] as? Int ?? 0, income])
            else { throw Failure.writeFailed("Transactions") }
        }
        // Any other transfer keeps the mark that says "not spending", with an id of its own: the
        // personal one would make a delete in the group also delete the owner's wallet entry.
        for leg in legs where leg["income"] as? Int == nil {
            guard let id = (leg["id"] as? Int).flatMap({ transactions[$0] }) else { continue }
            guard db.runStatement("UPDATE Transactions SET wallet_transfer_uuid = ? WHERE rowid = ?;",
                                  [UUID().uuidString, id])
            else { throw Failure.writeFailed("Transactions") }
        }
        let budgets = try copy("Budgets", groupId: groupId, account: account, db: db, includingDeleted: true,
                               skipping: "g.month_date = s.month_date")
        let allocations = try copy("BudgetAllocations", groupId: groupId, account: account, db: db,
                                   includingDeleted: true, skipping: "g.month_date = s.month_date AND g.category_key = s.category_key")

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
        // What the person sees: the deleted rows that came along are not counted.
        func live(_ table: String, _ copies: [Int: Int]) -> Int {
            copies.values.filter {
                !db.queryRows("""
                    SELECT 1 AS ok FROM \(table) WHERE rowid = ? AND (is_deleted IS NULL OR is_deleted = 0);
                    """, [$0]).isEmpty
            }.count
        }
        return Summary(transactions: live("Transactions", transactions), budgets: live("Budgets", budgets),
                       allocations: live("BudgetAllocations", allocations), cards: live("CreditCards", cards))
    }

    /// Copies this login's personal rows of one table. Returns old rowid → new rowid (`Budgets` has
    /// no `id` column; everywhere else `id` is the rowid).
    private static func copy(_ table: String, groupId: String, account: String, db: DBHelper,
                             includingDeleted: Bool = false,
                             requiring: (column: String, map: [Int: Int])? = nil,
                             excluding: Set<Int> = [],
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
        for oldId in source.compactMap({ $0["id"] as? Int }) where !excluding.contains(oldId) {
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
}
