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
}
