//
//  NotificationSettingsViewModel.swift
//  Finova
//
//  Created by Claude on 29/01/2026.
//

import Foundation

protocol NotificationSettingsViewModelDelegate: AnyObject {
  func didUpdateNotificationSettings(
    allDisabled: Bool,
    transactionEnabled: Bool,
    appUpdateEnabled: Bool,
    negativeBalanceEnabled: Bool,
    creditCardStatementEnabled: Bool
  )
}

final class NotificationSettingsViewModel {
  weak var delegate: NotificationSettingsViewModelDelegate?

  private let preferencesManager = NotificationPreferencesManager.shared

  // MARK: - Public Methods

  func loadSettings() {
    notifyDelegate()
  }

  func toggleAllNotifications(_ disabled: Bool) {
    preferencesManager.allNotificationsDisabled = disabled
    notifyDelegate()
  }

  func toggleTransactionNotifications(_ enabled: Bool) {
    preferencesManager.transactionNotificationsEnabled = enabled
    notifyDelegate()
  }

  func toggleAppUpdateNotifications(_ enabled: Bool) {
    preferencesManager.appUpdateNotificationsEnabled = enabled
    notifyDelegate()
  }

  func toggleNegativeBalanceNotifications(_ enabled: Bool) {
    preferencesManager.negativeBalanceNotificationsEnabled = enabled
    notifyDelegate()
  }

  func toggleCreditCardStatementNotifications(_ enabled: Bool) {
    preferencesManager.creditCardStatementNotificationsEnabled = enabled
    notifyDelegate()
  }

  // MARK: - By space

  /// Personal first, then each group this login is an active member of.
  func spaces(db: DBHelper = .shared) -> [(groupId: String?, title: String, isOn: Bool)] {
    let uid = SpaceReminders.currentUid
    var rows: [(groupId: String?, title: String, isOn: Bool)] = [
      (nil, "settings.notifications.personalReminders".localized,
       !SpaceReminders.isOff(groupId: nil, uid: uid, db: db))
    ]
    guard let uid, db.isInitialized else { return rows }
    for group in GroupSpaceStore.allGroups(db: db) where group.activeMember(uid) != nil {
      rows.append((group.id, String(format: "settings.notifications.groupReminders".localized, group.name),
                   !SpaceReminders.isOff(groupId: group.id, uid: uid, db: db)))
    }
    return rows
  }

  func toggleSpaceReminders(groupId: String?, enabled: Bool) {
    guard let uid = SpaceReminders.currentUid else { return }
    SpaceReminders.setOff(!enabled, groupId: groupId, uid: uid)
    notifyDelegate()
  }

  // MARK: - Private Methods

  private func notifyDelegate() {
    delegate?.didUpdateNotificationSettings(
      allDisabled: preferencesManager.allNotificationsDisabled,
      transactionEnabled: preferencesManager.transactionNotificationsEnabled,
      appUpdateEnabled: preferencesManager.appUpdateNotificationsEnabled,
      negativeBalanceEnabled: preferencesManager.negativeBalanceNotificationsEnabled,
      creditCardStatementEnabled: preferencesManager.creditCardStatementNotificationsEnabled
    )
  }
}
