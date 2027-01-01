//
//  GroupSpaceStore.swift
//  Finova
//
//  The local side of one family group (docs/family-groups-build.md): the sync store of the group's
//  space, and the group's own rows (`FamilyGroups`, `FamilyGroupMembers`, wire `groups` /
//  `group_members`) read into and written from the `FamilyGroup` / `GroupMember` models.
//
//  Writes here are local edits: they go through SQL, so the clock triggers stamp them and the
//  group store sends them. No CloudKit, no UI.
//

import Foundation

enum GroupSpaceStore {

    /// The sync store of a group's space on one cloud. Reads and sends only this group's rows.
    static func syncStore(db: DBHelper, account: String, groupId: String, place: SyncPlace = .icloud,
                          variant: String = "", backup: ((String) -> Bool)? = nil) -> DatabaseSyncStore {
        DatabaseSyncStore(db: db, account: account, place: place, variant: variant, space: .group(groupId), backup: backup)
    }

    // MARK: - Read

    /// A group and its members (removed members included, deleted rows not). Nil when the group row
    /// is missing or deleted.
    static func load(groupId: String, db: DBHelper) -> FamilyGroup? {
        guard let row = db.queryRows("""
            SELECT uuid, name, currency, owner_uid, created_at, moved_to FROM FamilyGroups
             WHERE uuid = ? AND is_deleted = 0;
            """, [groupId]).first,
              let ownerUid = row["owner_uid"] as? String else { return nil }
        let members = loadMembers(groupId: groupId, db: db)
        var group = FamilyGroup(
            id: groupId, name: row["name"] as? String ?? "", ownerUid: ownerUid,
            ownerName: members.first { $0.uid == ownerUid }?.name ?? "",
            currency: row["currency"] as? String ?? "BRL",
            createdAt: date(row["created_at"]))
        group.hasMoved = !((row["moved_to"] as? String) ?? "").isEmpty
        // No member row of the owner yet (still downloading): keep the one the model makes.
        if !members.isEmpty { group.members = members }
        return group
    }

    /// Every group on this device that is not deleted, by name.
    static func allGroups(db: DBHelper) -> [FamilyGroup] {
        db.queryRows("SELECT uuid FROM FamilyGroups WHERE is_deleted = 0 ORDER BY name, uuid;", [])
            .compactMap { ($0["uuid"] as? String).flatMap { load(groupId: $0, db: db) } }
    }

    static func loadMembers(groupId: String, db: DBHelper) -> [GroupMember] {
        db.queryRows("""
            SELECT uid, name, role, permissions, publishes, device_ids, cloud_id, is_removed, joined_at
              FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0
             ORDER BY joined_at, uid;
            """, [groupId]).compactMap { row -> GroupMember? in
            guard let uid = row["uid"] as? String else { return nil }
            var permissions = GroupPermissions.fromJSON(row["permissions"] as? String ?? "{}")
            // Transparent Mode is the member's own switch, kept in its own field.
            permissions.publishesPersonalLedger = (row["publishes"] as? Int ?? 0) != 0
            var member = GroupMember(
                uid: uid, name: row["name"] as? String ?? "",
                role: GroupRole(rawValue: row["role"] as? String ?? "") ?? .member,
                permissions: permissions,
                joinedAt: date(row["joined_at"]),
                isRemoved: (row["is_removed"] as? Int ?? 0) != 0,
                deviceIds: GroupWire.decodeDeviceIds((row["device_ids"] as? String).map(SyncValue.text)),
                cloudId: row["cloud_id"] as? String)
            if member.role == .owner { member.permissions.publishesPersonalLedger = permissions.publishesPersonalLedger }
            return member
        }
    }

    // MARK: - Write

    /// Saves the group row and every member row. Only changed fields get a new clock.
    @discardableResult
    static func save(_ group: FamilyGroup, db: DBHelper, account: String, zoneOwner: String? = nil) -> Bool {
        do {
            try db.inTransaction {
                guard db.runStatement("""
                    INSERT INTO FamilyGroups (uuid, name, currency, owner_uid, created_at, shared_group_id, user_id, ck_zone_owner)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (uuid) DO UPDATE SET
                        name = excluded.name, currency = excluded.currency,
                        ck_zone_owner = COALESCE(excluded.ck_zone_owner, FamilyGroups.ck_zone_owner);
                    """, [group.id, group.name, group.currency, group.ownerUid, seconds(group.createdAt),
                          group.id, account, zoneOwner]) else {
                    throw SyncStoreError.writeFailed("group \(group.id)")
                }
                for member in group.members {
                    guard saveMemberRow(member, groupId: group.id, db: db, account: account) else {
                        throw SyncStoreError.writeFailed("group member \(member.uid)")
                    }
                }
            }
            return true
        } catch {
            logError("[Groups] Could not save group \(group.id): \(error)")
            return false
        }
    }

    /// Saves one member row. The uid, role at creation and join date are fixed after the first save
    /// (`GroupChangeGuard` refuses changes to them); the rest follows the model.
    @discardableResult
    static func saveMember(_ member: GroupMember, groupId: String, db: DBHelper, account: String) -> Bool {
        saveMemberRow(member, groupId: groupId, db: db, account: account)
    }

    private static func saveMemberRow(_ member: GroupMember, groupId: String, db: DBHelper, account: String) -> Bool {
        let deviceIds: String
        if case .text(let json) = GroupWire.encodeDeviceIds(member.deviceIds) { deviceIds = json } else { deviceIds = "[]" }
        return db.runStatement("""
            INSERT INTO FamilyGroupMembers (uuid, uid, name, role, permissions, publishes, device_ids, cloud_id,
                                            is_removed, joined_at, shared_group_id, user_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (uuid) DO UPDATE SET
                name = excluded.name, role = excluded.role, permissions = excluded.permissions,
                publishes = excluded.publishes, device_ids = excluded.device_ids,
                cloud_id = COALESCE(FamilyGroupMembers.cloud_id, excluded.cloud_id),
                is_removed = excluded.is_removed,
                photo = CASE WHEN excluded.is_removed = 1 THEN NULL ELSE FamilyGroupMembers.photo END;
            """, [GroupWire.memberRowUuid(groupId: groupId, uid: member.uid), member.uid, member.name,
                  member.role.rawValue, member.permissions.asJSON,
                  member.permissions.publishesPersonalLedger ? 1 : 0, deviceIds, member.cloudId,
                  member.isRemoved ? 1 : 0, seconds(member.joinedAt), groupId, account])
    }

    /// The group's adjusted balance, in cents. Set by the owner, synced with the group row.
    static func balanceOffset(groupId: String, db: DBHelper) -> Int {
        db.queryRows("SELECT balance_offset AS v FROM FamilyGroups WHERE uuid = ?;", [groupId])
            .first?["v"] as? Int ?? 0
    }

    @discardableResult
    static func setBalanceOffset(_ offset: Int, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroups SET balance_offset = ? WHERE uuid = ?;", [offset, groupId])
    }

    /// The CloudKit zone owner of a group (members reach the zone through the shared database).
    static func zoneOwner(groupId: String, db: DBHelper) -> String? {
        db.queryRows("SELECT ck_zone_owner FROM FamilyGroups WHERE uuid = ?;", [groupId]).first?["ck_zone_owner"] as? String
    }

    // MARK: - Helpers

    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    private static func date(_ raw: Any?) -> Date {
        Date(timeIntervalSince1970: TimeInterval(raw as? Int ?? 0))
    }
}
