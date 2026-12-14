//
//  GroupChangeLogTests.swift
//  FinovaTests
//
//  The timeline of a group transaction keeps every change with its old and new values.
//

import XCTest
@testable import Finova

final class GroupChangeLogTests: XCTestCase {
    private var dir: URL!
    private var db: DBHelper!
    private let me = "uid-me"
    private let group = "group-log"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = DBHelper(path: dir.appendingPathComponent("AppFinance.sqlite"), syncDeviceId: "dev00001")
        XCTAssertNil(db.initializationError)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func insertGroupRow() -> String {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id,
                                      shared_group_id, created_by_uid, has_installments)
            VALUES ('row-1', 'Market', 'market', 'expense', 1000, 1797217200, 1797217200, ?, ?, ?, NULL);
            """, [me, group, me]))
        return "row-1"
    }

    func testTwoAmountEditsAreTwoChangesWithValuesAndNoFalseInstallmentsChange() {
        let uuid = insertGroupRow()
        // The edit form writes has_installments 0 over NULL: that is not a change.
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 1200, has_installments = 0 WHERE uuid = ?;", [uuid]))
        XCTAssertTrue(db.runStatement("UPDATE GroupChangeLog SET at_ms = at_ms - 60000;", []))  // a minute earlier
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 1500 WHERE uuid = ?;", [uuid]))

        let lines = GroupChangeLog.lines(uuid: uuid, db: db)
        XCTAssertEqual(lines.map(\.field), ["amount", "amount"])
        XCTAssertEqual(lines.map(\.old), ["1000", "1200"])
        XCTAssertEqual(lines.map(\.new), ["1200", "1500"])
        XCTAssertEqual(lines.first?.device, db.syncDeviceId)

        var fg = FamilyGroup(id: group, name: "Casa", ownerUid: me, ownerName: "Arthur")
        fg.members[0].deviceIds = [db.syncDeviceId]
        let base = GroupRowHistory(addedBy: nil, addedAt: nil, changes: [])
        let history = GroupRowHistoryReader.withLog(base, lines: lines, group: fg, me: me)
        XCTAssertEqual(history.changes.count, 2, "two edits, oldest last (newest first)")
        XCTAssertEqual(history.changes[0].values, [.init(field: "amount", old: "1200", new: "1500")])
        XCTAssertEqual(history.changes[1].values, [.init(field: "amount", old: "1000", new: "1200")])
        XCTAssertTrue(history.changes[0].who.isMe)
        XCTAssertEqual(history.firstValues["amount"], .some("1000"), "the amount it was added with")
    }

    func testInboundApplyIsNotLoggedByTheTriggerButByRecord() {
        let uuid = insertGroupRow()
        XCTAssertTrue(db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []))
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 9999 WHERE uuid = ?;", [uuid]))
        XCTAssertTrue(db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []))
        XCTAssertTrue(GroupChangeLog.lines(uuid: uuid, db: db).isEmpty)

        var before = SyncRowState(); before.values = ["amount": .int(1000), "title": .text("Market"), "has_installments": .null]
        var after = SyncRowState(); after.values = ["amount": .int(9999), "title": .text("Market"), "has_installments": .bool(false)]
        after.clocks["amount"] = HybridLogicalClock("0001797256441260-0000-b51e461b")
        let key = SyncRowKey(table: "transactions", id: uuid)
        var run = GroupRunChanges(groupId: group, account: me, changed: [key], makers: [key: "uid-other"], wasFirstPull: false)
        run.before = [key: before]
        run.after = [key: after]
        GroupChangeLog.record(run, db: db)

        let lines = GroupChangeLog.lines(uuid: uuid, db: db)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.field, "amount")
        XCTAssertEqual(lines.first?.whoUid, "uid-other")
        XCTAssertEqual(lines.first?.old, "1000")
        XCTAssertEqual(lines.first?.new, "9999")
        XCTAssertEqual(lines.first?.atMillis, 1797256441260)
    }

    func testTheEditSaveKeepsNullFlagsSoNoClockIsStamped() throws {
        let uuid = insertGroupRow()
        let id = try XCTUnwrap(db.queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int)
        let before = db.queryRows("SELECT clock FROM SyncFieldState WHERE tbl = 'transactions' AND uuid = ? AND field = 'has_installments';", [uuid]).first?["clock"] as? String
        try db.updateTransaction(TransactionModel(id: id, title: "Market", category: "market", amount: 1300,
                                                  type: "expense", dateTimestamp: 1797217200,
                                                  budgetMonthDate: 1797217200, hasInstallments: false))
        let row = db.queryRows("SELECT amount, has_installments FROM Transactions WHERE uuid = ?;", [uuid]).first
        XCTAssertEqual(row?["amount"] as? Int, 1300)
        XCTAssertNil(row?["has_installments"] as? Int, "NULL stays NULL")
        let after = db.queryRows("SELECT clock FROM SyncFieldState WHERE tbl = 'transactions' AND uuid = ? AND field = 'has_installments';", [uuid]).first?["clock"] as? String
        XCTAssertEqual(before, after, "no new clock for the flag")
    }

    func testAMonthGetsItsParentUuidInTheSameWrite() throws {
        _ = insertGroupRow()
        let head = try XCTUnwrap(db.queryRows("SELECT id FROM Transactions WHERE uuid = 'row-1';", []).first?["id"] as? Int)
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET parent_transaction_id = id, is_recurring = 1 WHERE uuid = 'row-1';", []))
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id,
                                      shared_group_id, parent_transaction_id)
            VALUES ('row-2', 'Market', 'market', 'expense', 1000, 1799895600, 1799895600, ?, ?, \(head));
            """, [me, group]))
        let rows = db.queryRows("SELECT uuid, parent_transaction_uuid AS p FROM Transactions ORDER BY uuid;", [])
        XCTAssertEqual(rows.map { $0["p"] as? String }, ["row-1", "row-1"], "the head points at itself, the month at the head")
        let clock = db.queryRows("SELECT clock FROM SyncFieldState WHERE uuid = 'row-2' AND field = 'parent_transaction_uuid';", []).first?["clock"] as? String
        XCTAssertNotNil(clock, "the link has a clock, so it travels with the first push")
    }

    func testPersonalRowsAreNotLogged() {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id)
            VALUES ('p-1', 'Gas', 'transport', 'expense', 500, 1797217200, 1797217200, ?);
            """, [me]))
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 700 WHERE uuid = 'p-1';", []))
        XCTAssertTrue(GroupChangeLog.lines(uuid: "p-1", db: db).isEmpty)
    }
}
