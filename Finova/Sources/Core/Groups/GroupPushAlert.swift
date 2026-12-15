//
//  GroupPushAlert.swift
//  Finova
//
//  The visible CloudKit push of iCloud family groups. Silent pushes alone do not reach a phone with
//  Background App Refresh off, and iOS delays them on a busy phone, so group changes came hours
//  late. Now each group push also carries a short alert:
//
//  - Members: one database subscription on the shared database (`memberSubscriptionId`). Its id is
//    new, so a phone with the old silent one saves the alert one at its next run and drops the old.
//  - Owners: one zone subscription per owned `Group-*` zone in the private database. A database
//    subscription there would also fire for the personal ledger.
//  - The alert text is generic (no names, no amounts, no titles): it goes through Apple as it is,
//    and it shows before the app runs. `content-available` stays, so the app still wakes (when iOS
//    lets it) and posts its own detailed notice.
//  - When the app has pulled the groups, it removes the generic alert: the detailed notice
//    replaces it, or nothing was worth a notice (this login's own change, the switch is off).
//

import CloudKit
import Foundation
import UserNotifications

enum GroupPushAlert {
    /// Members: the shared database subscription, with the alert.
    static let memberSubscriptionId = "nituva-group-alerts-v2"
    /// The old silent shared database subscription. Deleted when the new one is saved.
    static let legacyMemberSubscriptionId = "nituva-group-changes"
    /// Owners: one zone subscription per owned group zone.
    static let ownerSubscriptionPrefix = "nituva-group-zone-"

    /// No title: iOS already shows the app name above the alert.
    static let bodyKey = "groups.push.alert.body"

    static func ownerSubscriptionId(zoneName: String) -> String { ownerSubscriptionPrefix + zoneName }

    static func isGroupSubscription(_ id: String?) -> Bool {
        guard let id else { return false }
        return id == memberSubscriptionId || id == legacyMemberSubscriptionId || id.hasPrefix(ownerSubscriptionPrefix)
    }

    /// The alert of every group subscription.
    static func notificationInfo() -> CKSubscription.NotificationInfo {
        let info = CKSubscription.NotificationInfo()
        info.alertLocalizationKey = bodyKey
        info.soundName = "default"
        info.shouldSendContentAvailable = true
        return info
    }

    /// A CloudKit push about a family group: the shared database (a group this login joined) or an
    /// owned `Group-*` zone in the private database.
    static func isGroupPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let note = CKNotification(fromRemoteNotificationDictionary: userInfo),
              note.containerIdentifier == SyncCloudRecordFormat.containerId else { return false }
        if let database = note as? CKDatabaseNotification { return database.databaseScope == .shared }
        if let zone = note as? CKRecordZoneNotification, let zoneID = zone.recordZoneID {
            return zone.databaseScope == .private && GroupZoneTarget(zoneID: zoneID) != nil
        }
        return false
    }

    /// The notification is the generic alert of a group subscription.
    static func isGroupAlert(userInfo: [AnyHashable: Any]) -> Bool {
        guard userInfo["ck"] != nil, let note = CKNotification(fromRemoteNotificationDictionary: userInfo) else {
            return false
        }
        return isGroupSubscription(note.subscriptionID)
    }

    /// The group a tapped alert is about. The app's own notice names it; an owner's zone alert
    /// names its zone; a member's alert (the whole shared database) names none, so it is the only
    /// group this login has, or nil when there are several.
    static func groupToOpen(userInfo: [AnyHashable: Any], memberGroups: [String]) -> String? {
        if let groupId = userInfo[GroupActivityNotifier.groupIdKey] as? String { return groupId }
        guard isGroupAlert(userInfo: userInfo) else { return nil }
        if let zone = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKRecordZoneNotification,
           let zoneID = zone.recordZoneID, let target = GroupZoneTarget(zoneID: zoneID) {
            return target.groupId
        }
        return memberGroups.count == 1 ? memberGroups[0] : nil
    }

    /// A tap on a group notice: the app's own, or the generic CloudKit one.
    static func isGroupTap(userInfo: [AnyHashable: Any]) -> Bool {
        userInfo[GroupActivityNotifier.groupIdKey] is String || isGroupAlert(userInfo: userInfo)
    }

    /// Removes the generic group alerts from the lock screen and Notification Center.
    static func clearDelivered(center: UNUserNotificationCenter = .current()) {
        center.getDeliveredNotifications { delivered in
            let ids = delivered.filter { isGroupAlert(userInfo: $0.request.content.userInfo) }
                .map(\.request.identifier)
            guard !ids.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }
}
