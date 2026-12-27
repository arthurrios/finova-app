//
//  GroupPersonalCopyTests.swift
//  FinovaTests
//
//  A group can start from the owner's personal data: a copy, one time, with its links pointing at
//  the copies. And the personal adjusted balance never counts in a group.
//

import SQLite3
import XCTest
@testable import Finova

final class GroupPersonalCopyTests: XCTestCase {
    private let me = "uid-me"
    private let group = "group-copy"
    private var db: DBHelper!
    private var path: URL!
    private let month = Date().monthAnchor

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersonalCopy-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "device-me")
        XCTAssertTrue(GroupSpaceStore.save(FamilyGroup(id: group, name: "Casa", ownerUid: me, ownerName: "Me"),
                                           db: db, account: me))
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        super.tearDown()
    }

    private func insertTx(_ title: String, uuid: String, parent: Int? = nil) -> Int {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date,
                                      user_id, parent_transaction_id, parent_transaction_uuid)
            VALUES (?, ?, 'market', 'expense', 1000, ?, ?, ?, ?, ?);
            """, [uuid, title, Int(Date().timeIntervalSince1970), month, me, parent,
                  parent == nil ? nil : "p-head"]))
        return db.queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int ?? 0
    }

    private func count(_ table: String, group: String?) -> Int {
        let filter = group == nil ? "shared_group_id IS NULL" : "shared_group_id = '\(group!)'"
        return db.queryRows("SELECT COUNT(*) AS n FROM \(table) WHERE \(filter);", []).first?["n"] as? Int ?? -1
    }

    func testCopyKeepsPersonalRowsAndPointsLinksAtTheCopies() throws {
        let head = insertTx("head", uuid: "p-head")
        _ = insertTx("part", uuid: "p-part", parent: head)
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Budgets (uuid, month_date, amount, user_id) VALUES ('b1', ?, 100, ?);
            """, [month, me]))

        let summary = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)

        XCTAssertEqual(summary.transactions, 2)
        XCTAssertEqual(summary.budgets, 1)
        XCTAssertEqual(count("Transactions", group: nil), 2)
        XCTAssertEqual(count("Transactions", group: group), 2)
        let copies = db.queryRows("""
            SELECT c.title AS title, h.title AS head, h.shared_group_id AS headGroup, c.uuid AS uuid,
                   c.parent_transaction_uuid AS parentUuid, h.uuid AS headUuid
              FROM Transactions c JOIN Transactions h ON h.id = c.parent_transaction_id
             WHERE c.shared_group_id = ?;
            """, [group])
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(copies.first?["headGroup"] as? String, group)
        XCTAssertEqual(copies.first?["parentUuid"] as? String, copies.first?["headUuid"] as? String)
        XCTAssertNotEqual(copies.first?["uuid"] as? String, "p-part")
    }

    /// Copy back (merge): a copied row updates its personal row, a new group row is added with its
    /// links pointed at personal, a row deleted in the group stays in personal, the group keeps all.
    func testMergeBackUpdatesCopiedRowsAddsNewOnesAndDeletesNothing() throws {
        let head = insertTx("head", uuid: "p-head")
        _ = insertTx("part", uuid: "p-part", parent: head)
        _ = insertTx("gone", uuid: "p-gone")
        _ = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)

        // In the group: edit the head, delete "gone", add a new child of the head.
        XCTAssertTrue(db.runStatement("""
            UPDATE Transactions SET title = 'head edited', amount = 2500 WHERE shared_group_id = ? AND title = 'head';
            """, [group]))
        XCTAssertTrue(db.runStatement(
            "UPDATE Transactions SET is_deleted = 1 WHERE shared_group_id = ? AND title = 'gone';", [group]))
        let groupHead = db.queryRows("SELECT id, uuid FROM Transactions WHERE shared_group_id = ? AND title = 'head edited';",
                                     [group]).first
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id,
                                      shared_group_id, created_by_uid, parent_transaction_id, parent_transaction_uuid)
            VALUES ('g-new', 'new child', 'market', 'expense', 700, ?, ?, ?, ?, 'uid-other', ?, ?);
            """, [Int(Date().timeIntervalSince1970), month, me, group, groupHead?["id"], groupHead?["uuid"]]))
        let groupCount = count("Transactions", group: group)

        let summary = try GroupPersonalMerge.mergeRows(groupId: group, account: me, db: db)

        XCTAssertEqual(summary.updated, 2, "head and part came from personal")
        XCTAssertEqual(summary.added, 1)
        let personal = db.queryRows("""
            SELECT title, amount, uuid, parent_transaction_id AS p, parent_transaction_uuid AS pu,
                   (is_deleted IS NULL OR is_deleted = 0) AS alive
              FROM Transactions WHERE shared_group_id IS NULL ORDER BY title;
            """, [])
        let byTitle = Dictionary(uniqueKeysWithValues: personal.map { ($0["title"] as? String ?? "", $0) })
        XCTAssertEqual(byTitle["head edited"]?["uuid"] as? String, "p-head", "the personal row is updated in place")
        XCTAssertEqual(byTitle["head edited"]?["amount"] as? Int, 2500)
        XCTAssertEqual(byTitle["gone"]?["alive"] as? Int, 1, "a group delete never deletes in personal")
        XCTAssertEqual(byTitle["new child"]?["p"] as? Int, head, "the new row points at the personal head")
        XCTAssertEqual(byTitle["new child"]?["pu"] as? String, "p-head")
        XCTAssertNotEqual(byTitle["new child"]?["uuid"] as? String, "g-new")
        XCTAssertEqual(personal.count, 4)
        XCTAssertEqual(count("Transactions", group: group), groupCount, "the group does not change")

        // A second merge (from the (i) screen, then again before a delete) adds nothing.
        let personalCount = count("Transactions", group: nil)
        let second = try GroupPersonalMerge.mergeRows(groupId: group, account: me, db: db)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.updated, 3)
        XCTAssertEqual(count("Transactions", group: nil), personalCount)

        // Without links (an older copy, or a removed group): rows are added, never matched.
        GroupPersonalMerge.forgetLinks(groupId: group, db: db)
        let again = try GroupPersonalMerge.mergeRows(groupId: group, account: me, db: db)
        XCTAssertEqual(again.updated, 0)
        XCTAssertEqual(again.added, 3)
    }

    /// The sync engine sends a row when the triggers stamped it in SyncFieldState.
    func testEveryCopyIsStampedForSync() throws {
        _ = insertTx("one", uuid: "p-one")
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Budgets (uuid, month_date, amount, user_id) VALUES ('b1', ?, 100, ?);
            """, [month, me]))
        XCTAssertTrue(db.runStatement("""
            INSERT INTO BudgetAllocations (uuid, month_date, category_key, allocated_amount, user_id)
            VALUES ('a1', ?, 'market', 500, ?);
            """, [month, me]))
        XCTAssertTrue(db.runStatement("""
            INSERT INTO CreditCards (uuid, name, last_four_digits, card_brand, closing_day, due_day,
                                     credit_limit, card_color, user_id, created_at, updated_at)
            VALUES ('c1', 'Card', '1234', 'visa', 1, 10, 1000, 'blue', ?, 0, 0);
            """, [me]))

        let summary = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)

        XCTAssertEqual([summary.transactions, summary.budgets, summary.allocations, summary.cards], [1, 1, 1, 1])
        for table in ["Transactions", "Budgets", "BudgetAllocations", "CreditCards"] {
            let stamped = db.queryRows("""
                SELECT COUNT(DISTINCT t.uuid) AS n FROM \(table) t JOIN SyncFieldState f ON f.uuid = t.uuid
                 WHERE t.shared_group_id = ?;
                """, [group]).first?["n"] as? Int
            XCTAssertEqual(stamped, 1, table)
        }
    }

    func testAMemberWhoIsNotTheOwnerCannotCopy() {
        _ = insertTx("one", uuid: "p-one")
        XCTAssertThrowsError(try GroupPersonalCopy.copyRows(groupId: group, account: "uid-other", db: db))
        XCTAssertEqual(count("Transactions", group: group), 0)
    }

    /// A phone that already had groups gets the new column, and its changes are stamped for sync.
    func testAnOlderGroupsTableGetsTheBalanceColumnWithItsTriggers() throws {
        let old = FileManager.default.temporaryDirectory
            .appendingPathComponent("OldGroups-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: old.path + suffix) } }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(old.path, &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, """
            CREATE TABLE FamilyGroups (uuid TEXT PRIMARY KEY NOT NULL, name TEXT, currency TEXT, owner_uid TEXT,
                created_at INTEGER, is_deleted INTEGER NOT NULL DEFAULT 0, shared_group_id TEXT, user_id TEXT,
                ck_zone_owner TEXT);
            INSERT INTO FamilyGroups (uuid, name, owner_uid, shared_group_id) VALUES ('old', 'Casa', 'uid-me', 'old');
            INSERT INTO FamilyGroups (uuid, name, owner_uid, shared_group_id) VALUES ('kept', 'Viagem', 'uid-me', 'kept');
            CREATE TABLE SyncExtraFields (tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL,
                value TEXT NOT NULL, PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID;
            INSERT INTO SyncExtraFields VALUES ('groups', 'kept', 'balance_offset', '[-4500]');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)

        let upgraded = DBHelper(path: old, syncDeviceId: "device-me")
        // A value the older build received and kept aside becomes the group's balance.
        XCTAssertEqual(GroupSpaceStore.balanceOffset(groupId: "kept", db: upgraded), -4500)
        XCTAssertTrue(upgraded.queryRows("SELECT 1 AS ok FROM SyncExtraFields WHERE tbl = 'groups';", []).isEmpty)
        XCTAssertTrue(GroupSpaceStore.setBalanceOffset(700, groupId: "old", db: upgraded))

        XCTAssertEqual(GroupSpaceStore.balanceOffset(groupId: "old", db: upgraded), 700)
        XCTAssertFalse(upgraded.queryRows(
            "SELECT 1 AS ok FROM SyncFieldState WHERE tbl = 'groups' AND uuid = 'old' AND field = 'balance_offset';",
            []).isEmpty)
    }

    /// An occurrence the owner deleted stays deleted: the copy brings the deleted row, still deleted,
    /// so the series maker does not make that month again in the group.
    func testADeletedOccurrenceStaysDeletedInTheGroup() throws {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .month, value: -3, to: Date())!
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date,
                                      is_recurring, user_id)
            VALUES ('rent', 'rent', 'market', 'expense', 1000, ?, ?, 1, ?);
            """, [Int(start.timeIntervalSince1970), start.monthAnchor, me]))
        func series(_ scope: LedgerScope) {
            TransactionRepository.invalidateCache()
            let done = expectation(description: "series")
            // Kept alive: the manager holds itself weakly on its queue.
            let maker = RecurringTransactionManager(transactionRepo: TransactionRepository(db: db, scope: scope),
                                                    db: db)
            maker.materializeAllSeries { _ in done.fulfill() }
            wait(for: [done], timeout: 30)
            withExtendedLifetime(maker) {}
        }
        series(LedgerScope(groupId: nil, localUid: me))
        // The made rows carry whatever login the suite left behind: give them this test's owner.
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET user_id = ?;", [me]))
        XCTAssertTrue(db.runStatement("""
            UPDATE Transactions SET is_deleted = 1
             WHERE id = (SELECT id FROM Transactions WHERE parent_transaction_id IS NOT NULL ORDER BY date LIMIT 1);
            """, []))
        func live(_ group: String?) -> Int {
            let filter = group == nil ? "shared_group_id IS NULL" : "shared_group_id = '\(group!)'"
            return db.queryRows("""
                SELECT COUNT(*) AS n FROM Transactions WHERE \(filter) AND COALESCE(is_deleted, 0) = 0;
                """, []).first?["n"] as? Int ?? -1
        }
        let personal = live(nil)
        XCTAssertGreaterThan(personal, 3)

        let summary = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)
        series(LedgerScope(groupId: group, localUid: me))

        XCTAssertEqual(summary.transactions, personal)
        XCTAssertEqual(live(group), personal)
        XCTAssertEqual(count("Transactions", group: group), count("Transactions", group: nil))
    }

    func testASecondCopyIsRefused() throws {
        _ = insertTx("one", uuid: "p-one")
        _ = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)
        XCTAssertThrowsError(try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db))
        XCTAssertEqual(count("Transactions", group: group), 1)
    }

    func testAMonthTheGroupAlreadyBudgetedKeepsTheGroupsBudget() throws {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Budgets (uuid, month_date, amount, user_id) VALUES ('b1', ?, 100, ?);
            """, [month, me]))
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Budgets (uuid, month_date, amount, user_id, shared_group_id)
            VALUES ('g1', ?, 999, ?, ?);
            """, [month, me, group]))

        let summary = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)

        XCTAssertEqual(summary.budgets, 0)
        XCTAssertEqual(count("Budgets", group: group), 1)
    }

    func testThePersonalAdjustedBalanceDoesNotCountInAGroup() {
        let savedUid = UIDUserDefaultsManager.shared.currentUserUID
        let uid = "uid-offset-\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = uid
        UIDUserDefaultsManager.shared.setCurrentUserBalanceOffset(23_000_000, syncs: false)
        defer {
            UserDefaults.standard.removeObject(forKey: "balanceOffset_\(uid)")
            UserDefaults.standard.removeObject(forKey: "balanceOffset_\(uid)_localTs")
            UIDUserDefaultsManager.shared.currentUserUID = savedUid
        }
        func ledger(_ scope: LedgerScope) -> TransactionLedgerService {
            TransactionLedgerService(transactionRepo: TransactionRepository(db: db, scope: scope),
                                     statementUserId: { nil })
        }

        XCTAssertEqual(ledger(LedgerScope(groupId: group, localUid: uid)).balanceAsOf(transactions: []), 0)
        XCTAssertEqual(ledger(LedgerScope(groupId: nil, localUid: uid)).balanceAsOf(transactions: []), 23_000_000)

        // The owner's adjustment counts in the group only, and is stamped for sync.
        XCTAssertTrue(GroupSpaceStore.setBalanceOffset(500, groupId: group, db: db))
        XCTAssertEqual(ledger(LedgerScope(groupId: group, localUid: uid)).balanceAsOf(transactions: []), 500)
        XCTAssertEqual(ledger(LedgerScope(groupId: nil, localUid: uid)).balanceAsOf(transactions: []), 23_000_000)
        let stamped = db.queryRows("""
            SELECT 1 AS ok FROM SyncFieldState WHERE tbl = 'groups' AND uuid = ? AND field = 'balance_offset';
            """, [group])
        XCTAssertFalse(stamped.isEmpty)
    }

    /// A dollar salary split to a dollar wallet, plus a plain transfer: the group shows what the
    /// personal list shows, with the same balance and the same spending.
    func testSplitIncomeAndWalletTransfersCopyLikeThePersonalList() throws {
        let savedUid = UIDUserDefaultsManager.shared.currentUserUID
        UIDUserDefaultsManager.shared.currentUserUID = me
        let suite = "copy-wallet-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            UIDUserDefaultsManager.shared.currentUserUID = savedUid
            defaults.removePersistentDomain(forName: suite)
            TransactionRepository.invalidateCache()
        }
        let me = self.me
        let wallets = WalletService(db: db, mainCurrency: { "BRL" }, user: { me }, defaults: defaults)
        let usd = try wallets.createWallet(name: "BTG", currency: "USD", openingBalanceMinor: 0)
        let now = Date()
        TransactionRepository.invalidateCache()
        try TransactionRepository(db: db, scope: LedgerScope(groupId: nil, localUid: me)).insertTransaction(
            TransactionModel(title: "Salary", category: TransactionCategory.salary.key, amount: 2_800_000,
                             type: "income", dateTimestamp: Int(now.timeIntervalSince1970),
                             budgetMonthDate: month))
        let salary = try XCTUnwrap(db.fetchSingleInt("SELECT MAX(id) FROM Transactions;"))
        XCTAssertTrue(db.runStatement(
            "UPDATE Transactions SET fx_currency = 'USD', fx_amount = 500000 WHERE id = ?;", [salary]))
        try wallets.saveSplit(incomeId: salary,
                              parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
        _ = try wallets.transfer(from: .main, to: .wallet(usd.uuid), sentMinor: 100_000,
                                 receivedMinor: 18_000, date: now)
        _ = insertTx("market", uuid: "p-market")
        let walletBalance = wallets.balance(walletUuid: usd.uuid)

        _ = try GroupPersonalCopy.copyRows(groupId: group, account: me, db: db)

        let personal = LedgerScope(groupId: nil, localUid: me)
        let shared = LedgerScope(groupId: group, localUid: me)
        let rows = db.queryRows("""
            SELECT type, amount, fx_amount FROM Transactions WHERE shared_group_id = ? ORDER BY amount;
            """, [group])
        XCTAssertEqual(rows.compactMap { $0["amount"] as? Int }, [1_000, 100_000, 1_120_000, 2_800_000],
                       "every row, as the personal account has it")

        // The group has its own dollar wallet with the same money, and its own links.
        let inGroup = db.queryRows("SELECT uuid FROM Wallets WHERE shared_group_id = ?;", [group])
        XCTAssertEqual(inGroup.count, 1)
        let groupWallet = try XCTUnwrap(inGroup.first?["uuid"] as? String)
        XCTAssertNotEqual(groupWallet, usd.uuid)
        XCTAssertEqual(wallets.balance(walletUuid: groupWallet), walletBalance)
        let crossed = db.queryRows("""
            SELECT 1 AS x FROM WalletEntries e JOIN Transactions t
                ON t.wallet_transfer_uuid = e.transfer_uuid OR t.id = e.split_of_tx_id
             WHERE IFNULL(e.shared_group_id, '') != IFNULL(t.shared_group_id, '');
            """, [])
        XCTAssertTrue(crossed.isEmpty, "no copy points at a personal row, and no personal row at a copy")

        func figures(_ scope: LedgerScope) -> (balance: Int, used: Int) {
            TransactionRepository.invalidateCache()
            let ledger = TransactionLedgerService(
                transactionRepo: TransactionRepository(db: db, scope: scope), statementUserId: { nil })
            return (ledger.balanceAsOf(), ledger.calculateMonthlyData(for: 0...0).first?.usedValue ?? -1)
        }
        XCTAssertEqual(figures(shared).balance, figures(personal).balance)
        XCTAssertEqual(figures(personal).used, 1_000)
        XCTAssertEqual(figures(shared).used, 1_000, "a transfer is not spending in the group either")

        let follows = BudgetFollowsIncomeService(
            defaults: defaults, transactionRepo: TransactionRepository(db: db, scope: personal), db: db,
            userKey: { me })
        XCTAssertEqual(follows.walletTransfersOutByMonth()[month], 1_220_000,
                       "the group copy does not leave the personal income twice")

        // Deleting the copied transfer in the group does not touch the owner's wallet.
        TransactionRepository.invalidateCache()
        let groupRepo = TransactionRepository(db: db, scope: shared)
        let copy = try XCTUnwrap(db.queryRows(
            "SELECT id FROM Transactions WHERE shared_group_id = ? AND amount = 100000;", [group])
            .first?["id"] as? Int)
        try groupRepo.delete(id: copy)
        XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), walletBalance)
        XCTAssertEqual(wallets.balance(walletUuid: groupWallet), walletBalance - 18_000)
    }

    /// Wallets made in a group stay in it; the personal ones stay out. Only the owner makes wallets.
    func testAGroupHasItsOwnWalletsAndOnlyTheOwnerMakesThem() throws {
        let saved = ActiveSpace.shared
        let suite = "group-wallet-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            ActiveSpace.shared = saved
            defaults.removePersistentDomain(forName: suite)
            TransactionRepository.invalidateCache()
        }
        let db: DBHelper = self.db
        var login = me
        let space = ActiveSpace(db: db, defaults: defaults, account: { login }, isHydrated: { _, _ in true })
        ActiveSpace.shared = space
        let wallets = WalletService(db: db, mainCurrency: { "BRL" }, user: { login }, defaults: defaults,
                                    space: space)
        let mine = try wallets.createWallet(name: "Mine", currency: "USD", openingBalanceMinor: 100)
        try wallets.setBudget(currency: "USD", month: month, amount: 111)

        XCTAssertTrue(space.switchTo(.group(group)))
        XCTAssertTrue(wallets.wallets().isEmpty)
        XCTAssertNil(wallets.budgetAmount(currency: "USD", month: month))
        let shared = try wallets.createWallet(name: "Trip", currency: "USD", openingBalanceMinor: 0)
        try wallets.setBudget(currency: "USD", month: month, amount: 222)
        try wallets.createAllocation(currency: "USD", month: month, categoryKey: "market", amount: 10, isRecurring: true)
        _ = try wallets.transfer(from: .main, to: .wallet(shared.uuid), sentMinor: 5_000,
                                 receivedMinor: 900, date: Date())
        XCTAssertEqual(wallets.wallets().map(\.name), ["Trip"])
        XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month), 222)
        XCTAssertEqual(count("Transactions", group: group), 1, "the reais leave the group's money")
        XCTAssertEqual(count("Transactions", group: nil), 0)
        XCTAssertEqual(count("WalletEntries", group: group), 1)
        // What sync sends: the group's wallet rows go to the group, never to the personal space.
        let groupStore = GroupSpaceStore.syncStore(db: db, account: me, groupId: group, backup: { _ in true })
        let personalStore = DatabaseSyncStore(db: db, account: me, backup: { _ in true })
        let key = SyncRowKey(table: "wallets", id: shared.uuid)
        XCTAssertNotNil(groupStore.row(key))
        XCTAssertNil(personalStore.row(key))
        XCTAssertNil(groupStore.row(SyncRowKey(table: "wallets", id: mine.uuid)))
        let walletTables: Set = ["wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations"]
        XCTAssertEqual(Set(groupStore.allRows().keys.map(\.table)).intersection(walletTables), walletTables)
        let personalKeys = Set(personalStore.allRows().keys)
        XCTAssertTrue(personalKeys.isDisjoint(with: groupStore.allRows().keys), "no group row is personal")

        XCTAssertTrue(space.switchTo(.personal))
        XCTAssertEqual(wallets.wallets().map(\.name), ["Mine"])
        XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month), 111)

        // A member: no new wallet, no delete of the group's one.
        var casa = try XCTUnwrap(GroupSpaceStore.load(groupId: group, db: db))
        casa.members.append(GroupMember(uid: "uid-ana", name: "Ana"))
        XCTAssertTrue(GroupSpaceStore.save(casa, db: db, account: me))
        login = "uid-ana"
        XCTAssertTrue(space.switchTo(.group(group)))
        XCTAssertThrowsError(try wallets.createWallet(name: "No", currency: "EUR", openingBalanceMinor: 0))
        XCTAssertThrowsError(try wallets.deleteWallet(uuid: shared.uuid))
        XCTAssertEqual(wallets.wallets().map(\.name), ["Trip"])

        // Leaving or deleting the group takes its wallet rows off this phone, and only those.
        try GroupLocalStore.removeGroupLocally(groupId: group, account: "uid-ana", db: db,
                                               backup: { _ in true }, reason: "test")
        for table in ["Wallets", "WalletEntries", "CurrencyBudgets", "CurrencyBudgetAllocations"] {
            XCTAssertEqual(count(table, group: group), 0, table)
        }
        XCTAssertEqual(count("Wallets", group: nil), 1)
        XCTAssertEqual(count("CurrencyBudgets", group: nil), 1)
    }

    /// A group can have a wallet in reais too (2.0: any currency). Its "R$ wallets" budget is the
    /// group's own row (shared_group_id), never mixed with the personal R$ wallets budget.
    func testAGroupRealWalletKeepsItsOwnRealWalletsBudget() throws {
        let saved = ActiveSpace.shared
        let suite = "group-brl-wallet-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            ActiveSpace.shared = saved
            defaults.removePersistentDomain(forName: suite)
            TransactionRepository.invalidateCache()
        }
        let db: DBHelper = self.db
        let login = me
        let space = ActiveSpace(db: db, defaults: defaults, account: { login }, isHydrated: { _, _ in true })
        ActiveSpace.shared = space
        let wallets = WalletService(db: db, mainCurrency: { "BRL" }, user: { login }, defaults: defaults,
                                    space: space)
        _ = try wallets.createWallet(name: "Nubank", currency: "BRL", openingBalanceMinor: 100)
        try wallets.setBudget(currency: "BRL", month: month, amount: 111)

        XCTAssertTrue(space.switchTo(.group(group)))
        XCTAssertNil(wallets.budgetAmount(currency: "BRL", month: month), "the personal R$ budget stays out")
        let trip = try wallets.createWallet(name: "Trip", currency: "BRL", openingBalanceMinor: 0)
        try wallets.setBudget(currency: "BRL", month: month, amount: 222)
        _ = try wallets.transfer(from: .main, to: .wallet(trip.uuid), sentMinor: 5_000,
                                 receivedMinor: 5_000, date: Date())
        XCTAssertEqual(wallets.wallets().map(\.name), ["Trip"])
        XCTAssertEqual(wallets.balance(walletUuid: trip.uuid), 5_000, "reais move 1 = 1")
        XCTAssertEqual(wallets.budgetAmount(currency: "BRL", month: month), 222)
        XCTAssertEqual(wallets.budgetCurrencies(since: month), [BudgetKey.mainWallets("BRL")])
        XCTAssertEqual(count("Transactions", group: group), 1, "the reais leave the group's money")
        XCTAssertEqual(count("Transactions", group: nil), 0)
        let rows = db.queryRows("""
            SELECT amount, shared_group_id FROM CurrencyBudgets WHERE currency = 'BRL' AND is_deleted = 0
             ORDER BY amount;
            """, [])
        XCTAssertEqual(rows.compactMap { $0["amount"] as? Int }, [111, 222])
        XCTAssertNil(rows.first?["shared_group_id"] as? String)
        XCTAssertEqual(rows.last?["shared_group_id"] as? String, group)

        XCTAssertTrue(space.switchTo(.personal))
        XCTAssertEqual(wallets.wallets().map(\.name), ["Nubank"])
        XCTAssertEqual(wallets.budgetAmount(currency: "BRL", month: month), 111)
    }
}
