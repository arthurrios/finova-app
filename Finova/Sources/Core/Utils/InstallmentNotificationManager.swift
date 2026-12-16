//
//  InstallmentNotificationManager.swift
//  Finova
//
//  Created by Arthur Rios on 25/03/26.
//

import Foundation
import UserNotifications

/// Single source of truth for all `installment_month_<key>` and `installment_reminder_<key>` notifications.
final class InstallmentNotificationManager {
  static let shared = InstallmentNotificationManager()

  private let notificationCenter = UNUserNotificationCenter.current()
  private var calendar: Calendar = {
    var cal = Calendar.current
    cal.timeZone = TimeZone.current
    return cal
  }()

  private init() {}

  // MARK: - Schedule

  /// Groups installments by month and schedules one consolidated notification per month.
  func scheduleNotifications(for installments: [TransactionModel]) {
    guard NotificationPreferencesManager.shared.shouldShowNotification(type: .transaction) else { return }
    // Deleted, settled early, or in a space whose reminders are off (`ReminderEligibility`).
    let allowed = ReminderEligibility.eligible(installments.compactMap(\.data.id))
    let installments = installments.filter { $0.data.id.map(allowed.contains) ?? false }

    var installmentsByMonth: [String: [TransactionModel]] = [:]

    for installment in installments {
      let date = Date(timeIntervalSince1970: TimeInterval(installment.data.dateTimestamp))
      let monthKey = "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
      installmentsByMonth[monthKey, default: []].append(installment)
    }

    for (monthKey, monthInstallments) in installmentsByMonth {
      scheduleMonthlyInstallmentNotification(monthKey: monthKey, installments: monthInstallments)
    }
  }

  /// Fetches fresh installment data from DB and reschedules notifications for a parent transaction.
  func rescheduleNotifications(parentTransactionId: Int) {
    // One month's reminder covers EVERY series of every allowed space in that month (2026-12-16):
    // built from one series only, it showed just the last series scheduled.
    let repo = TransactionRepository()
    let months = Set(repo.fetchInstallmentTransactions(parentId: parentTransactionId).map { monthKey(for: $0.date) })
    guard !months.isEmpty else { return }
    let all = ReminderRebuild.seriesParts(ReminderEligibility.transactions()).installments
      .filter { months.contains(monthKey(for: $0.date)) }
    cancelNotifications(forMonthKeys: months)
    scheduleNotifications(for: all.map(MonthlyNotificationManager.notificationModel))
  }

  private func monthKey(for date: Date) -> String {
    "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
  }

  // MARK: - Cancel

  /// Cancels all installment notifications for a given parent transaction.
  func cancelNotifications(forParent parentTransactionId: Int) {
    let repo = TransactionRepository()
    let children = repo.fetchInstallmentTransactions(parentId: parentTransactionId)

    // Build the set of month keys used by these installments
    var monthKeys = Set<String>()
    for tx in children {
      let date = tx.date
      let monthKey = "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))"
      monthKeys.insert(monthKey)
    }

    let identifiers = monthKeys.flatMap { key in
      ["installment_month_\(key)", "installment_reminder_\(key)"]
    }

    if !identifiers.isEmpty {
      notificationCenter.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
  }

  /// Cancels the month-key pairs of many months in ONE call (one call blocks; never loop it).
  func cancelNotifications(forMonthKeys monthKeys: Set<String>) {
    guard !monthKeys.isEmpty else { return }
    notificationCenter.removePendingNotificationRequests(
      withIdentifiers: monthKeys.sorted().flatMap { ["installment_month_\($0)", "installment_reminder_\($0)"] }
    )
  }

  /// Cancels a single month-key notification pair.
  func cancelNotification(forMonthKey monthKey: String) {
    notificationCenter.removePendingNotificationRequests(
      withIdentifiers: ["installment_month_\(monthKey)", "installment_reminder_\(monthKey)"]
    )
  }

  // MARK: - Private

  private func scheduleMonthlyInstallmentNotification(monthKey: String, installments: [TransactionModel]) {
    // Fire on the EARLIEST still-upcoming installment of the month. Reading `installments.first`
    // instead meant an arbitrary member of the bucket decided the date — and if that one happened to
    // be in the past, the whole month's reminder was dropped even with later installments pending.
    let now = Date()
    let upcomingDates = installments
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
      scheduleReminderNotification(for: monthKey, installments: installments)
      return
    }

    let totalAmount = installments.reduce(0) { $0 + $1.data.amount }
    let installmentCount = installments.count

    let title = "notification.installment.title".localized
    let bodyKey = installmentCount == 1
      ? "notification.installment.body.singular"
      : "notification.installment.body.plural"
    let body = installmentCount == 1
      ? String(format: bodyKey.localized, totalAmount.currencyString)
      : String(format: bodyKey.localized, installmentCount, totalAmount.currencyString)

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    content.categoryIdentifier = "TRANSACTION_REMINDER"
    content.userInfo = [
      "type": "installment_month",
      "monthKey": monthKey,
      "installmentCount": installmentCount,
      "totalAmount": totalAmount,
    ]

    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: timeInterval, repeats: false)
    let request = UNNotificationRequest(
      identifier: "installment_month_\(monthKey)", content: content, trigger: trigger)

    notificationCenter.add(request) { error in
      if let error = error {
        logError("Error scheduling installment notification for month \(monthKey): \(error)")
      }
    }
  }

  private func scheduleReminderNotification(for monthKey: String, installments: [TransactionModel]) {
    let thirtyDaysInSeconds: TimeInterval = 30 * 24 * 60 * 60
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: thirtyDaysInSeconds, repeats: false)

    let content = UNMutableNotificationContent()
    content.title = "notification.installment.reminder.title".localized
    content.body = "notification.installment.reminder.body".localized
    content.sound = .default
    content.categoryIdentifier = "TRANSACTION_REMINDER"
    content.userInfo = ["type": "installment_reminder", "monthKey": monthKey]

    let request = UNNotificationRequest(
      identifier: "installment_reminder_\(monthKey)", content: content, trigger: trigger)

    notificationCenter.add(request) { error in
      if let error = error {
        logError("Error scheduling installment reminder for month \(monthKey): \(error)")
      }
    }
  }
}
