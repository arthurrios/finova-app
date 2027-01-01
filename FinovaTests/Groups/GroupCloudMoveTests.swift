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

// MARK: - Fake Google Drive (also for `FamilyPartSyncTests`)

final class MoveDrive {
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
    /// New groups get slot files (`DriveSlotPlace`), which a member can open only after choosing them.
    var makesSlots = false
    var picked: Set<String> = []
    /// The files of limited people's parts (`FamilyDriveParts`), by folder: whose, and every version.
    final class Slot {
        let id: String
        var person: String?
        var versions: [(id: String, writer: String, data: Data)] = []
        init(id: String, person: String?) { self.id = id; self.person = person }
    }
    var parts: [String: [Slot]] = [:]
    /// Set to make sharing fail, as with no internet.
    var sharingFails = false
    /// Uploads that still work before the internet drops; nil = it never drops.
    var uploadsLeft: Int?
    private var counter = 0
    let lock = NSRecursiveLock()

    func nextId(_ prefix: String) -> String { lock.withLock { counter += 1; return "\(prefix)\(counter)" } }
    func role(_ user: String, _ folder: String) -> String? {
        lock.withLock { folders[DriveSlotPlace.folderId(folder)]?.access[user] }
    }
}

final class MoveDriveUser: DriveGroupBackend {
    let drive: MoveDrive
    let me: String
    init(_ drive: MoveDrive, me: String) { self.drive = drive; self.me = me }

    func myPermissionId() throws -> String { me }

    func createFolder(name: String, groupId: String) throws -> String {
        let id = drive.nextId("folder-")
        drive.lock.withLock { drive.folders[id] = .init(owner: me, groupId: groupId, access: [me: "owner"]) }
        return drive.makesSlots ? DriveSlotPlace(folder: id, slots: (1...6).map { "\(id)-\($0)" }).text : id
    }

    func createPart(name: String, groupId: String) throws -> String {
        let id = drive.nextId("part-"), slots = ["\(id)-1", "\(id)-2"]
        drive.lock.withLock {
            drive.folders[id] = .init(owner: me, groupId: groupId, access: [me: "owner"])
            drive.parts[id] = [.init(id: slots[0], person: me), .init(id: slots[1], person: nil)]
            for slot in drive.parts[id]! { slot.versions = [(drive.nextId("v"), me, Data())] }
        }
        return DriveSlotPlace(folder: id, slots: slots).text
    }

    func slotStore(_ folderId: String) throws -> DriveSlotStore {
        MovePartFiles(drive: drive, folder: DriveSlotPlace.folderId(folderId), me: me)
    }

    func folderOwner(_ folderId: String) throws -> String? {
        // In the trash: Google's answer is "no such file" for everybody.
        guard drive.lock.withLock({ drive.folders[DriveSlotPlace.folderId(folderId)] != nil }) else { return nil }
        guard drive.role(me, folderId) != nil else { throw DriveSyncError.http(404, "not found") }
        let id = DriveSlotPlace.folderId(folderId)
        return try drive.lock.withLock {
            if folderId != id, drive.folders[id]?.owner != me, !drive.picked.contains("\(me) \(id)") {
                throw DriveSlotError.notAllPicked
            }
            return drive.folders[id]?.owner
        }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        drive.lock.withLock {
            drive.folders.filter { $0.value.access[me] != nil }
                .map { DriveGroupFolder(folderId: $0.key, groupId: $0.value.groupId, ownerId: $0.value.owner) }
        }
    }

    func notePicked(_ folderId: String) throws {
        _ = drive.lock.withLock { drive.picked.insert("\(me) \(DriveSlotPlace.folderId(folderId))") }
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        let folderId = DriveSlotPlace.folderId(folderId)
        if drive.sharingFails { throw DriveSyncError.http(500, "no") }
        guard drive.role(me, folderId) == "owner", let person = drive.lock.withLock({ drive.emails[email] }) else {
            throw DriveSyncError.http(403, "no")
        }
        drive.lock.withLock {
            drive.folders[folderId]?.access[person] = role.rawValue
            drive.parts[folderId]?.first { $0.person == nil }?.person = person
        }
        return person
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        drive.lock.withLock { (drive.folders[DriveSlotPlace.folderId(folderId)]?.access ?? [:]).map { person in
            DriveFolderPermission(id: person.key, role: person.value, email: drive.emails.first { $0.value == person.key }?.key)
        } }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        drive.lock.withLock { drive.folders[DriveSlotPlace.folderId(folderId)]?.access[permissionId] = role.rawValue }
    }

    func removePermission(folderId: String, permissionId: String) throws {
        drive.lock.withLock { drive.folders[DriveSlotPlace.folderId(folderId)]?.access[permissionId] = nil }
    }

    func trashFolder(_ folderId: String) throws { drive.lock.withLock { drive.folders[DriveSlotPlace.folderId(folderId)] = nil } }

    func files(in folderId: String) -> DriveAPI {
        if DriveSlotPlace(text: folderId)?.isPart == true, let store = try? slotStore(folderId) {
            return SlotDriveFolder(store: store, me: { [me] in me }, journal: { _ in MoveJournal() })
        }
        return MoveFolderView(drive: drive, folder: DriveSlotPlace.folderId(folderId), me: me)
    }
}

private final class MoveJournal: DriveSlotJournal {
    private var entries: [DriveSlotEntry] = []
    func load() -> [DriveSlotEntry] { entries }
    func save(_ entries: [DriveSlotEntry]) throws { self.entries = entries }
}

private final class MovePartFiles: DriveSlotStore {
    let drive: MoveDrive
    let folder: String
    let me: String
    init(drive: MoveDrive, folder: String, me: String) { self.drive = drive; self.folder = folder; self.me = me }

    private func open() throws -> [MoveDrive.Slot] {
        guard drive.role(me, folder) != nil, let slots = drive.lock.withLock({ drive.parts[folder] }) else {
            throw DriveSyncError.http(404, "not found")
        }
        return slots
    }
    private func slot(_ id: String) throws -> MoveDrive.Slot {
        guard let slot = try open().first(where: { $0.id == id }) else { throw DriveSyncError.http(404, "no slot") }
        return slot
    }
    func slots() throws -> [DriveSlot] {
        try open().map { DriveSlot(id: $0.id, person: $0.person, revision: $0.versions.last!.id, lastWriter: $0.versions.last!.writer) }
    }
    func revisions(slot: String) throws -> [DriveSlotRevision] {
        try self.slot(slot).versions.map { DriveSlotRevision(id: $0.id, writer: $0.writer) }
    }
    func read(slot: String, revision: String) throws -> Data {
        guard let version = try self.slot(slot).versions.first(where: { $0.id == revision }) else { throw DriveSyncError.http(404, "no version") }
        return version.data
    }
    func write(slot: String, data: Data) throws -> String {
        let id = drive.nextId("v")
        try self.slot(slot).versions.append((id, me, data))
        return id
    }
}

