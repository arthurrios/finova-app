//
//  GroupPersonalMerge.swift
//  Finova
//
//  "Copy group data to my personal account" (Arthur, 2026-12-14, choice "Merge"): before a group
//  is deleted or left, its rows go into the person's personal space so the personal account is
//  not out of date.
//
//  - A backup of the database is made first.
//  - A group row that came from a personal row (the starting copy, `GroupPersonalCopy`) updates
//    that personal row: its values, not its links to other rows.
//  - Every other live group row is added to personal as a new row, with its links pointed at the
//    personal rows.
//  - Nothing in personal is deleted. A row deleted in the group stays in personal.
//  - The group does not change.
//
//  The links between a copy and its personal row live only on the phone that made the copy, in
//  `GroupCopyLinks` (not synced). Groups copied before 2026-12-14 have no links, so their rows
//  are all added.
//

import Foundation

enum GroupPersonalMerge {
    struct Summary: Equatable {
        var updated = 0
        var added = 0
    }

    enum Failure: Error {
        /// The group's first full pull is not done: a part of the group would be copied.
        case notHydrated
        case backupFailed
        case writeFailed(String)
    }

    // MARK: - Links

    private static func ensureLinks(_ db: DBHelper) throws {
        guard db.runStatement("""
            CREATE TABLE IF NOT EXISTS GroupCopyLinks (
                group_id TEXT NOT NULL, tbl TEXT NOT NULL, group_uuid TEXT NOT NULL,
                personal_uuid TEXT NOT NULL, PRIMARY KEY (group_id, tbl, group_uuid)
            ) WITHOUT ROWID;
            """, []) else { throw Failure.writeFailed("GroupCopyLinks") }
    }

    static func link(groupId: String, table: String, groupUuid: String, personalUuid: String,
                     db: DBHelper) throws {
        try ensureLinks(db)
        guard db.runStatement("""
            INSERT OR REPLACE INTO GroupCopyLinks (group_id, tbl, group_uuid, personal_uuid) VALUES (?, ?, ?, ?);
            """, [groupId, table, groupUuid, personalUuid]) else { throw Failure.writeFailed("link \(table)") }
    }

    /// The group is gone from this phone: its links go too.
    static func forgetLinks(groupId: String, db: DBHelper) {
        try? ensureLinks(db)
        db.runStatement("DELETE FROM GroupCopyLinks WHERE group_id = ?;", [groupId])
    }

    private static func linkedPersonalUuid(_ groupId: String, _ table: String, _ groupUuid: String,
                                           _ db: DBHelper) -> String? {
        db.queryRows("SELECT personal_uuid FROM GroupCopyLinks WHERE group_id = ? AND tbl = ? AND group_uuid = ?;",
                     [groupId, table, groupUuid]).first?["personal_uuid"] as? String
    }

    // MARK: - Merge

    /// The whole flow, on screen: personal is the active space afterwards.
    @MainActor
    @discardableResult
    static func run(groupId: String, account: String) throws -> Summary {
        guard ActiveSpace.shared.isHydrated(groupId, account) else { throw Failure.notHydrated }
        guard BackupService.shared.createBackup(tag: "pre-group-merge") != nil else { throw Failure.backupFailed }
        // Background passes work on the active space: they must not see a half-written merge.
        guard ActiveSpace.shared.switchTo(.personal) else { throw Failure.writeFailed("switch to personal") }
        defer { TransactionRepository.invalidateCache() }
        let summary = try mergeRows(groupId: groupId, account: account, db: .shared)
        TransactionRepository.invalidateCache()
        let center = NotificationCenter.default
        for name in [Notification.Name.transactionDataChanged, .budgetDataChanged, .allocationDataChanged,
                     .creditCardDataChanged, .walletDataChanged] {
            center.post(name: name, object: nil)
        }
        return summary
    }

    /// The rows only, in one database transaction.
    static func mergeRows(groupId: String, account: String, db: DBHelper = .shared) throws -> Summary {
        var summary = Summary()
        try ensureLinks(db)
        try db.inTransaction { summary = try write(groupId: groupId, account: account, db: db) }
        return summary
    }

    /// Columns that name another row. A linked personal row keeps its own.
    private static let linkColumns: Set<String> = Set(DBHelper.uuidFKRules.flatMap { [$0.intCol, $0.uuidCol] })
        .union(["wallet_uuid", "transfer_uuid", "wallet_transfer_uuid", "series_uuid", "split_of_tx_id",
                "split_of_tx_uuid", "accounts", "statement_uuid", "credit_card_uuid", "credit_card_id"])

    private static let notCopied: Set<String> = ["id", "uuid", "shared_group_id", "user_id", "created_by_uid",
                                                  "sync_status", "import_batch_uuid", "family_transfer"]

