//
//  GroupCloudMoveTests.swift
//  FinovaTests
//
//  Moving a family group from iCloud to Google Drive (`GroupCloudMove`, Arthur 2026-12-14, pick A):
//  the owner copies the group to Drive and keeps iCloud in step; each member asks with their Google
//  email, the owner's phone shares the folder, the member joins. Nothing is deleted in iCloud.
//  iCloud is a fake zone that stamps each save with the saver's iCloud user; Drive is a fake shared
//  Drive that stamps each file with its Google owner.
//

import CloudKit
import XCTest
@testable import Finova

// MARK: - Fake iCloud zone

private final class MoveICloudZone {
    let inner = MergingFakeCloud()
    private(set) var savers: [SyncRowKey: String] = [:]
    var deleted = false

    func push(_ changes: [SyncChange], saver: String, device: String) throws {
        try inner.push(changes, from: device)
        for change in changes { savers[SyncRowKey(table: change.table, id: change.id)] = saver }
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let page = try inner.pull(after: token, limit: limit)
        return SyncPullPage(changes: page.changes.map {
            SyncChange(table: $0.table, id: $0.id, values: $0.values, clocks: $0.clocks, schema: $0.schema,
                       savedBy: savers[SyncRowKey(table: $0.table, id: $0.id)])
        }, nextToken: page.nextToken, hasMore: page.hasMore)
    }
}

private final class MoveICloudView: GroupZoneCloud {
    let zone: MoveICloudZone
    let saver: String
    init(_ zone: MoveICloudZone, saver: String) { self.zone = zone; self.saver = saver }
    func accountMarker() throws -> String? { try zone.inner.accountMarker() }
    func claim(account: String) throws { try zone.inner.claim(account: account) }
    func push(_ changes: [SyncChange], from device: String) throws { try zone.push(changes, saver: saver, device: device) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try zone.pull(after: token, limit: limit) }
    var zoneWasDeleted: Bool { zone.deleted }
    func clearFlags() { zone.deleted = false }
    func beginRun() {}
}

// MARK: - Fake Google Drive

private final class MoveDrive {
    struct Folder {
        let owner: String
        let groupId: String
        var access: [String: String]
    }

    struct Stored {
        var file: DriveFile
        let folder: String
        let data: Data
    }

    var folders: [String: Folder] = [:]
    var files: [String: Stored] = [:]
    var emails: [String: String] = [:]
    private var counter = 0
    let lock = NSRecursiveLock()

    func nextId(_ prefix: String) -> String { lock.withLock { counter += 1; return "\(prefix)\(counter)" } }
    func role(_ user: String, _ folder: String) -> String? { lock.withLock { folders[folder]?.access[user] } }
}

private final class MoveDriveUser: DriveGroupBackend {
    let drive: MoveDrive
    let me: String
    init(_ drive: MoveDrive, me: String) { self.drive = drive; self.me = me }

    func myPermissionId() throws -> String { me }

    func createFolder(name: String, groupId: String) throws -> String {
        let id = drive.nextId("folder-")
        drive.lock.withLock { drive.folders[id] = .init(owner: me, groupId: groupId, access: [me: "owner"]) }
        return id
    }

    func folderOwner(_ folderId: String) throws -> String? {
        guard drive.role(me, folderId) != nil else { throw DriveSyncError.http(404, "not found") }
        return drive.lock.withLock { drive.folders[folderId]?.owner }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        drive.lock.withLock {
            drive.folders.filter { $0.value.access[me] != nil }
                .map { DriveGroupFolder(folderId: $0.key, groupId: $0.value.groupId, ownerId: $0.value.owner) }
        }
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        guard drive.role(me, folderId) == "owner", let person = drive.lock.withLock({ drive.emails[email] }) else {
            throw DriveSyncError.http(403, "no")
        }
        drive.lock.withLock { drive.folders[folderId]?.access[person] = role.rawValue }
        return person
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        drive.lock.withLock { (drive.folders[folderId]?.access ?? [:]).map { DriveFolderPermission(id: $0.key, role: $0.value) } }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = role.rawValue }
    }

    func removePermission(folderId: String, permissionId: String) throws {
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = nil }
    }

    func trashFolder(_ folderId: String) throws { drive.lock.withLock { drive.folders[folderId] = nil } }

    func files(in folderId: String) -> DriveAPI { MoveFolderView(drive: drive, folder: folderId, me: me) }
}

private final class MoveFolderView: DriveAPI {
    let drive: MoveDrive
    let folder: String
    let me: String
    init(drive: MoveDrive, folder: String, me: String) { self.drive = drive; self.folder = folder; self.me = me }

