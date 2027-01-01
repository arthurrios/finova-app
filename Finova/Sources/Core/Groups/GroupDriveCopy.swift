//
//  GroupDriveCopy.swift
//  Finova
//
//  One family group in iCloud AND in Google Drive at the same time (Arthur, 2027-01-01).
//
//  iCloud stays the group's place. The owner turns the Drive copy on, and from then on the owner's phone
//  syncs the group with both on every pass (`GroupSyncController`): it carries what the people on iCloud
//  did to Drive, and what the people on Drive did (Android, later the website) to iCloud. Nobody on
//  iCloud has to do anything.
//
//  - Nothing new in how rows travel: the Drive files are those of a normal Drive group (slot files sealed
//    with the group key), and carrying is what `GroupCloudMove` does while a group moves. The difference:
//    nobody is asked to move, and it does not end.
//  - The group row says where the copy is (`also_in`: a `DriveSlotPlace`, never the key), so the owner's
//    other phones carry too once they have the key (iCloud Keychain) and the Google login.
//  - Drive is as new as the last sync of one of the owner's phones.
//  - Limited people (`FamilyParts`) have their own part, where they came in: in iCloud (`FamilyPartService`)
//    or in Drive (`FamilyDriveParts`). The group's own files in Drive are closed to them.
//

import CryptoKit
import Foundation

