//
//  GroupCloudKitService.swift
//  Finova
//
//  Family groups on iCloud, at the service level (docs/family-groups-plan.md sections 1, 3, 8, 9):
//  create, share, invite, permissions on the share (layer 3), remove, leave, delete, join, account
//  deletion. The screens call this; nothing here shows UI.
//
//  Every function waits for CloudKit: call it off the main thread (the `async` versions at the end
//  do that). Rules:
//  - Every action is checked by `GroupRules` first (the screens show a lock with the same reason).
//  - Owning a group is gated by `GroupOwnershipGate`.
//  - Joining reads the whole group first (hydration), and only then writes this login's member row.
//  - Leave, removal and delete remove the group's rows from THIS device only, after a backup and
//    without tombstones. Only "delete group" deletes in the cloud (the owner's zone).
//

import CloudKit
import Foundation

enum GroupServiceError: Error, Equatable, CustomStringConvertible {
    case notAllowed(GroupDenial)
    /// This login's plan does not include owning a group.
    case cannotOwnGroups
    case unknownGroup
    case noShare
    case notAGroupShare
    case notSignedIn
    case backupFailed
    /// The phone uses another iCloud account than the one the delete was planned with.
    case otherICloudAccount
    /// Google Drive has no separate parts yet (`FamilyParts`): a move would show limited people everything.
    case hasLimitedPeople

    var description: String {
        switch self {
        case .notAllowed(let denial): return "Not allowed in this group (\(denial))"
        case .cannotOwnGroups: return "This plan can not own a family group"
        case .unknownGroup: return "Unknown family group"
        case .noShare: return "The group's iCloud share was not found"
        case .notAGroupShare: return "This iCloud share is not a Nituva family group"
        case .notSignedIn: return "Sign in to Nituva to join the group"
        case .backupFailed: return "Could not take a backup first"
        case .hasLimitedPeople: return "Some people see only a part of this group, which needs iCloud"
        case .otherICloudAccount: return "Another iCloud account is signed in"
        }
    }
}

extension Notification.Name {
    /// A group was created, joined, left, removed or deleted on this device.
    static let familyGroupsChanged = Notification.Name("familyGroupsChanged")
    static let driveCopyStepChanged = Notification.Name("driveCopyStepChanged")
}

/// One group the account delete still has to delete (owner) or leave (member).
struct GroupExit: Codable, Equatable {
    let groupId: String
    let zoneOwner: String
    /// True only for a group this LOGIN owns, in this iCloud user's own zone.
    let deletes: Bool
    /// The iCloud user the plan was made with: nothing runs against another one.
    let cloudUser: String

    var target: GroupZoneTarget { GroupZoneTarget(groupId: groupId, zoneOwner: zoneOwner) }
}

/// The group part of an account delete, kept by the deleted login's uid until it is done.
struct PendingGroupExits {
    static let key = "account.delete.pendingGroupExits.v1"
    /// The synced keychain in the app (`SyncedKeychainJobs`): the plan survives reinstall, and the
    /// login's other phones finish it.
    let defaults: PendingJobStore

    init(defaults: PendingJobStore = SyncedKeychainJobs.shared) { self.defaults = defaults }

    var all: [String: [GroupExit]] {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([String: [GroupExit]].self, from: data) else { return [:] }
        return decoded
    }

    func set(_ account: String, _ exits: [GroupExit]) {
        var map = all
        map[account] = exits.isEmpty ? nil : exits
        defaults.set(try? JSONEncoder().encode(map), forKey: Self.key)
    }
}

final class GroupCloudKitService {
    static let shared = GroupCloudKitService()

    let backend: GroupCloudBackend
    let db: DBHelper
    let backup: (String) -> Bool
    /// One sync run of one group (pull, then send). `GroupSyncController` in the app.
    let runGroup: (GroupZoneTarget, String) throws -> SyncRunReport
    private let defaults: UserDefaults
    /// Where account-delete plans wait: the synced keychain in the app, the test's defaults in tests.
    private let exitStore: PendingJobStore
    /// Drive groups go to `GroupDriveService` (same rules, Google Drive instead of iCloud).
    private let drive: () -> GroupDriveService
    /// The relay of encrypted group notices: a deleted group's entry goes.
    let notices: GroupNoticeSending
    private let lock = NSLock()
    private var pendingShare: CKShare.Metadata?

