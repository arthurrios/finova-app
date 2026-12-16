//
//  RecurringNotificationManager.swift
//  Finova
//
//  Created by Arthur Rios on 25/03/26.
//

import Foundation
import UserNotifications

/// Single source of truth for all `recurring_month_<key>` and `recurring_reminder_<key>` notifications.
final class RecurringNotificationManager {
  static let shared = RecurringNotificationManager()

  private let notificationCenter = UNUserNotificationCenter.current()
  private var calendar: Calendar = {
    var cal = Calendar.current
    cal.timeZone = TimeZone.current
    return cal
  }()

  private init() {}

  // MARK: - Schedule

  /// Groups recurring instances by month and schedules one consolidated notification per month.
  func scheduleNotifications(for instances: [TransactionModel]) {
    guard NotificationPreferencesManager.shared.shouldShowNotification(type: .transaction) else { return }
    // Deleted, settled early, or in a space whose reminders are off (`ReminderEligibility`).
    let allowed = ReminderEligibility.eligible(instances.compactMap(\.data.id))
    let instances = instances.filter { $0.data.id.map(allowed.contains) ?? false }

    var instancesByMonth: [String: [TransactionModel]] = [:]

    for instance in instances {
      let date = Date(timeIntervalSince1970: TimeInterval(instance.data.dateTimestamp))
      let monthKey = "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
      instancesByMonth[monthKey, default: []].append(instance)
    }

    for (monthKey, monthInstances) in instancesByMonth {
      scheduleMonthlyRecurringNotification(monthKey: monthKey, instances: monthInstances)
    }
  }

  /// Fetches fresh recurring instance data from DB and reschedules notifications.
  func rescheduleNotifications(parentTransactionId: Int) {
    // One month's reminder covers EVERY series of every allowed space in that month (2026-12-16):
    // built from one series only, it showed just the last series scheduled.
    let repo = TransactionRepository()
    let months = Set(repo.fetchTransactionInstancesForRecurring(parentTransactionId).map { monthKey(for: $0.date) })
    guard !months.isEmpty else { return }
    let all = ReminderRebuild.seriesParts(ReminderEligibility.transactions()).recurring
      .filter { months.contains(monthKey(for: $0.date)) }
    cancelNotifications(forMonthKeys: months)
    scheduleNotifications(for: all.map(MonthlyNotificationManager.notificationModel))
  }

  private func monthKey(for date: Date) -> String {
    "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
  }

  // MARK: - Cancel

  /// Cancels all recurring notifications for a given parent transaction.
  func cancelNotifications(forParent parentTransactionId: Int) {
    let repo = TransactionRepository()
    let children = repo.fetchTransactionInstancesForRecurring(parentTransactionId)

    var monthKeys = Set<String>()
    for tx in children {
      let date = tx.date
      let monthKey = "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
      monthKeys.insert(monthKey)
    }

    let identifiers = monthKeys.flatMap { key in
      ["recurring_month_\(key)", "recurring_reminder_\(key)"]
    }

    if !identifiers.isEmpty {
      notificationCenter.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
  }

  /// Cancels the month-key pairs of many months in ONE call (one call blocks; never loop it).
  func cancelNotifications(forMonthKeys monthKeys: Set<String>) {
    guard !monthKeys.isEmpty else { return }
    notificationCenter.removePendingNotificationRequests(
      withIdentifiers: monthKeys.sorted().flatMap { ["recurring_month_\($0)", "recurring_reminder_\($0)"] }
    )
  }

  /// Cancels a single month-key notification pair.
  func cancelNotification(forMonthKey monthKey: String) {
    notificationCenter.removePendingNotificationRequests(
      withIdentifiers: ["recurring_month_\(monthKey)", "recurring_reminder_\(monthKey)"]
    )
  }

  // MARK: - Private

  private func scheduleMonthlyRecurringNotification(monthKey: String, instances: [TransactionModel]) {
    // Fire on the EARLIEST still-upcoming occurrence of the month — see the matching comment in
    // InstallmentNotificationManager for why `instances.first` was wrong.
    let now = Date()
    let upcomingDates = instances
      .map { Date(timeIntervalSince1970: TimeInterval($0.data.dateTimestamp)) }
      .compactMap { date -> Date? in
        let fire = calendar.date(byAdding: .hour, value: 8, to: calendar.startOfDay(for: date))
        return (fire ?? date) > now ? fire ?? date : nil
      }
      .sorted()

    guard let notificationDate = upcomingDates.first else { return }

    let oneYearFromNow = calendar.date(byAdding: .year, value: 1, to: now) ?? now
    if notificationDate > oneYearFromNow { return }

    let timeInterval = notificationDate.timeIntervalSinceNow
    let thirtyDaysInSeconds: TimeInterval = 30 * 24 * 60 * 60
    if timeInterval > thirtyDaysInSeconds {
      scheduleRecurringReminderNotification(for: monthKey, instances: instances)
      return
    }

    let totalAmount = instances.reduce(0) { $0 + $1.data.amount }
    let instanceCount = instances.count

    let title = "notification.recurring.title".localized
    let bodyKey = instanceCount == 1
      ? "notification.recurring.body.singular"
      : "notification.recurring.body.plural"
    let body = instanceCount == 1
      ? String(format: bodyKey.localized, totalAmount.currencyString)
      : String(format: bodyKey.localized, instanceCount, totalAmount.currencyString)

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    content.categoryIdentifier = "TRANSACTION_REMINDER"
    content.userInfo = [
      "type": "recurring_month",
      "monthKey": monthKey,
      "instanceCount": instanceCount,
      "totalAmount": totalAmount,
    ]

    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: timeInterval, repeats: false)
    let request = UNNotificationRequest(
      identifier: "recurring_month_\(monthKey)", content: content, trigger: trigger)

    notificationCenter.add(request) { error in
      if let error = error {
        logError("Error scheduling recurring notification for month \(monthKey): \(error)")
      }
    }
  }

  private func scheduleRecurringReminderNotification(for monthKey: String, instances: [TransactionModel]) {
    let thirtyDaysInSeconds: TimeInterval = 30 * 24 * 60 * 60
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: thirtyDaysInSeconds, repeats: false)

    let content = UNMutableNotificationContent()
    content.title = "notification.recurring.reminder.title".localized
    content.body = "notification.recurring.reminder.body".localized
    content.sound = .default
    content.categoryIdentifier = "TRANSACTION_REMINDER"
    content.userInfo = ["type": "recurring_reminder", "monthKey": monthKey]

    let request = UNNotificationRequest(
      identifier: "recurring_reminder_\(monthKey)", content: content, trigger: trigger)

    notificationCenter.add(request) { error in
      if let error = error {
        logError("Error scheduling recurring reminder for month \(monthKey): \(error)")
      }
    }
  }
}
