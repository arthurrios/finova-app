//
//  GroupDriveTests.swift
//  FinovaTests
//
//  Family groups on Google Drive: the transport (`DriveGroupCloud`, sealed files, key epochs), the
//  service (`GroupDriveService`) and the same guard as iCloud groups. Google can not run in tests:
//  `FakeSharedDrive` is one Drive with folders, sharing and Google's owner stamp on every file.
//

import CloudKit
import XCTest
@testable import Finova

/// One fake Google Drive shared by every test account.
private final class FakeSharedDrive {
    struct Folder {
        let owner: String
        let groupId: String
        var trashed = false
        /// Permission id → role ("owner", "writer", "reader").
        var access: [String: String]
    }

    struct StoredFile {
        var file: DriveFile
        let folder: String
        let data: Data
    }

    var folders: [String: Folder] = [:]
    var files: [String: StoredFile] = [:]
    /// Google e-mail → permission id.
    var emails: [String: String] = [:]
    /// New groups are made of slot files (`DriveSlotPlace`), as the app makes them now.
    var usesSlots = false
    struct Slot { let folder: String; var person: String?; var versions: [(id: String, writer: String, data: Data)] }
    var slots: [String: Slot] = [:]
    /// Slots a person did not pick: closed for them.
    var notPicked: [String: Set<String>] = [:]
    /// Every call fails like a dropped connection.
    var offline = false
    private var counter = 0
    let lock = NSRecursiveLock()

    func nextId(_ prefix: String) -> String {
        lock.withLock { counter += 1; return "\(prefix)\(counter)" }
    }

    func place(_ folder: String) -> String {
        let own = slots.filter { $0.value.folder == folder }.keys.sorted { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }
        return own.isEmpty ? folder : DriveSlotPlace(folder: folder, slots: own).text
    }

    func role(_ user: String, _ folder: String) -> String? {
        lock.withLock {
            guard let found = folders[folder], !found.trashed else { return nil }
            return found.access[user]
        }
    }
}

/// The Drive as one Google account sees it.
private final class FakeDriveUser: DriveGroupBackend {
    let drive: FakeSharedDrive
    let me: String
    init(_ drive: FakeSharedDrive, me: String) { self.drive = drive; self.me = me }

    private func online() throws { if drive.offline { throw DriveSyncError.http(503, "offline") } }

    func myPermissionId() throws -> String { try online(); return me }

    func createFolder(name: String, groupId: String) throws -> String {
        try online()
        let id = drive.nextId("folder-")
        drive.lock.withLock { drive.folders[id] = .init(owner: me, groupId: groupId, access: [me: "owner"]) }
        guard drive.usesSlots else { return id }
        let slots = (0..<DriveSlotPlace.slotCount).map { index -> String in
            let slot = drive.nextId("slot-")
            let version = (id: drive.nextId("v-"), writer: me, data: Data())
            drive.lock.withLock { drive.slots[slot] = .init(folder: id, person: index == 0 ? me : nil, versions: [version]) }
            return slot
        }
        return DriveSlotPlace(folder: id, slots: slots).text
    }

    func folderOwner(_ place: String) throws -> String? {
        try online()
        let folderId = DriveSlotPlace.folderId(place)
        if let slots = DriveSlotPlace(text: place)?.slots, drive.role(me, folderId) != nil,
           !(drive.notPicked[me] ?? []).isDisjoint(with: slots) { throw DriveSlotError.notAllPicked }
        guard drive.role(me, folderId) != nil else { return nil }
        return drive.lock.withLock { drive.folders[folderId]?.owner }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        try online()
        return drive.lock.withLock {
            drive.folders.filter { !$0.value.trashed && $0.value.access[me] != nil }
                .map { DriveGroupFolder(folderId: drive.place($0.key), groupId: $0.value.groupId, ownerId: $0.value.owner) }
        }
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        try online()
        let folderId = DriveSlotPlace.folderId(folderId)
        guard drive.role(me, folderId) == "owner" || drive.role(me, folderId) == "writer",
              let person = drive.lock.withLock({ drive.emails[email] }) else { throw DriveSyncError.http(403, "no") }
        drive.lock.withLock { drive.folders[folderId]?.access[person] = role.rawValue }
        try drive.lock.withLock {
            let own = drive.slots.filter { $0.value.folder == folderId }
            guard !own.isEmpty, !own.contains(where: { $0.value.person == person }) else { return }
            guard let free = own.filter({ $0.value.person == nil }).keys.sorted().first else { throw DriveSlotError.full }
            drive.slots[free]?.person = person
        }
        return person
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        try online()
        let folderId = DriveSlotPlace.folderId(folderId)
        return drive.lock.withLock {
            (drive.folders[folderId]?.access ?? [:]).map { DriveFolderPermission(id: $0.key, role: $0.value) }
        }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        try online()
        let folderId = DriveSlotPlace.folderId(folderId)
        guard drive.role(me, folderId) == "owner" else { throw DriveSyncError.http(403, "owner only") }
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = role.rawValue }
    }

    func removePermission(folderId: String, permissionId: String) throws {
        try online()
        let folderId = DriveSlotPlace.folderId(folderId)
        guard drive.role(me, folderId) == "owner" || permissionId == me else { throw DriveSyncError.http(403, "no") }
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = nil }
    }

    func trashFolder(_ folderId: String) throws {
        try online()
        let folderId = DriveSlotPlace.folderId(folderId)
        guard drive.role(me, folderId) == "owner" else { throw DriveSyncError.http(403, "owner only") }
        drive.lock.withLock { drive.folders[folderId]?.trashed = true }
    }

    private var journals: [String: FakeJournal] = [:]

    func files(in folderId: String) -> DriveAPI {
        guard let place = DriveSlotPlace(text: folderId) else { return FakeFolderView(drive: drive, folder: folderId, me: me) }
        let journal = journals[place.folder] ?? FakeJournal()
        journals[place.folder] = journal
        return SlotDriveFolder(store: FakeSlotFiles(drive: drive, place: place, me: me), me: { [me] in me }, journal: { _ in journal })
    }
}