final class MoveFolderView: DriveAPI {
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
        if let left = drive.uploadsLeft {
            guard left > 0 else { throw URLError(.networkConnectionLost) }
            drive.uploadsLeft = left - 1
        }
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

// MARK: - Fake iCloud accounts (zones, the share, its participants)

private final class MoveICloudWorld {
    var zoneOwners: [String: String] = [:]          // zone name -> owner's iCloud user
    var participants: [String: [String: Bool]] = [:] // zone name -> iCloud user -> read-only
    static func url(_ zoneName: String) -> URL { URL(string: "https://www.icloud.com/share/\(zoneName)")! }
}

private final class MoveICloudBackend: GroupCloudBackend {
    let world: MoveICloudWorld
    let me: String
    init(_ world: MoveICloudWorld, me: String) { self.world = world; self.me = me }

    func currentUserRecordName() throws -> String { me }
    func createZone(_ zoneID: CKRecordZone.ID) throws { world.zoneOwners[zoneID.zoneName] = me }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws { XCTFail("a move never deletes a zone") }
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { nil }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { share }
    func leaveShare(zoneID: CKRecordZone.ID) throws {}
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] {
        world.zoneOwners.filter { $0.value != me && world.participants[$0.key]?[me] != nil }
            .map { CKRecordZone.ID(zoneName: $0.key, ownerName: $0.value) }
    }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] {
        world.zoneOwners.filter { $0.value == me }.map { CKRecordZone.ID(zoneName: $0.key, ownerName: CKCurrentUserDefaultName) }
    }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("not used in tests") }

    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws {
        world.participants[zoneID.zoneName, default: [:]][userRecordName] = readOnly
    }

    func acceptShare(url: URL) throws -> CKRecordZone.ID {
        let zone = url.lastPathComponent
        guard let owner = world.zoneOwners[zone], world.participants[zone]?[me] != nil else {
            throw CKError(.participantMayNeedVerification)
        }
        return CKRecordZone.ID(zoneName: zone, ownerName: owner)
    }

    func groupShareURL(zoneID: CKRecordZone.ID, title: String) throws -> URL { MoveICloudWorld.url(zoneID.zoneName) }
}

/// A person's own app folder (`appDataFolder`).
private final class MemoryAppFolder: DriveAPI {
    var all: [String: (properties: [String: String], data: Data)] = [:]
    func list(properties: [String: String]) throws -> [DriveFile] {
        all.filter { file in properties.allSatisfy { file.value.properties[$0.key] == $0.value } }
            .map { DriveFile(id: $0.key, name: $0.key, appProperties: $0.value.properties) }
    }
    func download(id: String) throws -> Data { all[id]?.data ?? Data() }
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        let id = UUID().uuidString
        all[id] = (properties, data)
        return DriveFile(id: id, name: name, appProperties: properties)
    }
    func delete(id: String) throws { all[id] = nil }
}

