//
//  GroupDriveService.swift
//  Finova
//
//  Family groups on Google Drive, at the service level: create, invite, join, permissions on the
//  folder (layer 3), remove, leave, delete, account deletion. The same rules as iCloud groups
//  (`GroupCloudKitService`): `GroupRules` first, `GroupOwnershipGate` to own, a full pull before the
//  member row on join, and leave/remove/delete take the group off THIS device only (backup, no
//  tombstones). Only "delete group" deletes in the cloud (the owner trashes the folder).
//
//  `GroupCloudKitService` sends Drive groups here, so the screens keep one entry point.
//  Every function waits for Google: call it off the main thread.
//

import CloudKit
import Foundation

enum DriveGroupError: Error, Equatable, CustomStringConvertible {
    /// Google says this account can not see the folder: the owner has not shared it with this
    /// Google account yet.
    case folderNotReachable
    /// The folder's owner is not the one the invite names: a forged or wrong link.
    case wrongOwner
    case noKey
    /// Members are still on their way from the last move.
    case stillMoving
    /// The Drive copy can not stop (`GroupDriveCopy`): someone is in the group only through it.
    case peopleOnDrive
    /// This login is in the group through iCloud; its Drive copy is for the others.
    case alreadyOnICloud
    /// The group is in iCloud and in Drive already: nothing to move.
    case alsoInDrive

    var description: String {
        switch self {
        case .folderNotReachable: return "This Google account can not open the group's folder yet"
        case .wrongOwner: return "The invite does not match the group's folder"
        case .noKey: return "The group key is missing on this phone. Open the invite link again."
        case .stillMoving: return "The group is still moving. Wait until every member moved."
        case .peopleOnDrive: return "Someone is in the group only through Google Drive"
        case .alreadyOnICloud: return "This login is in the group through iCloud"
        case .alsoInDrive: return "The group is in Google Drive already"
        }
    }
}

final class GroupDriveService {
    static let shared: GroupDriveService = {
        let service = GroupDriveService(personalFiles: GroupWebAccess.personalFiles)
        service.onCopyStep = { GroupSyncController.shared.noteCopyStep($1, $0) }
        return service
    }()

    let db: DBHelper
    private let backendProvider: () -> DriveGroupBackend?
    let keys: GroupKeyStore
    let relay: GroupWakeRelaying
    /// The relay of encrypted group notices: a deleted group's entry goes.
    let notices: GroupNoticeSending
    let backup: (String) -> Bool
    let runGroup: (GroupZoneTarget, String) throws -> SyncRunReport
    /// Shows Google's list of these files and waits until the person chose all of them.
    private let pickFiles: ([String]) throws -> Void
    /// The steps of turning the Drive copy on (`GroupDriveCopy`), nil at the end.
    var onCopyStep: (String, GroupDriveCopy.Step?) -> Void = { _, _ in }
    /// This person's own app folder (`GroupWebAccess`). Only `shared` has one.
    let personalFiles: () -> DriveAPI?

    init(db: DBHelper = .shared,
         backend: @escaping () -> DriveGroupBackend? = { GroupSyncController.defaultDriveBackend },
         keys: GroupKeyStore = GroupSyncController.defaultKeyStore,
         relay: GroupWakeRelaying = GroupSyncController.defaultRelay,
         backup: ((String) -> Bool)? = nil,
         runGroup: ((GroupZoneTarget, String) throws -> SyncRunReport)? = nil,
         notices: GroupNoticeSending = GroupSyncController.defaultNoticeSender,
         pickFiles: @escaping ([String]) throws -> Void = { try DriveFilePicker.pickAndWait($0) },
         personalFiles: @escaping () -> DriveAPI? = { nil }) {
        self.db = db
        self.personalFiles = personalFiles
        self.pickFiles = pickFiles
        self.notices = notices
        backendProvider = backend
        self.keys = keys
        self.relay = relay
        self.backup = backup ?? { reason in
            BackupService.shared.createBackup(tag: reason, snapshot: { db.snapshotDatabase(tag: $0) }) != nil
        }
        self.runGroup = runGroup ?? { target, account in try GroupSyncController.shared.run(target, account: account) }
    }

    func backend() throws -> DriveGroupBackend {
        guard let backend = backendProvider() else { throw DriveSyncError.notConnected }
        return backend
    }