private final class FakeJournal: DriveSlotJournal {
    var entries: [DriveSlotEntry] = []
    func load() -> [DriveSlotEntry] { entries }
    func save(_ entries: [DriveSlotEntry]) { self.entries = entries }
}

/// A group's slot files as one account sees them.
private final class FakeSlotFiles: DriveSlotStore {
    let drive: FakeSharedDrive
    let place: DriveSlotPlace
    let me: String
    init(drive: FakeSharedDrive, place: DriveSlotPlace, me: String) { self.drive = drive; self.place = place; self.me = me }

    private func reach(_ slot: String) throws -> String {
        if drive.offline { throw DriveSyncError.http(503, "offline") }
        guard let role = drive.role(me, place.folder), drive.notPicked[me]?.contains(slot) != true else {
            throw DriveSyncError.http(404, "not found")
        }
        return role
    }

    func slots() throws -> [DriveSlot] {
        try place.slots.map { id in
            _ = try reach(id)
            let slot = drive.lock.withLock { drive.slots[id]! }
            return DriveSlot(id: id, person: slot.person, revision: slot.versions.last!.id, lastWriter: slot.versions.last!.writer)
        }
    }

    func revisions(slot: String) throws -> [DriveSlotRevision] {
        _ = try reach(slot)
        return drive.lock.withLock { drive.slots[slot]!.versions.map { DriveSlotRevision(id: $0.id, writer: $0.writer) } }
    }

    func read(slot: String, revision: String) throws -> Data {
        _ = try reach(slot)
        return drive.lock.withLock { drive.slots[slot]!.versions.first { $0.id == revision }!.data }
    }

    func write(slot: String, data: Data) throws -> String {
        guard try reach(slot) != "reader" else { throw DriveSyncError.http(403, "read only") }
        let id = drive.nextId("v-")
        drive.lock.withLock { drive.slots[slot]!.versions.append((id: id, writer: me, data: data)) }
        return id
    }
}

/// One folder's files as one account sees them. Google stamps the creator as the owner.
private final class FakeFolderView: DriveAPI {
    let drive: FakeSharedDrive
    let folder: String
    let me: String
    init(drive: FakeSharedDrive, folder: String, me: String) { self.drive = drive; self.folder = folder; self.me = me }

    private func reach() throws -> String {
        if drive.offline { throw DriveSyncError.http(503, "offline") }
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

private final class SpyNotices: GroupNoticeSending {
    var deleted: [String] = []
    var addresses: [(groupId: String, address: GroupNoticeAddress, tokens: [String])] = []
    func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String]) {
        addresses.append((groupId, address, tokens))
    }
    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {}
    func registerOwner(groupId: String, noticeKey: Data) {}
    func deleteOwner(groupId: String) { deleted.append(groupId) }
    func retryPendingDeletes() {}
}

private final class SpyRelay: GroupWakeRelaying {
    var calls: [String] = []
    func createGroup(_ groupId: String, joinHash: String) { calls.append("create \(groupId) \(joinHash)") }
    func joinGroup(_ groupId: String, joinSecret: String) { calls.append("join \(groupId) \(joinSecret)") }
    func leaveGroup(_ groupId: String) { calls.append("leave \(groupId)") }
    func removeMember(_ groupId: String, uid: String) { calls.append("remove \(groupId) \(uid)") }
    func rotateJoinSecret(_ groupId: String, joinHash: String) { calls.append("rotate \(groupId)") }
    func deleteGroup(_ groupId: String) { calls.append("delete \(groupId)") }
    func groupChanged(_ groupId: String) { calls.append("changed \(groupId)") }
    func accountChanged() { calls.append("account") }
    func registerDevice(account: Bool, groups: [RelayGroupProof]) {}
}

/// An iCloud that lists no group zone (a Drive group must survive that).
private final class EmptyICloud: GroupCloudBackend {
    func currentUserRecordName() throws -> String { "_icloud" }
    func createZone(_ zoneID: CKRecordZone.ID) throws {}
    func deleteZone(_ zoneID: CKRecordZone.ID) throws {}
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { nil }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { share }
    func leaveShare(zoneID: CKRecordZone.ID) throws {}
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("not used in tests") }
}

