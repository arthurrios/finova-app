//
//  ReminderSweep.swift
//  Finova
//
//  Safety net for transaction reminders (Arthur 2026-12-16): no phone may show a reminder for a
//  transaction that is gone or changed. Every path that changes transactions should reconcile its
//  own reminders; this sweep catches any path that does not (another device, a bulk job, a crash
//  between the write and the reconcile).
//
//  One read of the pending requests, one check against the database, ONE remove call for all stale
//  ones (`removePendingNotificationRequests` blocks per call: never loop it), then the changed
//  rows are scheduled again.
//  - "transaction_<id>": stale when the row is gone, deleted, on another day, or its text
//    (amount, title, income/expense) changed. A changed live row is scheduled again.
//  - "day_<ts>" (a far-off reminder of one row): stale when its row is gone, deleted or moved
//    to another day.
//  - Month buckets ("installment_…", "recurring_…"): stale when the month has no live row of
//    that kind any more, or fewer than the reminder counts (a row was removed); the month's
//    live series are scheduled again.
//  Runs when the app becomes active, when it goes to the background (so a change made while it was
//  open is checked before it sleeps), and after every applied sync run.
//

import Foundation
import UserNotifications

struct PendingReminder: Equatable {
    let id: String
    let body: String
    let userInfo: [String: AnyHashable]
}

struct ReminderSweepResult: Equatable {
    var remove: [String] = []
    /// Live single transactions whose reminder changed: scheduled again.
    var rescheduleIds: [Int] = []
    var installmentParents: Set<Int> = []
    var recurringParents: Set<Int> = []
}

enum ReminderSweep {

    /// The body `TransactionNotificationManager` writes for a row today.
    static func expectedBody(amount: Int, title: String, isIncome: Bool) -> String {
        let key = isIncome ? "notification.transaction.body.income" : "notification.transaction.body.expense"
        return String(format: key.localized, amount.currencyString, title)
    }

    static func check(_ pending: [PendingReminder], db: DBHelper, calendar: Calendar = .current,
                      uid: String? = SpaceReminders.currentUid) -> ReminderSweepResult {
        var result = ReminderSweepResult()
        for reminder in pending {
            let id = reminder.id
            if let rowId = id.dropPrefix("transaction_").flatMap(Int.init) {
                guard let row = liveRow(rowId, db: db, uid: uid) else { result.remove.append(id); continue }
                let sameDay = (reminder.userInfo["date"] as? Double).map {
                    calendar.isDate(Date(timeIntervalSince1970: $0), inSameDayAs: row.date)
                } ?? false
                if !sameDay || reminder.body != expectedBody(amount: row.amount, title: row.title, isIncome: row.isIncome) {
                    result.remove.append(id)
                    result.rescheduleIds.append(rowId)
                }
            } else if let day = id.dropPrefix("day_").flatMap(Double.init) {
                let rowId = int(reminder.userInfo["transactionId"])
                guard let rowId, let row = liveRow(rowId, db: db, uid: uid),
                      calendar.startOfDay(for: row.date).timeIntervalSince1970 == day else {
                    result.remove.append(id)
                    continue
                }
            } else if let (kind, month) = bucket(id) {
                let live = liveMonth(kind: kind, month: month, db: db, calendar: calendar, uid: uid)
                let counted = int(reminder.userInfo[kind == .installment ? "installmentCount" : "instanceCount"])
                if live.ids.isEmpty {
                    result.remove.append(id)
                } else if let counted, counted > live.ids.count {
                    result.remove.append(id)
                    if kind == .installment { result.installmentParents.formUnion(live.parents) } else {
                        result.recurringParents.formUnion(live.parents)
                    }
                }
            }
        }
        return result
    }

