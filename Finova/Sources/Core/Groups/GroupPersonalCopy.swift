//
//  GroupPersonalCopy.swift
//  Finova
//
//  "Start from my personal data": the owner copies their personal cards, statements, transactions,
//  budgets and allocations into a group that has no transactions yet. It is a COPY, one time: the
//  personal rows do not change, and later personal edits do not reach the group. Every copy gets a
//  new uuid, so the sync triggers send it to the group like any new row.
//
//  Wallets come too, with their entries and budgets: the group gets its own wallets in the same
//  currencies. Transfers, split parts and repeats keep their links, between the copies only, so a
//  delete in the group never touches a personal row. The main balance is matched by setting the
//  group's own adjusted balance, so no made-up income or expense appears.
//

import Foundation

enum GroupPersonalCopy {
    struct Summary: Equatable {
        var transactions = 0
        var budgets = 0
        var allocations = 0
        var cards = 0
        var wallets = 0
        var categories = 0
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
             WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0)
             UNION ALL
            SELECT 1 FROM Wallets WHERE shared_group_id = ? AND is_deleted = 0 LIMIT 1;
            """, [groupId, groupId]).isEmpty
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
        center.post(name: .walletDataChanged, object: nil)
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
        // Deleted rows come too (still deleted): they tell the series maker not to make them again.
        let transactions = try copy("Transactions", groupId: groupId, account: account, db: db,
                                    includingDeleted: true)
        let wallets = try copy("Wallets", groupId: groupId, account: account, db: db, includingDeleted: true)
        let entries = try copy("WalletEntries", groupId: groupId, account: account, db: db, includingDeleted: true)
        let walletBudgets = try copy("CurrencyBudgets", groupId: groupId, account: account, db: db, includingDeleted: true,
                                     skipping: "g.month_date = s.month_date AND g.currency = s.currency")
        let walletAllocations = try copy("CurrencyBudgetAllocations", groupId: groupId, account: account, db: db, includingDeleted: true)
        try relink(transactions: transactions, wallets: wallets, entries: entries, cards: cards,
                   statements: statements, db: db)
        for (table, rows) in [("CurrencyBudgets", Array(walletBudgets.values)), ("CurrencyBudgetAllocations", Array(walletAllocations.values))]
        where !WalletService.relinkPlans(table, rows: rows, wallets: wallets, db: db) { throw Failure.writeFailed(table) }
        let budgets = try copy("Budgets", groupId: groupId, account: account, db: db, includingDeleted: true,
                               skipping: "g.month_date = s.month_date")
        let allocations = try copy("BudgetAllocations", groupId: groupId, account: account, db: db,
                                   includingDeleted: true, skipping: "g.month_date = s.month_date AND g.category_key = s.category_key")
        // The custom categories the copies use come too, as the group's own (personal rows stay).
        let categories = try GroupCategoryCopies.ensure(groupId: groupId, account: account, db: db)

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
                       allocations: live("BudgetAllocations", allocations), cards: live("CreditCards", cards),
                       wallets: live("Wallets", wallets), categories: categories)
    }

    /// The wallet rows name each other by uuid: point every copy at the copies, or at nothing. A
    /// transfer gets one new id for its two sides, so the copy is its own transfer.
    private static func relink(transactions: [Int: Int], wallets: [Int: Int], entries: [Int: Int],
                               cards: [Int: Int], statements: [Int: Int], db: DBHelper) throws {
        func text(_ table: String, _ column: String, _ rowid: Int) -> String? {
            db.queryRows("SELECT \(column) AS v FROM \(table) WHERE rowid = ?;", [rowid]).first?["v"] as? String
        }
        func uuids(_ table: String, _ copies: [Int: Int]) -> [String: String] {
            var map: [String: String] = [:]
            for (old, new) in copies {
                if let from = text(table, "uuid", old), let to = text(table, "uuid", new) { map[from] = to }
            }
            return map
        }
        func set(_ table: String, _ column: String, _ value: String?, _ rowid: Int) throws {
            guard db.runStatement("UPDATE \(table) SET \(column) = ? WHERE rowid = ?;", [value, rowid])
            else { throw Failure.writeFailed(table) }
        }
        let walletIds = uuids("Wallets", wallets)
        let entryIds = uuids("WalletEntries", entries)
        let cardIds = uuids("CreditCards", cards)
        guard WalletService.relinkCards(Array(cards.values), wallets: walletIds, db: db) else { throw Failure.writeFailed("CreditCards") }
        let statementIds = uuids("CreditCardStatements", statements)
        var transfers: [String: String] = [:]
        func transfer(_ old: String) -> String {
            if let new = transfers[old] { return new }
            let new = UUID().uuidString
            transfers[old] = new
            return new
        }
        for (old, new) in transactions {
            if let id = text("Transactions", "wallet_transfer_uuid", old) {
                try set("Transactions", "wallet_transfer_uuid", transfer(id), new)
            }
        }
        for (old, new) in entries {
            // A split part belongs to the copy of its income.
            if let income = db.queryRows("SELECT split_of_tx_id AS v FROM WalletEntries WHERE rowid = ?;", [old])
                .first?["v"] as? Int {
                let copy = transactions[income]
                guard db.runStatement(
                    "UPDATE WalletEntries SET split_of_tx_id = ?, split_of_tx_uuid = ? WHERE rowid = ?;",
                    [copy, copy.flatMap { text("Transactions", "uuid", $0) }, new])
                else { throw Failure.writeFailed("WalletEntries") }
            }
            try set("WalletEntries", "wallet_uuid",
                    text("WalletEntries", "wallet_uuid", old).flatMap { walletIds[$0] } ?? "", new)
            if let id = text("WalletEntries", "transfer_uuid", old) {
                try set("WalletEntries", "transfer_uuid", transfer(id), new)
            }
            // A series is named after its first entry.
            if let id = text("WalletEntries", "series_uuid", old) {
                try set("WalletEntries", "series_uuid", entryIds[id] ?? transfer("series:" + id), new)
            }
            if let id = text("WalletEntries", "credit_card_uuid", old) {
                try set("WalletEntries", "credit_card_uuid", cardIds[id], new)
            }
            if let id = text("WalletEntries", "statement_uuid", old) {
                try set("WalletEntries", "statement_uuid", statementIds[id], new)
            }
        }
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
                        "sync_status", "import_batch_uuid", "wallet_transfer_uuid", "family_transfer"]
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
            // Which personal row each copy came from: the merge back updates that row.
            if let personalUuid = db.queryRows("SELECT uuid FROM \(table) WHERE rowid = ?;", [oldId]).first?["uuid"] as? String,
               let groupUuid = overrides[0].1 as? String {
                try GroupPersonalMerge.link(groupId: groupId, table: table, groupUuid: groupUuid,
                                            personalUuid: personalUuid, db: db)
            }
        }
        return map
    }
}
