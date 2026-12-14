//
//  GroupCloudMove.swift
//  Finova
//
//  Moving a family group from iCloud to Google Drive (Arthur 2026-12-14, members move by a notice
//  in the app, pick "A"). Nothing is deleted anywhere: the iCloud copy stays as it is.
//
//  1. The owner taps "Move to Google Drive". Backup, a last iCloud sync, then a new Drive folder and
//     group key. The group row gets the Drive invite (`moved_to`) and is sent; only then the owner's
//     member row gets the owner's Google account (`cloud_id`): the guard allows the owner to change a
//     cloud identity only in a group that moved.
//  2. The owner's phone now syncs the group with Drive, and keeps the old iCloud zone in step too
//     (a "bridge", `group_moved_from:` in SyncState): a member who has not moved yet still sees and
//     sends changes through iCloud, and the owner's phone carries them across. Each field goes to
//     each cloud by its own sent marks (`SyncSent`), so the first Drive sync copies every row.
//  3. A member sees a notice. They connect Google; their phone writes their Google email on their
//     own member row (`drive_email`) and sends it by iCloud.
//  4. The owner's phone shares the Drive folder with that email (writer, or reader for View only)
//     and sets the member's `cloud_id` to the Google permission id that Drive gives back.
//  5. The member's phone sees the folder, joins it from the invite (full pull first), says
//     `is_on_drive`, and syncs with Drive only.
//  6. When every active member is on Drive, the owner's phone stops the bridge.
//

import Foundation
import UserNotifications

// MARK: - Local bookkeeping

extension GroupLocalStore {
    private static func bridgeKey(account: String, groupId: String) -> String { "group_moved_from:\(account):\(groupId)" }
    private static func sharedKey(account: String, groupId: String, uid: String) -> String {
        "group_move_shared:\(account):\(groupId):\(uid)"
    }

    /// The owner's old iCloud zone of a group that moved to Drive, kept in step until all moved.
    static func registerMoveBridge(_ target: GroupZoneTarget, account: String, db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                        [bridgeKey(account: account, groupId: target.groupId), target.zoneOwner])
    }

    static func moveBridges(account: String, db: DBHelper) -> [GroupZoneTarget] {
        let prefix = "group_moved_from:\(account):"
        return db.queryRows("SELECT key, value FROM SyncState WHERE substr(key, 1, ?) = ? ORDER BY key;",
                            [prefix.count, prefix]).compactMap { row in
            guard let key = row["key"] as? String, let owner = row["value"] as? String else { return nil }
            return GroupZoneTarget(groupId: String(key.dropFirst(prefix.count)), zoneOwner: owner)
        }
    }

    static func endMoveBridge(groupId: String, account: String, db: DBHelper) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [bridgeKey(account: account, groupId: groupId)])
        let prefix = "group_move_shared:\(account):\(groupId):"
        db.runStatement("DELETE FROM SyncState WHERE substr(key, 1, ?) = ?;", [prefix.count, prefix])
    }

    /// The owner shared the Drive folder with this member's Google email (the email it was shared with).
    static func sharedForMove(groupId: String, uid: String, account: String, db: DBHelper) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;",
                     [sharedKey(account: account, groupId: groupId, uid: uid)]).first?["value"] as? String
    }

    static func noteSharedForMove(groupId: String, uid: String, email: String, account: String, db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                        [sharedKey(account: account, groupId: groupId, uid: uid), email])
    }
}

/// The move fields of the group's own rows.
enum GroupMoveStore {
    struct MemberState: Equatable {
        let uid: String
        let driveEmail: String?
        let isOnDrive: Bool
        let isRemoved: Bool
    }

    /// The Drive invite the owner put on the group row: the group moved (or is moving) to Drive.
    static func movedTo(groupId: String, db: DBHelper) -> DriveGroupInvite? {
        guard let text = db.queryRows("SELECT moved_to FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0;",
                                      [groupId]).first?["moved_to"] as? String,
              let url = URL(string: text) else { return nil }
        return DriveGroupInvite(url: url)
    }

    @discardableResult
    static func setMovedTo(_ invite: DriveGroupInvite, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroups SET moved_to = ? WHERE uuid = ?;", [invite.url.absoluteString, groupId])
    }

    static func members(groupId: String, db: DBHelper) -> [MemberState] {
        db.queryRows("""
            SELECT uid, drive_email, is_on_drive, is_removed FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0;
            """, [groupId]).compactMap { row in
            guard let uid = row["uid"] as? String else { return nil }
            let email = (row["drive_email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return MemberState(uid: uid, driveEmail: email, isOnDrive: (row["is_on_drive"] as? Int ?? 0) != 0,
                               isRemoved: (row["is_removed"] as? Int ?? 0) != 0)
        }
    }

    static func member(_ uid: String, groupId: String, db: DBHelper) -> MemberState? {
        members(groupId: groupId, db: db).first { $0.uid == uid }
    }

    private static func update(_ column: String, _ value: Any?, uid: String, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroupMembers SET \(column) = ? WHERE uuid = ?;",
                        [value, GroupWire.memberRowUuid(groupId: groupId, uid: uid)])
    }