    private struct Moved {
        /// group rowid → personal rowid, linked rows included.
        var all: [Int: Int] = [:]
        /// group rowid → personal rowid, only the rows added now.
        var added: [Int: Int] = [:]
        var updated = 0
    }

    private static func write(groupId: String, account: String, db: DBHelper) throws -> Summary {
        let cards = try move("CreditCards", groupId, account, db)
        let statements = try move("CreditCardStatements", groupId, account, db)
        let transactions = try move("Transactions", groupId, account, db)
        let wallets = try move("Wallets", groupId, account, db)
        let entries = try move("WalletEntries", groupId, account, db)
        let currencyBudgets = try move("CurrencyBudgets", groupId, account, db,
                                       sameAs: "p.month_date = g.month_date AND p.currency = g.currency")
        let currencyAllocations = try move("CurrencyBudgetAllocations", groupId, account, db)
        let budgets = try move("Budgets", groupId, account, db, sameAs: "p.month_date = g.month_date")
        let allocations = try move("BudgetAllocations", groupId, account, db,
                                   sameAs: "p.month_date = g.month_date AND p.category_key = g.category_key")

        try relinkIntegerAndUuid(maps: ["CreditCards": cards, "CreditCardStatements": statements,
                                        "Transactions": transactions, "BudgetAllocations": allocations], db: db)
        try relinkWallets(transactions: transactions, wallets: wallets, entries: entries, cards: cards,
                          statements: statements, db: db)
        for (table, rows) in [("CurrencyBudgets", Array(currencyBudgets.added.values)), ("CurrencyBudgetAllocations", Array(currencyAllocations.added.values))]
        where !WalletService.relinkPlans(table, rows: rows, wallets: wallets.all, db: db) { throw Failure.writeFailed(table) }
        let all = [cards, statements, transactions, wallets, entries, currencyBudgets, currencyAllocations,
                   budgets, allocations]
        return Summary(updated: all.map(\.updated).reduce(0, +), added: all.map(\.added.count).reduce(0, +))
    }

    /// Moves one table's live group rows into personal.
    private static func move(_ table: String, _ groupId: String, _ account: String, _ db: DBHelper,
                             sameAs: String? = nil) throws -> Moved {
        let columns = db.queryRows("PRAGMA table_info(\(table));", []).compactMap { $0["name"] as? String }
        let kept = columns.filter { !notCopied.contains($0) && !$0.hasPrefix("ck_") }
        let values = kept.filter { !linkColumns.contains($0) }
        let alive = columns.contains("is_deleted") ? " AND (g.is_deleted IS NULL OR g.is_deleted = 0)" : ""
        var moved = Moved()
        for row in db.queryRows("SELECT g.rowid AS r, g.uuid AS u FROM \(table) g WHERE g.shared_group_id = ?\(alive);",
                                [groupId]) {
            guard let groupRow = row["r"] as? Int, let groupUuid = row["u"] as? String else { continue }
            // 1. The personal row it was copied from.
            if let personalUuid = linkedPersonalUuid(groupId, table, groupUuid, db),
               let personalRow = db.queryRows("""
                   SELECT rowid AS r FROM \(table) WHERE uuid = ? AND shared_group_id IS NULL AND user_id = ?;
                   """, [personalUuid, account]).first?["r"] as? Int {
                if !values.isEmpty {
                    let set = values.map { "\($0) = (SELECT \($0) FROM \(table) WHERE rowid = ?)" }
                    guard db.runStatement("UPDATE \(table) SET \(set.joined(separator: ", ")) WHERE rowid = ?;",
                                          values.map { _ in groupRow as Any } + [personalRow])
                    else { throw Failure.writeFailed(table) }
                }
                moved.all[groupRow] = personalRow
                moved.updated += 1
                continue
            }
            // 2. Personal already has that month (budgets): personal keeps its own.
            if let sameAs, !db.queryRows("""
                SELECT 1 AS ok FROM \(table) p, \(table) g WHERE g.rowid = ? AND p.shared_group_id IS NULL
                   AND p.user_id = ? AND \(sameAs);
                """, [groupRow, account]).isEmpty { continue }
            // 3. A new personal row.
            let newUuid = UUID().uuidString
            var names = kept + ["uuid", "user_id"]
            var params: [Any?] = [newUuid, account]
            if columns.contains("created_by_uid") { names.append("created_by_uid"); params.append(nil) }
            let selects = kept + params.map { _ in "?" }
            guard db.runStatement("""
                INSERT INTO \(table) (\(names.joined(separator: ", ")))
                SELECT \(selects.joined(separator: ", ")) FROM \(table) WHERE rowid = ?;
                """, params + [groupRow]), db.lastChangeCount == 1,
                  let personalRow = db.queryRows("SELECT rowid AS r FROM \(table) WHERE uuid = ?;", [newUuid])
                    .first?["r"] as? Int
            else { throw Failure.writeFailed(table) }
            // A second merge updates this row instead of adding it again.
            try link(groupId: groupId, table: table, groupUuid: groupUuid, personalUuid: newUuid, db: db)
            moved.all[groupRow] = personalRow
            moved.added[groupRow] = personalRow
        }
        return moved
    }

