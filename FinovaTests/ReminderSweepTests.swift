//
//  ReminderSweepTests.swift
//  FinovaTests
//
//  `ReminderSweep.check`: a reminder for a transaction that is gone or changed is removed
//  (Arthur 2026-12-16).
//

import XCTest
@testable import Finova

final class ReminderSweepTests: XCTestCase {
    private var db: DBHelper!
    private var path: URL!
    private let calendar = Calendar.current

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory.appendingPathComponent("ReminderSweep-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "0000aaaa")
    }

    override func tearDown() {
        db = nil
        try? FileManager.default.removeItem(at: path)
        super.tearDown()
    }

    private let day = Date(timeIntervalSince1970: 1_893_456_000)  // 2030-01-01

    @discardableResult
    private func row(_ title: String, amount: Int = 5000, date: Date? = nil, parent: Int? = nil,
                     installment: Int? = nil, recurring: Bool = false) -> Int {
        let at = Int((date ?? day).timeIntervalSince1970)
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, is_recurring,
                                      parent_transaction_id, installment_number, uuid)
            VALUES (?, 'food', 'expense', ?, ?, ?, ?, ?, ?, ?);
            """, [title, amount, at, at, recurring ? 1 : 0, parent, installment, UUID().uuidString]))
        return db.queryRows("SELECT MAX(id) AS id FROM Transactions;", []).first?["id"] as? Int ?? -1
    }

    private func reminder(_ id: Int, title: String, amount: Int = 5000, date: Date? = nil) -> PendingReminder {
        PendingReminder(id: "transaction_\(id)",
                        body: ReminderSweep.expectedBody(amount: amount, title: title, isIncome: false),
                        userInfo: ["transactionId": id, "date": (date ?? day).timeIntervalSince1970])
    }

    func testAReminderOfAMatchingRowStays() {
        let id = row("Gym")
        XCTAssertEqual(ReminderSweep.check([reminder(id, title: "Gym")], db: db), ReminderSweepResult())
    }

    func testAReminderOfAGoneOrDeletedRowIsRemoved() {
        let deleted = row("Gym")
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [deleted]))
        let result = ReminderSweep.check([reminder(deleted, title: "Gym"), reminder(99_999, title: "Ghost")], db: db)
        XCTAssertEqual(result.remove, ["transaction_\(deleted)", "transaction_99999"])
        XCTAssertTrue(result.rescheduleIds.isEmpty, "nothing to schedule for a gone row")
    }

    func testAChangedRowGetsANewReminder() {
        let moved = row("Gym", date: day.addingTimeInterval(3 * 86_400))
        let repriced = row("Rent", amount: 9900)
        let renamed = row("Netflix")
        let result = ReminderSweep.check([reminder(moved, title: "Gym"), reminder(repriced, title: "Rent"),
                                          reminder(renamed, title: "Old name")], db: db)
        XCTAssertEqual(result.remove.count, 3)
        XCTAssertEqual(Set(result.rescheduleIds), [moved, repriced, renamed])
    }

    func testAFarOffDayReminderFollowsItsRow() {
        let id = row("Trip")
        let start = calendar.startOfDay(for: day).timeIntervalSince1970
        let keep = PendingReminder(id: "day_\(start)", body: "", userInfo: ["transactionId": id])
        XCTAssertTrue(ReminderSweep.check([keep], db: db).remove.isEmpty)
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [id]))
        XCTAssertEqual(ReminderSweep.check([keep], db: db).remove, [keep.id])
    }

    func testAMonthBucketGoesWithItsLastRowAndIsMadeAgainWhenARowLeaves() {
        let parent = row("Sofa")
        let first = row("Sofa 1/3", parent: parent, installment: 1)
        row("Sofa 2/3", parent: parent, installment: 2)
        let month = SyncNotificationPlan.monthKey(day, calendar: calendar)
        let bucket = PendingReminder(id: "installment_month_\(month)", body: "", userInfo: ["installmentCount": 2])
        XCTAssertEqual(ReminderSweep.check([bucket], db: db), ReminderSweepResult(), "two rows, counted two")

        XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [first]))
        let fewer = ReminderSweep.check([bucket], db: db)
        XCTAssertEqual(fewer.remove, [bucket.id])
        XCTAssertEqual(fewer.installmentParents, [parent], "the month is made again from the row left")

        XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE parent_transaction_id = ?;", [parent]))
        let none = ReminderSweep.check([bucket], db: db)
        XCTAssertEqual(none.remove, [bucket.id])
        XCTAssertTrue(none.installmentParents.isEmpty)
    }

    /// The monthly job gives series rows their own reminder too (TransactionNotificationManager
    /// `scheduleAllTransactionNotifications`): a matching one stays, and so does a bucket that
    /// counts fewer rows than the month has (another series shares the month).
    func testValidSeriesRemindersStay() {
        let parent = row("Sofa")
        let child = row("Sofa 1/3", parent: parent, installment: 1)
        let other = row("TV")
        row("TV 1/2", parent: other, installment: 1)
        XCTAssertEqual(ReminderSweep.check([reminder(child, title: "Sofa 1/3")], db: db), ReminderSweepResult())
        let monthOfOne = PendingReminder(id: "installment_month_\(SyncNotificationPlan.monthKey(day, calendar: calendar))",
                                         body: "", userInfo: ["installmentCount": 1])
        XCTAssertEqual(ReminderSweep.check([monthOfOne], db: db), ReminderSweepResult())

    }

    func testOtherRemindersAreLeftAlone() {
        let other = PendingReminder(id: "statement_due_12", body: "x", userInfo: [:])
        XCTAssertEqual(ReminderSweep.check([other], db: db), ReminderSweepResult())
    }
}