    @discardableResult
    static func setDriveEmail(_ email: String, uid: String, groupId: String, db: DBHelper) -> Bool {
        update("drive_email", email, uid: uid, groupId: groupId, db: db)
    }

    @discardableResult
    static func setOnDrive(uid: String, groupId: String, db: DBHelper) -> Bool {
        update("is_on_drive", 1, uid: uid, groupId: groupId, db: db)
    }

    /// Owner only (`GroupChangeGuard` lets only the owner change it): the member's Google account.
    @discardableResult
    static func setCloudId(_ cloudId: String, uid: String, groupId: String, db: DBHelper) -> Bool {
        update("cloud_id", cloudId, uid: uid, groupId: groupId, db: db)
    }

    /// Every active member's phone syncs with Drive: the bridge can stop.
    static func everyoneOnDrive(groupId: String, db: DBHelper) -> Bool {
        let active = members(groupId: groupId, db: db).filter { !$0.isRemoved }
        return !active.isEmpty && active.allSatisfy(\.isOnDrive)
    }

    /// What this login's screen shows for a group that moved.
    enum MemberStep: Equatable {
        /// Not moved, or this login is the owner, or already on Drive.
        case none
        /// The member must connect Google (the notice).
        case connectGoogle
        /// Asked: waiting for the owner's phone to share the folder.
        case waitingForOwner
    }

    static func memberStep(groupId: String, account: String, db: DBHelper) -> MemberStep {
        guard movedTo(groupId: groupId, db: db) != nil,
              let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db), !zone.isDrive,
              !zone.ownedHere, let me = member(account, groupId: groupId, db: db), !me.isRemoved else { return .none }
        return me.driveEmail == nil ? .connectGoogle : .waitingForOwner
    }
}

// MARK: - The service steps

extension GroupDriveService {
    /// Step 1, the owner: copy the iCloud group to a new Drive folder and tell the members.
    /// Safe to tap again: a group that already shows the move only syncs again.
    func moveToDrive(groupId: String, account: String) throws {
        guard let icloud = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else {
            throw GroupServiceError.unknownGroup
        }
        guard !icloud.isDrive else { return }  // already moved on this phone
        guard icloud.ownedHere else { throw GroupServiceError.notAllowed(.onlyOwner) }
        let group = try group(groupId)
        try decide(.moveToDrive, account: account, group: group)
        let backend = try backend()
        guard backup("pre-group-move") else { throw GroupServiceError.backupFailed }

        _ = try runGroup(icloud, account)  // the newest copy, before anything changes
        let cloudId = try backend.myPermissionId()
        let invite: DriveGroupInvite
        if let started = GroupMoveStore.movedTo(groupId: groupId, db: db), keys.load(groupId: groupId) != nil {
            invite = started  // an earlier try stopped after the folder was made
        } else {
            let folder = try backend.createFolder(name: "Nituva – \(group.name)", groupId: groupId)
            let chain = GroupKeyChain(key: GroupDriveCrypto.newKey())
            keys.save(chain, groupId: groupId)
            guard let key = chain.currentKey else { throw DriveGroupError.noKey }
            invite = DriveGroupInvite(groupId: groupId, folderId: folder, ownerCloudId: cloudId, epoch: chain.current,
                                      key: key, groupName: group.name,
                                      ownerName: group.activeMember(account)?.name ?? "")
        }
        // First the move itself, so every phone knows of it before any cloud identity changes
        // (`GroupChangeGuard` allows that only in a moved group).
        guard GroupMoveStore.setMovedTo(invite, groupId: groupId, db: db) else {
            throw SyncStoreError.writeFailed("moved_to \(groupId)")
        }
        _ = try runGroup(icloud, account)
        // The owner's row: the Google account (the Drive join proof), and "on Drive".
        GroupMoveStore.setCloudId(cloudId, uid: account, groupId: groupId, db: db)
        GroupMoveStore.setOnDrive(uid: account, groupId: groupId, db: db)
        _ = try runGroup(icloud, account)

        let drive = GroupZoneTarget.drive(groupId: groupId, folderId: invite.folderId, ownerCloudId: nil)
        GroupLocalStore.registerMoveBridge(icloud, account: account, db: db)
        GroupLocalStore.registerZone(drive, account: account, db: db)
        relay.createGroup(groupId, joinHash: GroupDriveCrypto.joinHash(secret: GroupDriveCrypto.joinSecret(groupKey: invite.key)))
        do {
            _ = try runGroup(drive, account)  // the copy; a failure only waits for the next sync
        } catch {
            logWarning("[Groups] First Drive copy of \(groupId.prefix(8)) waits: \(error)")
        }
        logInfo("[Groups] \(groupId.prefix(8)) moved to Google Drive; iCloud kept in step until all members move")
        changed()
    }

