//
//  SyncNotificationReconcile.swift
//  Finova
//
//  Reminders after changes that came from a cloud (personal sync and group sync).
//
//  Before 2026-12-16 both "after apply" steps reconciled only LIVE rows (`is_deleted = 0`). A row
//  deleted on another phone kept its reminder, and it fired the next day at 08:00 (Arthur's wife,
//  group transaction). Now a deleted row's reminder goes too:
//  - a single transaction: its `transaction_<id>` reminder;
//  - an installment or a repeating month: the month bucket of its date, then its series' buckets
//    again from the live rows that are left.
//  All cancels go in ONE call per kind: `removePendingNotificationRequests` blocks per call
//  (TransactionNotificationManager.cancelNotifications).
//

import Foundation

struct SyncNotificationPlan: Equatable {
    /// Live rows: the normal reconcile (`TransactionRepository.reconcileNotifications`).
    var liveIds: [Int] = []
    /// Deleted single transactions: their own reminder goes.
    var cancelIds: [Int] = []
    var installmentMonths: Set<String> = []
    var recurringMonths: Set<String> = []
    /// Live series whose month buckets are made again after the cancels.
    var installmentParents: Set<Int> = []
    var recurringParents: Set<Int> = []

    static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
    }

    /// One plan for the transaction rows a sync run changed.
    static func make(uuids: [String], db: DBHelper, calendar: Calendar = .current) -> SyncNotificationPlan {
        var plan = SyncNotificationPlan()
        for uuid in uuids {
            guard let row = db.queryRows("""
                SELECT id, is_deleted, parent_transaction_id, installment_number, is_recurring, has_installments, date
                  FROM Transactions WHERE uuid = ?;
                """, [uuid]).first, let id = int(row["id"]) else { continue }
            guard int(row["is_deleted"]) == 1 else {
                plan.liveIds.append(id)
                continue
            }
            let parent = int(row["parent_transaction_id"])
            let month = int(row["date"]).map { monthKey(Date(timeIntervalSince1970: TimeInterval($0)), calendar: calendar) }
            let parentAlive = parent.map {
                int(db.queryRows("SELECT is_deleted FROM Transactions WHERE id = ?;", [$0]).first?["is_deleted"]) == 0
            } ?? false
            if parent != nil, row["installment_number"].flatMap(int) != nil {
                if let month { plan.installmentMonths.insert(month) }
                if parentAlive, let parent { plan.installmentParents.insert(parent) }
            } else if parent != nil, int(row["is_recurring"]) == 1 {
                if let month { plan.recurringMonths.insert(month) }
                if parentAlive, let parent { plan.recurringParents.insert(parent) }
            } else if int(row["has_installments"]) == 1 || int(row["is_recurring"]) == 1 {
                continue  // a series head has no reminder of its own; its rows come as their own changes
            } else {
                plan.cancelIds.append(id)
            }
        }
        return plan
    }

    private static func int(_ any: Any?) -> Int? {
        switch any {
        case let value as Int: return value
        case let value as Int64: return Int(value)
        case let value as NSNumber: return value.intValue
        default: return nil
        }
    }
}

extension SyncNotificationPlan {
    /// Reminders for the transaction rows one sync run changed. Call on the main queue.
    static func apply(uuids: [String], db: DBHelper) {
        guard !uuids.isEmpty else { return }
        let plan = make(uuids: uuids, db: db)
        TransactionNotificationManager.shared.cancelNotifications(for: plan.cancelIds)
        InstallmentNotificationManager.shared.cancelNotifications(forMonthKeys: plan.installmentMonths)
        RecurringNotificationManager.shared.cancelNotifications(forMonthKeys: plan.recurringMonths)
        for parent in plan.installmentParents.sorted() {
            InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: parent)
        }
        for parent in plan.recurringParents.sorted() {
            RecurringNotificationManager.shared.rescheduleNotifications(parentTransactionId: parent)
        }
        let repo = TransactionRepository(db: db)
        for id in plan.liveIds { repo.reconcileNotifications(forLocalId: id) }
    }
}