enum GroupDriveCopy {
    /// Where the copy is, if the group has one.
    static func place(groupId: String, db: DBHelper) -> String? {
        (db.queryRows("SELECT also_in FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0;",
                      [groupId]).first?["also_in"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    @discardableResult
    static func setPlace(_ place: String?, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroups SET also_in = ? WHERE uuid = ?;", [place, groupId])
    }

    /// The Drive copy this phone keeps in step: only for the owner, whose place for the group is iCloud.
    static func target(groupId: String, account: String, db: DBHelper) -> GroupZoneTarget? {
        guard let main = GroupLocalStore.zone(groupId: groupId, account: account, db: db),
              !main.isDrive, !main.isPart, main.ownedHere, let place = place(groupId: groupId, db: db) else { return nil }
        return .drive(groupId: groupId, folderId: place, ownerCloudId: nil)
    }

    /// Came in through Google Drive: iCloud does not know this person. iCloud user names start with "_",
    /// Google ids do not.
    static func isOnDrive(_ member: GroupMember) -> Bool { isGoogle(member.cloudId) }

    static func isGoogle(_ cloudId: String?) -> Bool {
        guard let id = cloudId, !id.isEmpty else { return false }
        return !id.hasPrefix("_")
    }

    /// What the copy is doing now, for the group's screen.
    enum Step: Equatable {
        /// The backup, and the newest rows from iCloud.
        case preparing
        /// Looking at what Google Drive has.
        case checking
        case sending(Int, of: Int)
    }

    /// Rows sent in one upload. A slot goes up whole each time, so 100 at a time (as in iCloud) sent a big
    /// group's file dozens of times, and the first copy did not end before the iPhone slept (2027-01-01).
    static var rowsPerUpload = 1000
    /// A sync by itself shows its steps only when it has this much to send.
    static let showsFrom = 200

    /// Where this phone keeps the next number of its change files. New files start at 1 again: readers wait
    /// for a number that is missing. So each copy has its own count; the other Drive groups keep theirs.
    static func seqSpace(_ target: GroupZoneTarget, db: DBHelper) -> String {
        let base = DriveGroupCloud.space(groupId: target.groupId) + target.storeVariant
        guard let folder = target.driveFolderId, place(groupId: target.groupId, db: db) == folder else { return base }
        return base + ".copy." + DriveSlotPlace.folderId(folder)
    }

    enum State: Equatable {
        /// Not synced yet since the app started.
        case waiting
        case inStep
        /// This phone has no Google login for groups, or Google took it back.
        case needsGoogle
        /// The group key is not on this phone yet (iCloud Keychain).
        case needsKey
        /// The folder is not in this Google account (put in the trash, or another account).
        case gone
        case failed
    }
}

// MARK: - On and off

extension GroupDriveService {
    /// The owner: makes the Drive copy of an iCloud group and keeps it. Safe to tap again: a copy that is
    /// there is only synced; one that is gone is made anew.
    func keepInDriveToo(groupId: String, account: String) throws {
        guard let main = GroupLocalStore.zone(groupId: groupId, account: account, db: db), !main.isDrive else {
            throw GroupServiceError.unknownGroup
        }
        let group = try group(groupId)
        guard main.ownedHere, group.isOwner(account) else { throw GroupServiceError.notAllowed(.onlyOwner) }
        try decide(.moveCloud, account: account, group: group)
        guard !GroupLocalStore.moveBridges(account: account, db: db).contains(where: { $0.groupId == groupId }) else {
            throw DriveGroupError.stillMoving
        }
        onCopyStep(groupId, .preparing)
        defer { onCopyStep(groupId, nil) }
        let backend = try backend()
        if let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db), let folder = copy.driveFolderId,
           try backend.folderOwner(folder) == backend.myPermissionId() {
            // Another phone of the owner made it. New files would leave the people on Drive behind.
            guard keys.load(groupId: groupId) != nil else { throw DriveGroupError.noKey }
            _ = try runGroup(copy, account)
            _ = try runGroup(main, account)
            return changed()
        }
        guard backup("pre-group-drive-copy") else { throw GroupServiceError.backupFailed }
        _ = try runGroup(main, account)  // the newest rows first

        let place = try backend.createFolder(name: "Nituva – \(group.name)", groupId: groupId)
        let keysBefore = keys.load(groupId: groupId)
        do {
            // A new key: whoever had an older one (a group that was in Drive before) does not read this.
            var chain = keysBefore ?? GroupKeyChain(key: GroupDriveCrypto.newKey())
            if keysBefore != nil { chain.add(GroupDriveCrypto.newKey(), epoch: chain.current + 1) }
            keys.save(chain, groupId: groupId)
            // What an earlier copy held says nothing about these files.
            try store(.drive(groupId: groupId, folderId: place, ownerCloudId: nil), account: account).forgetPlace()
            // An old move that ended would ask the people on Drive to go to iCloud.
            guard db.runStatement("UPDATE FamilyGroups SET moved_to = NULL, also_in = ? WHERE uuid = ?;", [place, groupId]),
                  let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db) else {
                throw SyncStoreError.writeFailed("also_in \(groupId)")
            }
            if let key = chain.currentKey {
                relay.createGroup(groupId, joinHash: GroupDriveCrypto.joinHash(secret: GroupDriveCrypto.joinSecret(groupKey: key)))
            }
            // From here on a failure only waits for the next sync.
            for next in [copy, main] {
                do { _ = try runGroup(next, account) } catch {
                    logWarning("[Groups] \(groupId.prefix(8)) first Drive copy waits: \(error)")
                }
            }
        } catch {
            if let keysBefore { keys.save(keysBefore, groupId: groupId) } else { keys.remove(groupId: groupId) }
            try? backend.trashFolder(place)
            throw error
        }
        logInfo("[Groups] \(groupId.prefix(8)) is now in iCloud and in Google Drive")
        changed()
    }

    /// The owner: iCloud only again. The folder goes to the trash of their Drive. Refused while someone is
    /// in the group through Drive: it would vanish from their phone.
    func stopKeepingInDrive(groupId: String, account: String) throws {
        guard let main = GroupLocalStore.zone(groupId: groupId, account: account, db: db),
              let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db) else { return }
        // Their last changes first. A folder that is gone has none.
        _ = try runGroup(copy, account)
        let group = try group(groupId)
        guard !group.activeMembers.contains(where: { $0.uid != account && GroupDriveCopy.isOnDrive($0) }) else {
            throw DriveGroupError.peopleOnDrive
        }
        try deleteCopy(copy, account: account)
        guard GroupDriveCopy.setPlace(nil, groupId: groupId, db: db) else { throw SyncStoreError.writeFailed("also_in \(groupId)") }
        try store(copy, account: account).forgetPlace()
        do { _ = try runGroup(main, account) } catch { logWarning("[Groups] Drive copy off, not sent yet: \(error)") }
        logInfo("[Groups] \(groupId.prefix(8)) is in iCloud only again")
        changed()
    }