    /// Step 3, a member: ask for the Drive folder with this Google account.
    func requestDriveAccess(groupId: String, account: String, email: String) throws {
        guard let icloud = GroupLocalStore.zone(groupId: groupId, account: account, db: db), !icloud.isDrive,
              GroupMoveStore.movedTo(groupId: groupId, db: db) != nil else { throw GroupServiceError.unknownGroup }
        guard GroupMoveStore.setDriveEmail(email, uid: account, groupId: groupId, db: db) else {
            throw SyncStoreError.writeFailed("drive_email")
        }
        _ = try runGroup(icloud, account)
        _ = try? finishMemberMove(groupId: groupId, account: account)  // the owner may have shared already
        changed()
    }

    /// Step 4, the owner's phone on each sync: share the folder with members who asked. Returns how
    /// many were shared now.
    @discardableResult
    func shareWithMovingMembers(groupId: String, account: String) throws -> Int {
        guard let drive = GroupLocalStore.zone(groupId: groupId, account: account, db: db), drive.isDrive,
              drive.ownedHere, let folder = drive.driveFolderId else { return 0 }
        let group = try group(groupId)
        guard group.isOwner(account) else { return 0 }
        let backend = try backend()
        var shared = 0
        for member in GroupMoveStore.members(groupId: groupId, db: db) where member.uid != account && !member.isRemoved {
            guard let email = member.driveEmail,
                  GroupLocalStore.sharedForMove(groupId: groupId, uid: member.uid, account: account, db: db) != email,
                  let model = group.activeMember(member.uid) else { continue }
            let role: DriveShareRole = GroupCloudKitService.isViewOnly(model) ? .reader : .writer
            let permission = try backend.share(folderId: folder, email: email, role: role)
            GroupMoveStore.setCloudId(permission, uid: member.uid, groupId: groupId, db: db)
            GroupLocalStore.noteSharedForMove(groupId: groupId, uid: member.uid, email: email, account: account, db: db)
            shared += 1
        }
        return shared
    }

    /// Step 5, a member's phone on each sync: join the Drive folder once the owner shared it.
    /// False while the folder is not shared yet. Never shows the Google Picker.
    @discardableResult
    func finishMemberMove(groupId: String, account: String) throws -> Bool {
        guard GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) == .waitingForOwner,
              let invite = GroupMoveStore.movedTo(groupId: groupId, db: db) else { return false }
        let backend = try backend()
        do {
            guard try backend.folderOwner(invite.folderId) != nil else { return false }
        } catch DriveSyncError.http(let code, _) where code == 403 || code == 404 {
            return false
        }
        let name = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account)?.name ?? ""
        _ = try join(invite, account: account, memberName: name, allowPicker: false)
        GroupMoveStore.setOnDrive(uid: account, groupId: groupId, db: db)
        if let drive = GroupLocalStore.zone(groupId: groupId, account: account, db: db), drive.isDrive {
            do { _ = try runGroup(drive, account) } catch { logWarning("[Groups] On-Drive note waits: \(error)") }
        }
        logInfo("[Groups] \(groupId.prefix(8)) this phone now syncs the group with Google Drive")
        changed()
        return true
    }
}

// MARK: - The member's notice

enum GroupMoveNotice {
    private static func shownKey(_ groupId: String) -> String { "groups.moveNotice.shown.\(groupId)" }

    /// Once per group: "<group> moved to Google Drive. Open the group to keep syncing."
    static func showIfNeeded(groupId: String, account: String, db: DBHelper, defaults: UserDefaults = .standard) {
        guard GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) == .connectGoogle,
              !defaults.bool(forKey: shownKey(groupId)),
              let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return }
        defaults.set(true, forKey: shownKey(groupId))
        let content = UNMutableNotificationContent()
        content.body = "groups.move.notice".localized(group.name)
        content.sound = .default
        content.categoryIdentifier = GroupActivityNotifier.categoryIdentifier
        content.threadIdentifier = groupId
        content.userInfo = [GroupActivityNotifier.groupIdKey: groupId, "type": GroupActivityNotifier.categoryIdentifier]
        let request = UNNotificationRequest(identifier: "\(GroupActivityNotifier.identifierPrefix)\(groupId).move",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { logWarning("[Groups] Move notice not shown: \(error)") }
        }
    }
}