class GroupDriveTests: XCTestCase {
    /// `GroupDriveSlotTests` runs every test here again on slot files.
    var usesSlots: Bool { false }

    fileprivate final class Phone {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let google: FakeDriveUser
        let keys = MemoryGroupKeyStore()
        let relay = SpyRelay()
        let notices = SpyNotices()
        var backups: [String] = []
        /// What the person does when Google's list opens.
        var onPick: () throws -> Void = {}
        var picks = 0
        private var seqStores: [String: MemoryDriveSeqStore] = [:]
        lazy var controller: GroupSyncController = {
            let made = GroupSyncController(
                db: db, backend: nil, backup: { [unowned self] in self.backups.append($0); return true },
                cloudIdentity: { nil }, driveBackend: google, keys: keys, driveIdentity: { [google] in google.me },
                driveConnected: { true }, relay: relay,
                makeCloud: { [unowned self] target in
                    let seq = self.seqStores[target.groupId] ?? MemoryDriveSeqStore()
                    self.seqStores[target.groupId] = seq
                    return DriveGroupCloud(target: target, backend: self.google, keys: self.keys,
                                           device: self.deviceId, seqStore: seq)
                })
            made.onDriveSent = { [relay] in relay.groupChanged($0) }
            made.noticeSender = notices
            return made
        }()
        lazy var service = GroupDriveService(db: db, backend: { [google] in google }, keys: keys, relay: relay,
                                             backup: { _ in true },
                                             runGroup: { [unowned self] in try self.controller.run($0, account: $1) },
                                             notices: notices,
                                             pickFiles: { [unowned self] _ in self.picks += 1; try self.onPick() })

        init(_ drive: FakeSharedDrive, device: String, account: String, google: String) {
            self.account = account
            deviceId = device
            self.google = FakeDriveUser(drive, me: google)
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaDriveGroup-\(device)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: device)
        }

        func sync(_ groupId: String) throws {
            try controller.run(try XCTUnwrap(GroupLocalStore.zone(groupId: groupId, account: account, db: db)), account: account)
        }

