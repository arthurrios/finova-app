//
//  NotificationHistoryViewModel.swift
//  Finova
//
//  Created by Claude on 29/01/2026.
//

import Foundation

protocol NotificationHistoryViewModelDelegate: AnyObject {
  func didUpdateNotifications(_ notifications: [NotificationHistoryItem])
  func didMarkNotificationAsRead(at index: Int)
  func didDeleteNotification(at index: Int)
  func didClearAllNotifications()
  func didRequestOpenAppStore()
  func didRequestNavigateToTransaction(id: Int)
  func didRequestNavigateToStatement(statementId: Int)
}

final class NotificationHistoryViewModel {
  weak var delegate: NotificationHistoryViewModelDelegate?

  private let historyManager = NotificationHistoryManager.shared
  private var notifications: [NotificationHistoryItem] = []
  private var visibleIndices: Set<Int> = []

  // MARK: - Public Methods

  func loadNotifications() {
    notifications = historyManager.allNotifications
    delegate?.didUpdateNotifications(notifications)
  }

  func numberOfNotifications() -> Int {
    return notifications.count
  }

  func notification(at index: Int) -> NotificationHistoryItem? {
    guard index >= 0 && index < notifications.count else { return nil }
    return notifications[index]
  }

  /// Called when a notification cell becomes visible
  func notificationBecameVisible(at index: Int) {
    guard index >= 0 && index < notifications.count else { return }

    // Mark as visible for tracking
    visibleIndices.insert(index)

    // Mark as read if unread
    let notification = notifications[index]
    if !notification.isRead {
      historyManager.markAsRead(id: notification.id)
      notifications[index].isRead = true
      delegate?.didMarkNotificationAsRead(at: index)
    }
  }

  /// Called when user taps on a notification
  func didSelectNotification(at index: Int) {
    guard index >= 0 && index < notifications.count else { return }

    // Mark as read
    let notification = notifications[index]
    if !notification.isRead {
      historyManager.markAsRead(id: notification.id)
      notifications[index].isRead = true
      delegate?.didMarkNotificationAsRead(at: index)
    }

    // Handle navigation based on notification type
    switch notification.type {
    case .appUpdate:
      delegate?.didRequestOpenAppStore()
    case .transaction, .negativeBalance, .installment, .recurring:
      // Try to extract transaction ID from notification ID (format: transaction_<id>)
      if notification.id.hasPrefix("transaction_"),
         let transactionIdString = notification.id.split(separator: "_").last,
         let transactionId = Int(transactionIdString) {
        delegate?.didRequestNavigateToTransaction(id: transactionId)
      }
    case .creditCardStatement:
      // Extract statementId from ID (format: statement_due_<statementId> or statement_pay_<statementId>)
      if let statementIdString = notification.id.split(separator: "_").last,
         let statementId = Int(statementIdString) {
        delegate?.didRequestNavigateToStatement(statementId: statementId)
      }
    case .monthly, .groupInvitation, .other:
      // No navigation for these types. `.groupInvitation` entries can still sit in the saved history
      // from a build that had family groups; this one has nowhere to send them.
      break
    }
  }

  /// A line of a group notice's sublist: opens that transaction when it is on this phone.
  /// Only added and edited lines carry a row (a deleted one has nothing to open).
  func didSelectGroupRow(_ row: String) {
    guard let id = Self.transactionId(forRow: row) else { return }
    delegate?.didRequestNavigateToTransaction(id: id)
  }

  /// "transactions|<uuid>" to the local transaction id.
  static func transactionId(forRow row: String, db: DBHelper = .shared) -> Int? {
    let parts = row.split(separator: "|", maxSplits: 1).map(String.init)
    guard parts.count == 2, parts[0] == "transactions" else { return nil }
    let found = db.queryRows("SELECT id FROM Transactions WHERE uuid = ? LIMIT 1;", [parts[1]]).first?["id"]
    if let id = found as? Int { return id }
    if let id = found as? Int64 { return Int(id) }
    return nil
  }

  /// Called when view disappears - marks all visible notifications as read
  func viewWillDisappear() {
    // All visible notifications should already be marked as read
    // This ensures any edge cases are handled
    let unreadVisibleIds = visibleIndices.compactMap { index -> String? in
      guard index < notifications.count && !notifications[index].isRead else { return nil }
      return notifications[index].id
    }

    if !unreadVisibleIds.isEmpty {
      historyManager.markAsRead(ids: unreadVisibleIds)
    }
  }

  /// Deletes a notification at the specified index
  func deleteNotification(at index: Int) {
    guard index >= 0 && index < notifications.count else { return }
    let notification = notifications[index]
    historyManager.deleteNotification(id: notification.id)
    notifications.remove(at: index)
    delegate?.didDeleteNotification(at: index)
  }

  /// Clears all notifications
  func clearAllNotifications() {
    historyManager.clearHistory()
    notifications.removeAll()
    delegate?.didClearAllNotifications()
  }
}
