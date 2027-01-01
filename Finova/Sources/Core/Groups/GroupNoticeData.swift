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

    /// The uids of the group's active members (removed and deleted rows are out). On the owner's phone also
    /// without the people who have only their own part: they get no notices and may not keep the key.
    static func activeMemberUids(groupId: String, db: DBHelper) -> Set<String> {
        Set(db.queryRows("""
            SELECT uid FROM FamilyGroupMembers WHERE shared_group_id = ? AND is_deleted = 0 AND is_removed = 0;
            """, [groupId]).compactMap { $0["uid"] as? String })
            .filter { !FamilyGroupStore.isClosed(uid: $0, groupId: groupId, db: db) }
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

    @discardableResult
    private static func setToken(_ token: String, groupId: String, uid: String, deviceId: String,
                                 knownDeviceOnly: Bool, db: DBHelper) -> Bool {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        guard let row = db.queryRows("""
            SELECT push_tokens, device_ids FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;
            """, [uuid]).first else { return false }
        let devices = GroupWire.decodeDeviceIds((row["device_ids"] as? String).map(SyncValue.text))
        if knownDeviceOnly, !devices.contains(deviceId) { return false }
        var map = decodeTokens(row["push_tokens"] as? String).filter { devices.contains($0.key) }
        // An empty address takes this phone off: its "Member alerts" switch is off.
        map[deviceId] = token.isEmpty ? nil : token
        let json = encodeTokens(map)
        guard json != (row["push_tokens"] as? String) else { return false }
        return db.runStatement("UPDATE FamilyGroupMembers SET push_tokens = ? WHERE uuid = ?;", [json, uuid])
    }

    /// The push addresses of every OTHER active member's phones: the maker is never alerted.
    static func otherMembersTokens(groupId: String, me: String, db: DBHelper) -> [String] {
        let rows = db.queryRows("""
            SELECT uid, push_tokens, access FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0 AND is_removed = 0 AND uid <> ?
             ORDER BY joined_at, uid;
            """, [groupId, me])
        var seen = Set<String>()
        // Never to a limited person: an alert says what they may not see.
        return rows.filter { FamilyAccess(text: $0["access"] as? String)?.seesEverything ?? true }
            .flatMap { decodeTokens($0["push_tokens"] as? String).sorted { $0.key < $1.key }.map(\.value) }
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
        let current = decodeTokens(json)[deviceId]
        return token.isEmpty ? current == nil : current == token  // "" = no address for this phone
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

    // MARK: - Device keys (`GroupDeviceKeys`)

    static func deviceKeys(groupId: String, uid: String, db: DBHelper) -> [String: String] {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        return decodeTokens(db.queryRows("SELECT device_keys FROM FamilyGroupMembers WHERE uuid = ?;", [uuid])
            .first?["device_keys"] as? String)
    }

    /// This phone's public key on this login's member row (only for a phone in the row's device
    /// list). True when the row changed.
    @discardableResult
    static func setMyDeviceKey(_ publicKey: String, groupId: String, uid: String, deviceId: String, db: DBHelper) -> Bool {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        guard let row = db.queryRows("""
            SELECT device_keys, device_ids FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;
            """, [uuid]).first else { return false }
        let devices = GroupWire.decodeDeviceIds((row["device_ids"] as? String).map(SyncValue.text))
        guard devices.contains(deviceId) else { return false }
        var map = decodeTokens(row["device_keys"] as? String).filter { devices.contains($0.key) }
        map[deviceId] = publicKey
        let json = encodeTokens(map)
        guard json != (row["device_keys"] as? String) else { return false }
        return db.runStatement("UPDATE FamilyGroupMembers SET device_keys = ? WHERE uuid = ?;", [json, uuid])
    }

    // MARK: - Addresses that reach the owner through the relay

    enum AddressOutcome: Equatable {
        /// Signed by the key in the member's row: written on the row (the caller runs the group).
        case written(groupId: String)
        /// Same address as the row already has.
        case unchanged
        /// A phone with no key in the row: waits for the owner to compare the codes.
        case waitingForOwner(groupId: String, uid: String)
        /// Not for a group this login owns, bad or old signature, a key that does not match, a non-member.
        case refused
    }

    /// A phone the owner has not confirmed yet (kept on the owner's phone only, in SyncState).
    struct AddressRequest: Codable, Equatable {
        let groupId: String
        let uid: String
        let device: String
        let key: String
        let token: String
        /// When it arrived (seconds). A request older than `GroupDeviceKeys.maxAge` is dropped, so a
        /// key search has a short window. Nil only in requests saved before this field.
        var at: Int? = nil

        var code: String { GroupDeviceKeys.confirmCode(groupId: groupId, uid: uid, device: device, publicKey: key) }
    }

    private static let requestPrefix = "address_request|"

    /// Owner's phone: a quiet push brought an address. Opens it with the key of each group this login
    /// owns. It must be signed (`GroupDeviceKeys.verify`) by a member of that group. When the member's
    /// row has a key for that phone, the signature must be from it; a phone with no key waits for the
    /// owner (`AddressRequest`, never trusted on first arrival).
    static func acceptAddress(box: String, account: String, db: DBHelper, now: Date = Date()) -> AddressOutcome {
        let owned = db.queryRows("""
            SELECT uuid, notice_key FROM FamilyGroups WHERE owner_uid = ? AND is_deleted = 0 AND notice_key IS NOT NULL;
            """, [account])
        for row in owned {
            guard let groupId = row["uuid"] as? String, let text = row["notice_key"] as? String,
                  let key = Data(base64Encoded: text), key.count == 32,
                  let content = try? GroupNoticeBox.open(box, noticeKey: key),
                  content.g == groupId else { continue }
            if let part = content.p {
                return GroupPhotoRelay.accept(part, groupId: groupId, owner: account, db: db, now: now)
            }
            guard let address = content.a else { continue }
            guard address.u != account, activeMemberUids(groupId: groupId, db: db).contains(address.u),
                  GroupDeviceKeys.verify(address, groupId: groupId, now: now), let publicKey = address.k else {
                logWarning("[Notices] \(groupId.prefix(8)): an address was refused")
                return .refused
            }
            switch deviceKeys(groupId: groupId, uid: address.u, db: db)[address.d] {
            case publicKey?:
                guard setToken(address.t, groupId: groupId, uid: address.u, deviceId: address.d,
                               knownDeviceOnly: true, db: db) else {
                    return hasToken(address.t, groupId: groupId, uid: address.u, deviceId: address.d, db: db)
                        ? .unchanged : .refused
                }
                logInfo("[Notices] \(groupId.prefix(8)): a View only member's address written")
                return .written(groupId: groupId)
            case nil:
                // A phone with no key that wants no alerts: nothing to confirm.
                guard !address.t.isEmpty else { return .unchanged }
                let request = AddressRequest(groupId: groupId, uid: address.u, device: address.d, key: publicKey,
                                             token: address.t, at: Int(now.timeIntervalSince1970))
                guard let json = try? JSONEncoder().encode(request), let value = String(data: json, encoding: .utf8) else {
                    return .refused
                }
                db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                                ["\(requestPrefix)\(groupId)|\(address.u)|\(address.d)", value])
                logInfo("[Notices] \(groupId.prefix(8)): a new phone waits for the owner's code check")
                return .waitingForOwner(groupId: groupId, uid: address.u)
            default:
                logWarning("[Notices] \(groupId.prefix(8)): an address with another key was refused")
                return .refused
            }
        }
        return .refused
    }

    /// Owner's phone: the phones waiting for the code check in this group.
    static func addressRequests(groupId: String, db: DBHelper, now: Date = Date()) -> [AddressRequest] {
        let all = db.queryRows("SELECT value FROM SyncState WHERE key LIKE ? ORDER BY key;", ["\(requestPrefix)\(groupId)|%"])
            .compactMap { ($0["value"] as? String).flatMap { try? JSONDecoder().decode(AddressRequest.self, from: Data($0.utf8)) } }
        let members = activeMemberUids(groupId: groupId, db: db)
        var live: [AddressRequest] = []
        for request in all {
            let age = now.timeIntervalSince1970 - TimeInterval(request.at ?? 0)
            if members.contains(request.uid), age <= GroupDeviceKeys.maxAge {
                live.append(request)
            } else {
                removeRequest(request, db: db)  // expired, or the member left
            }
        }
        return live
    }

    private static func removeRequest(_ request: AddressRequest, db: DBHelper) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;",
                        ["\(requestPrefix)\(request.groupId)|\(request.uid)|\(request.device)"])
    }

    /// Owner's phone, after the owner saw the same code on both phones: the phone joins the member's
    /// device list with its key and address. True when the row changed (the caller runs the group).
    @discardableResult
    static func confirmAddress(_ request: AddressRequest, db: DBHelper) -> Bool {
        defer { removeRequest(request, db: db) }
        let uuid = GroupWire.memberRowUuid(groupId: request.groupId, uid: request.uid)
        guard let row = db.queryRows("""
            SELECT device_ids FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;
            """, [uuid]).first else { return false }
        var devices = GroupWire.decodeDeviceIds((row["device_ids"] as? String).map(SyncValue.text))
        if !devices.contains(request.device) {
            devices.insert(request.device)
            guard case .text(let json) = GroupWire.encodeDeviceIds(devices),
                  db.runStatement("UPDATE FamilyGroupMembers SET device_ids = ? WHERE uuid = ?;", [json, uuid]) else { return false }
        }
        var keys = deviceKeys(groupId: request.groupId, uid: request.uid, db: db)
        keys[request.device] = request.key
        guard db.runStatement("UPDATE FamilyGroupMembers SET device_keys = ? WHERE uuid = ?;", [encodeTokens(keys), uuid]) else {
            return false
        }
        setToken(request.token, groupId: request.groupId, uid: request.uid, deviceId: request.device,
                 knownDeviceOnly: true, db: db)
        return true
    }

    /// Owner's phone: the owner refused (the codes did not match, or not now).
    static func refuseAddress(_ request: AddressRequest, db: DBHelper) {
        removeRequest(request, db: db)
    }

    /// My own phones' addresses (never sent to).
    static func myTokens(groupId: String, me: String, db: DBHelper) -> Set<String> {
        let uuid = GroupWire.memberRowUuid(groupId: groupId, uid: me)
        let json = db.queryRows("SELECT push_tokens FROM FamilyGroupMembers WHERE uuid = ?;", [uuid]).first?["push_tokens"] as? String
        return Set(decodeTokens(json).values)
    }
}