    /// The added rows still point at group rows: point them at the personal rows, or at nothing.
    private static func relinkIntegerAndUuid(maps: [String: Moved], db: DBHelper) throws {
        for rule in DBHelper.uuidFKRules {
            guard let own = maps[rule.table], let target = maps[rule.refTable] else { continue }
            for (groupRow, personalRow) in own.added {
                let source = db.queryRows(
                    "SELECT \(rule.intCol) AS i, \(rule.uuidCol) AS u FROM \(rule.table) WHERE rowid = ?;",
                    [groupRow]).first
                var oldTarget = source?["i"] as? Int
                if oldTarget == nil, let uuid = source?["u"] as? String {
                    oldTarget = db.queryRows("SELECT rowid AS r FROM \(rule.refTable) WHERE uuid = ?;", [uuid])
                        .first?["r"] as? Int
                }
                let newTarget = oldTarget.flatMap { target.all[$0] }
                let newUuid = newTarget.flatMap {
                    db.queryRows("SELECT uuid FROM \(rule.refTable) WHERE rowid = ?;", [$0]).first?["uuid"] as? String
                }
                guard db.runStatement(
                    "UPDATE \(rule.table) SET \(rule.intCol) = ?, \(rule.uuidCol) = ? WHERE rowid = ?;",
                    [newTarget, newUuid, personalRow])
                else { throw Failure.writeFailed(rule.table) }
            }
        }
    }

    /// The wallet links of the added rows, the same way `GroupPersonalCopy` does it forward.
    private static func relinkWallets(transactions: Moved, wallets: Moved, entries: Moved, cards: Moved,
                                      statements: Moved, db: DBHelper) throws {
        func text(_ table: String, _ column: String, _ rowid: Int) -> String? {
            db.queryRows("SELECT \(column) AS v FROM \(table) WHERE rowid = ?;", [rowid]).first?["v"] as? String
        }
        func uuids(_ table: String, _ moved: Moved) -> [String: String] {
            var map: [String: String] = [:]
            for (from, to) in moved.all {
                if let a = text(table, "uuid", from), let b = text(table, "uuid", to) { map[a] = b }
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
        guard WalletService.relinkCards(Array(cards.added.values), wallets: walletIds, db: db) else { throw Failure.writeFailed("CreditCards") }
        let statementIds = uuids("CreditCardStatements", statements)
        // A transfer whose side is already in personal keeps that side's transfer id.
        var transfers: [String: String] = [:]
        for (from, to) in transactions.all where transactions.added[from] == nil {
            if let a = text("Transactions", "wallet_transfer_uuid", from),
               let b = text("Transactions", "wallet_transfer_uuid", to) { transfers[a] = b }
        }
        for (from, to) in entries.all where entries.added[from] == nil {
            if let a = text("WalletEntries", "transfer_uuid", from),
               let b = text("WalletEntries", "transfer_uuid", to) { transfers[a] = b }
        }
        func transfer(_ old: String) -> String {
            if let new = transfers[old] { return new }
            let new = UUID().uuidString
            transfers[old] = new
            return new
        }
        for (from, to) in transactions.added {
            if let id = text("Transactions", "wallet_transfer_uuid", from) {
                try set("Transactions", "wallet_transfer_uuid", transfer(id), to)
            }
        }
        for (from, to) in entries.added {
            if let income = db.queryRows("SELECT split_of_tx_id AS v FROM WalletEntries WHERE rowid = ?;", [from])
                .first?["v"] as? Int {
                let copy = transactions.all[income]
                guard db.runStatement(
                    "UPDATE WalletEntries SET split_of_tx_id = ?, split_of_tx_uuid = ? WHERE rowid = ?;",
                    [copy, copy.flatMap { text("Transactions", "uuid", $0) }, to])
                else { throw Failure.writeFailed("WalletEntries") }
            }
            try set("WalletEntries", "wallet_uuid",
                    text("WalletEntries", "wallet_uuid", from).flatMap { walletIds[$0] } ?? "", to)
            if let id = text("WalletEntries", "transfer_uuid", from) {
                try set("WalletEntries", "transfer_uuid", transfer(id), to)
            }
            if let id = text("WalletEntries", "series_uuid", from) {
                try set("WalletEntries", "series_uuid", entryIds[id] ?? transfer("series:" + id), to)
            }
            if let id = text("WalletEntries", "credit_card_uuid", from) {
                try set("WalletEntries", "credit_card_uuid", cardIds[id], to)
            }
            if let id = text("WalletEntries", "statement_uuid", from) {
                try set("WalletEntries", "statement_uuid", statementIds[id], to)
            }
        }
    }
}
