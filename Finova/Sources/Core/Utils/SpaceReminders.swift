//
//  SpaceReminders.swift
//  Finova
//
//  Reminder switches per space (Arthur 2026-12-16, plan "A"): with several groups the reminders
//  stack up, so each space (Personal, each family group) has its own "Reminders" switch.
//
//  - Synced per login: a `SyncSettings` row per space ("remindersOff.personal",
//    "remindersOff.group.<id>"), value 1 = off. Every phone of the login goes quiet. Android reads
//    the same personal row (it has no groups).
//  - A row may get a reminder (`ReminderEligibility`) when it is not deleted, not settled early,
//    and its space is not switched off. Every scheduler and the sweep use that one rule, so they
//    never disagree (a sweep that removed what a scheduler adds back would loop forever).
//  - Reminders cover EVERY space of the login, not only the one on screen.
//  - A switch change rebuilds at once (`ReminderRebuild`): one remove call for all transaction
//    reminders, then everything is scheduled again from the database. Off → the space's reminders
//    are gone at once; on → they are back at once.
//

import Foundation
import UserNotifications

enum SpaceReminders {
    static let personalName = "remindersOff.personal"
    static func groupName(_ groupId: String) -> String { "remindersOff.group.\(groupId)" }
    static func name(groupId: String?) -> String { groupId.map(groupName) ?? personalName }

    static var currentUid: String? { UIDUserDefaultsManager.shared.currentUserUID }

    /// True when the space's reminders are switched off for this login.
    static func isOff(groupId: String?, uid: String?, db: DBHelper = .shared) -> Bool {
        guard let uid else { return false }
        let value = db.queryRows("SELECT value FROM SyncSettings WHERE uuid = ? AND user_id = ? AND is_deleted = 0;",
                                 [SyncedSettings.rowId(name(groupId: groupId), uid: uid, db: db), uid]).first?["value"]
        return (value as? Int ?? (value as? NSNumber)?.intValue ?? 0) == 1
    }

    /// The user's switch. Synced like any edit; the reminders follow at once.
    static func setOff(_ off: Bool, groupId: String?, uid: String, db: DBHelper = .shared, apply: Bool = true) {
        SyncedSettings.recordEdit(name(groupId: groupId), value: off ? 1 : 0, uid: uid, db: db)
        guard apply else { return }  // tests: no notification center, no sync
        ReminderRebuild.run(db: db)
        SyncController.shared.requestSync(reason: "reminder switch")
    }
}

enum ReminderEligibility {

    /// The ids of `ids` that may have a reminder now.
    static func eligible(_ ids: [Int], db: DBHelper = .shared, uid: String? = SpaceReminders.currentUid) -> Set<Int> {
        guard !ids.isEmpty else { return [] }
        let personalOff = SpaceReminders.isOff(groupId: nil, uid: uid, db: db)
        var groupOff: [String: Bool] = [:]
        var result = Set<Int>()
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for row in db.queryRows("""
                SELECT id, shared_group_id FROM Transactions
                 WHERE id IN (\(marks)) AND IFNULL(is_deleted, 0) = 0 AND settled_by_transaction_id IS NULL;
                """, chunk) {
                guard let id = int(row["id"]) else { continue }
                if let group = row["shared_group_id"] as? String, !group.isEmpty {
                    let off = groupOff[group] ?? SpaceReminders.isOff(groupId: group, uid: uid, db: db)
                    groupOff[group] = off
                    if off { continue }
                } else if personalOff {
                    continue
                }
                result.insert(id)
            }
        }
        return result
    }

    static func isEligible(_ id: Int, db: DBHelper = .shared) -> Bool { eligible([id], db: db).contains(id) }

    /// Every row that may have a reminder, in every space of the login (personal and each group
    /// the login is an active member of), skipping spaces that are switched off.
    static func transactions(db: DBHelper = .shared, uid: String? = SpaceReminders.currentUid) -> [Transaction] {
        guard let uid else { return [] }
        var scopes: [LedgerScope] = []
        if !SpaceReminders.isOff(groupId: nil, uid: uid, db: db) { scopes.append(LedgerScope(groupId: nil, localUid: uid)) }
        for group in GroupSpaceStore.allGroups(db: db) where group.activeMember(uid) != nil {
            if !SpaceReminders.isOff(groupId: group.id, uid: uid, db: db) {
                scopes.append(LedgerScope(groupId: group.id, localUid: uid))
            }
        }
        let rows = scopes.flatMap { (try? db.getTransactions(in: $0)) ?? [] }
        let settled = Set(db.queryRows("SELECT id FROM Transactions WHERE settled_by_transaction_id IS NOT NULL;", [])
            .compactMap { int($0["id"]) })
        return rows.filter { $0.id.map { !settled.contains($0) } ?? false }
    }

    static func int(_ any: Any?) -> Int? {
        switch any {
        case let value as Int: return value
        case let value as Int64: return Int(value)
        case let value as NSNumber: return value.intValue
        default: return nil
        }
    }
}

