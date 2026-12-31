//
//  GroupCloudMove.swift
//  Finova
//
//  Moving a family group to the other cloud: iCloud → Google Drive, or Google Drive → iCloud
//  (Arthur 2026-12-14: members move by a notice in the app, pick "A"; the way back, pick "A" too).
//  Nothing is deleted anywhere: the old copy stays as it is.
//
//  1. The owner taps "Move to Google Drive" (or "Move to iCloud"). Backup, a last sync, then the new
//     place: a Drive folder and group key, or an iCloud zone and its share. The group row gets the
//     new place (`moved_to`: the Drive invite, or the iCloud share URL) and is sent; only then the
//     owner's member row gets the owner's account in the new cloud (`cloud_id`): the guard allows the
//     owner to change a cloud identity only in a group that moved.
//  2. The owner's phone now syncs the group with the new place, and keeps the old one in step too
//     (a "bridge", `group_moved_from:` in SyncState): a member who has not moved yet still sees and
//     sends changes through the old place, and the owner's phone carries them across. Each field
//     goes to each cloud by its own sent marks (`SyncSent`), so the first sync copies every row.
//  3. A member sees a notice. They connect Google (Drive), or tap "Join on iCloud"; their phone
//     writes their account in the new cloud on their own member row (`move_account`: the Google
//     email, or their iCloud user) and sends it through the old place.
//  4. The owner's phone opens the new place to that account (Drive: share the folder, writer or
//     reader for View only; iCloud: add them to the share, read-write or read-only) and sets the
//     member's `cloud_id` to their id there.
//  5. The member's phone sees it is open, joins (full pull first), notes `moved_for`, and syncs
//     with the new place only.
//  6. When every active member moved, the owner's phone stops the bridge.
//
//  `move_account` and `moved_for` name the move they belong to (`moveTag`, from `moved_to`), so a
//  group that moves back later never counts an old answer.
//
//  iCloud is Apple only: a member on Android can not follow a move to iCloud (Android has no family
//  groups yet, 2026-12-14).
//

import CloudKit
import CryptoKit
import Foundation
import UserNotifications

// MARK: - Local bookkeeping

extension GroupLocalStore {
    private static func bridgeKey(account: String, groupId: String) -> String { "group_moved_from:\(account):\(groupId)" }
    private static func sharedKey(account: String, groupId: String, uid: String) -> String {
        "group_move_shared:\(account):\(groupId):\(uid)"
    }

    /// The owner's old place of a group that moved, kept in step until all moved.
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

    /// The owner opened the new place to this member's account (the account it was opened to).
    static func sharedForMove(groupId: String, uid: String, account: String, db: DBHelper) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;",
                     [sharedKey(account: account, groupId: groupId, uid: uid)]).first?["value"] as? String
    }

    static func noteSharedForMove(groupId: String, uid: String, email: String, account: String, db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                        [sharedKey(account: account, groupId: groupId, uid: uid), email])
    }
}

/// Where a group moves to: the value of `moved_to`.
enum GroupMoveDestination: Equatable {
    case drive(DriveGroupInvite)
    /// The group zone's iCloud share URL.
    case icloud(URL)

    init?(text: String) {
        guard !text.isEmpty, let url = URL(string: text) else { return nil }
        if let invite = DriveGroupInvite(url: url) {
            self = .drive(invite)
        } else if url.host?.hasSuffix("icloud.com") == true {
            self = .icloud(url)
        } else {
            return nil
        }
    }

    var text: String {
        switch self {
        case .drive(let invite): return invite.url.absoluteString
        case .icloud(let url): return url.absoluteString
        }
    }

    var place: SyncPlace {
        switch self {
        case .drive: return .drive
        case .icloud: return .icloud
        }
    }
}

/// The move fields of the group's own rows.
enum GroupMoveStore {
    struct MemberState: Equatable {
        let uid: String
        /// The member's account in the new cloud, for THIS move (nil: not asked yet).
        let moveAccount: String?
        /// The member's phone syncs with the new place, for THIS move.
        let isMoved: Bool
        let isRemoved: Bool
    }