        func addTransaction(_ title: String, group: String) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(title: title))
            let uuid = db.queryRows("SELECT uuid FROM Transactions WHERE id = ?;", [id]).first?["uuid"] as! String
            XCTAssertTrue(db.runStatement(
                "UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE uuid = ?;",
                [group, account, account, uuid]))
            return uuid
        }

        func title(_ uuid: String) -> String? {
            db.queryRows("SELECT title FROM Transactions WHERE uuid = ?;", [uuid]).first?["title"] as? String
        }

        func groupRows(_ groupId: String) -> Int {
            db.queryRows("SELECT COUNT(*) AS n FROM Transactions WHERE shared_group_id = ?;", [groupId]).first?["n"] as? Int ?? -1
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    fileprivate var drive: FakeSharedDrive!
    fileprivate var ana: Phone!
    fileprivate var bruno: Phone!
    fileprivate var carla: Phone!

    override func setUp() {
        super.setUp()
        // These tests are about the group services, not the plan: let this device own groups.
        GroupOwnershipGate.ownerForTests = true
        TransactionRepository.invalidateCache()
        drive = FakeSharedDrive()
        drive.usesSlots = usesSlots
        drive.emails = ["ana@gmail.com": "g-ana", "bruno@gmail.com": "g-bruno", "carla@gmail.com": "g-carla"]
        ana = Phone(drive, device: "0000000a", account: "uid-ana-\(UUID().uuidString)", google: "g-ana")
        bruno = Phone(drive, device: "0000000b", account: "uid-bruno-\(UUID().uuidString)", google: "g-bruno")
        carla = Phone(drive, device: "0000000c", account: "uid-carla-\(UUID().uuidString)", google: "g-carla")
    }

    override func tearDown() {
        GroupOwnershipGate.ownerForTests = nil
        TransactionRepository.invalidateCache()
        for phone in [ana, bruno, carla] { phone?.remove() }
        ana = nil; bruno = nil; carla = nil; drive = nil
        super.tearDown()
    }

    /// Ana makes "Casa" on Drive with one transaction; Bruno (and Carla) join by invite.
    fileprivate func casaWithMembers(_ members: [Phone]) throws -> (FamilyGroup, String) {
        let group = try ana.service.createGroup(name: "Casa", currency: "BRL", account: ana.account, ownerName: "Ana")
        let groceries = try ana.addTransaction("Groceries", group: group.id)
        try ana.sync(group.id)
        for (phone, email) in members.map({ ($0, "\($0.google.me.dropFirst(2))@gmail.com") }) {
            let invite = try ana.service.invite(groupId: group.id, email: email, account: ana.account)
            let link = try XCTUnwrap(DriveGroupInvite(url: invite.url))
            try phone.service.join(link, account: phone.account, memberName: String(email.prefix { $0 != "@" }))
        }
        try ana.sync(group.id)
        return (group, groceries)
    }

    // MARK: - Target and link

    func testDriveTargetKeepsFolderAndOwnerAndRoundTripsThroughTheRegistry() {
        let mine = GroupZoneTarget.drive(groupId: "g1", folderId: "f1", ownerCloudId: nil)
        XCTAssertTrue(mine.isDrive)
        XCTAssertTrue(mine.ownedHere)
        XCTAssertEqual(mine.place, .drive)
        XCTAssertEqual(mine.driveFolderId, "f1")
        let theirs = GroupZoneTarget.drive(groupId: "g1", folderId: "f1", ownerCloudId: "g-ana")
        XCTAssertFalse(theirs.ownedHere)
        XCTAssertEqual(theirs.cloudOwner, "g-ana")

        GroupLocalStore.registerZone(theirs, account: bruno.account, db: bruno.db)
        XCTAssertEqual(GroupLocalStore.zone(groupId: "g1", account: bruno.account, db: bruno.db), theirs)

        let iCloud = GroupZoneTarget(groupId: "g2", zoneOwner: "_owner")
        XCTAssertFalse(iCloud.isDrive)
        XCTAssertEqual(iCloud.cloudOwner, "_owner")
        XCTAssertEqual(iCloud.place, .icloud)
    }

    func testInviteLinkRoundTripsAndRefusesOtherLinks() throws {
        let invite = DriveGroupInvite(groupId: "g1", folderId: "f1", ownerCloudId: "g-ana", epoch: 2,
                                      key: Data(repeating: 7, count: 32), groupName: "Casa ☀️", ownerName: "Ana")
        XCTAssertEqual(invite.url.host, "nituva.com")
        XCTAssertNil(invite.url.query, "the key is only after #, never sent to a server")
        XCTAssertEqual(DriveGroupInvite(url: invite.url), invite)
        XCTAssertEqual(DriveGroupInvite(url: URL(string: "nituva://join#\(invite.fragment)")!), invite)
        XCTAssertNil(DriveGroupInvite(url: URL(string: "https://evil.example/join#\(invite.fragment)")!))
        XCTAssertNil(DriveGroupInvite(url: URL(string: "https://nituva.com/join#d1.bm9wZQ")!))
    }

    // MARK: - Crypto

    func testJoinSecretMatchesTheRelay() {
        // functions/test/relay.test.js has the same key and value.
        let secret = GroupDriveCrypto.joinSecret(groupKey: Data(repeating: 7, count: 32))
        XCTAssertEqual(secret, "5a99f17641e4c696d6f1ea626afefddf93ec352ffb2fd574f741980ae939f634")
        XCTAssertEqual(GroupDriveCrypto.joinHash(secret: secret).count, 64)
    }

    func testSealedFileOpensOnlyWithItsKeyAndItsGroup() throws {
        let key = GroupDriveCrypto.newKey()
        let sealed = try GroupDriveCrypto.seal(Data("hello".utf8), key: key, epoch: 3, groupId: "g1")
        XCTAssertEqual(GroupDriveCrypto.epoch(of: sealed), 3)
        XCTAssertEqual(try GroupDriveCrypto.open(sealed, keys: [3: key], groupId: "g1"), Data("hello".utf8))
        XCTAssertThrowsError(try GroupDriveCrypto.open(sealed, keys: [3: key], groupId: "g2"), "moved into another group")
        XCTAssertThrowsError(try GroupDriveCrypto.open(sealed, keys: [2: key], groupId: "g1"))
        XCTAssertThrowsError(try GroupDriveCrypto.open(sealed, keys: [3: GroupDriveCrypto.newKey()], groupId: "g1"))
    }

    func testKeyFilesGiveOldMembersTheNextKeyAndNewMembersTheOldKeys() throws {
        var owner = GroupKeyChain(key: GroupDriveCrypto.newKey())
        owner.add(GroupDriveCrypto.newKey(), epoch: 1)
        let file1 = try JSONDecoder().decode(GroupDriveCrypto.KeyFileBody.self,
                                             from: GroupDriveCrypto.keyFile(chain: owner, epoch: 1, groupId: "g1"))
        owner.add(GroupDriveCrypto.newKey(), epoch: 2)
        let file2 = try JSONDecoder().decode(GroupDriveCrypto.KeyFileBody.self,
                                             from: GroupDriveCrypto.keyFile(chain: owner, epoch: 2, groupId: "g1"))

        var oldMember = GroupKeyChain(key: try XCTUnwrap(owner.keys[0]))
        XCTAssertTrue(GroupDriveCrypto.absorb([file2, file1], into: &oldMember, groupId: "g1"))
        XCTAssertEqual(oldMember, owner)

        var lateJoiner = GroupKeyChain(key: try XCTUnwrap(owner.keys[2]), epoch: 2)
        GroupDriveCrypto.absorb([file1, file2], into: &lateJoiner, groupId: "g1")
        XCTAssertEqual(lateJoiner.keys, owner.keys)

        var stranger = GroupKeyChain(key: GroupDriveCrypto.newKey())
        XCTAssertFalse(GroupDriveCrypto.absorb([file1, file2], into: &stranger, groupId: "g1"))
    }

    // MARK: - Create, join, sync

    func testCreateJoinAndSyncBothWaysWithSealedFiles() throws {
        let (group, groceries) = try casaWithMembers([bruno])

        XCTAssertEqual(bruno.title(groceries), "Groceries")
        let seen = try XCTUnwrap(GroupSpaceStore.load(groupId: group.id, db: bruno.db))
        XCTAssertEqual(seen.ownerUid, ana.account)
        XCTAssertEqual(seen.activeMember(bruno.account)?.cloudId, "g-bruno")
        XCTAssertTrue(bruno.controller.isHydrated(groupId: group.id, account: bruno.account))
        // Ana accepted Bruno's member row (Google's owner stamp = his cloud id).
        XCTAssertEqual(GroupSpaceStore.load(groupId: group.id, db: ana.db)?.activeMember(bruno.account)?.deviceIds, ["0000000b"])

        let rent = try bruno.addTransaction("Rent", group: group.id)
        try bruno.sync(group.id)
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(rent), "Rent")

        // Nothing readable in the folder.
        for stored in drive.files.values where stored.file.appProperties?["kind"] == "changes" {
            XCTAssertNotNil(GroupDriveCrypto.epoch(of: stored.data))
            XCTAssertNil(String(data: stored.data, encoding: .utf8)?.range(of: "Groceries"))
            XCTAssertNil(String(data: stored.data, encoding: .utf8)?.range(of: "Rent"))
        }
        // Relay: made by Ana, joined by Bruno with the key's proof, woken after sends.
        let key = try XCTUnwrap(ana.keys.load(groupId: group.id)?.currentKey)
        let secret = GroupDriveCrypto.joinSecret(groupKey: key)
        XCTAssertTrue(ana.relay.calls.contains("create \(group.id) \(GroupDriveCrypto.joinHash(secret: secret))"))
        XCTAssertTrue(bruno.relay.calls.contains("join \(group.id) \(secret)"))
        XCTAssertTrue(bruno.relay.calls.contains("changed \(group.id)"))
    }

    func testJoinNeedsFolderAccessAndTheRealOwner() throws {
        let group = try ana.service.createGroup(name: "Casa", currency: "BRL", account: ana.account, ownerName: "Ana")
        let link = try ana.service.inviteLink(groupId: group.id, account: ana.account)
        XCTAssertThrowsError(try bruno.service.join(link, account: bruno.account, memberName: "Bruno")) {
            XCTAssertEqual($0 as? DriveGroupError, .folderNotReachable)
        }
        _ = try ana.service.invite(groupId: group.id, email: "bruno@gmail.com", account: ana.account)
        let forged = DriveGroupInvite(groupId: link.groupId, folderId: link.folderId, ownerCloudId: "g-mallory",
                                      epoch: link.epoch, key: link.key, groupName: "Casa", ownerName: "Ana")
        XCTAssertThrowsError(try bruno.service.join(forged, account: bruno.account, memberName: "Bruno")) {
            XCTAssertEqual($0 as? DriveGroupError, .wrongOwner)
        }
        XCTAssertNil(GroupLocalStore.zone(groupId: group.id, account: bruno.account, db: bruno.db))
    }

    func testRefusedEditIsDroppedAndTheOwnerPutsItBack() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        // Bruno (Member default: edit own only) edits Ana's row.
        XCTAssertTrue(bruno.db.runStatement("UPDATE Transactions SET title = 'Hacked' WHERE uuid = ?;", [groceries]))
        try bruno.sync(group.id)
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(groceries), "Groceries")
        try bruno.sync(group.id)
        XCTAssertEqual(bruno.title(groceries), "Groceries", "every phone ends with the allowed value")
    }

    func testGroupRowsNotSavedByTheFolderOwnerAreRefused() throws {
        let group = try ana.service.createGroup(name: "Casa", currency: "BRL", account: ana.account, ownerName: "Ana")
        let folder = try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId)
        _ = try ana.service.invite(groupId: group.id, email: "bruno@gmail.com", account: ana.account)
        _ = try ana.service.invite(groupId: group.id, email: "carla@gmail.com", account: ana.account)
        // Bruno (writer) writes a fake history before anyone else read the folder: a "groups" row
        // that names him the owner, sealed with the right key.
        var fakeOwner = FamilyGroup(id: group.id, name: "Mine", ownerUid: bruno.account, ownerName: "Bruno")
        fakeOwner.members[0].deviceIds = [bruno.deviceId]
        let fakeDb = bruno.db
        XCTAssertTrue(GroupSpaceStore.save(fakeOwner, db: fakeDb, account: bruno.account))
        let changes = GroupSpaceStore.syncStore(db: fakeDb, account: bruno.account, groupId: group.id, place: .drive).dirtyChanges()
        let key = try XCTUnwrap(ana.keys.load(groupId: group.id))
        let sealed = SealedDriveFolder(inner: bruno.google.files(in: folder), groupId: group.id, keys: { key })
        try DriveSyncCloud(api: sealed, space: DriveGroupCloud.space(groupId: group.id), device: bruno.deviceId,
                           seqStore: MemoryDriveSeqStore()).push(changes, from: bruno.deviceId)

        let link = try ana.service.inviteLink(groupId: group.id, account: ana.account)
        try carla.service.join(link, account: carla.account, memberName: "Carla")
        let seen = try XCTUnwrap(GroupSpaceStore.load(groupId: group.id, db: carla.db))
        XCTAssertEqual(seen.name, "Casa")
        XCTAssertEqual(seen.ownerUid, ana.account)
        XCTAssertNil(seen.activeMember(bruno.account), "Bruno's fake rows came from a phone of no member")
    }

    // MARK: - Permissions, removal, key change

    private func makeViewOnly(_ member: Phone, in groupId: String) throws {
        try GroupCloudKitService(db: ana.db, backend: EmptyICloud(), backup: { _ in true },
                                 runGroup: { [ana] in try ana!.controller.run($0, account: $1) },
                                 drive: { [ana] in ana!.service })
            .updatePermissions(groupId: groupId, memberUid: member.account, permissions: .viewOnly, account: ana.account)
    }

    func testAViewOnlyDriveMemberKeepsAlertsThroughTheOwner() throws {
        ana.controller.pushToken = { "token-of-ana-phone-000000" }
        bruno.controller.pushToken = { "token-of-bruno-phone-0000" }
        let (group, _) = try casaWithMembers([bruno, carla])
        try ana.sync(group.id)
        try carla.sync(group.id)
        try makeViewOnly(carla, in: group.id)

        // Carla is a Google reader now: Google refuses any file she writes.
        carla.controller.pushToken = { "token-of-carla-phone-0000" }
        XCTAssertNoThrow(try carla.sync(group.id), "a reader's phone still syncs")
        XCTAssertEqual(GroupNoticeData.myTokens(groupId: group.id, me: carla.account, db: carla.db), [],
                       "she does not write her own address")
        let sent = try XCTUnwrap(carla.notices.addresses.last, "her address goes to the owner")
        XCTAssertEqual(sent.tokens, ["token-of-ana-phone-000000"])
        XCTAssertEqual([sent.address.u, sent.address.d, sent.address.t], [carla.account, carla.deviceId, "token-of-carla-phone-0000"])
        XCTAssertNotNil(sent.address.s, "signed with her phone's key")

        // The quiet push reaches Ana's phone, which writes it and sends it out.
        let key = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: group.id, db: carla.db))
        let box = try GroupNoticeData.addressBox(groupId: group.id, address: sent.address, noticeKey: key)
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: box, account: ana.account, db: ana.db), .written(groupId: group.id),
                       "her key is in her row: she wrote it while she could write")
        try ana.sync(group.id)
        try bruno.sync(group.id)
        try carla.sync(group.id)
        XCTAssertTrue(GroupNoticeData.otherMembersTokens(groupId: group.id, me: bruno.account, db: bruno.db)
            .contains("token-of-carla-phone-0000"), "Bruno's changes alert Carla's phone")
        XCTAssertEqual(GroupNoticeData.myTokens(groupId: group.id, me: carla.account, db: carla.db),
                       ["token-of-carla-phone-0000"])
        carla.notices.addresses.removeAll()
        try carla.sync(group.id)
        XCTAssertTrue(carla.notices.addresses.isEmpty, "on her row now: not sent again")
    }

    func testAnAddressWrittenBeforeThePhoneKnewItIsViewOnlyIsDroppedNotRefused() throws {
        let (group, _) = try casaWithMembers([bruno, carla])
        try carla.sync(group.id)
        try makeViewOnly(carla, in: group.id)
        // Written as a writer, not sent yet; then Google made her a reader.
        GroupNoticeData.setMyToken("token-of-carla-phone-0000", groupId: group.id, uid: carla.account,
                                   deviceId: carla.deviceId, db: carla.db)
        XCTAssertNoThrow(try carla.sync(group.id), "the address field is not sent, so Google refuses nothing")
        XCTAssertNoThrow(try carla.sync(group.id))
    }

    func testViewOnlyIsReaderAndRemovalTakesAccessAndChangesTheKey() throws {
        let (group, _) = try casaWithMembers([bruno, carla])
        let folder = DriveSlotPlace.folderId(try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId))
        try bruno.sync(group.id)
        try carla.sync(group.id)

        try GroupCloudKitService(db: ana.db, backend: EmptyICloud(), backup: { _ in true },
                                 runGroup: { [ana] in try ana!.controller.run($0, account: $1) },
                                 drive: { [ana] in ana!.service })
            .updatePermissions(groupId: group.id, memberUid: carla.account, permissions: .viewOnly, account: ana.account)
        XCTAssertEqual(drive.role("g-carla", folder), "reader", "View only is enforced by Google too (layer 3)")

        let service = GroupCloudKitService(db: ana.db, backend: EmptyICloud(), backup: { _ in true },
                                           runGroup: { [ana] in try ana!.controller.run($0, account: $1) },
                                           drive: { [ana] in ana!.service })
        let oldNoticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: group.id, db: ana.db))
        try service.removeMember(groupId: group.id, memberUid: bruno.account, account: ana.account)
        let newNoticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: group.id, db: ana.db))
        XCTAssertNotEqual(newNoticeKey, oldNoticeKey, "Bruno's copy of the notice key stops working")
        try carla.sync(group.id)
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: group.id, db: carla.db), newNoticeKey, "the others get the new key")
        XCTAssertNil(drive.role("g-bruno", folder))
        XCTAssertEqual(ana.keys.load(groupId: group.id)?.current, 1, "the key changed after a removal")
        XCTAssertTrue(ana.relay.calls.contains("remove \(group.id) \(bruno.account)"))
        XCTAssertTrue(ana.relay.calls.contains("rotate \(group.id)"))

        let after = try ana.addTransaction("After removal", group: group.id)
        try ana.sync(group.id)
        try carla.sync(group.id)
        XCTAssertEqual(carla.title(after), "After removal", "Carla read the new key from the key file")
        XCTAssertEqual(carla.keys.load(groupId: group.id)?.current, 1)

        // Bruno's phone: Google says the folder is gone for him → the group leaves his phone only.
        XCTAssertGreaterThan(bruno.groupRows(group.id), 0)
        try bruno.sync(group.id)
        XCTAssertEqual(bruno.groupRows(group.id), 0)
        XCTAssertNil(GroupLocalStore.zone(groupId: group.id, account: bruno.account, db: bruno.db))
        XCTAssertFalse(bruno.backups.isEmpty, "a backup first")
        XCTAssertNil(bruno.title(after))
        XCTAssertGreaterThan(ana.groupRows(group.id), 0, "nothing deleted for the others")
    }

    func testALateJoinerReadsOlderFilesWithTheNewestKey() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        try GroupCloudKitService(db: ana.db, backend: EmptyICloud(), backup: { _ in true },
                                 runGroup: { [ana] in try ana!.controller.run($0, account: $1) },
                                 drive: { [ana] in ana!.service })
            .removeMember(groupId: group.id, memberUid: bruno.account, account: ana.account)
        let invite = try ana.service.invite(groupId: group.id, email: "carla@gmail.com", account: ana.account)
        XCTAssertEqual(invite.epoch, 1)
        try carla.service.join(invite, account: carla.account, memberName: "Carla")
        XCTAssertEqual(carla.title(groceries), "Groceries", "an epoch-0 file, opened with the history")
    }

    // MARK: - Safety

    func testANetworkErrorNeverRemovesTheGroup() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        drive.offline = true
        XCTAssertThrowsError(try bruno.sync(group.id))
        drive.offline = false
        XCTAssertEqual(bruno.title(groceries), "Groceries")
        XCTAssertNotNil(GroupLocalStore.zone(groupId: group.id, account: bruno.account, db: bruno.db))
    }

    func testADriveGroupSurvivesAnICloudListThatDoesNotShowIt() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        let withICloud = GroupSyncController(db: bruno.db, backend: EmptyICloud(), backup: { _ in true },
                                             cloudIdentity: { "_icloud" }, driveBackend: bruno.google, keys: bruno.keys,
                                             driveIdentity: { "g-bruno" }, driveConnected: { true },
                                             makeCloud: { [bruno] target in
            DriveGroupCloud(target: target, backend: bruno!.google, keys: bruno!.keys, device: bruno!.deviceId,
                            seqStore: MemoryDriveSeqStore())
        })
        withICloud.runAll(account: bruno.account, refreshList: true)
        XCTAssertEqual(bruno.title(groceries), "Groceries")
        XCTAssertNotNil(GroupLocalStore.zone(groupId: group.id, account: bruno.account, db: bruno.db))
    }

    func testLeaveGivesUpAccessAndRemovesOnlyThisPhonesCopy() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        let folder = try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId)
        try ana.sync(group.id)
        let oldNoticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: group.id, db: ana.db))
        try bruno.service.leave(groupId: group.id, account: bruno.account)
        XCTAssertNil(drive.role("g-bruno", folder))
        XCTAssertEqual(bruno.groupRows(group.id), 0)
        XCTAssertNil(bruno.keys.load(groupId: group.id))
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(groceries), "Groceries")
        XCTAssertEqual(GroupSpaceStore.load(groupId: group.id, db: ana.db)?.members.first { $0.uid == bruno.account }?.isRemoved, true)
        XCTAssertNotEqual(GroupNoticeData.noticeKey(groupId: group.id, db: ana.db), oldNoticeKey,
                          "the owner's phone makes a new notice key after Bruno left")
    }

    func testDeleteTrashesTheFolderAndMembersRemoveTheirCopy() throws {
        let (group, _) = try casaWithMembers([bruno])
        let folder = DriveSlotPlace.folderId(try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId))
        XCTAssertThrowsError(try bruno.service.deleteGroup(groupId: group.id, account: bruno.account), "owner only")
        try ana.service.deleteGroup(groupId: group.id, account: ana.account)
        XCTAssertEqual(drive.folders[folder]?.trashed, true)
        XCTAssertEqual(ana.groupRows(group.id), 0)
        try bruno.sync(group.id)
        XCTAssertEqual(bruno.groupRows(group.id), 0)
        XCTAssertTrue(ana.relay.calls.contains("delete \(group.id)"))
        XCTAssertEqual(ana.notices.deleted, [group.id], "the notice relay entry goes too")
        XCTAssertEqual(bruno.notices.deleted, [], "only the owner's phone")
    }

    func testASecondPhoneOfTheOwnerFindsTheGroupWithTheSyncedKey() throws {
        let (group, groceries) = try casaWithMembers([])
        // Ana's iPad: same Google account, the key came by iCloud Keychain.
        let pad = Phone(drive, device: "0000000d", account: ana.account, google: "g-ana")
        defer { pad.remove() }
        pad.keys.save(try XCTUnwrap(ana.keys.load(groupId: group.id)), groupId: group.id)
        pad.controller.runAll(account: ana.account, refreshList: true)
        XCTAssertEqual(pad.title(groceries), "Groceries")
        XCTAssertTrue(try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: pad.db)).ownedHere)
    }
}