    private func reach() throws -> String {
        guard let role = drive.role(me, folder) else { throw DriveSyncError.http(404, "not found") }
        return role
    }

    func list(properties: [String: String]) throws -> [DriveFile] {
        _ = try reach()
        return drive.lock.withLock {
            drive.files.values.filter { stored in
                stored.folder == folder && properties.allSatisfy { stored.file.appProperties?[$0.key] == $0.value }
            }.map(\.file).sorted { $0.id < $1.id }
        }
    }

    func download(id: String) throws -> Data {
        _ = try reach()
        guard let stored = drive.lock.withLock({ drive.files[id] }), stored.folder == folder else {
            throw DriveSyncError.http(404, "not found")
        }
        return stored.data
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        guard try reach() != "reader" else { throw DriveSyncError.http(403, "read only") }
        let file = DriveFile(id: drive.nextId("file-"), name: name, appProperties: properties,
                             owners: [DriveFileOwner(permissionId: me)])
        drive.lock.withLock { drive.files[file.id] = .init(file: file, folder: folder, data: data) }
        return file
    }

    func delete(id: String) throws {
        _ = try reach()
        drive.lock.withLock { _ = drive.files.removeValue(forKey: id) }
    }
}

private final class MoveRelay: GroupWakeRelaying {
    var calls: [String] = []
    func createGroup(_ groupId: String, joinHash: String) { calls.append("create \(groupId)") }
    func joinGroup(_ groupId: String, joinSecret: String) { calls.append("join \(groupId)") }
    func leaveGroup(_ groupId: String) {}
    func removeMember(_ groupId: String, uid: String) {}
    func rotateJoinSecret(_ groupId: String, joinHash: String) {}
    func deleteGroup(_ groupId: String) {}
    func groupChanged(_ groupId: String) {}
    func accountChanged() {}
    func registerDevice(account: Bool, groups: [RelayGroupProof]) {}
}

// MARK: - Tests

final class GroupCloudMoveTests: XCTestCase {
    private final class Phone {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let iCloudId: String
        let google: MoveDriveUser
        let iCloud: MoveICloudZone
        let keys = MemoryGroupKeyStore()
        let relay = MoveRelay()
        var backups: [String] = []
        private var seqStores: [String: MemoryDriveSeqStore] = [:]
        lazy var controller = GroupSyncController(
            db: db, backend: nil, backup: { [unowned self] in self.backups.append($0); return true },
            cloudIdentity: { [iCloudId] in iCloudId }, driveBackend: google, keys: keys,
            driveIdentity: { [google] in google.me }, driveConnected: { true }, relay: relay,
            makeCloud: { [unowned self] target in
                guard target.isDrive else { return MoveICloudView(self.iCloud, saver: self.iCloudId) }
                let seq = self.seqStores[target.groupId] ?? MemoryDriveSeqStore()
                self.seqStores[target.groupId] = seq
                return DriveGroupCloud(target: target, backend: self.google, keys: self.keys,
                                       device: self.deviceId, seqStore: seq)
            })
        lazy var service = GroupDriveService(db: db, backend: { [google] in google }, keys: keys, relay: relay,
                                             backup: { [unowned self] in self.backups.append($0); return true },
                                             runGroup: { [unowned self] in try self.controller.run($0, account: $1) },
                                             pickFolder: nil)

        init(device: String, account: String, iCloudId: String, google: MoveDriveUser, iCloud: MoveICloudZone) {
            self.account = account
            deviceId = device
            self.iCloudId = iCloudId
            self.google = google
            self.iCloud = iCloud
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaMove-\(device)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: device)
        }

        var zone: GroupZoneTarget? { GroupLocalStore.zone(groupId: GroupCloudMoveTests.groupId, account: account, db: db) }

        func syncAll() { controller.runAll(account: account) }

