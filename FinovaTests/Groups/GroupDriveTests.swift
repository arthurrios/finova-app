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
    /// Every call fails like a dropped connection.
    var offline = false
    /// Real Google with drive.file: a folder someone else shared stays hidden (404) from this app
    /// until the person picks it once in the Google Picker.
    var needsPick = false
    /// "permission id|folder id" pairs picked in the Picker.
    var picked: Set<String> = []
    private var counter = 0
    let lock = NSRecursiveLock()

    func nextId(_ prefix: String) -> String {
        lock.withLock { counter += 1; return "\(prefix)\(counter)" }
    }

    func role(_ user: String, _ folder: String) -> String? {
        lock.withLock {
            guard let found = folders[folder], !found.trashed else { return nil }
            if needsPick, found.owner != user, !picked.contains("\(user)|\(folder)") { return nil }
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
        return id
    }

    func folderOwner(_ folderId: String) throws -> String? {
        try online()
        guard drive.role(me, folderId) != nil else { return nil }
        return drive.lock.withLock { drive.folders[folderId]?.owner }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        try online()
        return drive.lock.withLock {
            drive.folders.filter { !$0.value.trashed && $0.value.access[me] != nil }
                .map { DriveGroupFolder(folderId: $0.key, groupId: $0.value.groupId, ownerId: $0.value.owner) }
        }
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        try online()
        guard drive.role(me, folderId) == "owner" || drive.role(me, folderId) == "writer",
              let person = drive.lock.withLock({ drive.emails[email] }) else { throw DriveSyncError.http(403, "no") }
        drive.lock.withLock { drive.folders[folderId]?.access[person] = role.rawValue }
        return person
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        try online()
        return drive.lock.withLock {
            (drive.folders[folderId]?.access ?? [:]).map { DriveFolderPermission(id: $0.key, role: $0.value) }
        }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        try online()
        guard drive.role(me, folderId) == "owner" else { throw DriveSyncError.http(403, "owner only") }
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = role.rawValue }
    }

    func removePermission(folderId: String, permissionId: String) throws {
        try online()
        guard drive.role(me, folderId) == "owner" || permissionId == me else { throw DriveSyncError.http(403, "no") }
        drive.lock.withLock { drive.folders[folderId]?.access[permissionId] = nil }
    }

    func trashFolder(_ folderId: String) throws {
        try online()
        guard drive.role(me, folderId) == "owner" else { throw DriveSyncError.http(403, "owner only") }
        drive.lock.withLock { drive.folders[folderId]?.trashed = true }
    }

    func files(in folderId: String) -> DriveAPI { FakeFolderView(drive: drive, folder: folderId, me: me) }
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

final class GroupDriveTests: XCTestCase {
    private final class Phone {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let google: FakeDriveUser
        let keys = MemoryGroupKeyStore()
        let relay = SpyRelay()
        var backups: [String] = []
        /// The Google Picker stand-in. Default: closes with "done" but grants nothing.
        var picker: (String) -> Result<Void, DriveFolderPickError> = { _ in .success(()) }
        var pickCalls: [String] = []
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
            return made
        }()
        lazy var service = GroupDriveService(db: db, backend: { [google] in google }, keys: keys, relay: relay,
                                             backup: { _ in true },
                                             runGroup: { [unowned self] in try self.controller.run($0, account: $1) },
                                             pickFolder: { [unowned self] in self.pickCalls.append($0); return self.picker($0) })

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