/// Removes every transaction reminder in one call and schedules them all again from the database.
enum ReminderRebuild {
    static let prefixes = ["transaction_", "day_", "installment_", "recurring_"]

    static func isTransactionReminder(_ id: String) -> Bool { prefixes.contains { id.hasPrefix($0) } }

    /// Sign-out: every reminder of the old login (its rows stay on the phone; another login must
    /// not get them). App-wide ones (the monthly "set up your month" reminder) stay.
    static func clearedAtSignOut(_ id: String) -> Bool {
        isTransactionReminder(id) || id.hasPrefix("negative_balance_") || StatementNotificationPlan.isStatementIdentifier(id)
    }

    /// Removes all transaction reminders (one call). Sign-out uses it alone.
    static func clear(center: UNUserNotificationCenter = .current(), also: @escaping (String) -> Bool = { _ in false },
                      then: (() -> Void)? = nil) {
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { isTransactionReminder($0) || also($0) }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
            DispatchQueue.main.async { then?() }
        }
    }

    /// Clears and schedules again: singles, installment months and repeating months (each month
    /// covers every series of every allowed space), and card statements.
    static func run(db: DBHelper = .shared, done: (() -> Void)? = nil) {
        guard db.isInitialized else { done?(); return }
        clear {
            defer { done?() }
            let preferences = NotificationPreferencesManager.shared
            guard preferences.shouldShowNotification(type: .transaction) else { return }
            TransactionRepository.invalidateCache()
            let all = ReminderEligibility.transactions(db: db)
            TransactionNotificationManager.shared.scheduleAllTransactionNotifications(
                transactions: all, clearExisting: false, limit: 30)
            let parts = seriesParts(all)
            RecurringNotificationManager.shared.scheduleNotifications(for: parts.recurring.map(MonthlyNotificationManager.notificationModel))
            InstallmentNotificationManager.shared.scheduleNotifications(for: parts.installments.map(MonthlyNotificationManager.notificationModel))
            StatementNotificationManager.shared.rescheduleAllNotifications()
        }
    }

    /// Installment rows and repeating months whose series is among `all`.
    static func seriesParts(_ all: [Transaction]) -> (installments: [Transaction], recurring: [Transaction]) {
        let recurringParents = Set(all.filter { $0.isRecurring == true && $0.parentTransactionId == nil }.compactMap(\.id))
        let installmentParents = Set(all.filter { $0.hasInstallments == true && $0.parentTransactionId == nil }.compactMap(\.id))
        let recurring = all.filter { tx in
            guard let parent = tx.parentTransactionId else { return false }
            return recurringParents.contains(parent) && tx.id != parent
        }
        let installments = all.filter { tx in
            guard let parent = tx.parentTransactionId else { return false }
            return installmentParents.contains(parent)
        }
        return (installments, recurring)
    }
}
