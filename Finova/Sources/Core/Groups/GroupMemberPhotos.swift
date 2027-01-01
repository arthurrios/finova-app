//
//  GroupMemberPhotos.swift
//  Finova
//
//  Each member's profile photo, for the other members of a family group (Arthur, 2026-12-31).
//
//  The photo travels in the member's own row (`group_members.photo`): a small square JPEG as base64
//  text, inside the group's own iCloud zone or Drive files like every other group row. A View only
//  member's photo gets there through the owner's phone (`GroupPhotoRelay`). Only the member and the owner may change it (`GroupWire.selfEditable`); it is cleared
//  when the member leaves or is removed (`GroupSpaceStore.saveMember`).
//
//  - `publish` runs in each group pass. It writes only when this phone's photo file is not the one it
//    sent last, so a phone with no photo, or an old one, never replaces the photo of another phone.
//  - A build from before this field refuses the photo. An owner's phone on such a build may also put
//    "no photo" back, so an empty photo is sent again, at most once a day.
//
//  Android: `GroupMemberPhotos.kt`, the same rules.
//

import CryptoKit
import Foundation

enum GroupMemberPhotos {
    /// Pixels per side: the largest avatar on screen is 56 pt.
    static let side = 192
    /// The text a phone accepts from another member. Larger is ignored (a changed app).
    static let maxTextLength = 96 * 1024
    static let resendSeconds: TimeInterval = 24 * 3600

    static func stateKey(groupId: String, account: String) -> String { "group_photo:\(groupId):\(account)" }

    /// Puts this phone's photo on this login's member row. True when the row changed.
    /// - Parameter shrink: the saved photo file to the small JPEG that is sent.
    static func publish(_ file: Data, groupId: String, uid: String, db: DBHelper, now: Date = Date(),
                        shrink: (Data) -> Data? = GroupMemberPhotos.small) -> Bool {
        let row = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        guard let member = db.queryRows("""
            SELECT device_ids, photo FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;
            """, [row]).first,
              // A phone the group does not know yet: the others would refuse the change.
              GroupWire.decodeDeviceIds((member["device_ids"] as? String).map(SyncValue.text)).contains(db.syncDeviceId)
        else { return false }
        let current = member["photo"] as? String ?? ""
        let mark = SHA256.hash(data: file).prefix(8).map { String(format: "%02x", $0) }.joined()
        let key = stateKey(groupId: groupId, account: uid)
        let state = (db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String)?
            .split(separator: "|").map(String.init) ?? []

        if state.first == mark {
            let sentAt = state.count > 1 ? TimeInterval(state[1]) ?? 0 : 0
            guard current.isEmpty, now.timeIntervalSince1970 - sentAt >= resendSeconds else { return false }
        }
        func remember() {
            db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                            [key, "\(mark)|\(Int(now.timeIntervalSince1970))"])
        }
        // The first time on this phone, and another phone of this person already sent a photo: keep it.
        if state.isEmpty, !current.isEmpty {
            remember()
            return false
        }
        guard let text = shrink(file)?.base64EncodedString(), text.count <= maxTextLength else { return false }
        guard text == current
                || db.runStatement("UPDATE FamilyGroupMembers SET photo = ? WHERE uuid = ?;", [text, row]) else { return false }
        remember()
        return text != current
    }

    /// The group is gone from this phone: a later join sends the photo again.
    static func forget(groupId: String, account: String, db: DBHelper) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [stateKey(groupId: groupId, account: account)])
        GroupPhotoRelay.forget(groupId: groupId, account: account, db: db)
    }

    /// The JPEG of each active member who has one, by uid.
    static func load(groupId: String, db: DBHelper) -> [String: Data] {
        var photos: [String: Data] = [:]
        for row in db.queryRows("""
            SELECT uid, photo FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0 AND is_removed = 0 AND IFNULL(photo, '') <> '';
            """, [groupId]) {
            guard let uid = row["uid"] as? String, let text = row["photo"] as? String,
                  text.count <= maxTextLength, let data = Data(base64Encoded: text) else { continue }
            photos[uid] = data
        }
        return photos
    }
}

/// Where the member who added a row goes, next to its date. The date is never cut: when the room is
/// short, first the name is shortened, then the member moves to a line above the date, and only when
/// the row is not tall enough for that does the name, and at last the photo, give way.
enum GroupMemberLine: Equatable {
  case oneLine, twoLines, photoAndDate, dateOnly

  static func fitting(
    width: Double, height: Double, photo: Double, name: Double, shortestName: Double, dot: Double,
    date: Double, extras: Double, twoLineHeight: Double
  ) -> GroupMemberLine {
    if photo + min(name, shortestName) + dot + date + extras <= width { return .oneLine }
    if twoLineHeight <= height, date <= width, photo < width { return .twoLines }
    return photo + date <= width ? .photoAndDate : .dateOnly
  }
}