    private var drive: FakeSharedDrive!
    private var ana: Phone!
    private var bruno: Phone!
    private var carla: Phone!

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        drive = FakeSharedDrive()
        drive.emails = ["ana@gmail.com": "g-ana", "bruno@gmail.com": "g-bruno", "carla@gmail.com": "g-carla"]
        ana = Phone(drive, device: "0000000a", account: "uid-ana-\(UUID().uuidString)", google: "g-ana")
        bruno = Phone(drive, device: "0000000b", account: "uid-bruno-\(UUID().uuidString)", google: "g-bruno")
        carla = Phone(drive, device: "0000000c", account: "uid-carla-\(UUID().uuidString)", google: "g-carla")
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        for phone in [ana, bruno, carla] { phone?.remove() }
        ana = nil; bruno = nil; carla = nil; drive = nil
        super.tearDown()
    }

    /// Ana makes "Casa" on Drive with one transaction; Bruno (and Carla) join by invite.
    private func casaWithMembers(_ members: [Phone]) throws -> (FamilyGroup, String) {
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

    // MARK: - Google Picker on join

    func testJoinShowsThePickerOnceWhenGoogleHidesTheSharedFolder() throws {
        drive.needsPick = true
        let group = try ana.service.createGroup(name: "Casa", currency: "BRL", account: ana.account, ownerName: "Ana")
        let groceries = try ana.addTransaction("Groceries", group: group.id)
        try ana.sync(group.id)
        let invite = try ana.service.invite(groupId: group.id, email: "bruno@gmail.com", account: ana.account)
        let folder = invite.folderId
        bruno.picker = { [drive, bruno] id in
            drive!.picked.insert("\(bruno!.google.me)|\(id)")
            return .success(())
        }

        try bruno.service.join(invite, account: bruno.account, memberName: "Bruno")

        XCTAssertEqual(bruno.pickCalls, [folder], "one Picker, for the group's folder")
        XCTAssertEqual(bruno.title(groceries), "Groceries")
        let rent = try bruno.addTransaction("Rent", group: group.id)
        try bruno.sync(group.id)
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(rent), "Rent")
        XCTAssertEqual(bruno.pickCalls.count, 1, "later syncs need no Picker")
        XCTAssertTrue(ana.pickCalls.isEmpty, "the owner never picks her own folder")
    }

    func testNoPickerWhenTheFolderIsAlreadyReachable() throws {
        _ = try casaWithMembers([bruno])
        XCTAssertTrue(bruno.pickCalls.isEmpty)
    }

    func testClosingThePickerStopsTheJoinAndChangesNothing() throws {
        drive.needsPick = true
        let group = try ana.service.createGroup(name: "Casa", currency: "BRL", account: ana.account, ownerName: "Ana")
        let invite = try ana.service.invite(groupId: group.id, email: "bruno@gmail.com", account: ana.account)

        for outcome in [DriveFolderPickError.cancelled, .wrongPick] {
            bruno.picker = { _ in .failure(outcome) }
            XCTAssertThrowsError(try bruno.service.join(invite, account: bruno.account, memberName: "Bruno")) {
                XCTAssertEqual($0 as? DriveGroupError, .folderNotPicked)
            }
        }
        bruno.picker = { _ in .failure(.failed("invalid_client")) }
        XCTAssertThrowsError(try bruno.service.join(invite, account: bruno.account, memberName: "Bruno")) {
            XCTAssertEqual($0 as? DriveFolderPickError, .failed("invalid_client"))
        }
        XCTAssertNil(GroupLocalStore.zone(groupId: group.id, account: bruno.account, db: bruno.db))
        XCTAssertNil(bruno.keys.load(groupId: group.id), "no key kept for a join that did not happen")
        XCTAssertFalse(bruno.relay.calls.contains { $0.hasPrefix("join") })
        XCTAssertEqual(bruno.groupRows(group.id), 0)
    }

    func testPickerRequestAsksForOneFolderWithPKCE() throws {
        let request = DrivePickerRequest(clientId: "123-abc.apps.googleusercontent.com", folderId: "folder-9",
                                         loginHint: "bruno@gmail.com", state: "s1",
                                         verifier: "nituva-test-verifier-0123456789-abcdefghijklmnopq")
        XCTAssertEqual(request.scheme, "com.googleusercontent.apps.123-abc")
        XCTAssertEqual(request.redirectURI, "com.googleusercontent.apps.123-abc:/oauth2redirect")
        // openssl dgst -sha256 -binary | base64url of the verifier above.
        XCTAssertEqual(DrivePickerRequest.challenge(for: request.verifier), "7EIgnMm4gld-6FyyA8aLJDqKSIGkh7iw_49Xyk7AW1A")

        let url = request.url
        XCTAssertEqual(url.host, "accounts.google.com")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["trigger_onepick"], "true")
        XCTAssertEqual(items["allow_folder_selection"], "true")
        XCTAssertEqual(items["file_ids"], "folder-9")
        XCTAssertEqual(items["mimetypes"], "application/vnd.google-apps.folder")
        XCTAssertEqual(items["scope"], "https://www.googleapis.com/auth/drive.file", "drive.file only: Google refuses other scopes here")
        XCTAssertEqual(items["prompt"], "consent")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], "7EIgnMm4gld-6FyyA8aLJDqKSIGkh7iw_49Xyk7AW1A")
        XCTAssertEqual(items["state"], "s1")
        XCTAssertEqual(items["login_hint"], "bruno@gmail.com")
        XCTAssertNil(items["code_verifier"], "the verifier never goes in the URL")

        let body = String(decoding: request.tokenBody(code: "c+1/2"), as: UTF8.self)
        XCTAssertTrue(body.contains("code=c%2B1/2") || body.contains("code=c%2B1%2F2"))
        XCTAssertTrue(body.contains("code_verifier=nituva-test-verifier-0123456789-abcdefghijklmnopq"))
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
    }

    func testPickerReplyIsCheckedBeforeUse() {
        let request = DrivePickerRequest(clientId: "123-abc.apps.googleusercontent.com", folderId: "folder-9",
                                         loginHint: nil, state: "s1", verifier: "v")
        let base = "com.googleusercontent.apps.123-abc:/oauth2redirect?"
        func reply(_ query: String) -> Result<String, DriveFolderPickError> { request.code(from: URL(string: base + query)!) }

        XCTAssertEqual(reply("state=s1&code=abc&picked_file_ids=folder-9"), .success("abc"))
        XCTAssertEqual(reply("state=s1&code=abc&picked_file_ids=other,folder-9"), .success("abc"))
        XCTAssertEqual(reply("state=s1&code=abc"), .success("abc"), "no id list: the join reads the folder to check")
        XCTAssertEqual(reply("state=s1&code=abc&picked_file_ids=other"), .failure(.wrongPick))
        XCTAssertEqual(reply("state=evil&code=abc&picked_file_ids=folder-9"), .failure(.stateMismatch))
        XCTAssertEqual(reply("code=abc&picked_file_ids=folder-9"), .failure(.stateMismatch))
        XCTAssertEqual(reply("state=s1&error=access_denied"), .failure(.cancelled))
        XCTAssertEqual(reply("state=s1&error=invalid_request"), .failure(.failed("invalid_request")))
        XCTAssertEqual(reply("state=s1"), .failure(.failed("no code")))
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

    func testViewOnlyIsReaderAndRemovalTakesAccessAndChangesTheKey() throws {
        let (group, _) = try casaWithMembers([bruno, carla])
        let folder = try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId)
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
        try service.removeMember(groupId: group.id, memberUid: bruno.account, account: ana.account)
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
        try bruno.service.leave(groupId: group.id, account: bruno.account)
        XCTAssertNil(drive.role("g-bruno", folder))
        XCTAssertEqual(bruno.groupRows(group.id), 0)
        XCTAssertNil(bruno.keys.load(groupId: group.id))
        try ana.sync(group.id)
        XCTAssertEqual(ana.title(groceries), "Groceries")
        XCTAssertEqual(GroupSpaceStore.load(groupId: group.id, db: ana.db)?.members.first { $0.uid == bruno.account }?.isRemoved, true)
    }

    func testDeleteTrashesTheFolderAndMembersRemoveTheirCopy() throws {
        let (group, _) = try casaWithMembers([bruno])
        let folder = try XCTUnwrap(GroupLocalStore.zone(groupId: group.id, account: ana.account, db: ana.db)?.driveFolderId)
        XCTAssertThrowsError(try bruno.service.deleteGroup(groupId: group.id, account: bruno.account), "owner only")
        try ana.service.deleteGroup(groupId: group.id, account: ana.account)
        XCTAssertEqual(drive.folders[folder]?.trashed, true)
        XCTAssertEqual(ana.groupRows(group.id), 0)
        try bruno.sync(group.id)
        XCTAssertEqual(bruno.groupRows(group.id), 0)
        XCTAssertTrue(ana.relay.calls.contains("delete \(group.id)"))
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