    init(db: DBHelper = .shared, backend: GroupCloudBackend = GroupSyncController.defaultBackend,
         backup: ((String) -> Bool)? = nil,
         runGroup: ((GroupZoneTarget, String) throws -> SyncRunReport)? = nil,
         defaults: UserDefaults = .standard,
         drive: (() -> GroupDriveService)? = nil,
         notices: GroupNoticeSending = GroupSyncController.defaultNoticeSender) {
        self.db = db
        self.notices = notices
        self.drive = drive ?? { .shared }
        self.backend = backend
        self.defaults = defaults
        self.exitStore = defaults === UserDefaults.standard ? SyncedKeychainJobs.shared : defaults
        self.backup = backup ?? { reason in
            BackupService.shared.createBackup(tag: reason, snapshot: { db.snapshotDatabase(tag: $0) }) != nil
        }
        self.runGroup = runGroup ?? { target, account in
            try GroupSyncController.shared.run(target, account: account)
        }
    }

    // MARK: - Helpers

    func target(_ groupId: String, account: String) throws -> GroupZoneTarget {
        guard let target = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else {
            throw GroupServiceError.unknownGroup
        }
        return target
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

    /// View only (no switch on) is enforced by iCloud too: a read-only participant (layer 3).
    static func isViewOnly(_ member: GroupMember) -> Bool {
        var permissions = member.permissions
        permissions.publishesPersonalLedger = false
        return permissions == .viewOnly
    }

    // MARK: - Create

    /// Makes a group owned by this login: its zone, the groups row, the owner's member row (this
    /// device's id, `cloud_id` = this iCloud user) and a zone-wide share for invites.
    /// `place`: where the owner keeps the group (Arthur's pick 2 A): iCloud (Apple only) or Google
    /// Drive (iPhone and Android).
    @discardableResult
    func createGroup(name: String, currency: String, account: String, ownerName: String,
                     place: SyncPlace = .icloud) throws -> FamilyGroup {
        if place == .drive {
            return try drive().createGroup(name: name, currency: currency, account: account, ownerName: ownerName)
        }
        guard GroupOwnershipGate.canOwnGroup() else { throw GroupServiceError.cannotOwnGroups }
        let cloudId = try backend.currentUserRecordName()
        var group = FamilyGroup(name: name, ownerUid: account, ownerName: ownerName, currency: currency)
        group.members[0].deviceIds = [db.syncDeviceId]
        group.members[0].cloudId = cloudId
        let target = GroupZoneTarget(groupId: group.id, zoneOwner: CKCurrentUserDefaultName)

        try backend.createZone(target.zoneID)
        let share = CKShare(recordZoneID: target.zoneID)
        share[CKShare.SystemFieldKey.title] = name
        share.publicPermission = .none
        try backend.saveShare(share, scope: .private)

        guard GroupSpaceStore.save(group, db: db, account: account, zoneOwner: CKCurrentUserDefaultName) else {
            throw SyncStoreError.writeFailed("group \(group.id)")
        }
        GroupLocalStore.registerZone(target, account: account, db: db)
        // The first run reads the (empty) zone and sends the group rows. A failure here only
        // delays the send to the next pass.
        do { _ = try runGroup(target, account) } catch { logWarning("[Groups] First send of \(group.id.prefix(8)) waits: \(error)") }
        changed()
        return group
    }

    // MARK: - Share and invites

    /// The group's zone-wide share, for `UICloudSharingController` (invite). The owner gets one
    /// made if it is missing; a member reads the one the owner made.
    func share(groupId: String, account: String) throws -> CKShare {
        let target = try target(groupId, account: account)
        guard !target.isDrive else { throw GroupServiceError.noShare }  // Drive: `GroupDriveService.invite`
        let group = try group(groupId)
        try decide(.invite, account: account, group: group)
        if let share = try backend.fetchShare(zoneID: target.zoneID, scope: target.scope) { return share }
        guard target.ownedHere else { throw GroupServiceError.noShare }
        let share = CKShare(recordZoneID: target.zoneID)
        share[CKShare.SystemFieldKey.title] = group.name
        share.publicPermission = .none
        return try backend.saveShare(share, scope: .private)
    }

    /// The container the share lives in (for `UICloudSharingController`).
    var container: CKContainer { backend.container }

    /// Owner only: makes the share match the member rows. View only members are read-only
    /// participants (layer 3), everyone else read-write; removed members leave the share.
    /// Participants with no member row yet (invited, not joined) are left as they are.
    func applySharePermissions(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        if target.isDrive { return try drive().applyFolderPermissions(groupId: groupId, account: account) }
        let group = try group(groupId)
        guard group.isOwner(account), target.ownedHere else { throw GroupServiceError.notAllowed(.onlyOwner) }
        guard let share = try backend.fetchShare(zoneID: target.zoneID, scope: .private) else {
            throw GroupServiceError.noShare
        }
        var edited = false
        for participant in share.participants where participant.role != .owner {
            guard let name = participant.userIdentity.userRecordID?.recordName,
                  let member = group.members.first(where: { $0.cloudId == name }) else { continue }
            if member.isRemoved {
                share.removeParticipant(participant)
                edited = true
                continue
            }
            let wanted: CKShare.ParticipantPermission = Self.isViewOnly(member) ? .readOnly : .readWrite
            if participant.permission != wanted {
                participant.permission = wanted
                edited = true
            }
        }
        if edited { try backend.saveShare(share, scope: .private) }
        if GroupDriveCopy.target(groupId: groupId, account: account, db: db) != nil {
            // Without Google now: every sync of the copy does this again.
            do { try drive().applyFolderPermissions(groupId: groupId, account: account) } catch {
                logWarning("[Groups] Drive copy's permissions wait: \(error)")
            }
        }
    }

    /// Owner only: a member's switches (section 9). View only also becomes read-only in iCloud.
    func updatePermissions(groupId: String, memberUid: String, permissions: GroupPermissions,
                           account: String) throws {
        let group = try group(groupId)
        try decide(.editPermissions(memberUid: memberUid), account: account, group: group)
        guard var member = group.members.first(where: { $0.uid == memberUid }) else { throw GroupServiceError.unknownGroup }
        let publishes = member.permissions.publishesPersonalLedger
        member.permissions = permissions
        member.permissions.publishesPersonalLedger = publishes  // the member's own switch
        guard GroupSpaceStore.saveMember(member, groupId: groupId, db: db, account: account) else {
            throw SyncStoreError.writeFailed("member \(memberUid)")
        }
        try applySharePermissions(groupId: groupId, account: account)
        // At once: the member's phone learns it is View only right after the cloud made it
        // read-only, so it stops writing (its push address then goes through the owner).
        do { _ = try runGroup(try target(groupId, account: account), account) } catch {
            logWarning("[Groups] Permissions not sent yet: \(error)")
        }
        changed()
    }

    /// Removes a member (owner, or a member with the remove switch). Their rows stay in the group.
    /// The owner's phone also takes them out of the share; for a member who removes someone, the
    /// owner's phone does that on its next pass (`GroupSyncController`).
    func removeMember(groupId: String, memberUid: String, account: String) throws {
        let group = try group(groupId)
        try decide(.removeMember(uid: memberUid), account: account, group: group)
        guard var member = group.members.first(where: { $0.uid == memberUid }) else { throw GroupServiceError.unknownGroup }
        member.isRemoved = true
        guard GroupSpaceStore.saveMember(member, groupId: groupId, db: db, account: account) else {
            throw SyncStoreError.writeFailed("member \(memberUid)")
        }
        if group.isOwner(account) { try applySharePermissions(groupId: groupId, account: account) }
        // At once, not at the next sync: the run sends the removal and makes a new notice key, so
        // the removed member's copy of the old key stops working now.
        do { _ = try runGroup(try target(groupId, account: account), account) } catch {
            logWarning("[Groups] Removal not sent yet: \(error)")
        }
        changed()
    }

    // MARK: - Leave and delete

    /// A member leaves: marks their member row removed (sent if the cloud answers), leaves the
    /// iCloud share, then removes the group's rows from this device (backup first, no tombstones).
    /// Nothing in the cloud is deleted.
    func leave(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        if target.isDrive { return try drive().leave(groupId: groupId, account: account) }
        let group = try group(groupId)
        try decide(.leave, account: account, group: group)
        guard backup("pre-group-leave") else { throw GroupServiceError.backupFailed }
        if var me = group.members.first(where: { $0.uid == account }), !me.isRemoved {
            me.isRemoved = true
            GroupSpaceStore.saveMember(me, groupId: groupId, db: db, account: account)
            do { _ = try runGroup(target, account) } catch { logWarning("[Groups] Leave note not sent: \(error)") }
        }
        try backend.leaveShare(zoneID: target.zoneID)
        try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db,
                                               backup: { _ in true }, reason: "leave")
        changed()
    }