    /// Reads the pending requests, removes the stale ones in one call, schedules the changed ones.
    static func run(db: DBHelper = .shared, center: UNUserNotificationCenter = .current(), done: (() -> Void)? = nil) {
        // A closed or failed database reads as "every row is gone": never sweep then.
        guard db.isInitialized,
              db.queryRows("SELECT 1 FROM sqlite_master WHERE name = 'Transactions';", []).first != nil else {
            done?()
            return
        }
        center.getPendingNotificationRequests { requests in
            let pending = requests.map {
                PendingReminder(id: $0.identifier, body: $0.content.body,
                                userInfo: ($0.content.userInfo as? [String: AnyHashable]) ?? [:])
            }
            DispatchQueue.main.async {
                let result = check(pending, db: db)
                if !result.remove.isEmpty {
                    center.removePendingNotificationRequests(withIdentifiers: result.remove)
                    logInfo("[Reminders] Sweep removed \(result.remove.count) stale reminder(s)")
                }
                let repo = TransactionRepository(db: db)
                for id in result.rescheduleIds {
                    if let tx = repo.fetchTransaction(byId: id) { TransactionNotificationManager.shared.scheduleNotification(for: tx) }
                }
                for parent in result.installmentParents.sorted() {
                    InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: parent)
                }
                for parent in result.recurringParents.sorted() {
                    RecurringNotificationManager.shared.rescheduleNotifications(parentTransactionId: parent)
                }
                done?()
            }
        }
    }

    // MARK: - Database

    struct Row { let date: Date; let amount: Int; let title: String; let isIncome: Bool }

    /// A row that may have a reminder: the same rule as every scheduler (`ReminderEligibility`:
    /// not deleted, not settled early, its space's reminders on), so the sweep never removes what a
    /// scheduler adds back.
    private static func liveRow(_ id: Int, db: DBHelper, uid: String?) -> Row? {
        guard ReminderEligibility.eligible([id], db: db, uid: uid).contains(id) else { return nil }
        guard let row = db.queryRows("""
            SELECT date, amount, title, type FROM Transactions
             WHERE id = ? AND IFNULL(is_deleted, 0) = 0;
            """, [id]).first, let date = int(row["date"]) else { return nil }
        return Row(date: Date(timeIntervalSince1970: TimeInterval(date)), amount: int(row["amount"]) ?? 0,
                   title: row["title"] as? String ?? "", isIncome: (row["type"] as? String) == "income")
    }

    enum Kind { case installment, recurring }

    private static func bucket(_ id: String) -> (Kind, String)? {
        for (prefix, kind) in [("installment_month_", Kind.installment), ("installment_reminder_", .installment),
                               ("recurring_month_", .recurring), ("recurring_reminder_", .recurring)] {
            if let month = id.dropPrefix(prefix) { return (kind, month) }
        }
        return nil
    }

    /// Live rows of one kind dated in one "year-month" (the managers' month key), and their series.
    private static func liveMonth(kind: Kind, month: String, db: DBHelper, calendar: Calendar,
                                  uid: String?) -> (ids: [Int], parents: Set<Int>) {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return ([], []) }
        let kindFilter = kind == .installment ? "installment_number IS NOT NULL" : "is_recurring = 1 AND installment_number IS NULL"
        let rows = db.queryRows("""
            SELECT id, parent_transaction_id FROM Transactions
             WHERE parent_transaction_id IS NOT NULL AND \(kindFilter) AND IFNULL(is_deleted, 0) = 0
               AND date >= ? AND date < ?;
            """, [Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970)])
        let allowed = ReminderEligibility.eligible(rows.compactMap { int($0["id"]) }, db: db, uid: uid)
        let kept = rows.filter { int($0["id"]).map(allowed.contains) ?? false }
        return (kept.compactMap { int($0["id"]) }, Set(kept.compactMap { int($0["parent_transaction_id"]) }))
    }

    private static func int(_ any: Any?) -> Int? {
        switch any {
        case let value as Int: return value
        case let value as Int64: return Int(value)
        case let value as NSNumber: return value.intValue
        case let value as String: return Int(value)
        default: return nil
        }
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}
