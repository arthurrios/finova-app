//
//  GroupLocalStore.swift
//  Finova
//
//  Local bookkeeping of the groups this device syncs, and the local-only removal of a group.
//
//  - Zone registry: which group zones this login reaches, and through whom. Kept in `SyncState`
//    (`group_zone:<account>:<groupId>` = the zone owner's user record name, or
//    `CKCurrentUserDefaultName` for a zone this login owns). Written at create and at join, BEFORE
//    the group's rows exist on the device, so the first full pull knows where to read.
//  - `removeGroupLocally`: the rows of ONE group leave this device only (leave, removed by the
//    owner, group deleted). Backup first. Deletes run with `SyncClock.applying = 1`, so no delete
//    clock (tombstone) is recorded and nothing is sent. Only that group's clocks and marks go: the
//    tombstones of other spaces stay (`dropLocalDataForCloud` removes every clock with no row,
//    which would also drop personal tombstones of hard-deleted rows).
//

import CloudKit
import Foundation

/// One group zone this login syncs: an iCloud zone, or a Google Drive folder.
struct GroupZoneTarget: Hashable {
    let groupId: String
    /// iCloud: the zone owner's CloudKit user record name; `CKCurrentUserDefaultName` for own zones.
    /// Google Drive: `drive|<folderId>|<owner>`, where owner is the folder owner's Google permission
    /// id, or `CKCurrentUserDefaultName` for a folder this login owns (`GroupZoneTarget.drive`).
    let zoneOwner: String

    static let drivePrefix = "drive|"

    /// A Drive group: the folder `folderId`, owned by `ownerCloudId` (nil = this login).
    static func drive(groupId: String, folderId: String, ownerCloudId: String?) -> GroupZoneTarget {
        GroupZoneTarget(groupId: groupId,
                        zoneOwner: "\(drivePrefix)\(folderId)|\(ownerCloudId ?? CKCurrentUserDefaultName)")
    }

    /// A limited person's own copy of the group (`FamilyParts`): `part|<zone name>|<owner>`.
    static let partPrefix = "part|"

    static func part(groupId: String, zoneName: String, ownerCloudId: String = CKCurrentUserDefaultName) -> GroupZoneTarget {
        GroupZoneTarget(groupId: groupId, zoneOwner: "\(partPrefix)\(zoneName)|\(ownerCloudId)")
    }

    var isPart: Bool { zoneOwner.hasPrefix(Self.partPrefix) }
    private var partFields: [String] {
        zoneOwner.dropFirst(Self.partPrefix.count).split(separator: "|", maxSplits: 1).map(String.init)
    }

    var isDrive: Bool { zoneOwner.hasPrefix(Self.drivePrefix) }
    var place: SyncPlace { isDrive ? .drive : .icloud }

    /// Drive groups live in slot files; one made before them lives in an older folder. While a group moves
    /// from the older folder to slot files the owner's phone syncs both, each with its own marks.
    static let slotsVariant = "-slots"
    var isSlots: Bool { driveFolderId.map { DriveSlotPlace(text: $0) != nil } ?? false }
    var isOlderDrive: Bool { isDrive && !isSlots }
    var storeVariant: String {
        if isPart { return "-part-\(partFields.first ?? "")" }
        guard let slots = driveFolderId.flatMap(DriveSlotPlace.init(text:)) else { return "" }
        // A limited person's own files (`FamilyDriveParts`): every part counts its files from 1.
        return slots.isPart ? "-part-\(slots.folder)" : Self.slotsVariant
    }

    private var driveParts: [String] {
        zoneOwner.dropFirst(Self.drivePrefix.count).split(separator: "|", maxSplits: 1).map(String.init)
    }

    /// The Drive folder of a Drive group.
    var driveFolderId: String? { isDrive ? driveParts.first : nil }

    /// Who owns the space, as the cloud names that person (the join proof): the zone owner's
    /// CloudKit user, or the folder owner's Google permission id. `CKCurrentUserDefaultName` = me.
    var cloudOwner: String {
        if isPart { return partFields.count == 2 ? partFields[1] : CKCurrentUserDefaultName }
        guard isDrive else { return zoneOwner }
        let parts = driveParts
        return parts.count == 2 ? parts[1] : CKCurrentUserDefaultName
    }