/// Every Drive group test again, with a group made of slot files.
final class GroupDriveSlotTests: GroupDriveTests {
    override var usesSlots: Bool { true }

    func testTheGroupMakesNoFileAfterItsCreationAndNothingIsReadable() throws {
        let (group, _) = try casaWithMembers([bruno])
        _ = try bruno.addTransaction("Rent", group: group.id)
        try bruno.sync(group.id)
        XCTAssertEqual(drive.files.count, 0)
        XCTAssertEqual(drive.slots.count, DriveSlotPlace.slotCount)
        for version in drive.slots.values.flatMap(\.versions) {
            let text = String(decoding: version.data, as: UTF8.self)
            XCTAssertFalse(text.contains("Rent") || text.contains("Groceries"))
        }
    }

    /// Google answers "not found" for a file that was not picked, the same as for a deleted group.
    func testAMemberWhoPickedOnlySomeFilesIsToldAndNeverLosesTheGroup() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        let one = try XCTUnwrap(drive.slots.keys.sorted().last)
        drive.notPicked["g-bruno"] = [one]
        XCTAssertThrowsError(try bruno.sync(group.id)) { XCTAssertEqual($0 as? DriveSlotError, .notAllPicked) }
        XCTAssertEqual(bruno.title(groceries), "Groceries", "the group stays on the phone")
        drive.notPicked = [:]
        XCTAssertNoThrow(try bruno.sync(group.id))