    /// Owner only: deletes the group for everyone (its zone). Backup first. Members' phones see the
    /// zone go and remove the group locally (`GroupSyncController`).
    func deleteGroup(groupId: String, account: String) throws {
        let target = try target(groupId, account: account)
        if target.isDrive { return try drive().deleteGroup(groupId: groupId, account: account) }
        let group = try group(groupId)
        try decide(.deleteGroup, account: account, group: group)
        guard target.ownedHere else { throw GroupServiceError.notAllowed(.onlyOwner) }
        guard backup("pre-group-delete") else { throw GroupServiceError.backupFailed }
        // The Drive copy first: without Google nothing is deleted, and the owner can try again.
        if let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db) {
            try drive().deleteCopy(copy, account: account)
        }
        for part in try backend.ownPartZoneIDs(groupId: groupId) { try backend.deleteZone(part) }
        try backend.deleteZone(target.zoneID)
        notices.deleteOwner(groupId: groupId)
        try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db,
                                               backup: { _ in true }, reason: "delete")
        changed()
    }

    // MARK: - Join

    /// The user tapped an invite link (SceneDelegate). Accepted at once when a login is signed in;
    /// otherwise kept until the next sync pass of a signed-in login (`acceptPendingShare`).
    func handleIncomingShare(_ metadata: CKShare.Metadata, account: String?, memberName: String) {
        guard let account else {
            lock.withLock { pendingShare = metadata }
            logInfo("[Groups] Invite kept until a login is signed in")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.acceptShare(metadata, account: account, memberName: memberName)
            } catch {
                logError("[Groups] Could not join the group: \(error)")
                self.lock.withLock { self.pendingShare = metadata }
            }
        }
    }

    /// An invite that arrived before a login was signed in (or that failed): accepted now.
    func acceptPendingShare(account: String, memberName: String) {
        guard let metadata = lock.withLock({ () -> CKShare.Metadata? in
            defer { pendingShare = nil }
            return pendingShare
        }) else { return }
        do {
            try acceptShare(metadata, account: account, memberName: memberName)
        } catch {
            logError("[Groups] Could not join the group: \(error)")
        }
    }

    /// Accepts the invite in iCloud, then joins (`completeJoin`).
    @discardableResult
    func acceptShare(_ metadata: CKShare.Metadata, account: String, memberName: String) throws -> SyncRunReport {
        guard let target = GroupZoneTarget(zoneID: metadata.share.recordID.zoneID) else {
            throw GroupServiceError.notAGroupShare
        }
        try backend.accept(metadata)
        return try completeJoin(target, account: account, memberName: memberName)
    }

    /// After the share is accepted: a full pull of the group first (the device knows nothing of it
    /// yet; personal data is not touched), then this login's member row (role member, Member
    /// default switches, this device's id, `cloud_id` = this iCloud user: the join proof the other
    /// phones check against the cloud's stamp), then a run that sends it. A second phone of a
    /// login that already joined only adds its device id to the existing row.
    @discardableResult
    func completeJoin(_ target: GroupZoneTarget, account: String, memberName: String) throws -> SyncRunReport {
        let cloudId = try backend.currentUserRecordName()
        GroupLocalStore.registerZone(target, account: account, db: db)
        let pulled = try runGroup(target, account)
        GroupLocalStore.registerZone(target, account: account, db: db)  // the groups row exists now

        let existing = GroupSpaceStore.loadMembers(groupId: target.groupId, db: db).first { $0.uid == account }
        var member = existing ?? GroupMember(uid: account, name: memberName, role: .member,
                                             permissions: .memberDefault, joinedAt: Date(),
                                             deviceIds: [], cloudId: cloudId)
        let device = db.syncDeviceId
        if existing == nil || !member.deviceIds.contains(device) {
            member.deviceIds.insert(device)
            guard GroupSpaceStore.saveMember(member, groupId: target.groupId, db: db, account: account) else {
                throw SyncStoreError.writeFailed("own member row")
            }
            do { _ = try runGroup(target, account) } catch { logWarning("[Groups] Member row send waits: \(error)") }
        }
        try? backend.ensureSharedSubscription()
        changed()
        return pulled
    }

    // MARK: - Listing

    /// Every group zone this iCloud user reaches: joined (shared database) and owned (private).
    func listGroupZones() throws -> [GroupZoneTarget] {
        let joined = try backend.sharedZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
        let owned = try backend.ownGroupZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
        return owned + joined
    }

    // MARK: - Account deletion (plan section 8, Arthur's picks A and A)

    /// Groups this login owns that have other active members: the delete screen warns with these
    /// ("Casa has 2 other members. It will be deleted for them too.").
    func ownedGroupsWithOtherMembers(account: String) -> [(group: FamilyGroup, otherMembers: Int)] {
        GroupLocalStore.registeredZones(account: account, db: db).compactMap { target in
            guard let group = GroupSpaceStore.load(groupId: target.groupId, db: db), group.isOwner(account) else { return nil }
            let others = group.activeMembers.filter { $0.uid != account }.count
            return others > 0 ? (group, others) : nil
        }
    }

    /// Runs BEFORE the Nituva account is deleted (after the user saw the warning). It deletes and
    /// leaves nothing: a refused account delete must leave every group as it was. It only decides,
    /// per group, what `finishAccountDeletion` does once the account is gone.
    /// `listCloud`: this device syncs with iCloud, so also find groups made or joined on another
    /// phone of the login. Throws when a group can not be read: the account deletion waits.
    func prepareForAccountDeletion(account: String, listCloud: Bool = false) throws {
        let pending = PendingGroupExits(defaults: exitStore)
        pending.set(account, [])
        let known = GroupLocalStore.registeredZones(account: account, db: db)
        var found: [GroupZoneTarget] = []
        // iCloud is listed only when this login uses it: a Drive-only person may have no iCloud.
        let knownICloud = known.contains { !$0.isDrive }
        if listCloud || knownICloud {
            do { found = try listGroupZones().filter { !known.contains($0) } } catch {
                if knownICloud { throw error }
                logWarning("[Groups] Account delete: could not list group zones: \(error)")
            }
        }
        guard !(known + found).isEmpty else { return }
        var iCloudUser: String?
        var googleUser: String?
        func cloudUser(_ target: GroupZoneTarget) throws -> String {
            if target.isDrive {
                if googleUser == nil { googleUser = try drive().cloudUser() }
                return googleUser ?? ""
            }
            if iCloudUser == nil { iCloudUser = try backend.currentUserRecordName() }
            return iCloudUser ?? ""
        }
        var exits: [GroupExit] = []
        for target in known + found {
            let isKnown = known.contains(target)
            if !isKnown || GroupSpaceStore.load(groupId: target.groupId, db: db) == nil {
                _ = try runGroup(target, account)
            }
            let group = GroupSpaceStore.load(groupId: target.groupId, db: db)
            let owns = group?.isOwner(account) == true
            // A member (also a removed one whose phone still holds the zone) leaves it. A zone of
            // this iCloud user that another LOGIN owns is left whole.
            let joined = !target.ownedHere && group != nil
                && (isKnown || group?.activeMember(account) != nil)
            // The Drive copy of an owned group goes too.
            if owns, let copy = GroupDriveCopy.target(groupId: target.groupId, account: account, db: db) {
                exits.append(GroupExit(groupId: copy.groupId, zoneOwner: copy.zoneOwner, deletes: true, cloudUser: try cloudUser(copy)))
            }
            if owns || joined {
                exits.append(GroupExit(groupId: target.groupId, zoneOwner: target.zoneOwner,
                                       deletes: owns && target.ownedHere, cloudUser: try cloudUser(target)))
            } else if !isKnown {
                // Only undoes the pull above. A group this phone already held stays as it is,
                // since the account delete can still be refused.
                try forget(target.groupId, account: account)
            }
        }
        pending.set(account, exits)
    }

    /// Runs AFTER the account is gone: deletes each owned group for everyone (its zone, by zone
    /// ID) and leaves each joined one. Never deletes a record of a group this login does not own.
    /// Returns the first error; what is not done stays stored for the next try.
    @discardableResult
    func finishAccountDeletion(account: String) -> Error? {
        let pending = PendingGroupExits(defaults: exitStore)
        guard let exits = pending.all[account] else { return nil }
        var left: [GroupExit] = []
        var firstError: Error?
        for exit in exits {
            do { try finish(exit, account: account) } catch {
                logWarning("[Groups] Account delete: group \(exit.groupId.prefix(8)) not done: \(error)")
                left.append(exit)
                firstError = firstError ?? error
            }
        }
        pending.set(account, left)
        changed()
        return firstError
    }

    private func finish(_ exit: GroupExit, account: String) throws {
        if exit.target.isDrive { return try drive().finish(exit, account: account) }
        // First, before any cloud step can fail (offline): the notice relay delete waits in the
        // synced keychain until it is done (`GroupNoticeSender`).
        if exit.deletes { notices.deleteOwner(groupId: exit.groupId) }
        guard try backend.currentUserRecordName() == exit.cloudUser else { throw GroupServiceError.otherICloudAccount }
        let target = exit.target
        // False on a retry after this phone's data was cleared: the zone ID is all that is needed.
        let held = GroupLocalStore.zone(groupId: exit.groupId, account: account, db: db) != nil
        if exit.deletes {
            for part in try backend.ownPartZoneIDs(groupId: exit.groupId) { try backend.deleteZone(part) }
            try backend.deleteZone(target.zoneID)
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
            // A group this login owns in another iCloud user's zone can only be left too.
            if !target.ownedHere { try backend.leaveShare(zoneID: target.zoneID) }
        }
        if GroupLocalStore.zone(groupId: exit.groupId, account: account, db: db) != nil {
            try GroupLocalStore.removeGroupLocally(groupId: exit.groupId, account: account, db: db,
                                                   backup: backup, reason: "account-deletion")
        }
    }

    /// Drops this login's view of a group that is not its own. Another login of this phone may
    /// hold the same group: then only this login's registration goes.
    private func forget(_ groupId: String, account: String) throws {
        if GroupLocalStore.isRegisteredByAnotherLogin(groupId: groupId, account: account, db: db) {
            GroupLocalStore.unregisterZone(groupId: groupId, account: account, db: db)
        } else {
            try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db,
                                                   backup: backup, reason: "account-deletion")
        }
    }
}

