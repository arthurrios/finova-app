//
//  GroupNoticeData.swift
//  Finova
//
//  What end-to-end encrypted group notices need, kept in the group's own data (so only members can
//  read it, and our server keeps nothing):
//  - `groups.notice_key`: 32 random bytes (base64), made by the owner's phone. The box key and the
//    relay's membership proof come from it (`GroupNoticeBox`). Owner only (`GroupChangeGuard`).
//  - `group_members.push_tokens`: JSON object {sync device id: FCM push address} of that member's
//    phones. Each member writes their own row (`GroupWire.selfEditable`). A View only member can not
//    write to the group (read-only in iCloud, a reader in Google Drive): their phone sends its
//    address to the owner's phones through the notice relay, sealed with the notice key, and the
//    owner's phone writes it (`sendAddress`, `acceptAddress`).
//  Plain SQL on the synced columns: the clock triggers stamp each change, and the next group run
//  sends it.
//

import CryptoKit
import Foundation

enum GroupNoticeData {

    // MARK: - Notice key

    static func noticeKey(groupId: String, db: DBHelper) -> Data? {
        guard let text = db.queryRows("SELECT notice_key FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0;",
                                      [groupId]).first?["notice_key"] as? String,
              let key = Data(base64Encoded: text), key.count == 32 else { return nil }
        return key
    }

    /// Owner's phone: makes the group's notice key once. True when it made one now.
    @discardableResult
    static func ensureNoticeKey(groupId: String, db: DBHelper,
                                random: () -> Data = { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }) -> Bool {
        guard noticeKey(groupId: groupId, db: db) == nil else { return false }
        let key = random()
        guard key.count == 32 else { return false }
        return db.runStatement("UPDATE FamilyGroups SET notice_key = ? WHERE uuid = ? AND notice_key IS NULL;",
                               [key.base64EncodedString(), groupId]) && db.lastChangeCount > 0
    }

    // MARK: - New key when someone leaves

    private static func membersStateKey(_ groupId: String) -> String { "notice_members:\(groupId)" }

    /// The uids of the group's active members (removed and deleted rows are out).
    static func activeMemberUids(groupId: String, db: DBHelper) -> Set<String> {
        Set(db.queryRows("""
            SELECT uid FROM FamilyGroupMembers WHERE shared_group_id = ? AND is_deleted = 0 AND is_removed = 0;
            """, [groupId]).compactMap { $0["uid"] as? String })
    }