        let link = try ana.service.invite(groupId: group.id, email: "carla@gmail.com", account: ana.account)
        drive.notPicked["g-carla"] = [one]
        XCTAssertThrowsError(try carla.service.join(link, account: carla.account, memberName: "Carla", mayAsk: false)) {
            XCTAssertEqual($0 as? DriveSlotError, .notAllPicked)
        }
        XCTAssertNil(GroupLocalStore.zone(groupId: group.id, account: carla.account, db: carla.db))
        carla.onPick = { throw DriveFilePickError.cancelled }
        XCTAssertThrowsError(try carla.service.join(link, account: carla.account, memberName: "Carla")) {
            XCTAssertEqual($0 as? DriveFilePickError, .cancelled)
        }
        XCTAssertNil(GroupLocalStore.zone(groupId: group.id, account: carla.account, db: carla.db), "stopped: nothing changed")
        // The next try: the person picks, and the join goes on by itself.
        carla.onPick = { [drive] in drive!.notPicked["g-carla"] = [] }
        XCTAssertNoThrow(try carla.service.join(link, account: carla.account, memberName: "Carla"))
        XCTAssertEqual(carla.title(groceries), "Groceries")
        XCTAssertEqual(carla.picks, 2)
    }

    func testTheMemberChoosesTheFilesAgainFromTheGroupScreen() throws {
        let (group, groceries) = try casaWithMembers([bruno])
        let one = try XCTUnwrap(drive.slots.keys.sorted().last)
        drive.notPicked["g-bruno"] = [one]
        XCTAssertThrowsError(try bruno.sync(group.id))
        bruno.onPick = { [drive] in drive!.notPicked = [:] }
        XCTAssertNoThrow(try bruno.service.chooseFiles(groupId: group.id, account: bruno.account))
        XCTAssertEqual(bruno.title(groceries), "Groceries")
    }

    func testASeventhPersonIsRefusedAndAReturningPersonKeepsTheirFile() throws {
        let (group, _) = try casaWithMembers([])
        for number in 1...6 { drive.emails["p\(number)@gmail.com"] = "g-p\(number)" }
        for number in 1...5 {
            XCTAssertNoThrow(try ana.service.invite(groupId: group.id, email: "p\(number)@gmail.com", account: ana.account))
        }
        XCTAssertNoThrow(try ana.service.invite(groupId: group.id, email: "p2@gmail.com", account: ana.account))
        XCTAssertThrowsError(try ana.service.invite(groupId: group.id, email: "p6@gmail.com", account: ana.account)) {
            XCTAssertEqual($0 as? DriveSlotError, .full)
        }
    }

    func testAMembersFileOverwrittenBySomeoneElseComesBackWithTheNextSync() throws {
        let (group, _) = try casaWithMembers([bruno, carla])
        let rent = try bruno.addTransaction("Rent", group: group.id)
        try bruno.sync(group.id)
        let slot = try XCTUnwrap(drive.slots.first { $0.value.person == "g-bruno" }?.key)
        drive.slots[slot]!.versions.append((id: "evil", writer: "g-carla", data: Data()))
        try ana.sync(group.id)
        XCTAssertNil(ana.title(rent), "Carla's version of Bruno's file is not read")
        try bruno.sync(group.id)
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(rent), "Rent")
    }
}
