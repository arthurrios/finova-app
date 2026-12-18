//
//  NotificationService.swift
//  NituvaNotices
//
//  The Notification Service Extension of end-to-end encrypted group notices
//  (functions/notice.js, `GroupNoticeSender`). A group alert arrives with a generic text and a
//  sealed box (`nb`). This extension opens the box with the group keys the app shared
//  (`GroupNoticeShared`) and shows the maker's text: "Ana added Groceries, R$ 50,00 in Casa".
//
//  - Read only: it never touches the app's database. It writes one small file entry (notice id and
//    row keys, no text) so the app does not show the same change again, and removes the app's own
//    local notice for the same rows if that came first.
//  - Any failure (no key yet, a key rotated, a bad box, time running out): the generic text stays.
//

import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var fallback: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        fallback = request.content
        guard let box = request.content.userInfo["nb"] as? String,
              let content = Self.open(box, keys: GroupNoticeShared.allKeys()),
              content.a == nil, !content.b.isEmpty else {
            // An address box (a View only member's push address) is never a notice: if an older
            // relay sent it as an alert, the generic text stays.
            return finish(request.content)
        }
        let better = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        // Several changes (2026-12-17): the group name over three lines (who and how many, counts,
        // examples); an older maker's box: its summary over one line per change. Line 1 says when the
        // change was made if that is over an hour ago.
        let shown = content.shown(suffix: GroupNoticeTime.suffix(content.t, now: Date()))
        if !shown.title.isEmpty { better.title = shown.title }
        better.body = shown.body
        better.threadIdentifier = content.g
        better.categoryIdentifier = "GROUP_ACTIVITY"
        // Over 7 days old: no alert should show (only the in-app list, under its real date). An
        // extension can not drop a push without Apple's filtering entitlement, so it goes in quietly:
        // no banner, no sound, no screen wake. The app files it under its edit time.
        if GroupNoticeTime.isStale(content.t, now: Date()) {
            better.sound = nil
            better.interruptionLevel = .passive
            better.relevanceScore = 0
        }
        var info = request.content.userInfo
        info.removeValue(forKey: "nb")
        // The same keys the app's own alert carries.
        for (key, value) in content.alertUserInfo { info[key] = value }
        info["noticeId"] = content.id
        better.userInfo = info

        GroupNoticeShared.recordShown(id: content.id, rows: content.r, file: GroupNoticeShared.defaultFile)
        Self.removeLocalNotices(covering: Set(content.r)) { [weak self] in self?.finish(better) }
    }

    override func serviceExtensionTimeWillExpire() {
        if let fallback { finish(fallback) }
    }

    private func finish(_ content: UNNotificationContent) {
        contentHandler?(content)
        contentHandler = nil
    }

    /// The box opens with exactly one of this phone's group keys (the box hides which group).
    static func open(_ box: String, keys: [String: Data]) -> GroupNoticeContent? {
        for key in keys.values {
            if let content = try? GroupNoticeBox.open(box, noticeKey: key) { return content }
        }
        return nil
    }

    /// The app's own local notice for the same rows came first: it goes, this one stays.
    private static func removeLocalNotices(covering rows: Set<String>, then done: @escaping () -> Void) {
        guard !rows.isEmpty else { return done() }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered.compactMap { note -> String? in
                guard let own = note.request.content.userInfo["groupRows"] as? [String],
                      GroupNoticeShared.localNoticeIsCovered(localRows: own, boxRows: rows) else { return nil }
                return note.request.identifier
            }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
            done()
        }
    }
}