// MARK: - Async API for the screens

extension GroupCloudKitService {
    private func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    func createGroup(name: String, currency: String, account: String, ownerName: String,
                     place: SyncPlace = .icloud) async throws -> FamilyGroup {
        try await offMain { try self.createGroup(name: name, currency: currency, account: account, ownerName: ownerName, place: place) }
    }

    func share(groupId: String, account: String) async throws -> CKShare {
        try await offMain { try self.share(groupId: groupId, account: account) }
    }

    func updatePermissions(groupId: String, memberUid: String, permissions: GroupPermissions, account: String) async throws {
        try await offMain { try self.updatePermissions(groupId: groupId, memberUid: memberUid, permissions: permissions, account: account) }
    }

    func removeMember(groupId: String, memberUid: String, account: String) async throws {
        try await offMain { try self.removeMember(groupId: groupId, memberUid: memberUid, account: account) }
    }

    func leave(groupId: String, account: String) async throws {
        try await offMain { try self.leave(groupId: groupId, account: account) }
    }

    func deleteGroup(groupId: String, account: String) async throws {
        try await offMain { try self.deleteGroup(groupId: groupId, account: account) }
    }

    func prepareForAccountDeletion(account: String, listCloud: Bool = false) async throws {
        try await offMain { try self.prepareForAccountDeletion(account: account, listCloud: listCloud) }
    }
}