    /// The files of the copy and what opens them.
    func deleteCopy(_ copy: GroupZoneTarget, account: String) throws {
        guard let folder = copy.driveFolderId else { return }
        let backend = try backend()
        // Limited people's own parts too, first: the group's rows say where they are.
        for part in FamilyDriveParts.places(groupId: copy.groupId, db: db) { try backend.trashFolder(part) }
        try backend.trashFolder(folder)
        relay.deleteGroup(copy.groupId)
        GroupWebAccess.remove(groupId: copy.groupId, account: account, files: personalFiles())
        keys.remove(groupId: copy.groupId)
    }

    private func store(_ target: GroupZoneTarget, account: String) -> DatabaseSyncStore {
        GroupSpaceStore.syncStore(db: db, account: account, groupId: target.groupId, place: target.place,
                                  variant: target.storeVariant, backup: { _ in true })
    }
}

// MARK: - What the website needs

/// The website has no keychain and never sees an invite link, so it can not open the sealed files of a group
/// by itself. Each iPhone that syncs a group with Drive leaves one small file per group in the person's OWN
/// hidden app folder, next to their Personal data: which files, and the keys (docs/sync-wire-format.md,
/// "A group on the website"). Only for someone who keeps Personal in Google Drive. Erased with the account
/// (`space` property).
enum GroupWebAccess {
    static let kind = "group-access"

    struct Record: Codable, Equatable {
        var v = 1
        let group: String
        let name: String
        /// `DriveSlotPlace.text`.
        let place: String
        /// Google permission id of the files' owner.
        let owner: String
        /// Epoch → key, base64.
        let keys: [String: String]
        let current: Int
    }

    static func record(_ target: GroupZoneTarget, name: String, ownerCloudId: String, chain: GroupKeyChain) -> Record? {
        guard target.isSlots, let place = target.driveFolderId else { return nil }
        return Record(group: target.groupId, name: name, place: place, owner: ownerCloudId,
                      keys: Dictionary(uniqueKeysWithValues: chain.keys.map { (String($0.key), $0.value.base64EncodedString()) }),
                      current: chain.current)
    }

    private static func properties(groupId: String, account: String) -> [String: String] {
        ["space": account, "kind": kind, "group": groupId]
    }

    /// Writes the record when it is missing or not the same any more. True when it wrote.
    @discardableResult
    static func publish(_ record: Record, account: String, files: DriveAPI) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(record)
        // Not the plain hash of a file with keys: a short one only tells "changed".
        let rev = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let old = try files.list(properties: properties(groupId: record.group, account: account))
        if old.count == 1, old[0].appProperties?["rev"] == rev { return false }
        _ = try files.create(name: "\(account).group.\(record.group).json",
                             properties: properties(groupId: record.group, account: account).merging(["rev": rev]) { $1 }, data: data)
        for file in old { try? files.delete(id: file.id) }
        return true
    }

    /// The group is no longer this person's, or no longer in Drive.
    static func remove(groupId: String, account: String, files: DriveAPI?) {
        guard let files else { return }
        do {
            for file in try files.list(properties: properties(groupId: groupId, account: account)) { try files.delete(id: file.id) }
        } catch {
            logWarning("[Groups] Website access of \(groupId.prefix(8)) not removed: \(error)")
        }
    }

    /// This phone's app folder, when Personal is kept in Google Drive.
    static func personalFiles() -> DriveAPI? {
        let client = DriveRESTClient()
        return client.isConnected ? client : nil
    }
}