    /// Owner's phone: when a member who could read the current notice key is no longer active
    /// (removed by the owner, or left by themself), makes a new key. The relay then gets the new
    /// join proof (`GroupNoticeSending.registerOwner`), so the old key's proof stops working there.
    /// This phone remembers, in the database, which members were active with which key. True when
    /// the key changed now.
    @discardableResult
    static func rotateIfMemberLeft(groupId: String, db: DBHelper,
                                   random: () -> Data = { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }) -> Bool {
        guard let key = noticeKey(groupId: groupId, db: db) else { return false }
        let active = activeMemberUids(groupId: groupId, db: db)
        let stateKey = membersStateKey(groupId)
        let saved = (db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [stateKey]).first?["value"] as? String)
            .flatMap { try? JSONDecoder().decode(KeyMembers.self, from: Data($0.utf8)) }
        let tag = GroupNoticeBox.sha256Hex(key.base64EncodedString())
        var rotated = false
        var record = KeyMembers(key: tag, uids: active.sorted())
        // First sight of this key on this phone (a new phone, or an update to this build): any member
        // who already left may hold it, so a new key is made once.
        let leftBefore = saved == nil && !db.queryRows("""
            SELECT 1 FROM FamilyGroupMembers WHERE shared_group_id = ? AND (is_removed = 1 OR is_deleted = 1) LIMIT 1;
            """, [groupId]).isEmpty
        if leftBefore || (saved.map { $0.key == tag && !Set($0.uids).isSubset(of: active) } ?? false) {
            let fresh = random()
            if fresh.count == 32, db.runStatement("UPDATE FamilyGroups SET notice_key = ? WHERE uuid = ?;",
                                                   [fresh.base64EncodedString(), groupId]) {
                record = KeyMembers(key: GroupNoticeBox.sha256Hex(fresh.base64EncodedString()), uids: active.sorted())
                rotated = true
                logInfo("[Notices] \(groupId.prefix(8)): new notice key, a member left")
            }
        }
        // A key that changed elsewhere (this login's other phone) or new members: remember as is.
        if record != saved, let json = try? JSONEncoder().encode(record), let text = String(data: json, encoding: .utf8) {
            db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [stateKey, text])
        }
        return rotated
    }

    private struct KeyMembers: Codable, Equatable {
        /// SHA-256 of the key (base64), never the key.
        let key: String
        let uids: [String]
    }

    // MARK: - Push addresses

    private static let pushTokenKey = "groups.notice.pushToken"

    /// The FCM push address Firebase last gave this phone (`AppDelegate`).
    static func savedPushToken(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: pushTokenKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func savePushToken(_ token: String, defaults: UserDefaults = .standard) {
        defaults.set(token, forKey: pushTokenKey)
    }

    static func decodeTokens(_ json: String?) -> [String: String] {
        guard let json, let map = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else { return [:] }
        return map
    }

    static func encodeTokens(_ map: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(map)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Puts this phone's push address on this login's member row. Phones no longer in the row's
    /// device list lose theirs. True when the row changed.
    @discardableResult
    static func setMyToken(_ token: String, groupId: String, uid: String, deviceId: String, db: DBHelper) -> Bool {
        setToken(token, groupId: groupId, uid: uid, deviceId: deviceId, knownDeviceOnly: false, db: db)
    }

    private static func setToken(_ token: String, groupId: String, uid: String, deviceId: String,
                                 knownDeviceOnly: Bool, db: DBHelper) -> Bool {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        guard !token.isEmpty, let row = db.queryRows("""
            SELECT push_tokens, device_ids FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;
            """, [uuid]).first else { return false }
        let devices = GroupWire.decodeDeviceIds((row["device_ids"] as? String).map(SyncValue.text))
        if knownDeviceOnly, !devices.contains(deviceId) { return false }
        var map = decodeTokens(row["push_tokens"] as? String).filter { devices.contains($0.key) }
        map[deviceId] = token
        let json = encodeTokens(map)
        guard json != (row["push_tokens"] as? String) else { return false }
        return db.runStatement("UPDATE FamilyGroupMembers SET push_tokens = ? WHERE uuid = ?;", [json, uuid])
    }

    /// The push addresses of every OTHER active member's phones: the maker is never alerted.
    static func otherMembersTokens(groupId: String, me: String, db: DBHelper) -> [String] {
        let rows = db.queryRows("""
            SELECT uid, push_tokens FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0 AND is_removed = 0 AND uid <> ?
             ORDER BY joined_at, uid;
            """, [groupId, me])
        var seen = Set<String>()
        return rows.flatMap { decodeTokens($0["push_tokens"] as? String).sorted { $0.key < $1.key }.map(\.value) }
            .filter { seen.insert($0).inserted }
    }

    // MARK: - View only members' addresses, through the owner

    /// True when this member is View only: they can not write to the group.
    static func isViewOnly(groupId: String, uid: String, db: DBHelper) -> Bool {
        GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(uid).map(GroupCloudKitService.isViewOnly) ?? false
    }

    /// The owner's phones' push addresses.
    static func ownerTokens(groupId: String, db: DBHelper) -> [String] {
        guard let owner = db.queryRows("SELECT owner_uid FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0;",
                                       [groupId]).first?["owner_uid"] as? String else { return [] }
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: owner)
        let json = db.queryRows("SELECT push_tokens FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0;",
                                [uuid]).first?["push_tokens"] as? String
        return decodeTokens(json).sorted { $0.key < $1.key }.map(\.value)
    }

    /// True when this phone's address is already on the member row (as the group data has it).
    static func hasToken(_ token: String, groupId: String, uid: String, deviceId: String, db: DBHelper) -> Bool {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        let json = db.queryRows("SELECT push_tokens FROM FamilyGroupMembers WHERE uuid = ?;", [uuid]).first?["push_tokens"] as? String
        return decodeTokens(json)[deviceId] == token
    }

    /// The sealed address (same fixed size as a notice).
    static func addressBox(groupId: String, address: GroupNoticeAddress, noticeKey: Data) throws -> String {
        try GroupNoticeBox.seal(GroupNoticeContent(g: groupId, id: UUID().uuidString, b: "", a: address),
                                noticeKey: noticeKey)
    }

    /// Sent again only for a new address, or 6 hours later while the owner has not written it.
    static let addressResendSeconds: TimeInterval = 6 * 60 * 60
    private static func addressStateKey(_ groupId: String) -> String { "notice_address:\(groupId)" }

    static func addressDue(groupId: String, token: String, db: DBHelper, now: Date = Date()) -> Bool {
        guard let saved = db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [addressStateKey(groupId)])
            .first?["value"] as? String else { return true }
        let parts = saved.split(separator: "|")
        guard parts.count == 2, let at = TimeInterval(parts[1]),
              String(parts[0]) == GroupNoticeBox.sha256Hex(token) else { return true }
        return now.timeIntervalSince1970 - at >= addressResendSeconds
    }

    static func noteAddressSent(groupId: String, token: String, db: DBHelper, now: Date = Date()) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                        [addressStateKey(groupId), "\(GroupNoticeBox.sha256Hex(token))|\(Int(now.timeIntervalSince1970))"])
    }

    /// Owner's phone: a quiet push brought a View only member's address. Opens it with the key of
    /// each group this login owns; writes it on that member's row when the member is active and the
    /// phone is in the member's device list. Returns the group id when the row changed (the caller
    /// runs the group so the address goes out). Limit: any member holds the key, so a changed app
    /// could send an address for another member's known phone (as with device ids on data fields).
    @discardableResult
    static func acceptAddress(box: String, account: String, db: DBHelper) -> String? {
        let owned = db.queryRows("""
            SELECT uuid, notice_key FROM FamilyGroups WHERE owner_uid = ? AND is_deleted = 0 AND notice_key IS NOT NULL;
            """, [account])
        for row in owned {
            guard let groupId = row["uuid"] as? String, let text = row["notice_key"] as? String,
                  let key = Data(base64Encoded: text), key.count == 32,
                  let content = try? GroupNoticeBox.open(box, noticeKey: key),
                  content.g == groupId, let address = content.a, address.u != account,
                  activeMemberUids(groupId: groupId, db: db).contains(address.u) else { continue }
            let changed = setToken(address.t, groupId: groupId, uid: address.u, deviceId: address.d,
                                   knownDeviceOnly: true, db: db)
            if changed { logInfo("[Notices] \(groupId.prefix(8)): a View only member's address written") }
            return changed ? groupId : nil
        }
        return nil
    }

    /// My own phones' addresses (never sent to).
    static func myTokens(groupId: String, me: String, db: DBHelper) -> Set<String> {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: me)
        let json = db.queryRows("SELECT push_tokens FROM FamilyGroupMembers WHERE uuid = ?;", [uuid]).first?["push_tokens"] as? String
        return Set(decodeTokens(json).values)
    }
}