    /// The owner of the group's files. A member can open them only after choosing them once in Google's
    /// list; `mayAsk` shows that list. Google answers 403 (or no owner) when they are not shared yet.
    private func reachableOwner(_ folderId: String, backend: DriveGroupBackend, mayAsk: Bool) throws -> String {
        func read() throws -> String? {
            do { return try backend.folderOwner(folderId) } catch DriveSyncError.http(403, _) { return nil }
        }
        do {
            if let owner = try read() { return owner }
            guard mayAsk, DriveSlotPlace(text: folderId) != nil else { throw DriveGroupError.folderNotReachable }
        } catch DriveSlotError.notAllPicked where mayAsk {}
        try choose(folderId, backend: backend)
        guard let owner = try read() else { throw DriveGroupError.folderNotReachable }
        return owner
    }

    private func choose(_ folderId: String, backend: DriveGroupBackend) throws {
        let files = try backend.filesToPick(folderId)
        if !files.isEmpty { try pickFiles(files) }
        try backend.notePicked(folderId)
    }

    /// The row "Choose the group's files": Google's list, then a sync.
    func chooseFiles(groupId: String, account: String) throws {
        if case .waitingForOwner(.drive) = GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) {
            guard try finishMemberMove(groupId: groupId, account: account, mayAsk: true) else {
                throw DriveGroupError.folderNotReachable
            }
            return
        }
        let target = try target(groupId, account: account)
        guard let folder = target.driveFolderId else { throw GroupServiceError.unknownGroup }
        try choose(folder, backend: backend())
        _ = try runGroup(target, account)
        changed()
    }

    /// The group's Drive files: its place, or the copy of an iCloud group (`GroupDriveCopy`).
    private func target(_ groupId: String, account: String) throws -> GroupZoneTarget {
        if let target = GroupLocalStore.zone(groupId: groupId, account: account, db: db), target.isDrive { return target }
        guard let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db) else {
            throw GroupServiceError.unknownGroup
        }
        return copy
    }

    func group(_ groupId: String) throws -> FamilyGroup {
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db) else { throw GroupServiceError.unknownGroup }
        return group
    }

    func decide(_ action: GroupAction, account: String, group: FamilyGroup) throws {
        let hydrated = GroupLocalStore.isHydrated(groupId: group.id, account: account, db: db)
        if case .denied(let denial) = GroupRules.decide(action, me: account, in: group, hydrated: hydrated) {
            throw GroupServiceError.notAllowed(denial)
        }
    }

    func changed() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) }
    }

    // MARK: - Create

    /// Makes a group owned by this login in its Google Drive: the folder, the group key, the groups
    /// row and the owner's member row (`cloud_id` = this Google account), then the first send.
    @discardableResult
    func createGroup(name: String, currency: String, account: String, ownerName: String) throws -> FamilyGroup {
        guard GroupOwnershipGate.canOwnGroup() else { throw GroupServiceError.cannotOwnGroups }
        let backend = try backend()
        let cloudId = try backend.myPermissionId()
        var group = FamilyGroup(name: name, ownerUid: account, ownerName: ownerName, currency: currency)
        group.members[0].deviceIds = [db.syncDeviceId]
        group.members[0].cloudId = cloudId

        let folder = try backend.createFolder(name: "Nituva – \(name)", groupId: group.id)
        let chain = GroupKeyChain(key: GroupDriveCrypto.newKey())
        keys.save(chain, groupId: group.id)
        let target = GroupZoneTarget.drive(groupId: group.id, folderId: folder, ownerCloudId: nil)

        guard GroupSpaceStore.save(group, db: db, account: account, zoneOwner: target.zoneOwner) else {
            throw SyncStoreError.writeFailed("group \(group.id)")
        }
        GroupLocalStore.registerZone(target, account: account, db: db)
        if let key = chain.currentKey {
            relay.createGroup(group.id, joinHash: GroupDriveCrypto.joinHash(secret: GroupDriveCrypto.joinSecret(groupKey: key)))
        }
        do { _ = try runGroup(target, account) } catch { logWarning("[Groups] First Drive send of \(group.id.prefix(8)) waits: \(error)") }
        changed()
        return group
    }

    // MARK: - Invite

    /// Gives `email` (the member's Google account) access to the folder, and returns the invite
    /// link with the group key. The owner sends the link by WhatsApp, Messages or e-mail.
    func invite(groupId: String, email: String, account: String) throws -> DriveGroupInvite {
        let target = try target(groupId, account: account)
        let group = try group(groupId)
        try decide(.invite, account: account, group: group)
        guard let folder = target.driveFolderId else { throw GroupServiceError.unknownGroup }
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { try backend().share(folderId: folder, email: trimmed, role: .writer) }
        return try inviteLink(groupId: groupId, account: account)
    }

    /// The invite link with the newest key (no new access is given).
    func inviteLink(groupId: String, account: String) throws -> DriveGroupInvite {
        let target = try target(groupId, account: account)
        let group = try group(groupId)
        guard let folder = target.driveFolderId else { throw GroupServiceError.unknownGroup }
        guard let chain = keys.load(groupId: groupId), let key = chain.currentKey else { throw DriveGroupError.noKey }
        let owner = target.ownedHere ? try backend().myPermissionId() : target.cloudOwner
        return DriveGroupInvite(groupId: groupId, folderId: try backend().currentPlace(folder), ownerCloudId: owner, epoch: chain.current, key: key,
                                groupName: group.name, ownerName: group.activeMember(group.ownerUid)?.name ?? "")
    }

    // MARK: - Join

    /// Joins from an invite link: Google must show the folder to this account (shared with it, and
    /// picked once), and its owner must be the one the link names. Then a full pull, then this
    /// login's member row (`cloud_id` = this Google account: the join proof other phones check
    /// against Google's owner stamp), then a send. A second phone of a member only adds its id.
    @discardableResult
    func join(_ invite: DriveGroupInvite, account: String, memberName: String, mayAsk: Bool = true) throws -> SyncRunReport {
        // In the group through iCloud already: its Drive copy must not take iCloud's place on this phone.
        if let held = GroupLocalStore.zone(groupId: invite.groupId, account: account, db: db), !held.isDrive,
           GroupMoveStore.movedTo(groupId: invite.groupId, db: db) == nil {
            throw DriveGroupError.alreadyOnICloud
        }
        let backend = try backend()
        let owner = try reachableOwner(invite.folderId, backend: backend, mayAsk: mayAsk)
        guard owner == invite.ownerCloudId else { throw DriveGroupError.wrongOwner }
        let cloudId = try backend.myPermissionId()

        var chain = keys.load(groupId: invite.groupId) ?? GroupKeyChain(key: invite.key, epoch: invite.epoch)
        if chain.keys[invite.epoch] == nil { chain.add(invite.key, epoch: invite.epoch) }
        keys.save(chain, groupId: invite.groupId)

        let mine = owner == cloudId
        let target = GroupZoneTarget.drive(groupId: invite.groupId, folderId: invite.folderId, ownerCloudId: mine ? nil : owner)
        GroupLocalStore.registerZone(target, account: account, db: db)
        let pulled = try runGroup(target, account)
        GroupLocalStore.registerZone(target, account: account, db: db)  // the groups row exists now

        let existing = GroupSpaceStore.loadMembers(groupId: invite.groupId, db: db).first { $0.uid == account }
        // The same, on a phone that did not know it: the others would refuse all this phone sends, because
        // this person's member row names their iCloud account.
        if !mine, let existing, !existing.isRemoved, existing.cloudId?.hasPrefix("_") == true {
            try GroupLocalStore.removeGroupLocally(groupId: invite.groupId, account: account, db: db, backup: { _ in true }, reason: "on-icloud")
            keys.remove(groupId: invite.groupId)
            throw DriveGroupError.alreadyOnICloud
        }
        var member = existing ?? GroupMember(uid: account, name: memberName, role: .member, permissions: .memberDefault,
                                             joinedAt: Date(), deviceIds: [], cloudId: cloudId)
        let device = db.syncDeviceId
        if existing == nil || !member.deviceIds.contains(device) {
            member.deviceIds.insert(device)
            guard GroupSpaceStore.saveMember(member, groupId: invite.groupId, db: db, account: account) else {
                throw SyncStoreError.writeFailed("own member row")
            }
            do { _ = try runGroup(target, account) } catch { logWarning("[Groups] Member row send waits: \(error)") }
        }
        if let key = keys.load(groupId: invite.groupId)?.currentKey {
            relay.joinGroup(invite.groupId, joinSecret: GroupDriveCrypto.joinSecret(groupKey: key))
        }
        changed()
        return pulled
    }

    /// A Drive group this app can see that this phone does not hold yet (a second phone of the same
    /// person). Needs the key, from iCloud Keychain; without it the group waits for the invite link.
    func adoptListedFolders(account: String) throws -> [GroupZoneTarget] {
        let backend = try backend()
        let me = try backend.myPermissionId()
        let known = Set(GroupLocalStore.registeredZones(account: account, db: db).map(\.groupId))
        var added: [GroupZoneTarget] = []
        let listed = try backend.groupFolders()
        let older = Set(listed.filter { DriveSlotPlace(text: $0.folderId) == nil }.map(\.groupId))
        for folder in listed where !known.contains(folder.groupId) {
            // A group that moved has two places. The older one first: its note leads to the new files,
            // and new files without that note may be half made.
            if older.contains(folder.groupId), DriveSlotPlace(text: folder.folderId) != nil { continue }
            guard keys.load(groupId: folder.groupId) != nil, let owner = folder.ownerId else { continue }
            let target = GroupZoneTarget.drive(groupId: folder.groupId, folderId: folder.folderId,
                                               ownerCloudId: owner == me ? nil : owner)
            GroupLocalStore.registerZone(target, account: account, db: db)
            added.append(target)
        }
        return added
    }

    // MARK: - Permissions on the folder (layer 3)

    /// Owner only: makes the folder match the member rows. View only = reader, others writer;
    /// removed members lose access. When someone lost access, the group key changes, so the files
    /// from now on are closed to them even if they kept a copy of the key.
    func applyFolderPermissions(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        let group = try group(groupId)
        guard group.isOwner(account), target.ownedHere, let folder = target.driveFolderId else {
            throw GroupServiceError.notAllowed(.onlyOwner)
        }
        let backend = try backend()
        let byId = Dictionary(try backend.permissions(folderId: folder).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var removed: [GroupMember] = []
        for member in group.members where member.uid != group.ownerUid {
            guard let cloudId = member.cloudId, let permission = byId[cloudId], permission.role != "owner" else { continue }
            if member.isRemoved {
                try backend.removePermission(folderId: folder, permissionId: cloudId)
                removed.append(member)
                continue
            }
            let wanted: DriveShareRole = GroupCloudKitService.isViewOnly(member) ? .reader : .writer
            if permission.role != wanted.rawValue {
                try backend.setRole(folderId: folder, permissionId: cloudId, role: wanted)
            }
        }
        guard !removed.isEmpty else { return }
        let older = olderFolders(groupId)
        for folder in older {
            for id in removed.compactMap(\.cloudId) {
                do { try backend.removePermission(folderId: folder, permissionId: id) } catch {
                    logWarning("[Groups] Older folder still open to a removed member: \(error)")
                }
            }
        }
        let chain = try DriveGroupCloud.rotateKey(target: target, backend: backend, keys: keys)
        for folder in older {
            // Members who did not move yet read the new key there.
            do { try DriveGroupCloud.writeKeyFile(chain, groupId: groupId, folder: folder, backend: backend) } catch {
                logWarning("[Groups] New key not in the older folder: \(error)")
            }
        }
        for member in removed { relay.removeMember(groupId, uid: member.uid) }
        if let key = chain.currentKey {
            relay.rotateJoinSecret(groupId, joinHash: GroupDriveCrypto.joinHash(secret: GroupDriveCrypto.joinSecret(groupKey: key)))
        }
    }

    // MARK: - Leave and delete

    /// A member leaves: marks their member row removed (sent if Google answers), gives up the folder
    /// access, then removes the group from this device (backup first, no tombstones).
    func leave(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        let group = try group(groupId)
        try decide(.leave, account: account, group: group)
        guard backup("pre-group-leave") else { throw GroupServiceError.backupFailed }
        if var me = group.members.first(where: { $0.uid == account }), !me.isRemoved {
            me.isRemoved = true
            GroupSpaceStore.saveMember(me, groupId: groupId, db: db, account: account)
            do { _ = try runGroup(target, account) } catch { logWarning("[Groups] Leave note not sent: \(error)") }
        }
        if let folder = target.driveFolderId, !target.ownedHere {
            let backend = try backend()
            let me = try backend.myPermissionId()
            try backend.removePermission(folderId: folder, permissionId: me)
            for older in olderFolders(groupId) { try? backend.removePermission(folderId: older, permissionId: me) }
        }
        relay.leaveGroup(groupId)
        GroupWebAccess.remove(groupId: groupId, account: account, files: personalFiles())
        try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db, backup: { _ in true }, reason: "leave")
        keys.remove(groupId: groupId)
        changed()
    }

    /// Owner only: deletes the group for everyone (the folder goes to the owner's Drive trash).
    /// Members' phones see the folder go and remove the group locally.
    func deleteGroup(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        let group = try group(groupId)
        try decide(.deleteGroup, account: account, group: group)
        guard target.ownedHere, let folder = target.driveFolderId else { throw GroupServiceError.notAllowed(.onlyOwner) }
        guard backup("pre-group-delete") else { throw GroupServiceError.backupFailed }
        let backend = try backend()
        let older = olderFolders(groupId) + FamilyDriveParts.places(groupId: groupId, db: db)
        try backend.trashFolder(folder)
        for folder in older { try? backend.trashFolder(folder) }
        relay.deleteGroup(groupId)
        GroupWebAccess.remove(groupId: groupId, account: account, files: personalFiles())
        notices.deleteOwner(groupId: groupId)
        try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db, backup: { _ in true }, reason: "delete")
        keys.remove(groupId: groupId)
        changed()
    }

    // MARK: - Account deletion

    /// This Google account's id, the `cloudUser` of an account-delete plan for Drive groups.
    func cloudUser() throws -> String { try backend().myPermissionId() }

    /// After the account is gone: an owned Drive group is trashed; a joined one is left (member row
    /// marked "Former member", Transparent copies tombstoned, folder access given up).
    func finish(_ exit: GroupExit, account: String) throws {
        // First, before any cloud step can fail (offline): the notice relay delete waits in the
        // synced keychain until it is done (`GroupNoticeSender`).
        if exit.deletes { notices.deleteOwner(groupId: exit.groupId) }
        let backend = try backend()
        guard try backend.myPermissionId() == exit.cloudUser else { throw GroupServiceError.otherICloudAccount }
        let target = exit.target
        let held = GroupLocalStore.zone(groupId: exit.groupId, account: account, db: db) != nil
        if exit.deletes {
            let older = olderFolders(exit.groupId) + FamilyDriveParts.places(groupId: exit.groupId, db: db)
            if let folder = target.driveFolderId { try backend.trashFolder(folder) }
            for folder in older { try? backend.trashFolder(folder) }
            relay.deleteGroup(exit.groupId)
        } else {
            if held, GroupSpaceStore.load(groupId: exit.groupId, db: db) != nil {
                _ = try runGroup(target, account)
                GroupLocalStore.tombstonePublishedCopies(groupId: exit.groupId, account: account, db: db)
                if var me = GroupSpaceStore.load(groupId: exit.groupId, db: db)?.members.first(where: { $0.uid == account }) {
                    me.isRemoved = true
                    me.name = GroupMember.formerMemberKey
                    me.permissions.publishesPersonalLedger = false
                    GroupSpaceStore.saveMember(me, groupId: exit.groupId, db: db, account: account)
                }
                _ = try runGroup(target, account)
            }
            if !target.ownedHere, let folder = target.driveFolderId {
                try backend.removePermission(folderId: folder, permissionId: exit.cloudUser)
            }
            relay.leaveGroup(exit.groupId)
        }
        if GroupLocalStore.zone(groupId: exit.groupId, account: account, db: db) != nil {
            try GroupLocalStore.removeGroupLocally(groupId: exit.groupId, account: account, db: db,
                                                   backup: backup, reason: "account-deletion")
        }
        keys.remove(groupId: exit.groupId)
    }
}

// MARK: - Async API for the screens

extension GroupDriveService {
    private func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }

    func invite(groupId: String, email: String, account: String) async throws -> DriveGroupInvite {
        try await offMain { try self.invite(groupId: groupId, email: email, account: account) }
    }

    func join(_ invite: DriveGroupInvite, account: String, memberName: String) async throws {
        _ = try await offMain { try self.join(invite, account: account, memberName: memberName) }
    }
}