    private static func movedToText(groupId: String, db: DBHelper) -> String? {
        (db.queryRows("SELECT moved_to FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0;",
                      [groupId]).first?["moved_to"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where the owner moved (or is moving) the group, if anywhere.
    static func destination(groupId: String, db: DBHelper) -> GroupMoveDestination? {
        movedToText(groupId: groupId, db: db).flatMap(GroupMoveDestination.init(text:))
    }

    /// The Drive invite of a group that moved (or is moving) to Drive.
    static func movedTo(groupId: String, db: DBHelper) -> DriveGroupInvite? {
        if case .drive(let invite)? = destination(groupId: groupId, db: db) { return invite }
        return nil
    }

    /// Names one move: a short hash of `moved_to` (a new folder or a new share each time).
    static func moveTag(groupId: String, db: DBHelper) -> String? {
        movedToText(groupId: groupId, db: db).map { text in
            SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        }
    }

    @discardableResult
    static func setMovedTo(_ destination: GroupMoveDestination, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroups SET moved_to = ? WHERE uuid = ?;", [destination.text, groupId])
    }

    @discardableResult
    static func setMovedTo(_ invite: DriveGroupInvite, groupId: String, db: DBHelper) -> Bool {
        setMovedTo(.drive(invite), groupId: groupId, db: db)
    }

    static func members(groupId: String, db: DBHelper) -> [MemberState] {
        let tag = moveTag(groupId: groupId, db: db)
        return db.queryRows("""
            SELECT uid, move_account, moved_for, is_removed FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0;
            """, [groupId]).compactMap { row in
            guard let uid = row["uid"] as? String else { return nil }
            var account: String?
            if let tag, let raw = row["move_account"] as? String, raw.hasPrefix(tag + "|") {
                account = String(raw.dropFirst(tag.count + 1))
            }
            let moved = tag != nil && (row["moved_for"] as? String) == tag
            return MemberState(uid: uid, moveAccount: account.flatMap { $0.isEmpty ? nil : $0 }, isMoved: moved,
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

    /// The member's own answer: their account in the new cloud, for the current move.
    @discardableResult
    static func setMoveAccount(_ moveAccount: String, uid: String, groupId: String, db: DBHelper) -> Bool {
        guard let tag = moveTag(groupId: groupId, db: db) else { return false }
        return update("move_account", "\(tag)|\(moveAccount)", uid: uid, groupId: groupId, db: db)
    }

    @discardableResult
    static func setMoved(uid: String, groupId: String, db: DBHelper) -> Bool {
        guard let tag = moveTag(groupId: groupId, db: db) else { return false }
        return update("moved_for", tag, uid: uid, groupId: groupId, db: db)
    }

    /// Owner only (`GroupChangeGuard` lets only the owner change it, in a moved group): the member's
    /// account in the new cloud.
    @discardableResult
    static func setCloudId(_ cloudId: String, uid: String, groupId: String, db: DBHelper) -> Bool {
        update("cloud_id", cloudId, uid: uid, groupId: groupId, db: db)
    }

    /// Every active member's phone syncs with the new place: the bridge can stop.
    static func everyoneMoved(groupId: String, db: DBHelper) -> Bool {
        let active = members(groupId: groupId, db: db).filter { !$0.isRemoved }
        return !active.isEmpty && active.allSatisfy(\.isMoved)
    }

    /// What this login's screen shows for a group that moved.
    enum MemberStep: Equatable {
        /// Not moved, or this login is the owner, or already moved.
        case none
        /// The member must answer (connect Google, or join on iCloud): the notice.
        case connect(SyncPlace)
        /// Answered: waiting for the owner's phone to open the new place.
        case waitingForOwner(SyncPlace)
    }

    /// The member must choose the group's files in Google's list: after a move, once the owner's phone
    /// opened them to the member's Google account; or later (`DriveSlotAccess`).
    static func needsFilePick(groupId: String, account: String, db: DBHelper,
                              access: DriveSlotAccess = DriveSlotAccess()) -> Bool {
        if memberStep(groupId: groupId, account: account, db: db) == .waitingForOwner(.drive) {
            guard let invite = movedTo(groupId: groupId, db: db), DriveSlotPlace(text: invite.folderId) != nil,
                  let id = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account)?.cloudId else { return false }
            return !id.isEmpty && !id.hasPrefix("_")  // iCloud user names start with "_", Google ids do not
        }
        guard let folder = GroupLocalStore.zone(groupId: groupId, account: account, db: db)?.driveFolderId,
              let place = DriveSlotPlace(text: folder) else { return false }
        return access.needsPick(place.folder)
    }

    static func memberStep(groupId: String, account: String, db: DBHelper) -> MemberStep {
        guard let destination = destination(groupId: groupId, db: db),
              let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db),
              zone.place != destination.place, !zone.ownedHere,
              let me = member(account, groupId: groupId, db: db), !me.isRemoved else { return .none }
        return me.moveAccount == nil ? .connect(destination.place) : .waitingForOwner(destination.place)
    }
}

// MARK: - iCloud → Google Drive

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
        try decide(.moveCloud, account: account, group: group)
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
        // The owner's row: the Google account (the Drive join proof), and "moved".
        GroupMoveStore.setCloudId(cloudId, uid: account, groupId: groupId, db: db)
        GroupMoveStore.setMoved(uid: account, groupId: groupId, db: db)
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
        guard GroupMoveStore.setMoveAccount(email, uid: account, groupId: groupId, db: db) else {
            throw SyncStoreError.writeFailed("move_account")
        }
        _ = try runGroup(icloud, account)
        _ = try? finishMemberMove(groupId: groupId, account: account)  // the owner may have shared already
        changed()
    }

    /// Step 4, the owner's phone on each sync: share the folder with members who asked. Returns how
    /// many were shared now.
    @discardableResult
    func shareWithMovingMembers(groupId: String, account: String) throws -> Int {
        guard GroupMoveStore.movedTo(groupId: groupId, db: db) != nil,
              let drive = GroupLocalStore.zone(groupId: groupId, account: account, db: db), drive.isDrive,
              drive.ownedHere, let folder = drive.driveFolderId else { return 0 }
        let group = try group(groupId)
        guard group.isOwner(account) else { return 0 }
        let backend = try backend()
        var shared = 0
        for member in GroupMoveStore.members(groupId: groupId, db: db) where member.uid != account && !member.isRemoved {
            guard let email = member.moveAccount,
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
    /// False while the files are not shared, or not chosen yet: only the screen (`mayAsk`) may show
    /// Google's list.
    @discardableResult
    func finishMemberMove(groupId: String, account: String, mayAsk: Bool = false) throws -> Bool {
        guard GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) == .waitingForOwner(.drive),
              let invite = GroupMoveStore.movedTo(groupId: groupId, db: db) else { return false }
        let backend = try backend()
        if !mayAsk {
            do {
                guard try backend.folderOwner(invite.folderId) != nil else { return false }
            } catch DriveSyncError.http(let code, _) where code == 403 || code == 404 {
                return false
            } catch DriveSlotError.notAllPicked {
                return false
            }
        }
        let name = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account)?.name ?? ""
        _ = try join(invite, account: account, memberName: name, mayAsk: mayAsk)
        GroupMoveStore.setMoved(uid: account, groupId: groupId, db: db)
        if let drive = GroupLocalStore.zone(groupId: groupId, account: account, db: db), drive.isDrive {
            do { _ = try runGroup(drive, account) } catch { logWarning("[Groups] Moved note waits: \(error)") }
        }
        logInfo("[Groups] \(groupId.prefix(8)) this phone now syncs the group with Google Drive")
        changed()
        return true
    }
}

// MARK: - Google Drive → iCloud

extension GroupCloudKitService {
    /// Step 1, the owner: copy the Drive group to a new iCloud zone and tell the members.
    /// Safe to tap again: a group that already shows the move only syncs again.
    func moveToICloud(groupId: String, account: String) throws {
        let drive = try target(groupId, account: account)
        guard drive.isDrive else { return }  // already moved on this phone
        guard drive.ownedHere else { throw GroupServiceError.notAllowed(.onlyOwner) }
        let group = try group(groupId)
        try decide(.moveCloud, account: account, group: group)
        guard GroupOwnershipGate.canOwnGroup() else { throw GroupServiceError.cannotOwnGroups }
        guard backup("pre-group-move") else { throw GroupServiceError.backupFailed }

        _ = try runGroup(drive, account)  // the newest copy, before anything changes
        let cloudId = try backend.currentUserRecordName()
        let icloud = GroupZoneTarget(groupId: groupId, zoneOwner: CKCurrentUserDefaultName)
        let url: URL
        if case .icloud(let started)? = GroupMoveStore.destination(groupId: groupId, db: db) {
            url = started  // an earlier try stopped after the zone was made
        } else {
            try backend.createZone(icloud.zoneID)
            url = try backend.groupShareURL(zoneID: icloud.zoneID, title: group.name)
        }
        // First the move itself, so every phone knows of it before any cloud identity changes.
        guard GroupMoveStore.setMovedTo(.icloud(url), groupId: groupId, db: db) else {
            throw SyncStoreError.writeFailed("moved_to \(groupId)")
        }
        _ = try runGroup(drive, account)
        // The owner's row: the iCloud user (the iCloud join proof), and "moved".
        GroupMoveStore.setCloudId(cloudId, uid: account, groupId: groupId, db: db)
        GroupMoveStore.setMoved(uid: account, groupId: groupId, db: db)
        _ = try runGroup(drive, account)

        GroupLocalStore.registerMoveBridge(drive, account: account, db: db)
        GroupLocalStore.registerZone(icloud, account: account, db: db)
        do {
            _ = try runGroup(icloud, account)  // the copy; a failure only waits for the next sync
        } catch {
            logWarning("[Groups] First iCloud copy of \(groupId.prefix(8)) waits: \(error)")
        }
        logInfo("[Groups] \(groupId.prefix(8)) moved to iCloud; Google Drive kept in step until all members move")
        changed()
    }

    /// Step 3, a member: "Join on iCloud". Writes this iCloud user on the own member row.
    func requestICloudAccess(groupId: String, account: String) throws {
        let drive = try target(groupId, account: account)
        guard drive.isDrive, case .icloud? = GroupMoveStore.destination(groupId: groupId, db: db) else {
            throw GroupServiceError.unknownGroup
        }
        let me = try backend.currentUserRecordName()
        guard GroupMoveStore.setMoveAccount(me, uid: account, groupId: groupId, db: db) else {
            throw SyncStoreError.writeFailed("move_account")
        }
        _ = try runGroup(drive, account)
        _ = try? finishMemberMoveToICloud(groupId: groupId, account: account)  // the owner may have added us
        changed()
    }

    /// Step 4, the owner's phone on each sync: add members who asked to the iCloud share. Returns how
    /// many were added now.
    @discardableResult
    func shareICloudWithMovingMembers(groupId: String, account: String) throws -> Int {
        guard case .icloud? = GroupMoveStore.destination(groupId: groupId, db: db),
              let icloud = GroupLocalStore.zone(groupId: groupId, account: account, db: db), !icloud.isDrive,
              icloud.ownedHere else { return 0 }
        let group = try group(groupId)
        guard group.isOwner(account) else { return 0 }
        var shared = 0
        for member in GroupMoveStore.members(groupId: groupId, db: db) where member.uid != account && !member.isRemoved {
            guard let user = member.moveAccount,
                  GroupLocalStore.sharedForMove(groupId: groupId, uid: member.uid, account: account, db: db) != user,
                  let model = group.activeMember(member.uid) else { continue }
            try backend.addShareParticipant(userRecordName: user, readOnly: Self.isViewOnly(model), zoneID: icloud.zoneID)
            GroupMoveStore.setCloudId(user, uid: member.uid, groupId: groupId, db: db)
            GroupLocalStore.noteSharedForMove(groupId: groupId, uid: member.uid, email: user, account: account, db: db)
            shared += 1
        }
        return shared
    }

    /// Step 5, a member's phone on each sync: accept the iCloud share once the owner added this
    /// user, then join (full pull first). False while the share is not open to us yet.
    @discardableResult
    func finishMemberMoveToICloud(groupId: String, account: String) throws -> Bool {
        guard GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) == .waitingForOwner(.icloud),
              case .icloud(let url)? = GroupMoveStore.destination(groupId: groupId, db: db) else { return false }
        let zoneID: CKRecordZone.ID
        do {
            zoneID = try backend.acceptShare(url: url)
        } catch let error as CKError where error.isNotAParticipantYet {
            return false
        }
        guard let icloud = GroupZoneTarget(zoneID: zoneID), icloud.groupId == groupId else {
            throw GroupServiceError.notAGroupShare
        }
        let name = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account)?.name ?? ""
        _ = try completeJoin(icloud, account: account, memberName: name)
        GroupMoveStore.setMoved(uid: account, groupId: groupId, db: db)
        do { _ = try runGroup(icloud, account) } catch { logWarning("[Groups] Moved note waits: \(error)") }
        logInfo("[Groups] \(groupId.prefix(8)) this phone now syncs the group with iCloud")
        changed()
        return true
    }
}

// MARK: - The member's notice

enum GroupMoveNotice {
    private static func shownKey(_ groupId: String, tag: String) -> String { "groups.moveNotice.shown.\(groupId).\(tag)" }

    /// Once per move: "<group> moved to Google Drive (iCloud). Open the group to keep syncing."
    static func showIfNeeded(groupId: String, account: String, db: DBHelper, defaults: UserDefaults = .standard) {
        guard case .connect(let place) = GroupMoveStore.memberStep(groupId: groupId, account: account, db: db),
              let tag = GroupMoveStore.moveTag(groupId: groupId, db: db),
              !defaults.bool(forKey: shownKey(groupId, tag: tag)),
              let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return }
        defaults.set(true, forKey: shownKey(groupId, tag: tag))
        let content = UNMutableNotificationContent()
        content.body = (place == .icloud ? "groups.moveICloud.notice" : "groups.move.notice").localized(group.name)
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