    var ownedHere: Bool { cloudOwner == CKCurrentUserDefaultName }
    var scope: CKDatabase.Scope { ownedHere ? .private : .shared }
    var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: isPart ? partFields.first ?? "" : SyncSpace.group(groupId).cloudKitZoneName,
                        ownerName: isPart ? cloudOwner : zoneOwner)
    }

    init(groupId: String, zoneOwner: String) {
        self.groupId = groupId
        self.zoneOwner = zoneOwner
    }

    /// A zone CloudKit listed, if it is a group zone.
    init?(zoneID: CKRecordZone.ID) {
        if let id = FamilyParts.groupId(ofZone: zoneID.zoneName) {
            self = .part(groupId: id, zoneName: zoneID.zoneName, ownerCloudId: zoneID.ownerName)
            return
        }
        guard case .group(let id)? = SyncSpace(cloudKitZoneName: zoneID.zoneName) else { return nil }
        self.init(groupId: id, zoneOwner: zoneID.ownerName)
    }
}

enum GroupLocalStore {

    // MARK: - Zone registry

    private static func zoneKey(account: String, groupId: String) -> String { "group_zone:\(account):\(groupId)" }

    static func registerZone(_ target: GroupZoneTarget, account: String, db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                        [zoneKey(account: account, groupId: target.groupId), target.zoneOwner])
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [lostKey(account: account, groupId: target.groupId)])
        // The local-only column the screens read (`GroupSpaceStore.zoneOwner`), once the row exists.
        db.runStatement("UPDATE FamilyGroups SET ck_zone_owner = ? WHERE uuid = ?;", [target.zoneOwner, target.groupId])
    }

    // MARK: - A group this phone lost

    private static func lostKey(account: String, groupId: String) -> String { "group_lost:\(account):\(groupId)" }
    private static let looksFor: TimeInterval = 14 * 24 * 3600

    /// A joined iCloud group left this phone and the person did not ask for it. For two weeks the phone
    /// still looks in iCloud, so a group that opens again comes back by itself. Noted once per loss.
    static func noteLost(groupId: String, account: String, db: DBHelper, now: Date = Date()) {
        db.runStatement("INSERT OR IGNORE INTO SyncState (key, value) VALUES (?, ?);",
                        [lostKey(account: account, groupId: groupId), String(Int(now.timeIntervalSince1970))])
    }

    static func looksForLostGroup(account: String, db: DBHelper, now: Date = Date()) -> Bool {
        let prefix = lostKey(account: account, groupId: "")
        return db.queryRows("SELECT value FROM SyncState WHERE substr(key, 1, ?) = ?;", [prefix.count, prefix]).contains { row in
            guard let text = row["value"] as? String, let time = TimeInterval(text) else { return false }
            return now.timeIntervalSince1970 - time < looksFor
        }
    }

    static func unregisterZone(groupId: String, account: String, db: DBHelper) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [zoneKey(account: account, groupId: groupId)])
    }

    static func zone(groupId: String, account: String, db: DBHelper) -> GroupZoneTarget? {
        guard let owner = db.queryRows("SELECT value FROM SyncState WHERE key = ?;",
                                       [zoneKey(account: account, groupId: groupId)]).first?["value"] as? String
        else { return nil }
        return GroupZoneTarget(groupId: groupId, zoneOwner: owner)
    }

    /// Every group zone this login syncs on this device, by group id.
    static func isRegisteredByAnotherLogin(groupId: String, account: String, db: DBHelper) -> Bool {
        let mine = zoneKey(account: account, groupId: groupId)
        return db.queryRows("SELECT key FROM SyncState WHERE substr(key, 1, 11) = 'group_zone:';", [])
            .contains { row in
                guard let key = row["key"] as? String else { return false }
                return key != mine && key.hasSuffix(":\(groupId)")
            }
    }

    static func registeredZones(account: String, db: DBHelper) -> [GroupZoneTarget] {
        let prefix = "group_zone:\(account):"
        return db.queryRows("SELECT key, value FROM SyncState WHERE substr(key, 1, ?) = ? ORDER BY key;",
                            [prefix.count, prefix]).compactMap { row in
            guard let key = row["key"] as? String, let owner = row["value"] as? String else { return nil }
            return GroupZoneTarget(groupId: String(key.dropFirst(prefix.count)), zoneOwner: owner)
        }
    }

    // MARK: - Hydration

    /// The group's first full pull is done on this device (GroupRules' `hydrated`).
    static func isHydrated(groupId: String, account: String, db: DBHelper) -> Bool {
        let target = zone(groupId: groupId, account: account, db: db)
        return GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, place: target?.place ?? .icloud,
                                         variant: target?.storeVariant ?? "",
                                         backup: { _ in true }).firstPullDone
    }

    // MARK: - Local removal

    /// Local tables that hold rows of a group space.
    static func groupTables(db: DBHelper) -> [SyncedTable] {
        DatabaseSyncStore.dataTables(in: .group("_")).filter { table in
            db.queryRows("SELECT 1 AS x FROM pragma_table_info(?) WHERE name = 'shared_group_id';", [table.local]).first != nil
        }
    }

    /// Removes one group's rows from this device only. Returns the removed rows.
    /// `keepsRecordsOf`: a zone this phone just read, whose CloudKit change tags stay.
    @discardableResult
    static func removeGroupLocally(groupId: String, account: String, db: DBHelper,
                                   backup: (String) -> Bool, reason: String, keepsRecordsOf kept: String? = nil) throws -> Set<SyncRowKey> {
        guard backup("pre-group-\(reason)") else { throw SyncStoreError.writeFailed("backup before removing group") }
        var removed = Set<SyncRowKey>()
        var transactionIds: [Int] = []
        let tables = groupTables(db: db)
        try db.inTransaction {
            guard db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []) else {
                throw SyncStoreError.writeFailed("applying flag")
            }
            defer { db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
            for table in tables {
                let idColumn = table.local == "Transactions" ? ", id" : ""
                for row in db.queryRows("SELECT uuid\(idColumn) FROM \(table.local) WHERE shared_group_id = ?;", [groupId]) {
                    if let uuid = row["uuid"] as? String { removed.insert(SyncRowKey(table: table.wire, id: uuid)) }
                    if let id = row["id"] as? Int { transactionIds.append(id) }
                }
                guard db.runStatement("DELETE FROM \(table.local) WHERE shared_group_id = ?;", [groupId]) else {
                    throw SyncStoreError.writeFailed("remove group rows \(table.local)")
                }
            }
            for key in removed {
                for sql in ["DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ?;",
                            "DELETE FROM SyncSent WHERE tbl = ? AND uuid = ?;",
                            "DELETE FROM SyncExtraFields WHERE tbl = ? AND uuid = ?;"] {
                    db.runStatement(sql, [key.table, key.id])
                }
            }
            // Sent marks and state (pull position, first pull) of this group's space, every cloud.
            for place in SyncPlace.allCases {
                let tag = SyncSpace.group(groupId).sentTag(place)
                db.runStatement("DELETE FROM SyncSent WHERE place = ? OR substr(place, 1, ?) = ?;", [tag, tag.count + 1, tag + "-"])
            }
            let suffix = "\(SyncSpace.group(groupId).stateSuffix):\(account)"
            for row in db.queryRows("SELECT key FROM SyncState WHERE substr(key, 1, 5) = 'sync_';", []) {
                guard let key = row["key"] as? String, key.hasSuffix(suffix) else { continue }
                db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key])
            }
            GroupMemberPhotos.forget(groupId: groupId, account: account, db: db)
            unregisterZone(groupId: groupId, account: account, db: db)
            endMoveBridge(groupId: groupId, account: account, db: db)
        }
        // The CloudKit change tags of the zone (only a cache; the table may not exist yet).
        let zonePrefix = SyncSpace.group(groupId).cloudKitZoneName + "|"
        let keptPrefix = (kept ?? "") + "|"
        let forget = "DELETE FROM SyncCloudRecords WHERE substr(name, 1, ?) = ? AND substr(name, 1, ?) <> ?;"
        db.runStatement(forget, [zonePrefix.count, zonePrefix, keptPrefix.count, keptPrefix])
        let partPrefix = "\(FamilyParts.zonePrefix)\(groupId)-"
        db.runStatement(forget, [partPrefix.count, partPrefix, keptPrefix.count, keptPrefix])
        FamilyPartMirror.forgetAll(groupId: groupId, db: db)

        TransactionRepository.invalidateCache()
        if db === DBHelper.shared {
            // Reminders of the removed rows go (one call for all, see TransactionNotificationManager).
            let ids = transactionIds
            DispatchQueue.main.async {
                TransactionNotificationManager.shared.cancelNotifications(for: ids)
                StatementNotificationManager.shared.rescheduleAllNotifications()
                for name: Notification.Name in [.transactionDataChanged, .budgetDataChanged,
                                                .creditCardDataChanged, .allocationDataChanged, .walletDataChanged] {
                    NotificationCenter.default.post(name: name, object: nil)
                }
            }
        }
        logWarning("[Groups] Removed group \(groupId.prefix(8)) from this device (\(reason)): \(removed.count) rows, backup taken")
        GroupPersonalMerge.forgetLinks(groupId: groupId, db: db)
        return removed
    }

    /// Rows the owner's phone took out of this login's part (`FamilyParts`): they leave this phone with
    /// their clocks, and no delete is recorded, so nothing is sent. Only rows of `groupId`.
    static func removeRows(_ keys: [SyncRowKey], groupId: String, db: DBHelper) throws {
        let tables = Dictionary(groupTables(db: db).map { ($0.wire, $0.local) }) { first, _ in first }
        try db.inTransaction {
            guard db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", []) else {
                throw SyncStoreError.writeFailed("applying flag")
            }
            defer { db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
            for key in keys {
                // The group itself and its people are never taken out one by one.
                guard let local = tables[key.table], ![GroupWire.groupsTable, GroupWire.membersTable].contains(key.table)
                else { continue }
                guard db.runStatement("DELETE FROM \(local) WHERE uuid = ? AND shared_group_id = ?;", [key.id, groupId]) else {
                    throw SyncStoreError.writeFailed("take out \(key.table)")
                }
                guard !db.uuidIsHeld(key.id, in: local) else { continue }  // a row of another space
                for table in ["SyncFieldState", "SyncSent", "SyncExtraFields"] {
                    db.runStatement("DELETE FROM \(table) WHERE tbl = ? AND uuid = ?;", [key.table, key.id])
                }
            }
        }
        GroupChangeLog.forget(Set(keys), db: db)
        TransactionRepository.invalidateCache()
    }

    // MARK: - Owner restore and endorsement

    /// Gives fields of a local row a new clock (same values) so they are sent again and win over
    /// the refused or unvouched copy in the cloud.
    static func restamp(_ key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator, db: DBHelper) {
        for field in fields.sorted() {
            db.runStatement("""
                INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, 1)
                ON CONFLICT (tbl, uuid, field) DO UPDATE SET clock = excluded.clock, dirty = 1;
                """, [key.table, key.id, field, clock.next().description])
        }
    }

    // MARK: - Transparent Mode copies

    /// Marks deleted (with a normal delete clock, so it is sent) every Transparent Mode copy this
    /// login published into the group. The copies are personal data (plan section 8 b).
    @discardableResult
    static func tombstonePublishedCopies(groupId: String, account: String, db: DBHelper) -> Int {
        var count = 0
        for table in groupTables(db: db) where !SyncSpace.groupOnlyTables.contains(table.wire) {
            let personal = db.queryRows("""
                SELECT uuid FROM \(table.local) WHERE user_id = ? AND shared_group_id IS NULL AND uuid IS NOT NULL;
                """, [account]).compactMap { $0["uuid"] as? String }
            let copies = personal.map { GroupIdentity.publishedCopyUuid(groupId: groupId, personalUuid: $0) }
            for start in stride(from: 0, to: copies.count, by: 200) {
                let chunk = Array(copies[start..<min(start + 200, copies.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let sql = "UPDATE \(table.local) SET is_deleted = 1 WHERE shared_group_id = ? AND is_deleted = 0 AND uuid IN (\(marks));"
                if db.runStatement(sql, [groupId] + chunk) {
                    count += db.queryRows("SELECT changes() AS n;", []).first?["n"] as? Int ?? 0
                }
            }
        }
        return count
    }
}