/// Counts the alerts a phone sends.
private final class MoveNoticeSpy: GroupNoticeSending {
    var sent: [[GroupActivityNotice]] = []
    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {
        sent.append(notices)
    }
    func registerOwner(groupId: String, noticeKey: Data) {}
    func deleteOwner(groupId: String) {}
    func retryPendingDeletes() {}
    func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String]) {}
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
        let icloudBackend: MoveICloudBackend?
        var backups: [String] = []
        private var seqStores: [String: MemoryDriveSeqStore] = [:]
        lazy var controller = GroupSyncController(
            db: db, backend: icloudBackend, backup: { [unowned self] in self.backups.append($0); return true },
            cloudIdentity: { [iCloudId] in iCloudId }, driveBackend: google, keys: keys,
            driveIdentity: { [google] in google.me }, driveConnected: { true }, relay: relay,
            makeCloud: { [unowned self] target in
                guard target.isDrive else { return MoveICloudView(self.iCloud, saver: self.iCloudId) }
                let space = GroupDriveCopy.seqSpace(target, db: self.db)
                let seq = self.seqStores[space] ?? MemoryDriveSeqStore()
                self.seqStores[space] = seq
                return DriveGroupCloud(target: target, backend: self.google, keys: self.keys,
                                       device: self.deviceId, seqStore: seq)
            })
        lazy var service = GroupDriveService(db: db, backend: { [google] in google }, keys: keys, relay: relay,
                                             backup: { [unowned self] in self.backups.append($0); return true },
                                             runGroup: { [unowned self] in try self.controller.run($0, account: $1) },
                                             pickFiles: { _ in })
        lazy var icloudService = GroupCloudKitService(
            db: db, backend: icloudBackend!, backup: { [unowned self] in self.backups.append($0); return true },
            runGroup: { [unowned self] in try self.controller.run($0, account: $1) }, drive: { [unowned self] in self.service })

        init(device: String, account: String, iCloudId: String, google: MoveDriveUser, iCloud: MoveICloudZone,
             world: MoveICloudWorld? = nil) {
            icloudBackend = world.map { MoveICloudBackend($0, me: iCloudId) }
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

        func addMany(_ count: Int) throws {
            XCTAssertTrue(db.runStatement("BEGIN;", []))
            for index in 0..<count { _ = try add("Item \(index)") }
            XCTAssertTrue(db.runStatement("COMMIT;", []))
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
        // These tests are about the group services, not the plan: let this device own groups.
        GroupOwnershipGate.ownerForTests = true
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
        GroupOwnershipGate.ownerForTests = nil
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
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .connect(.drive))
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: ana.account, db: ana.db), .none)

        // 3. Bruno asks with his Google email; the folder is not shared yet.
        try bruno.service.requestDriveAccess(groupId: Self.groupId, account: bruno.account, email: "bruno@gmail.com")
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .waitingForOwner(.drive))
        XCTAssertEqual(bruno.zone?.isDrive, false)

        // 4. Ana's phone shares the folder and sets Bruno's Google account.
        ana.syncAll()
        XCTAssertEqual(drive.folders.values.first?.access["g-bruno"], "writer")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(bruno.account)?.cloudId, "g-bruno")

        // 5. Bruno's phone joins Drive.
        bruno.syncAll()
        XCTAssertEqual(bruno.zone?.isDrive, true)
        XCTAssertEqual(bruno.title(groceries), "Groceries", "nothing lost on the way")
        XCTAssertTrue(GroupMoveStore.member(bruno.account, groupId: Self.groupId, db: bruno.db)?.isMoved ?? false)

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
        XCTAssertEqual(GroupRules.decide(.moveCloud, me: ana.account, in: group, hydrated: false),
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

    // MARK: - Google Drive → iCloud

    /// Ana owns "Casa" on Google Drive with Bruno and Carla (every phone an iPhone), one transaction.
    @discardableResult
    private func driveCasa(world: MoveICloudWorld) throws -> String {
        for (index, (name, phone)) in [("ana", ana!), ("bruno", bruno!), ("carla", carla!)].enumerated() {
            let fresh = Phone(device: phone.deviceId, account: phone.account, iCloudId: "_\(name)",
                              google: phone.google, iCloud: iCloud, world: world)
            phone.remove()
            switch index { case 0: ana = fresh; case 1: bruno = fresh; default: carla = fresh }
        }
        let folder = try ana.google.createFolder(name: "Nituva – Casa", groupId: Self.groupId)
        let chain = GroupKeyChain(key: GroupDriveCrypto.newKey())
        var group = FamilyGroup(id: Self.groupId, name: "Casa", ownerUid: ana.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [ana.deviceId]
        group.members[0].cloudId = "g-ana"
        for (phone, name, google) in [(bruno!, "Bruno", "g-bruno"), (carla!, "Carla", "g-carla")] {
            group.members.append(GroupMember(uid: phone.account, name: name, joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                             deviceIds: [phone.deviceId], cloudId: google))
            drive.folders[folder]?.access[google] = "writer"
        }
        for phone in [ana!, bruno!, carla!] { phone.keys.save(chain, groupId: Self.groupId) }
        let owned = GroupZoneTarget.drive(groupId: Self.groupId, folderId: folder, ownerCloudId: nil)
        XCTAssertTrue(GroupSpaceStore.save(group, db: ana.db, account: ana.account, zoneOwner: owned.zoneOwner))
        GroupLocalStore.registerZone(owned, account: ana.account, db: ana.db)
        let groceries = try ana.add("Groceries")
        ana.syncAll()
        for phone in [bruno!, carla!] {
            GroupLocalStore.registerZone(.drive(groupId: Self.groupId, folderId: folder, ownerCloudId: "g-ana"),
                                         account: phone.account, db: phone.db)
            phone.syncAll()
            XCTAssertEqual(phone.title(groceries), "Groceries")
        }
        return groceries
    }

    // MARK: - Older Drive folder → slot files

    private func olderFolderId() -> String { drive.folders.keys.min()! }
    private func newFolderId() -> String { drive.folders.keys.max()! }

    func testOwnerMovesAnOlderFolderToSlotFilesAndMembersFollowWithNothingLost() throws {
        let groceries = try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        let older = olderFolderId()

        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(ana.zone?.isSlots, true)
        XCTAssertTrue(ana.backups.contains("pre-group-move"))
        XCTAssertEqual(drive.folders.count, 2, "the older folder stays")
        XCTAssertEqual(drive.role("g-bruno", newFolderId()), "writer")
        XCTAssertTrue(drive.files.values.contains { $0.folder == newFolderId() }, "the group was copied")

        // Bruno's phone reads the note in the older folder. It may not ask by itself.
        bruno.syncAll()
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .waitingForOwner(.drive))
        XCTAssertTrue(GroupMoveStore.needsFilePick(groupId: Self.groupId, account: bruno.account, db: bruno.db))
        XCTAssertEqual(bruno.zone?.driveFolderId, older)
        try bruno.service.chooseFiles(groupId: Self.groupId, account: bruno.account)
        XCTAssertEqual(bruno.zone?.isSlots, true)
        XCTAssertEqual(bruno.title(groceries), "Groceries")

        // Bruno (new files) and Carla (older folder) see each other's rows through Ana's phone.
        let rent = try bruno.add("Rent")
        bruno.syncAll()
        let water = try carla.add("Water")
        carla.syncAll()
        ana.syncAll(); ana.syncAll()
        bruno.syncAll(); carla.syncAll()
        XCTAssertEqual(bruno.title(water), "Water")
        XCTAssertEqual(carla.title(rent), "Rent")
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).count, 1, "Carla has not moved")

        try carla.service.chooseFiles(groupId: Self.groupId, account: carla.account)
        ana.syncAll()
        XCTAssertTrue(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).isEmpty)
        XCTAssertNotNil(drive.folders[older], "nothing is deleted")
        XCTAssertEqual(ana.groupTitles(), ["Groceries", "Rent", "Water"])
        XCTAssertEqual(bruno.groupTitles(), ana.groupTitles())
        XCTAssertEqual(carla.groupTitles(), ana.groupTitles())
    }

    func testTheMoveAndCarriedRowsAreNoNews() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        let spies = [ana!, bruno!, carla!].map { phone -> MoveNoticeSpy in
            let spy = MoveNoticeSpy()
            phone.controller.noticeSender = spy
            phone.controller.pushToken = { "token-of-\(phone.deviceId)-0000000000" }
            return spy
        }
        for _ in 0..<3 { for phone in [ana!, bruno!, carla!] { phone.syncAll() } }
        _ = try ana.add("Milk")
        ana.syncAll()
        XCTAssertEqual(spies[0].sent.count, 1, "alerts work before the move")
        spies.forEach { $0.sent = [] }

        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        XCTAssertTrue(spies[0].sent.isEmpty, "the copy is no news")
        bruno.syncAll()
        try bruno.service.chooseFiles(groupId: Self.groupId, account: bruno.account)
        XCTAssertTrue(spies[1].sent.isEmpty)
        // Ana's phone only carries Carla's row across: Carla's phone told the others.
        _ = try carla.add("Water")
        carla.syncAll()
        ana.syncAll()
        XCTAssertTrue(spies[0].sent.isEmpty, "a carried row is not her news")
        _ = try ana.add("Bread")
        ana.syncAll()
        XCTAssertEqual(spies[0].sent.count, 1)
    }

    func testAViewOnlyMemberChoosesTheNewFilesAndStillReads() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        ana.syncAll()
        var row = try XCTUnwrap(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(carla.account))
        row.permissions = .viewOnly
        XCTAssertTrue(GroupSpaceStore.saveMember(row, groupId: Self.groupId, db: ana.db, account: ana.account))
        ana.syncAll()
        carla.syncAll()
        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(drive.role("g-carla", newFolderId()), "reader")
        carla.syncAll()
        try carla.service.chooseFiles(groupId: Self.groupId, account: carla.account)
        let rent = try ana.add("Rent")
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.title(rent), "Rent")
    }

    func testAMoveThatStoppedHalfWayGoesOnAtTheNextSync() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        // As if the app closed right after the note went out: still at the older folder, no bridge.
        GroupLocalStore.endMoveBridge(groupId: Self.groupId, account: ana.account, db: ana.db)
        GroupLocalStore.registerZone(.drive(groupId: Self.groupId, folderId: olderFolderId(), ownerCloudId: nil),
                                     account: ana.account, db: ana.db)
        ana.syncAll()
        XCTAssertEqual(ana.zone?.isSlots, true)
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).count, 1)
        XCTAssertEqual(drive.folders.count, 2, "no second copy")
    }

    func testAMemberIsLetInLaterWhenSharingFailedAtTheMove() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        drive.sharingFails = true
        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        XCTAssertNil(drive.role("g-bruno", newFolderId()))
        drive.sharingFails = false
        ana.syncAll()
        XCTAssertEqual(drive.role("g-bruno", newFolderId()), "writer")
    }

    func testOnlyTheOwnerMovesAnOlderFolder() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        XCTAssertThrowsError(try bruno.service.moveToSlotFiles(groupId: Self.groupId, account: bruno.account))
        XCTAssertEqual(drive.folders.count, 1)
    }

    func testARemovedMemberLosesTheOlderFolderTooAndTheOthersStillReadIt() throws {
        try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        let older = olderFolderId()
        try ana.icloudService.removeMember(groupId: Self.groupId, memberUid: bruno.account, account: ana.account)
        XCTAssertNil(drive.role("g-bruno", newFolderId()))
        XCTAssertNil(drive.role("g-bruno", older))
        // Carla did not move yet. Rows closed with the new key still reach her.
        let rent = try ana.add("Rent")
        ana.syncAll(); ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.title(rent), "Rent")
    }

    func testANewPhoneOfTheOwnerFindsTheMovedGroupThroughTheOlderFolder() throws {
        let groceries = try driveCasa(world: MoveICloudWorld())
        drive.makesSlots = true
        try ana.service.moveToSlotFiles(groupId: Self.groupId, account: ana.account)
        let second = Phone(device: "0000000d", account: ana.account, iCloudId: "_ana", google: ana.google, iCloud: iCloud)
        defer { second.remove() }
        second.keys.save(ana.keys.load(groupId: Self.groupId)!, groupId: Self.groupId)
        second.controller.runAll(account: second.account, refreshList: true)
        XCTAssertEqual(second.zone?.isSlots, true)
        XCTAssertEqual(second.zone?.driveFolderId, ana.zone?.driveFolderId)
        XCTAssertEqual(second.title(groceries), "Groceries")
        // The new phone did not send its empty "moved" note over the real one.
        let note = GroupMoveStore.moveTag(groupId: Self.groupId, db: ana.db)
        XCTAssertNotNil(note)
        ana.syncAll()
        XCTAssertEqual(GroupMoveStore.moveTag(groupId: Self.groupId, db: ana.db), note)
    }

    func testOwnerMovesADriveGroupToICloudAndMembersFollow() throws {
        let world = MoveICloudWorld()
        let groceries = try driveCasa(world: world)

        // 1. Ana moves the group to iCloud.
        try ana.icloudService.moveToICloud(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(ana.zone?.isDrive, false)
        XCTAssertEqual(ana.zone?.ownedHere, true)
        XCTAssertTrue(ana.backups.contains("pre-group-move"))
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).map(\.isDrive), [true])
        XCTAssertNotNil(drive.folders.values.first, "the Drive folder stays")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(ana.account)?.cloudId, "_ana")

        // 2. Bruno's phone sees the move through Drive.
        bruno.syncAll()
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .connect(.icloud))

        // 3. Bruno taps "Join on iCloud": not open to him yet.
        try bruno.icloudService.requestICloudAccess(groupId: Self.groupId, account: bruno.account)
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .waitingForOwner(.icloud))
        XCTAssertEqual(bruno.zone?.isDrive, true)

        // 4. Ana's phone adds him to the iCloud share and sets his iCloud user.
        ana.syncAll()
        let zoneName = SyncSpace.group(Self.groupId).cloudKitZoneName
        XCTAssertEqual(world.participants[zoneName]?["_bruno"], false, "read-write")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(bruno.account)?.cloudId, "_bruno")

        // 5. Bruno's phone joins iCloud.
        bruno.syncAll()
        XCTAssertEqual(bruno.zone?.isDrive, false)
        XCTAssertEqual(bruno.zone?.zoneOwner, "_ana")
        XCTAssertEqual(bruno.title(groceries), "Groceries", "nothing lost on the way")
        XCTAssertTrue(GroupMoveStore.member(bruno.account, groupId: Self.groupId, db: bruno.db)?.isMoved ?? false)

        // Bruno (iCloud) and Carla (still Drive) see each other's new rows through Ana's phone.
        let rent = try bruno.add("Rent")
        bruno.syncAll()
        let water = try carla.add("Water")
        carla.syncAll()
        ana.syncAll()
        ana.syncAll()
        bruno.syncAll()
        carla.syncAll()
        XCTAssertEqual(bruno.title(water), "Water", "Drive member's row reached the iCloud member")
        XCTAssertEqual(carla.title(rent), "Rent", "iCloud member's row reached the Drive member")
        XCTAssertEqual(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).count, 1, "Carla has not moved")

        // 6. Carla moves too; the bridge ends. Nothing is deleted on Drive.
        try carla.icloudService.requestICloudAccess(groupId: Self.groupId, account: carla.account)
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.zone?.isDrive, false)
        ana.syncAll()
        XCTAssertTrue(GroupLocalStore.moveBridges(account: ana.account, db: ana.db).isEmpty)
        XCTAssertFalse(drive.files.isEmpty, "the Drive copy stays")
        XCTAssertEqual(ana.groupTitles(), ["Groceries", "Rent", "Water"])
        XCTAssertEqual(bruno.groupTitles(), ana.groupTitles())
        XCTAssertEqual(carla.groupTitles(), ana.groupTitles())
    }

    func testAViewOnlyMemberJoinsICloudReadOnlyAndOnlyTheOwnerMoves() throws {
        let world = MoveICloudWorld()
        try driveCasa(world: world)
        XCTAssertThrowsError(try bruno.icloudService.moveToICloud(groupId: Self.groupId, account: bruno.account))
        XCTAssertTrue(world.zoneOwners.isEmpty)
        // Settle the members' rows first (each phone wrote its signing key): the owner's phone then
        // has nothing new to apply to the folder until the move. KNOWN GAP (older than the keys):
        // once the owner's phone makes Carla a Google reader, she can not answer a move.
        ana.syncAll()

        var carlaRow = try XCTUnwrap(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(carla.account))
        carlaRow.permissions = .viewOnly
        XCTAssertTrue(GroupSpaceStore.saveMember(carlaRow, groupId: Self.groupId, db: ana.db, account: ana.account))
        ana.syncAll()
        carla.syncAll()
        try ana.icloudService.moveToICloud(groupId: Self.groupId, account: ana.account)
        carla.syncAll()
        try carla.icloudService.requestICloudAccess(groupId: Self.groupId, account: carla.account)
        ana.syncAll()
        XCTAssertEqual(world.participants[SyncSpace.group(Self.groupId).cloudKitZoneName]?["_carla"], true, "read-only")
    }

    func testAGroupThatMovesBackNeverCountsTheOldAnswers() throws {
        try iCloudCasa()
        try ana.service.moveToDrive(groupId: Self.groupId, account: ana.account)
        bruno.syncAll()
        try bruno.service.requestDriveAccess(groupId: Self.groupId, account: bruno.account, email: "bruno@gmail.com")
        XCTAssertNotNil(GroupMoveStore.member(bruno.account, groupId: Self.groupId, db: bruno.db)?.moveAccount)
        // A new move (a new place): the old answers are not answers to it.
        XCTAssertTrue(GroupMoveStore.setMovedTo(.icloud(MoveICloudWorld.url("Group-x")), groupId: Self.groupId, db: bruno.db))
        let state = GroupMoveStore.member(bruno.account, groupId: Self.groupId, db: bruno.db)
        XCTAssertNil(state?.moveAccount)
        XCTAssertEqual(state?.isMoved, false)
        XCTAssertFalse(GroupMoveStore.everyoneMoved(groupId: Self.groupId, db: bruno.db))
    }

    // MARK: - In iCloud and in Google Drive (`GroupDriveCopy`)

    /// Carla is not in the iCloud group: she has Android, or joins with the Drive link.
    private func iCloudCasaOfTwo() throws -> String {
        var group = FamilyGroup(id: Self.groupId, name: "Casa", ownerUid: ana.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [ana.deviceId]
        group.members[0].cloudId = ana.iCloudId
        group.members.append(GroupMember(uid: bruno.account, name: "Bruno", joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: [bruno.deviceId], cloudId: bruno.iCloudId))
        XCTAssertTrue(GroupSpaceStore.save(group, db: ana.db, account: ana.account, zoneOwner: CKCurrentUserDefaultName))
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: CKCurrentUserDefaultName),
                                     account: ana.account, db: ana.db)
        let groceries = try ana.add("Groceries")
        ana.syncAll()
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: "_ana"), account: bruno.account, db: bruno.db)
        bruno.syncAll()
        XCTAssertEqual(bruno.title(groceries), "Groceries")
        return groceries
    }

    private func joinCarlaOnDrive() throws {
        let invite = try ana.service.invite(groupId: Self.groupId, email: "carla@gmail.com", account: ana.account)
        try carla.service.join(invite, account: carla.account, memberName: "Carla")
    }

    private func set(_ uuid: String, title: String, on phone: Phone) {
        XCTAssertTrue(phone.db.runStatement("UPDATE Transactions SET title = ? WHERE uuid = ?;", [title, uuid]))
    }

    private func delete(_ uuid: String, on phone: Phone) {
        XCTAssertTrue(phone.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE uuid = ?;", [uuid]))
    }

    private func liveCount(_ phone: Phone, _ uuid: String) -> Int {
        phone.db.queryRows("SELECT 1 AS x FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [uuid]).count
    }

    func testTheGroupStaysInICloudAndIsAlsoInDrive() throws {
        drive.makesSlots = true
        let groceries = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)

        XCTAssertEqual(ana.zone?.isDrive, false, "iCloud stays the group's place")
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .inStep)
        XCTAssertFalse(drive.files.isEmpty)
        bruno.syncAll()
        XCTAssertEqual(bruno.zone?.isDrive, false)
        XCTAssertEqual(GroupMoveStore.memberStep(groupId: Self.groupId, account: bruno.account, db: bruno.db), .none,
                       "nobody on iCloud is asked anything")

        try joinCarlaOnDrive()
        XCTAssertEqual(carla.title(groceries), "Groceries")

        // Drive -> iCloud in one pass of Ana's phone.
        let bread = try carla.add("Bread")
        carla.syncAll()
        ana.syncAll()
        bruno.syncAll()
        XCTAssertEqual(bruno.title(bread), "Bread")
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: bruno.db)?.activeMember(carla.account)?.name, "Carla")

        // iCloud -> Drive in one pass: a new row, an edit of hers, and a delete.
        let milk = try bruno.add("Milk")
        set(bread, title: "Brown bread", on: ana)
        delete(groceries, on: ana)
        bruno.syncAll()
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.title(milk), "Milk")
        XCTAssertEqual(carla.title(bread), "Brown bread")
        XCTAssertEqual(liveCount(carla, groceries), 0)

        // And the other way: she edits and deletes.
        set(bread, title: "Rye bread", on: carla)
        carla.syncAll()
        ana.syncAll()
        bruno.syncAll()
        XCTAssertEqual(bruno.title(bread), "Rye bread")
        delete(bread, on: carla)
        carla.syncAll()
        ana.syncAll()
        bruno.syncAll()
        XCTAssertEqual(liveCount(bruno, bread), 0)
        XCTAssertEqual(ana.groupTitles(), ["Milk"])
        XCTAssertEqual(bruno.groupTitles(), ["Milk"])
        XCTAssertEqual(carla.groupTitles(), ["Milk"])
    }

    func testAQuietPassSendsNothingMore() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        ana.syncAll()
        let files = drive.files.count
        for _ in 0..<3 { bruno.syncAll(); ana.syncAll() }
        XCTAssertEqual(drive.files.count, files)
        XCTAssertFalse(ana.controller.hasUnsentChanges(account: ana.account))
    }

    func testTheSameRowEditedOnBothSidesEndsTheSameEverywhere() throws {
        let groceries = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll(); bruno.syncAll()
        ana.syncAll(); carla.syncAll()
        XCTAssertTrue(GroupSpaceStore.load(groupId: Self.groupId, db: bruno.db)?.activeMember(carla.account) != nil)
        // Full access, so both may edit Ana's row.
        for phone in [bruno!, carla!] {
            var member = try XCTUnwrap(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(phone.account))
            member.permissions = .fullAccess
            XCTAssertTrue(GroupSpaceStore.saveMember(member, groupId: Self.groupId, db: ana.db, account: ana.account))
        }
        ana.syncAll(); bruno.syncAll(); carla.syncAll()
        set(groceries, title: "From iCloud", on: bruno)
        set(groceries, title: "From Drive", on: carla)
        for _ in 0..<2 { bruno.syncAll(); carla.syncAll(); ana.syncAll() }
        bruno.syncAll(); carla.syncAll()
        XCTAssertEqual(ana.title(groceries), "From Drive", "the later edit wins")
        XCTAssertEqual(bruno.title(groceries), "From Drive")
        XCTAssertEqual(carla.title(groceries), "From Drive")
    }

    func testAPersonWhoJoinsICloudLaterIsKnownOnDrive() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()

        // Bruno gets a second iPhone.
        let brunoPad = Phone(device: "000000b2", account: bruno.account, iCloudId: "_bruno",
                             google: MoveDriveUser(drive, me: "g-bruno"), iCloud: iCloud)
        defer { brunoPad.remove() }
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: "_ana"), account: brunoPad.account, db: brunoPad.db)
        brunoPad.syncAll()
        let jam = try brunoPad.add("Jam")
        brunoPad.syncAll()
        ana.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.title(jam), "Jam")
    }

    func testTheOwnersNewPhoneCarriesToo() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()

        // The old phone is gone; the new one has the key from iCloud Keychain and reads iCloud.
        let newAna = Phone(device: "000000a2", account: ana.account, iCloudId: "_ana",
                           google: MoveDriveUser(drive, me: "g-ana"), iCloud: iCloud)
        defer { newAna.remove() }
        newAna.keys.save(try XCTUnwrap(ana.keys.load(groupId: Self.groupId)), groupId: Self.groupId)
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: Self.groupId, zoneOwner: CKCurrentUserDefaultName),
                                     account: newAna.account, db: newAna.db)
        newAna.syncAll()
        XCTAssertEqual(newAna.controller.driveCopyState(groupId: Self.groupId), .inStep)
        let soap = try newAna.add("Soap")
        newAna.syncAll()
        carla.syncAll()
        XCTAssertEqual(carla.title(soap), "Soap", "Carla's phone knows the owner's new phone")
        let tea = try carla.add("Tea")
        carla.syncAll()
        newAna.syncAll()
        bruno.syncAll()
        XCTAssertEqual(bruno.title(tea), "Tea")
    }

    /// Google Drive is looked at before iCloud on a new phone.
    func testANewPhoneThatFindsTheDriveCopyFirstGoesToICloud() throws {
        let world = MoveICloudWorld()
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        world.zoneOwners["Group-\(Self.groupId)"] = "_ana"
        let newAna = Phone(device: "000000a3", account: ana.account, iCloudId: "_ana",
                           google: MoveDriveUser(drive, me: "g-ana"), iCloud: iCloud, world: world)
        defer { newAna.remove() }
        newAna.keys.save(try XCTUnwrap(ana.keys.load(groupId: Self.groupId)), groupId: Self.groupId)
        newAna.controller.runAll(account: newAna.account, refreshList: true)
        newAna.controller.runAll(account: newAna.account, refreshList: true)
        XCTAssertEqual(newAna.zone?.isDrive, false)
        XCTAssertEqual(newAna.groupTitles(), ["Groceries"])
        XCTAssertEqual(newAna.controller.driveCopyState(groupId: Self.groupId), .inStep)
    }

    func testAPersonRemovedLosesTheDriveFilesAtOnce() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()
        let epoch = try XCTUnwrap(ana.keys.load(groupId: Self.groupId)?.current)

        var member = try XCTUnwrap(GroupSpaceStore.load(groupId: Self.groupId, db: ana.db)?.activeMember(carla.account))
        member.isRemoved = true
        XCTAssertTrue(GroupSpaceStore.saveMember(member, groupId: Self.groupId, db: ana.db, account: ana.account))
        ana.syncAll()
        XCTAssertNil(drive.folders.values.first?.access["g-carla"])
        XCTAssertEqual(ana.keys.load(groupId: Self.groupId)?.current, epoch + 1, "a new key for what comes next")
        let late = try ana.add("Secret")
        ana.syncAll()
        carla.syncAll()
        XCTAssertNil(carla.title(late))
        bruno.syncAll()
        XCTAssertEqual(bruno.title(late), "Secret")
    }

    func testDriveTroubleDoesNotTouchICloud() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        // The owner threw the folder away in Google Drive.
        drive.folders.removeAll()
        let milk = try bruno.add("Milk")
        bruno.syncAll()
        ana.syncAll()
        XCTAssertEqual(ana.title(milk), "Milk")
        XCTAssertEqual(ana.zone?.isDrive, false)
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .gone)
        XCTAssertFalse(iCloud.deleted)

        // On again: new files with everything in them.
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .inStep)
        try joinCarlaOnDrive()
        XCTAssertEqual(carla.groupTitles(), ["Groceries", "Milk"])
    }

    /// A first copy that stops half way says why, and the next one sends only what is left (Arthur, 2027-01-01).
    func testACopyThatStopsSaysWhyAndContinues() throws {
        let usual = GroupDriveCopy.rowsPerUpload
        GroupDriveCopy.rowsPerUpload = 100
        defer { GroupDriveCopy.rowsPerUpload = usual }
        _ = try iCloudCasaOfTwo()
        try ana.addMany(230)
        ana.service.onCopyStep = { [unowned self] in ana.controller.noteCopyStep($1, $0) }
        // Two parts of 100 rows go, then the internet drops.
        drive.uploadsLeft = 2
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .failed)
        XCTAssertEqual(ana.controller.driveCopyProblem(groupId: Self.groupId), .offline)
        XCTAssertNil(ana.controller.driveCopyStep(groupId: Self.groupId), "the row goes when the work ends")
        XCTAssertEqual(drive.files.values.filter { $0.file.appProperties?["kind"] == "changes" }.count, 2)

        drive.uploadsLeft = nil
        ana.syncAll()
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .inStep)
        XCTAssertEqual(drive.files.values.filter { $0.file.appProperties?["kind"] == "changes" }.count, 3, "only the rest")
        try joinCarlaOnDrive()
        XCTAssertEqual(carla.groupTitles().count, 231)
    }

    func testIOSStopsTheCopyBetweenParts() throws {
        let usual = GroupDriveCopy.rowsPerUpload
        GroupDriveCopy.rowsPerUpload = 100
        defer { GroupDriveCopy.rowsPerUpload = usual }
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try ana.addMany(150)
        let before = drive.files.count
        ana.controller.runAll(account: ana.account, shouldStop: { [drive] in drive!.files.count > before })
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .waiting)
        ana.syncAll()
        XCTAssertEqual(ana.controller.driveCopyState(groupId: Self.groupId), .inStep)
        try joinCarlaOnDrive()
        XCTAssertEqual(carla.groupTitles().count, 151)
    }

    func testOffAndOnAgain() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try ana.service.stopKeepingInDrive(groupId: Self.groupId, account: ana.account)
        XCTAssertTrue(drive.folders.isEmpty)
        XCTAssertNil(GroupDriveCopy.place(groupId: Self.groupId, db: ana.db))
        XCTAssertNil(ana.keys.load(groupId: Self.groupId))
        XCTAssertFalse(ana.controller.hasUnsentChanges(account: ana.account))

        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        XCTAssertEqual(carla.groupTitles(), ["Groceries"])
        ana.syncAll()
        XCTAssertThrowsError(try ana.service.stopKeepingInDrive(groupId: Self.groupId, account: ana.account)) {
            XCTAssertEqual($0 as? DriveGroupError, .peopleOnDrive)
        }
        XCTAssertFalse(drive.folders.isEmpty)
    }

    func testAPersonOnICloudKeepsICloudWhenTheyOpenTheDriveLink() throws {
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        bruno.syncAll()
        let invite = try ana.service.invite(groupId: Self.groupId, email: "bruno@gmail.com", account: ana.account)
        XCTAssertThrowsError(try bruno.service.join(invite, account: bruno.account, memberName: "Bruno")) {
            XCTAssertEqual($0 as? DriveGroupError, .alreadyOnICloud)
        }
        XCTAssertEqual(bruno.zone?.isDrive, false)
        XCTAssertEqual(bruno.groupTitles(), ["Groceries"])

        // The same login on a phone that did not hold the group.
        let other = Phone(device: "000000b3", account: bruno.account, iCloudId: "_bruno",
                          google: MoveDriveUser(drive, me: "g-bruno"), iCloud: iCloud)
        defer { other.remove() }
        XCTAssertThrowsError(try other.service.join(invite, account: other.account, memberName: "Bruno"))
        XCTAssertNil(other.zone)
        XCTAssertTrue(other.groupTitles().isEmpty)
    }

    func testTheGroupKeyIsNotInICloudOrOnTheGroupRow() throws {
        drive.makesSlots = true
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        bruno.syncAll()
        let key = try XCTUnwrap(ana.keys.load(groupId: Self.groupId)?.currentKey)
        let place = try XCTUnwrap(GroupDriveCopy.place(groupId: Self.groupId, db: bruno.db))
        XCTAssertNotNil(DriveSlotPlace(text: place))
        for row in bruno.db.queryRows("SELECT * FROM FamilyGroups;", []) {
            for value in row.values {
                XCTAssertFalse("\(value)".contains(key.base64EncodedString()) || "\(value)".contains(key.base64URL))
            }
        }
    }

    func testTheWebsiteGetsWhatItNeedsToOpenTheFiles() throws {
        drive.makesSlots = true
        let files = MemoryAppFolder()
        ana.controller.personalFiles = { files }
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        ana.syncAll()
        XCTAssertEqual(files.all.count, 1, "one file, and not again on each sync")
        let stored = try XCTUnwrap(files.all.values.first)
        XCTAssertEqual(stored.properties["space"], ana.account, "goes with the account")
        let record = try JSONDecoder().decode(GroupWebAccess.Record.self, from: stored.data)
        XCTAssertEqual(record.group, Self.groupId)
        XCTAssertEqual(record.name, "Casa")
        XCTAssertEqual(record.owner, "g-ana")
        XCTAssertEqual(record.place, GroupDriveCopy.place(groupId: Self.groupId, db: ana.db))

        // With only the record, a sealed file opens.
        let keys = Dictionary(uniqueKeysWithValues: record.keys.map { (Int($0.key)!, Data(base64Encoded: $0.value)!) })
        let sealed = try XCTUnwrap(drive.files.values.first { $0.file.appProperties?["kind"] == "changes" })
        let plain = try GroupDrivePacking.unpack(GroupDriveCrypto.open(sealed.data, keys: keys, groupId: Self.groupId))
        XCTAssertFalse(try DriveSyncCloud.decodeLines(plain, name: "x").isEmpty)

        // A new key (someone was removed): a new record in place of the old one.
        let target = try XCTUnwrap(GroupDriveCopy.target(groupId: Self.groupId, account: ana.account, db: ana.db))
        try DriveGroupCloud.rotateKey(target: target, backend: ana.google, keys: ana.keys)
        ana.syncAll()
        XCTAssertEqual(files.all.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(GroupWebAccess.Record.self, from: files.all.values.first!.data).current, 1)
    }

    /// A limited person's part never says where the Drive copy is.
    func testALimitedPersonDoesNotGetThePlace() {
        let clock = HybridLogicalClock(millis: 1, counter: 0, device: "0000000a")
        let row = SyncRowState(values: [GroupWire.alsoIn: .text("slots:f,a"), "name": .text("Casa")],
                               clocks: [GroupWire.alsoIn: clock, "name": clock])
        let key = SyncRowKey(table: GroupWire.groupsTable, id: Self.groupId)
        let person = FamilyPerson(id: "uid-teen", name: "", email: "", hasJoined: true, access: FamilyAccess(preset: .teen))
        let part = FamilyParts.project([key: row], for: person, visibility: [:], view: "", mirror: [:]) { clock }
        XCTAssertEqual(part[key]?.values[GroupWire.alsoIn], SyncValue.null)
    }

    // MARK: - Limited people who came in through Google Drive (`FamilyDriveParts`)

    /// Carla's Android phone in her own part. There is no such app here: this reads and writes the files the way
    /// docs/sync-wire-format.md says.
    private struct Part {
        let invite: DriveGroupInvite
        let google: MoveDriveUser
        var folder: String { DriveSlotPlace.folderId(invite.folderId) }

        func copy() throws -> [SyncRowKey: SyncRowState] {
            let store = try google.slotStore(invite.folderId)
            let owners = try XCTUnwrap(store.slots().first { $0.person == "g-ana" })
            return try XCTUnwrap(FamilyPartCopy.rows(DriveSlotContent.decode(
                store.read(slot: owners.id, revision: owners.revision), slot: owners.id), part: invite))
        }

        func titles() throws -> Set<String> {
            Set(try copy().filter { $0.key.table == "transactions" && !$0.value.isDeleted }.compactMap { FamilyParts.text($0.value.values["title"]) })
        }

        func send(_ changes: [SyncChange], seq: Int) throws {
            let files = SealedDriveFolder(inner: google.files(in: invite.folderId), groupId: invite.groupId, packs: true) {
                GroupKeyChain(key: invite.key, epoch: invite.epoch)
            }
            let store = MemoryDriveSeqStore()
            store.save(seq)
            try DriveSyncCloud(api: files, space: DriveGroupCloud.space(groupId: invite.groupId), device: "0000000c", seqStore: store)
                .push(changes, from: "0000000c")
        }
    }

    private func limitCarla(_ access: FamilyAccess) {
        XCTAssertTrue(FamilyGroupStore.save(access, uid: carla.account, groupId: Self.groupId, db: ana.db))
        ana.syncAll()
    }

    private func carlasPart() throws -> Part {
        let place = try XCTUnwrap(FamilyGroupStore.member(carla.account, groupId: Self.groupId, db: ana.db)?.place)
        XCTAssertEqual(place.zone, FamilyParts.zoneName(groupId: Self.groupId, uid: carla.account))
        return Part(invite: try XCTUnwrap(DriveGroupInvite(url: XCTUnwrap(URL(string: place.url)))), google: carla.google)
    }

    private func clock(_ seconds: TimeInterval = 0) -> HybridLogicalClock {
        HybridLogicalClock(millis: Int64((Date().timeIntervalSince1970 + seconds) * 1000), counter: 0, device: "0000000c")
    }

    private func change(_ table: String, _ id: String, _ values: [String: SyncValue], _ at: HybridLogicalClock) -> SyncChange {
        SyncChange(table: table, id: id, values: values, clocks: values.mapValues { _ in at }, schema: 1)
    }

    private func carlasNotes(at folder: String, _ clock: HybridLogicalClock) -> SyncChange {
        var notes = FamilyNotes()
        notes.at = folder
        return change(GroupWire.membersTable, GroupWire.memberRowUuid(groupId: Self.groupId, uid: carla.account),
                      [GroupWire.notes: .text(FamilyText.write(notes)!)], clock)
    }

    func testALimitedPersonOnDriveGetsTheirOwnFilesAndTheGroupCloses() throws {
        drive.makesSlots = true
        let groceries = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()
        let main = try XCTUnwrap(GroupDriveCopy.target(groupId: Self.groupId, account: ana.account, db: ana.db)?.driveFolderId)
        let epoch = try XCTUnwrap(ana.keys.load(groupId: Self.groupId)).current

        // She may see nobody else's expenses: not even the title.
        limitCarla(FamilyAccess(preset: .child))
        let part = try carlasPart()
        XCTAssertEqual(try part.titles(), [])
        XCTAssertNotNil(FamilyParts.text(try part.copy()[SyncRowKey(table: GroupWire.groupsTable, id: Self.groupId)]?.values[GroupWire.partView]))
        XCTAssertEqual(drive.folders[part.folder]?.access, ["g-ana": "owner", "g-carla": "writer"])
        XCTAssertEqual(drive.role("g-carla", main), "writer", "the group stays open until her phone moved")
        carla.syncAll()
        XCTAssertEqual(FamilyGroupStore.member(carla.account, groupId: Self.groupId, db: carla.db)?.place,
                       FamilyGroupStore.member(carla.account, groupId: Self.groupId, db: ana.db)?.place,
                       "the group's files tell her phone where to go")

        // Her phone reads the part, says so, and adds an expense. Everyone gets it in one pass.
        let busId = UUID().uuidString.lowercased(), at = clock()
        let template = try XCTUnwrap(store(ana).row(SyncRowKey(table: "transactions", id: groceries)))
        var bus = template.values
        bus["title"] = .text("Bus")
        bus[GroupWire.createdBy] = .text(carla.account)
        try part.send([carlasNotes(at: part.folder, at), change("transactions", busId, bus, at)], seq: 1)
        ana.syncAll()
        bruno.syncAll()
        XCTAssertEqual(bruno.title(busId), "Bus")
        XCTAssertEqual(try part.titles(), ["Bus"])

        // The group's own files are closed to her, with a new key.
        XCTAssertNil(drive.role("g-carla", main))
        XCTAssertEqual(ana.keys.load(groupId: Self.groupId)?.current, epoch + 1)
        XCTAssertEqual(part.invite.epoch, 0)
        XCTAssertNil(ana.keys.load(groupId: Self.groupId)?.keys.values.first { $0 == part.invite.key }, "a key of its own")

        // She can change her own expense, never someone else's.
        let later = clock(1)
        try part.send([change("transactions", busId, ["title": .text("Bus card")], later),
                       change("transactions", groceries, ["title": .text("Hacked")], later)], seq: 2)
        ana.syncAll()
        XCTAssertEqual(ana.title(busId), "Bus card")
        XCTAssertEqual(ana.title(groceries), "Groceries")

        // Nothing changed: nothing is written.
        ana.syncAll()
        let writes = drive.parts[part.folder]!.map(\.versions.count)
        ana.syncAll()
        ana.syncAll()
        XCTAssertEqual(drive.parts[part.folder]!.map(\.versions.count), writes)

        // Deleted by someone else: the whole copy says so.
        delete(busId, on: ana)
        ana.syncAll()
        XCTAssertEqual(try part.copy()[SyncRowKey(table: "transactions", id: busId)]?.isDeleted, true)
    }

    private func store(_ phone: Phone) -> DatabaseSyncStore {
        GroupSpaceStore.syncStore(db: phone.db, account: phone.account, groupId: Self.groupId)
    }

    func testAPersonOnDriveWhoSeesEverythingAgainIsLetBackIn() throws {
        drive.makesSlots = true
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()
        let main = try XCTUnwrap(GroupDriveCopy.target(groupId: Self.groupId, account: ana.account, db: ana.db)?.driveFolderId)
        limitCarla(FamilyAccess(preset: .teen))
        let part = try carlasPart()
        try part.send([carlasNotes(at: part.folder, clock())], seq: 1)
        ana.syncAll()
        XCTAssertNil(drive.role("g-carla", main))

        limitCarla(FamilyAccess(preset: .partner))
        XCTAssertEqual(drive.role("g-carla", main), "writer")
        let mine = SyncRowKey(table: GroupWire.membersTable, id: GroupWire.memberRowUuid(groupId: Self.groupId, uid: carla.account))
        let place = try XCTUnwrap(FamilyPlace(text: FamilyParts.text(part.copy()[mine]?.values[GroupWire.place])))
        XCTAssertEqual(place.zone, "Group-\(Self.groupId)")
        let invite = try XCTUnwrap(DriveGroupInvite(url: XCTUnwrap(URL(string: place.url))))
        XCTAssertEqual(DriveSlotPlace.folderId(invite.folderId), DriveSlotPlace.folderId(main))
        XCTAssertEqual(invite.key, ana.keys.load(groupId: Self.groupId)?.currentKey, "the way back opens the group as it is now")
        XCTAssertNotNil(drive.folders[part.folder], "the part stays for her other phones")

        // A day after she is back the part goes.
        XCTAssertTrue(FamilyGroupStore.setNotes({ var notes = FamilyNotes(); notes.at = DriveSlotPlace.folderId(main); return notes }(),
                                                uid: carla.account, groupId: Self.groupId, db: ana.db))
        FamilyGroupStore.setBack(Date().addingTimeInterval(-25 * 3600), uid: carla.account, groupId: Self.groupId, db: ana.db)
        ana.syncAll()
        XCTAssertNil(drive.folders[part.folder])
    }

    func testDeletingTheGroupTakesThePartsToo() throws {
        drive.makesSlots = true
        _ = try iCloudCasaOfTwo()
        try ana.service.keepInDriveToo(groupId: Self.groupId, account: ana.account)
        try joinCarlaOnDrive()
        ana.syncAll()
        limitCarla(FamilyAccess(preset: .teen))
        let part = try carlasPart()
        let copy = try XCTUnwrap(GroupDriveCopy.target(groupId: Self.groupId, account: ana.account, db: ana.db))
        try ana.service.deleteCopy(copy, account: ana.account)
        XCTAssertNil(drive.folders[part.folder])
    }
}
