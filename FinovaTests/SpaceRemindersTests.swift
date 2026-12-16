//
//  SpaceRemindersTests.swift
//  FinovaTests
//
//  The "Reminders" switch per space (`SpaceReminders`, Arthur 2026-12-16): off takes the space's
//  reminders away, on brings them back. Paid-early rows get none. A month reminder covers every
//  series of that month.
//

import XCTest
@testable import Finova

final class SpaceRemindersTests: XCTestCase {
    private var db: DBHelper!
    private var path: URL!
    private let uid = "user-ana"
    private let groupId = "group-casa"
    private let day = Date(timeIntervalSince1970: 1_893_456_000)  // 2030-01-01

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory.appendingPathComponent("SpaceReminders-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "0000aaaa")
        let group = FamilyGroup(id: groupId, name: "Casa", ownerUid: uid, ownerName: "Ana")
        XCTAssertTrue(GroupSpaceStore.save(group, db: db, account: uid))
    }

    override func tearDown() {
        db = nil
        try? FileManager.default.removeItem(at: path)
        super.tearDown()
    }

    @discardableResult
    private func row(_ title: String, group: String? = nil, date: Date? = nil, parent: Int? = nil,
                     installment: Int? = nil, recurring: Bool = false) -> Int {
        let at = Int((date ?? day).timeIntervalSince1970)
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, is_recurring,
                                      parent_transaction_id, installment_number, uuid, user_id, shared_group_id)
            VALUES (?, 'food', 'expense', 5000, ?, ?, ?, ?, ?, ?, ?, ?);
            """, [title, at, at, recurring ? 1 : 0, parent, installment, UUID().uuidString, uid, group]))
        return db.queryRows("SELECT MAX(id) AS id FROM Transactions;", []).first?["id"] as? Int ?? -1
    }

    private func reminder(_ id: Int, title: String) -> PendingReminder {
        PendingReminder(id: "transaction_\(id)",
                        body: ReminderSweep.expectedBody(amount: 5000, title: title, isIncome: false),
                        userInfo: ["transactionId": id, "date": day.timeIntervalSince1970])
    }

    private func reminderIds() -> Set<Int> {
        Set(ReminderEligibility.transactions(db: db, uid: uid).compactMap(\.id))
    }

    // MARK: - Off → on, per space

    func testPersonalRemindersGoWhenOffAndComeBackWhenOn() {
        let gym = row("Gym")
        let rent = row("Rent", group: groupId)
        XCTAssertEqual(reminderIds(), [gym, rent], "both spaces have reminders by default")

        SpaceReminders.setOff(true, groupId: nil, uid: uid, db: db, apply: false)
        XCTAssertTrue(SpaceReminders.isOff(groupId: nil, uid: uid, db: db))
        XCTAssertEqual(reminderIds(), [rent], "the rebuild schedules nothing for the personal space")
        XCTAssertEqual(ReminderSweep.check([reminder(gym, title: "Gym")], db: db, uid: uid).remove, ["transaction_\(gym)"],
                       "an already-scheduled personal reminder is removed")
        XCTAssertTrue(ReminderSweep.check([reminder(rent, title: "Rent")], db: db, uid: uid).remove.isEmpty,
                      "the group's reminder stays")

        SpaceReminders.setOff(false, groupId: nil, uid: uid, db: db, apply: false)
        XCTAssertEqual(reminderIds(), [gym, rent], "on again: the rebuild schedules it again")
        XCTAssertTrue(ReminderSweep.check([reminder(gym, title: "Gym")], db: db, uid: uid).remove.isEmpty)
    }

    func testAGroupsRemindersGoWhenOffAndComeBackWhenOn() {
        let gym = row("Gym")
        let rent = row("Rent", group: groupId)

        SpaceReminders.setOff(true, groupId: groupId, uid: uid, db: db, apply: false)
        XCTAssertTrue(SpaceReminders.isOff(groupId: groupId, uid: uid, db: db))
        XCTAssertFalse(SpaceReminders.isOff(groupId: nil, uid: uid, db: db), "the personal switch is its own")
        XCTAssertEqual(reminderIds(), [gym])
        XCTAssertEqual(ReminderSweep.check([reminder(rent, title: "Rent")], db: db, uid: uid).remove, ["transaction_\(rent)"])

        SpaceReminders.setOff(false, groupId: groupId, uid: uid, db: db, apply: false)
        XCTAssertEqual(reminderIds(), [gym, rent])
        XCTAssertTrue(ReminderSweep.check([reminder(rent, title: "Rent")], db: db, uid: uid).remove.isEmpty)
    }

    func testTheSwitchIsPerLogin() {
        let gym = row("Gym")
        SpaceReminders.setOff(true, groupId: nil, uid: "user-bruno", db: db, apply: false)
        XCTAssertEqual(reminderIds(), [gym], "another login's switch does not touch this login")
    }

    func testTheSwitchIsASyncedSetting() {
        SpaceReminders.setOff(true, groupId: groupId, uid: uid, db: db, apply: false)
        let clocks = db.queryRows("SELECT COUNT(*) AS n FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ?;",
                                  [SyncedSettings.uuid(SpaceReminders.groupName(groupId))]).first?["n"]
        XCTAssertGreaterThan(ReminderEligibility.int(clocks) ?? 0, 0, "a user edit: stamped, so it syncs to the other phones")
    }

    func testAGroupThisLoginLeftGetsNoReminders() {
        let rent = row("Rent", group: "group-gone")
        XCTAssertFalse(reminderIds().contains(rent))
    }

    // MARK: - Paid early

    func testAPaidEarlyRowGetsNoReminder() {
        let parent = row("Phone", installment: nil)
        let early = row("Phone 3/10", parent: parent, installment: 3)
        let payment = row("Early payment")
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET settled_by_transaction_id = ? WHERE id = ?;", [payment, early]))
        XCTAssertFalse(ReminderEligibility.eligible([early], db: db, uid: uid).contains(early))
        XCTAssertFalse(reminderIds().contains(early))
        XCTAssertEqual(ReminderSweep.check([reminder(early, title: "Phone 3/10")], db: db, uid: uid).remove,
                       ["transaction_\(early)"], "an old reminder of a paid-early row is removed")
    }

    // MARK: - Month reminder covers every series

    func testAMonthReminderCoversEverySeries() {
        let phone = row("Phone")
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET has_installments = 1 WHERE id = ?;", [phone]))
        let phone1 = row("Phone 1/2", parent: phone, installment: 1)
        let sofa = row("Sofa", group: groupId)
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET has_installments = 1 WHERE id = ?;", [sofa]))
        let sofa1 = row("Sofa 1/3", group: groupId, parent: sofa, installment: 1)

        let parts = ReminderRebuild.seriesParts(ReminderEligibility.transactions(db: db, uid: uid))
        XCTAssertEqual(Set(parts.installments.compactMap(\.id)), [phone1, sofa1],
                       "one month: the personal and the group series together")

        SpaceReminders.setOff(true, groupId: groupId, uid: uid, db: db, apply: false)
        let quiet = ReminderRebuild.seriesParts(ReminderEligibility.transactions(db: db, uid: uid))
        XCTAssertEqual(quiet.installments.compactMap(\.id), [phone1], "a switched-off group leaves the month")
    }

    // MARK: - Global switches: back on = at once

    func testTheGlobalSwitchesBringRemindersBackAtOnce() {
        let preferences = NotificationPreferencesManager.shared
        let keepAll = preferences.allNotificationsDisabled
        let keepTransactions = preferences.transactionNotificationsEnabled
        let keepRebuild = NotificationPreferencesManager.remindersBackOn
        let keepTopic = NotificationPreferencesManager.appUpdatesTopic
        var rebuilds = 0
        NotificationPreferencesManager.remindersBackOn = { rebuilds += 1 }
        NotificationPreferencesManager.appUpdatesTopic = { _ in }
        defer {
            preferences.allNotificationsDisabled = keepAll
            preferences.transactionNotificationsEnabled = keepTransactions
            NotificationPreferencesManager.remindersBackOn = keepRebuild
            NotificationPreferencesManager.appUpdatesTopic = keepTopic
        }

        preferences.allNotificationsDisabled = true
        XCTAssertEqual(rebuilds, 0, "off schedules nothing")
        preferences.allNotificationsDisabled = false
        XCTAssertEqual(rebuilds, 1, "all notifications back on: reminders rebuilt at once")

        preferences.transactionNotificationsEnabled = false
        XCTAssertEqual(rebuilds, 1)
        preferences.transactionNotificationsEnabled = true
        XCTAssertEqual(rebuilds, 2, "transaction reminders back on: rebuilt at once")
    }

    // MARK: - Sign-out

    func testSignOutClearsTheOldLoginsReminders() {
        let pending = ["transaction_12", "day_1893456000", "installment_month_2030-1", "installment_reminder_2030-1",
                       "recurring_month_2030-1", "recurring_reminder_2030-1", "negative_balance_2030-1",
                       "statement_due_7", "monthly_reminder"]
        XCTAssertEqual(pending.filter(ReminderRebuild.clearedAtSignOut),
                       Array(pending.dropLast()), "every reminder of the login's data; the app-wide monthly one stays")
    }

    func testOnlyTransactionReminderIdsAreCleared() {
        XCTAssertTrue(ReminderRebuild.isTransactionReminder("transaction_12"))
        XCTAssertTrue(ReminderRebuild.isTransactionReminder("day_1893456000"))
        XCTAssertTrue(ReminderRebuild.isTransactionReminder("installment_month_2030-1"))
        XCTAssertTrue(ReminderRebuild.isTransactionReminder("recurring_reminder_2030-1"))
        XCTAssertFalse(ReminderRebuild.isTransactionReminder("statement_due_7"))
        XCTAssertFalse(ReminderRebuild.isTransactionReminder("monthly_reminder"))
    }
}