        func add(_ title: String) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(title: title))
            let uuid = db.queryRows("SELECT uuid FROM Transactions WHERE id = ?;", [id]).first?["uuid"] as! String
            XCTAssertTrue(db.runStatement(
                "UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE uuid = ?;",
                [GroupCloudMoveTests.groupId, account, account, uuid]))
            return uuid
        }

        func title(_ uuid: String) -> String? {
            db.queryRows("SELECT title FROM Transactions WHERE uuid = ?;", [uuid]).first?["title"] as? String
        }

        func groupTitles() -> Set<String> {
            Set(db.queryRows("SELECT title FROM Transactions WHERE shared_group_id = ? AND is_deleted = 0;",
                             [GroupCloudMoveTests.groupId]).compactMap { $0["title"] as? String })
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    static let groupId = "group-move"
    private var drive: MoveDrive!
    private var iCloud: MoveICloudZone!
    private var ana: Phone!
    private var bruno: Phone!
    private var carla: Phone!

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        drive = MoveDrive()
        drive.emails = ["bruno@gmail.com": "g-bruno", "carla@gmail.com": "g-carla"]
        iCloud = MoveICloudZone()
        ana = Phone(device: "0000000a", account: "uid-ana-\(UUID().uuidString)", iCloudId: "_ana",
                    google: MoveDriveUser(drive, me: "g-ana"), iCloud: iCloud)
        bruno = Phone(device: "0000000b", account: "uid-bruno-\(UUID().uuidString)", iCloudId: "_bruno",
                      google: MoveDriveUser(drive, me: "g-bruno"), iCloud: iCloud)
        carla = Phone(device: "0000000c", account: "uid-carla-\(UUID().uuidString)", iCloudId: "_carla",
                      google: MoveDriveUser(drive, me: "g-carla"), iCloud: iCloud)
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        for phone in [ana, bruno, carla] { phone?.remove() }
        ana = nil; bruno = nil; carla = nil; drive = nil; iCloud = nil
        super.tearDown()
    }

    /// Ana owns "Casa" in iCloud with Bruno and Carla, and one transaction everyone has.
    @discardableResult
    private func iCloudCasa() throws -> String {
        var group = FamilyGroup(id: Self.groupId, name: "Casa", ownerUid: ana.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [ana.deviceId]
        group.members[0].cloudId = ana.iCloudId
        for (phone, name) in [(bruno!, "Bruno"), (carla!, "Carla")] {
            group.members.append(GroupMember(uid: phone.account, name: name, joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                             deviceIds: [phone.deviceId], cloudId: phone.iCloudId))
        }
        XCTAssertTrue(GroupSpaceStore.save(group, db: ana.db, account: ana.account, zoneOwner: CKCurrentUserDefaultName))
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: CKCurrentUserDefaultName),
                                     account: ana.account, db: ana.db)
        let groceries = try ana.add("Groceries")
        ana.syncAll()
        for phone in [bruno!, carla!] {
            GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: "_ana"), account: phone.account, db: phone.db)
            phone.syncAll()
            XCTAssertEqual(phone.title(groceries), "Groceries")
        }
        return groceries
    }

    func testOwnerMovesAndMembersFollowWithNothingLost() throws {
        let groceries = try iCloudCasa()

        // 1. Ana moves the group.
        try ana.service.moveToDrive(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(ana.zone?.isDrive, true)
        // The first iCloud sync, the move's own backup, then the usual safety copy before the first
        // read of a new place (Drive) while rows are already on the phone (`SyncSession`).
        XCTAssertEqual(ana.backups, ["pre-first-sync", "pre-group-move", "pre-first-sync"])
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).map(\.groupId), [Self.groupId])
        XCTAssertTrue(ana.relay.calls.contains("create \(Self.groupId)"))
        XCTAssertFalse(drive.files.isEmpty, "the group was copied to Drive")
        XCTAssertFalse(iCloud.deleted)

        // 2. Bruno's phone sees the move through iCloud.
        bruno.syncAll()
        XCTAssertNotNil(GroupMoveStore.movedTo(groupId: Self.groupId, db: bruno.db))
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .connectGoogle)
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: ana.account, db: ana.db), .none)

        // 3. Bruno asks with his Google email; the folder is not shared yet.
        try bruno.service.requestDriveAccess(groupId: Self.groupId, account: bruno.account, email: "bruno@gmail.com")
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .waitingForOwner)
        XCTAssertEqual(bruno.zone?.isDrive, false)

        // 4. Ana's phone shares the folder and sets Bruno's Google account.
        ana.syncAll()
        XCTAssertEqual(drive.folders.values.first?.access["g-bruno"], "writer")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(bruno.account)?.cloudId, "g-bruno")

        // 5. Bruno's phone joins Drive.
        bruno.syncAll()
        XCTAssertEqual(bruno.zone?.isDrive, true)
        XCTAssertEqual(bruno.title(groceries), "Groceries", "nothing lost on the way")
        XCTAssertTrue(GroupMoveStore.member(bruno.account, groupId: Self.groupId, db: bruno.db)?.isOnDrive ?? false)

        // Bruno (Drive) and Carla (still iCloud) see each other's new rows through Ana's phone.
        let rent = try bruno.add("Rent")
        bruno.syncAll()
        let water = try carla.add("Water")
        carla.syncAll()
        ana.syncAll()
        ana.syncAll()  // the bridge carries Bruno's Drive row to iCloud on the next pass
        bruno.syncAll()
        carla.syncAll()
        XCTAssertEqual(ana.title(rent), "Rent")
        XCTAssertEqual(ana.title(water), "Water")
        XCTAssertEqual(bruno.title(water), "Water", "iCloud member's row reached the Drive member")
        XCTAssertEqual(carla.title(rent), "Rent", "Drive member's row reached the iCloud member")
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).count, 1, "Carla has not moved")

        // 6. Carla moves too; the bridge ends. iCloud is never deleted.
        carla.syncAll()
        try carla.service.requestDriveAccess(groupId: Self.groupId, account: carla.account, email: "carla@gmail.com")
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.zone?.isDrive, true)
        ana.syncAll()
        XCTAssertTrue(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).isEmpty)
        XCTAssertFalse(iCloud.deleted)
        XCTAssertEqual(ana.groupTitles(), ["Groceries", "Rent", "Water"])
        XCTAssertEqual(bruno.groupTitles(), ana.groupTitles())
        XCTAssertEqual(carla.groupTitles(), ana.groupTitles())
    }

    func testOnlyTheOwnerMovesAndOnlyAfterTheFullPull() throws {
        try iCloudCasa()
        XCTAssertThrowsError(try bruno.service.moveToDrive(groupId: Self.groupId, account: bruno.account))
        XCTAssertTrue(drive.folders.isEmpty)

        let fresh = Phone(device: "0000000d", account: ana.account, iCloudId: "_ana",
                          google: MoveDriveUser(drive, me: "g-ana"), iCloud: MoveICloudZone())
        defer { fresh.remove() }
        var group = FamilyGroup(id: Self.groupId, name: "Casa", ownerUid: ana.account, ownerName: "Ana")
        group.members[0].deviceIds = [fresh.deviceId]
        XCTAssertTrue(GroupSpaceStore.save(group, db: fresh.db, account: fresh.account, zoneOwner: CKCurrentUserDefaultName))
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: CKCurrentUserDefaultName),
                                     account: fresh.account, db: fresh.db)
        XCTAssertEqual(GroupRules.decide(.moveToDrive, me: ana.account, in: group, hydrated: false),
                       .denied(.notHydrated))
    }

    func testOnlyTheOwnerOfAMovedGroupChangesACloudId() throws {
        try iCloudCasa()
        // Bruno's phone tries to set Carla's Google account: refused on every other phone.
        XCTAssertTrue(GroupMoveStore.setCloudId("g-bruno", uid: carla.account, groupId: Self.groupId, db: bruno.db))
        bruno.syncAll()
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(carla.account)?.cloudId, "_carla")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: carla.db)?.activeMember(carla.account)?.cloudId, "_carla")

        // Not even the owner, while the group has not moved.
        XCTAssertTrue(GroupMoveStore.setCloudId("g-carla", uid: carla.account, groupId: Self.groupId, db: ana.db))
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: carla.db)?.activeMember(carla.account)?.cloudId, "_carla")

        // After the group row says it moved, the owner may (the move sets each member's Google account).
        let invite = DriveGroupInvite(groupId: Self.groupId, folderId: "f1", ownerCloudId: "g-ana", epoch: 0,
                                      key: Data(repeating: 7, count: 32), groupName: "Casa", ownerName: "Ana")
        XCTAssertTrue(GroupMoveStore.setMovedTo(invite, groupId: Self.groupId, db: ana.db))
        ana.syncAll()
        carla.syncAll()
        XCTAssertTrue(GroupMoveStore.setCloudId("g-carla2", uid: carla.account, groupId: Self.groupId, db: ana.db))
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: carla.db)?.activeMember(carla.account)?.cloudId, "g-carla2")
    }

    func testAMovedGroupIsNotTakenBackToICloudByTheZoneList() {
        let drive = GroupZoneTarget.drive(groupId: Self.groupId, folderId: "f1", ownerCloudId: "g-ana")
        GroupLocalStore.registerZone(drive, account: bruno.account, db: bruno.db)
        GroupLocalStore.registerMoveBridge(GroupZoneTarget(groupId: Self.groupId, zoneOwner: CKCurrentUserDefaultName),
                                           account: bruno.account, db: bruno.db)
        XCTAssertEqual(GroupLocalStore.zone(groupId: Self.groupId, account: bruno.account, db: bruno.db), drive)
        GroupLocalStore.endMoveBridge(groupId: Self.groupId, account: bruno.account, db: bruno.db)
        XCTAssertTrue(GroupLocalStore.moveBridges(account: bruno.account, db: bruno.db).isEmpty)
    }
}
