//
//  GroupCloudSyncTests.swift
//  FinovaTests
//
//  Family groups steps 3 and 4: groups sync as their own spaces through a guarded cloud
//  (`GroupGuardedCloud`), run by `GroupSyncController`, joined and left through
//  `GroupCloudKitService`. CloudKit can not run in tests: the zone is a fake that stamps every
//  save with the saver's iCloud user (as CloudKit's `lastModifiedUserRecordID` does).
//

import CloudKit
import CryptoKit
import XCTest
@testable import Finova

/// One group zone in "iCloud": rows plus who saved each record last.
private final class StampedZone {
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

    func row(_ key: SyncRowKey) -> SyncRowState? { inner.rows[key]?.row }
}

/// The zone as one iCloud user reaches it.
private final class StampedZoneView: GroupZoneCloud {
    let zone: StampedZone
    let saver: String
    init(_ zone: StampedZone, saver: String) { self.zone = zone; self.saver = saver }
    func accountMarker() throws -> String? { try zone.inner.accountMarker() }
    func claim(account: String) throws { try zone.inner.claim(account: account) }
    func push(_ changes: [SyncChange], from device: String) throws { try zone.push(changes, saver: saver, device: device) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try zone.pull(after: token, limit: limit) }
    var zoneWasDeleted: Bool { zone.deleted }
    func clearFlags() { zone.deleted = false }
    func beginRun() {}
}

private final class FakeGroupBackend: GroupCloudBackend {
    var userRecordName: String
    var shared: [CKRecordZone.ID] = []
    var owned: [CKRecordZone.ID] = []
    var created: [CKRecordZone.ID] = []
    var deletedZones: [CKRecordZone.ID] = []
    var left: [CKRecordZone.ID] = []
    var savedShares = 0
    /// The owner's groups have a CKShare (with no other participants).
    var hasShares = false
    /// No network: every call fails.
    var offline = false
    init(_ name: String) { userRecordName = name }
    func currentUserRecordName() throws -> String {
        if offline { throw URLError(.notConnectedToInternet) }
        return userRecordName
    }
    func createZone(_ zoneID: CKRecordZone.ID) throws { created.append(zoneID) }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws {
        if offline { throw URLError(.notConnectedToInternet) }
        deletedZones.append(zoneID)
    }
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? {
        hasShares ? CKShare(recordZoneID: zoneID) : nil
    }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { savedShares += 1; return share }
    func leaveShare(zoneID: CKRecordZone.ID) throws { left.append(zoneID) }
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] { shared }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { owned }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("not used in tests") }
}

private final class SpyPoster: GroupActivityPosting {
    var posted: [GroupActivityNotice] = []
    func post(_ notices: [GroupActivityNotice]) { posted += notices }
}

final class GroupCloudSyncTests: XCTestCase {
    private final class Device {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let cloudId: String
        var zones: [String: StampedZone] = [:]
        var backups: [String] = []
        lazy var controller: GroupSyncController = {
            let controller = GroupSyncController(
                db: db, backend: nil, backup: { [unowned self] in self.backups.append($0); return true },
                cloudIdentity: { [cloudId] in cloudId },
                makeCloud: { [unowned self] target in StampedZoneView(self.zones[target.groupId]!, saver: self.cloudId) })
            controller.pushToken = { [unowned self] in self.pushToken }
            controller.noticeSender = noticeSpy
            return controller
        }()
        /// This phone's push address for group runs (nil: none).
        var pushToken: String?
        let noticeSpy = NoticeSpy()

        init(id: String, account: String, cloudId: String) {
            self.account = account
            deviceId = id
            self.cloudId = cloudId
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaGroupCloud-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
        }

        var personal: DatabaseSyncStore { DatabaseSyncStore(db: db, account: account, backup: { _ in true }) }

        func group(_ id: String) -> DatabaseSyncStore {
            GroupSpaceStore.syncStore(db: db, account: account, groupId: id, backup: { _ in true })
        }

        /// Reaches `zone` for group `id`; `owner` = the zone owner's iCloud user (nil = this login).
        func reach(_ id: String, _ zone: StampedZone, owner: String?) {
            zones[id] = zone
            GroupLocalStore.registerZone(GroupZoneTarget(groupId: id, zoneOwner: owner ?? CKCurrentUserDefaultName),
                                         account: account, db: db)
        }

        @discardableResult
        func sync(_ id: String) throws -> SyncRunReport {
            try controller.run(try XCTUnwrap(GroupLocalStore.zone(groupId: id, account: account, db: db)), account: account)
        }

        func addTransaction(_ title: String, group: String? = nil, maker: String? = nil) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title))
            let uuid = scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
            if let group {
                XCTAssertTrue(db.runStatement(
                    "UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE uuid = ?;",
                    [group, maker ?? account, maker ?? account, uuid]))
            }
            return uuid
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }

        func title(_ uuid: String) -> String? {
            scalar("SELECT title FROM Transactions WHERE uuid = ?;", [uuid]) as? String
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    final class NoticeSpy: GroupNoticeSending {
        struct Sent { let groupId: String; let notices: [GroupActivityNotice]; let rows: Set<SyncRowKey>; let tokens: [String] }
        var sent: [Sent] = []
        var registered: [String] = []
        var registeredKeys: [Data] = []
        var deleted: [String] = []
        var addresses: [(groupId: String, address: GroupNoticeAddress, tokens: [String])] = []
        func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String]) {
            addresses.append((groupId, address, tokens))
        }
        func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {
            sent.append(Sent(groupId: groupId, notices: notices, rows: rows, tokens: tokens))
        }
        func registerOwner(groupId: String, noticeKey: Data) {
            registered.append(groupId)
            registeredKeys.append(noticeKey)
        }
        func deleteOwner(groupId: String) { deleted.append(groupId) }
        func retryPendingDeletes() {}
    }

    private var a: Device!
    private var b: Device!
    private let g1 = "group-one"
    private let g2 = "group-two"

    override func setUp() {
        super.setUp()
        // These tests are about the group services, not the plan: let this device own groups.
        GroupOwnershipGate.ownerForTests = true
        TransactionRepository.invalidateCache()
        a = Device(id: "0000000a", account: "acct-a-\(UUID().uuidString)", cloudId: "_ana")
        b = Device(id: "0000000b", account: "acct-b-\(UUID().uuidString)", cloudId: "_bruno")
    }

    override func tearDown() {
        GroupOwnershipGate.ownerForTests = nil
        TransactionRepository.invalidateCache()
        a.remove()
        b.remove()
        a = nil
        b = nil
        super.tearDown()
    }

    private func key(_ uuid: String) -> SyncRowKey { SyncRowKey(table: "transactions", id: uuid) }

    /// A owns `id` (this device, `_ana`); B is a Member default member when `withB`.
    private func makeGroup(_ id: String, withB: Bool = true) -> FamilyGroup {
        var group = FamilyGroup(id: id, name: "Casa", ownerUid: a.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [a.deviceId]
        group.members[0].cloudId = a.cloudId
        if withB {
            group.members.append(GroupMember(uid: b.account, name: "Bruno",
                                             joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                             deviceIds: [b.deviceId], cloudId: b.cloudId))
        }
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account, zoneOwner: CKCurrentUserDefaultName))
        return group
    }

    // MARK: - Group cloud marker

    /// Groups sync with no personal cloud, the switch off or no Plus: only for a login that holds a
    /// group here, and never while sync is paused.
    func testGroupsRunWithoutPersonalSyncOnlyForALoginThatHoldsAGroup() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("GroupsAlone-\(UUID().uuidString).sqlite")
        let db = DBHelper(path: path, syncDeviceId: "device-alone")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        let groups = GroupSyncController(db: db, backend: nil)
        XCTAssertFalse(groups.holdsGroup(account: "uid-member"))

        GroupLocalStore.registerZone(GroupZoneTarget(groupId: "g1", zoneOwner: "_owner"),
                                     account: "uid-member", db: db)

        XCTAssertTrue(groups.holdsGroup(account: "uid-member"))
        XCTAssertFalse(groups.holdsGroup(account: "uid-other"), "another login on the same phone")
        XCTAssertTrue(GroupSyncController.runsWithoutPersonalSync(holdsGroup: true, syncPaused: false))
        XCTAssertFalse(GroupSyncController.runsWithoutPersonalSync(holdsGroup: true, syncPaused: true))
        XCTAssertFalse(GroupSyncController.runsWithoutPersonalSync(holdsGroup: false, syncPaused: false))
    }

    func testGroupCloudHasNoAccountMarkerAndNeverClaims() throws {
        let zone = StampedZone()
        zone.inner.marker = "somebody-else"
        let guarded = GroupGuardedCloud(inner: StampedZoneView(zone, saver: "_bruno"), groupId: g1, me: b.account,
                                        myCloudId: "_bruno", zoneOwnerCloudId: "_ana", store: b.group(g1),
                                        loadGroup: { nil })
        XCTAssertNil(try guarded.accountMarker())
        try guarded.claim(account: b.account)
        XCTAssertEqual(zone.inner.marker, "somebody-else", "claim is never forwarded")

        // Members are other accounts: a session of B on A's zone is not an account mismatch.
        _ = makeGroup(g1)
        a.reach(g1, zone, owner: nil)
        let report = try a.sync(g1)
        XCTAssertEqual(report.status, .ok)
        XCTAssertGreaterThan(report.pushedChanges, 0)
        b.reach(g1, zone, owner: "_ana")
        XCTAssertEqual(try b.sync(g1).status, .ok)
        XCTAssertEqual(zone.inner.marker, "somebody-else")
    }

    // MARK: - Bootstrap

    func testBootstrapTakesTheOwnersRowsAndRefusesUnknownDevices() throws {
        let zone = StampedZone()
        _ = makeGroup(g1)
        let groceries = try a.addTransaction("Groceries", group: g1)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)

        // A phone of no member writes a row into the zone (it has share access, nothing else).
        let stranger = SyncChange(table: "transactions", id: "stranger-row",
                                  values: ["title": .text("Mine now"), GroupWire.createdBy: .text("x")],
                                  clocks: ["title": HybridLogicalClock(millis: 1_900_000_000_000, counter: 0, device: "0000000c"),
                                           GroupWire.createdBy: HybridLogicalClock(millis: 1_900_000_000_000, counter: 0, device: "0000000c")],
                                  schema: 1)
        try zone.push([stranger], saver: "_x", device: "0000000c")

        b.reach(g1, zone, owner: "_ana")
        XCTAssertNil(GroupSpaceStore.load(groupId: g1, db: b.db), "B knows nothing of the group yet")
        try b.sync(g1)

        let seen = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: b.db))
        XCTAssertEqual(seen.ownerUid, a.account)
        XCTAssertEqual(Set(seen.members.map(\.uid)), [a.account, b.account])
        XCTAssertEqual(b.title(groceries), "Groceries")
        XCTAssertNil(b.title("stranger-row"))
        XCTAssertTrue(b.group(g1).firstPullDone)
        XCTAssertTrue(b.controller.isHydrated(groupId: g1, account: b.account))
    }

    func testBootstrapRefusesAGroupNotSavedByTheZoneOwner() throws {
        let zone = StampedZone()
        _ = makeGroup(g1)
        _ = try a.addTransaction("Groceries", group: g1)
        // The rows reach the zone, but the cloud says someone else saved them.
        let changes = a.group(g1).dirtyChanges()
        try zone.push(changes, saver: "_mallory", device: a.deviceId)

        b.reach(g1, zone, owner: "_ana")
        let report = try b.sync(g1)
        XCTAssertEqual(report.changed, [])
        XCTAssertNil(GroupSpaceStore.load(groupId: g1, db: b.db))
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE shared_group_id = ?;", [g1]) as? Int, 0)
    }

    // MARK: - Refused change and owner restore

    func testRefusedEditIsDroppedAndTheOwnerPutsTheValueBack() throws {
        let zone = StampedZone()
        _ = makeGroup(g1)
        let groceries = try a.addTransaction("Groceries", group: g1)
        a.reach(g1, zone, owner: nil)
        b.reach(g1, zone, owner: "_ana")
        try a.sync(g1)
        try b.sync(g1)

        // B (Member default: edit own only) edits A's row.
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET title = 'Hacked' WHERE uuid = ?;", [groceries]))
        try b.sync(g1)
        XCTAssertEqual(zone.row(key(groceries))?.values["title"], .text("Hacked"), "the zone holds what B sent")

        try a.sync(g1)
        XCTAssertEqual(a.title(groceries), "Groceries", "the refused field is not merged")
        XCTAssertEqual(zone.row(key(groceries))?.values["title"], .text("Groceries"), "the owner sent the value back")
        XCTAssertGreaterThanOrEqual(a.controller.status(groupId: g1)?.refusedFields ?? 0, 1)

        try b.sync(g1)
        XCTAssertEqual(b.title(groceries), "Groceries", "every phone ends with the allowed value")
    }

    func testDataFromAPhoneOfNoMemberIsRefusedAfterBootstrapToo() throws {
        let zone = StampedZone()
        _ = makeGroup(g1)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)

        let clock = HybridLogicalClock(millis: 1_900_000_000_000, counter: 0, device: "0000000c")
        try zone.push([SyncChange(table: "transactions", id: "late-stranger",
                                  values: ["title": .text("x"), GroupWire.createdBy: .text(b.account)],
                                  clocks: ["title": clock, GroupWire.createdBy: clock], schema: 1)],
                      saver: "_bruno", device: "0000000c")
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertNil(b.title("late-stranger"))
        XCTAssertNil(a.title("late-stranger"))
    }

    // MARK: - Join

    func testJoinPullsFirstThenWritesACorrectMemberRowTheOwnerAccepts() throws {
        let zone = StampedZone()
        _ = makeGroup(g1, withB: false)
        let groceries = try a.addTransaction("Groceries", group: g1)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)

        b.zones[g1] = zone
        var memberRowAtFirstRun: Bool?
        var runs = 0
        let service = GroupCloudKitService(db: b.db, backend: FakeGroupBackend("_bruno"), backup: { _ in true },
                                           runGroup: { [b] target, account in
            runs += 1
            if memberRowAtFirstRun == nil {
                memberRowAtFirstRun = !GroupSpaceStore.loadMembers(groupId: target.groupId, db: b!.db)
                    .contains { $0.uid == account }
            }
            return try b!.controller.run(target, account: account)
        })
        try service.completeJoin(GroupZoneTarget(groupId: g1, zoneOwner: "_ana"), account: b.account, memberName: "Bruno")

        XCTAssertEqual(memberRowAtFirstRun, true, "the full pull runs before the member row is written")
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(b.title(groceries), "Groceries")
        let mine = try XCTUnwrap(GroupSpaceStore.loadMembers(groupId: g1, db: b.db).first { $0.uid == b.account })
        XCTAssertEqual(mine.role, .member)
        XCTAssertEqual(mine.permissions, .memberDefault)
        XCTAssertEqual(mine.deviceIds, [b.deviceId])
        XCTAssertEqual(mine.cloudId, "_bruno")
        XCTAssertFalse(mine.isRemoved)
        XCTAssertEqual(GroupLocalStore.zone(groupId: g1, account: b.account, db: b.db)?.zoneOwner, "_ana")
        XCTAssertEqual(GroupSpaceStore.zoneOwner(groupId: g1, db: b.db), "_ana")

        // The owner's phone accepts the joiner (the cloud's stamp is the proof) and vouches for
        // the joiner's phone.
        try a.sync(g1)
        let seen = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: a.db)?.activeMember(b.account))
        XCTAssertEqual(seen.deviceIds, [b.deviceId])
        XCTAssertEqual(seen.permissions, .memberDefault)
        XCTAssertEqual(zone.row(SyncRowKey(table: GroupWire.membersTable,
                                           id: GroupWire.memberRowUuid(groupId: g1, uid: b.account)))?
                        .clocks[GroupWire.deviceIds]?.device, a.deviceId)

        // B's own data now reaches the owner.
        let bread = try b.addTransaction("Bread", group: g1)
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.title(bread), "Bread")

        // A third member joins later. B's row was last saved by the owner (the vouch), so the cloud's
        // stamp is not B's: B's own fields are trusted through the owner-vouched device list.
        let c = Device(id: "0000000c", account: "acct-c-\(UUID().uuidString)", cloudId: "_carla")
        defer { c.remove() }
        c.reach(g1, zone, owner: "_ana")
        try c.sync(g1)
        let bOnC = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: c.db)?.activeMember(b.account))
        XCTAssertEqual(bOnC.deviceIds, [b.deviceId])
        XCTAssertEqual(bOnC.name, "Bruno")
        XCTAssertEqual(c.title(bread), "Bread")
        XCTAssertEqual(c.title(groceries), "Groceries")
    }

    func testCreateGroupWritesTheOwnerRowAndRegistersAnOwnZone() throws {
        let backend = FakeGroupBackend("_ana")
        let service = GroupCloudKitService(db: a.db, backend: backend, backup: { _ in true },
                                           runGroup: { _, _ in SyncRunReport() })
        let group = try service.createGroup(name: "Casa", currency: "BRL", account: a.account, ownerName: "Ana")
        let saved = try XCTUnwrap(GroupSpaceStore.load(groupId: group.id, db: a.db))
        XCTAssertEqual(saved.members.count, 1)
        XCTAssertEqual(saved.members[0].role, .owner)
        XCTAssertEqual(saved.members[0].deviceIds, [a.deviceId])
        XCTAssertEqual(saved.members[0].cloudId, "_ana")
        XCTAssertEqual(backend.created.map(\.zoneName), ["Group-\(group.id)"])
        XCTAssertEqual(backend.savedShares, 1)
        XCTAssertEqual(GroupLocalStore.zone(groupId: group.id, account: a.account, db: a.db)?.ownedHere, true)
    }

    // MARK: - Controller

    func testControllerRunsTwoGroupsApartAndNeverTouchesPersonalRows() throws {
        let z1 = StampedZone()
        let z2 = StampedZone()
        _ = makeGroup(g1)
        _ = makeGroup(g2)
        let mine = try a.addTransaction("Personal")
        let one = try a.addTransaction("One", group: g1)
        let two = try a.addTransaction("Two", group: g2)
        a.reach(g1, z1, owner: nil)
        a.reach(g2, z2, owner: nil)
        let personalBefore = a.personal.allRows()
        let personalDirty = a.personal.dirtyFieldCount()

        var notices: [String: Set<SyncRowKey>] = [:]
        b.controller.onChanges = { notices[$0.groupId] = $0.changed }
        let reports = a.controller.runAll(account: a.account)
        XCTAssertEqual(Set(reports.keys), [g1, g2])

        let ids1 = Set(z1.inner.rows.keys.map(\.id))
        let ids2 = Set(z2.inner.rows.keys.map(\.id))
        XCTAssertTrue(ids1.contains(one))
        XCTAssertFalse(ids1.contains(two))
        XCTAssertTrue(ids2.contains(two))
        XCTAssertFalse(ids2.contains(one))
        XCTAssertFalse(ids1.contains(mine) || ids2.contains(mine))
        XCTAssertEqual(a.personal.allRows(), personalBefore)
        XCTAssertEqual(a.personal.dirtyFieldCount(), personalDirty, "personal rows are still unsent")
        XCTAssertEqual(a.controller.status(groupId: g1)?.hydrated, true)
        XCTAssertEqual(a.controller.status(groupId: g2)?.hydrated, true)

        // B gets both groups, each into its own space, and a change notice per group.
        b.reach(g1, z1, owner: "_ana")
        b.reach(g2, z2, owner: "_ana")
        b.controller.runAll(account: b.account)
        XCTAssertEqual(b.scalar("SELECT shared_group_id FROM Transactions WHERE uuid = ?;", [one]) as? String, g1)
        XCTAssertEqual(b.scalar("SELECT shared_group_id FROM Transactions WHERE uuid = ?;", [two]) as? String, g2)
        XCTAssertTrue(notices[g1]?.contains(key(one)) == true)
        XCTAssertTrue(notices[g2]?.contains(key(two)) == true)
        XCTAssertNil(b.personal.row(key(one)))
        XCTAssertNil(b.title(mine))
    }

    func testAZoneThatIsGoneRemovesTheGroupFromThisDeviceOnly() throws {
        let zone = StampedZone()
        _ = makeGroup(g1)
        let shared = try a.addTransaction("Shared", group: g1)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)
        let bMine = try b.addTransaction("B personal")
        XCTAssertEqual(b.title(shared), "Shared")

        zone.deleted = true
        try b.sync(g1)
        XCTAssertNil(b.title(shared))
        XCTAssertNil(GroupSpaceStore.load(groupId: g1, db: b.db))
        XCTAssertNil(GroupLocalStore.zone(groupId: g1, account: b.account, db: b.db))
        XCTAssertEqual(b.title(bMine), "B personal")
        XCTAssertEqual(b.backups.last, "pre-group-gone")
        XCTAssertEqual(zone.row(key(shared))?.isDeleted, false, "nothing is deleted in the cloud")
    }

    // MARK: - Leave

    func testLeaveRemovesOnlyThatGroupsRowsWithNoTombstones() throws {
        let z1 = StampedZone()
        let z2 = StampedZone()
        _ = makeGroup(g1)
        _ = makeGroup(g2)
        let one = try a.addTransaction("One", group: g1)
        let two = try a.addTransaction("Two", group: g2)
        a.reach(g1, z1, owner: nil)
        a.reach(g2, z2, owner: nil)
        a.controller.runAll(account: a.account)
        b.reach(g1, z1, owner: "_ana")
        b.reach(g2, z2, owner: "_ana")
        b.controller.runAll(account: b.account)

        // B's personal data, with a tombstone of a hard-deleted personal row.
        let bMine = try b.addTransaction("B personal")
        let bGone = try b.addTransaction("B deleted")
        XCTAssertTrue(b.db.runStatement("DELETE FROM Transactions WHERE uuid = ?;", [bGone]))
        // A tombstone = a `_deleted` clock whose row is gone.
        let tombstones = { self.b.db.queryRows("""
            SELECT s.uuid FROM SyncFieldState s WHERE s.field = '_deleted'
               AND NOT EXISTS (SELECT 1 FROM Transactions t WHERE t.uuid = s.uuid)
               AND NOT EXISTS (SELECT 1 FROM FamilyGroupMembers m WHERE m.uuid = s.uuid)
               AND NOT EXISTS (SELECT 1 FROM FamilyGroups g WHERE g.uuid = s.uuid);
            """, []).compactMap { $0["uuid"] as? String } }
        XCTAssertEqual(Set(tombstones()), [bGone])
        let g2Clocks = b.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = ?;", [two]) as? Int

        let backend = FakeGroupBackend("_bruno")
        var backups: [String] = []
        let service = GroupCloudKitService(db: b.db, backend: backend, backup: { backups.append($0); return true },
                                           runGroup: { [b] target, account in try b!.controller.run(target, account: account) })
        try service.leave(groupId: g1, account: b.account)

        XCTAssertEqual(backups, ["pre-group-leave"])
        XCTAssertEqual(backend.left.map(\.zoneName), ["Group-\(g1)"])
        XCTAssertEqual(backend.left.first?.ownerName, "_ana")
        XCTAssertNil(b.title(one))
        XCTAssertNil(GroupSpaceStore.load(groupId: g1, db: b.db))
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE shared_group_id = ?;", [g1]) as? Int, 0)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM FamilyGroupMembers WHERE shared_group_id = ?;", [g1]) as? Int, 0)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = ?;", [one]) as? Int, 0)
        XCTAssertEqual(Set(tombstones()), [bGone], "no tombstone for the group's rows; personal ones stay")
        XCTAssertFalse(b.group(g1).firstPullDone)
        XCTAssertNil(GroupLocalStore.zone(groupId: g1, account: b.account, db: b.db))

        XCTAssertEqual(b.title(two), "Two")
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = ?;", [two]) as? Int, g2Clocks)
        XCTAssertNotNil(GroupSpaceStore.load(groupId: g2, db: b.db))
        XCTAssertEqual(b.title(bMine), "B personal")

        // The cloud keeps the group's rows; B's leave note reached it.
        XCTAssertEqual(z1.row(key(one))?.isDeleted, false)
        try a.sync(g1)
        XCTAssertEqual(GroupSpaceStore.load(groupId: g1, db: a.db)?.members.first { $0.uid == b.account }?.isRemoved, true)
    }

    func testTheOwnerCanNotLeave() throws {
        _ = makeGroup(g1)
        a.reach(g1, StampedZone(), owner: nil)
        let service = GroupCloudKitService(db: a.db, backend: FakeGroupBackend("_ana"), backup: { _ in true },
                                           runGroup: { _, _ in SyncRunReport() })
        XCTAssertThrowsError(try service.leave(groupId: g1, account: a.account)) {
            XCTAssertEqual($0 as? GroupServiceError, .notAllowed(.ownerCanNotLeave))
        }
    }

    func testSharedDatabasePushIsRecognized() {
        XCTAssertFalse(GroupSyncController.isSharedDatabasePush([:]))
    }

    // MARK: - Tapping a group notice

    func testTheTapPillSaysSyncedUnlessAGroupFailedInThatPull() {
        let start = Date()
        var ok = GroupSyncStatus(); ok.lastRun = start.addingTimeInterval(1)
        var failedBefore = GroupSyncStatus(); failedBefore.lastRun = start.addingTimeInterval(-60); failedBefore.lastError = "old"
        var failedNow = GroupSyncStatus(); failedNow.lastRun = start.addingTimeInterval(2); failedNow.lastError = "offline"
        XCTAssertEqual(SyncController.groupTapToast(statuses: ["a": ok, "b": failedBefore], since: start), .synced,
                       "an old error from an earlier pull does not count")
        XCTAssertEqual(SyncController.groupTapToast(statuses: ["a": ok, "c": failedNow], since: start), .failed)
        XCTAssertEqual(SyncController.groupTapToast(statuses: [:], since: start), .synced)
    }

    // MARK: - Account delete

    private var suite = ""

    private func exitDefaults() -> UserDefaults {
        suite = "groups-exit-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { [suite] in defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func service(_ device: Device, _ backend: FakeGroupBackend, _ defaults: UserDefaults) -> GroupCloudKitService {
        GroupCloudKitService(db: device.db, backend: backend, backup: { _ in true },
                             runGroup: { [unowned device] in try device.controller.run($0, account: $1) },
                             defaults: defaults, notices: device.noticeSpy)
    }

    /// A owns g1 and B has joined it; both phones hold it in full.
    private func sharedGroup() throws -> (zone: StampedZone, groceries: String) {
        let zone = StampedZone()
        _ = makeGroup(g1)
        let groceries = try a.addTransaction("Groceries", group: g1)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)
        return (zone, groceries)
    }

    // MARK: - End-to-end encrypted notices: data in the group

    func testTheOwnersNoticeKeyAndEachMembersPushAddressReachTheOtherPhone() throws {
        let (zone, _) = try sharedGroup()
        // The owner's first group run made the key.
        let keyBytes = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        XCTAssertEqual(keyBytes.count, 32)
        XCTAssertFalse(GroupNoticeData.ensureNoticeKey(groupId: g1, db: a.db, random: { Data(count: 32) }),
                       "made once; never replaced by a second call")
        XCTAssertTrue(GroupNoticeData.setMyToken("token-of-ana-phone-000000", groupId: g1, uid: a.account,
                                                 deviceId: a.deviceId, db: a.db))
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: g1, db: b.db), keyBytes, "the member has the key")

        XCTAssertTrue(GroupNoticeData.setMyToken("token-of-bruno-phone-0000", groupId: g1, uid: b.account,
                                                 deviceId: b.deviceId, db: b.db))
        XCTAssertFalse(GroupNoticeData.setMyToken("token-of-bruno-phone-0000", groupId: g1, uid: b.account,
                                                  deviceId: b.deviceId, db: b.db), "same address: no change")
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db),
                       ["token-of-bruno-phone-0000"], "the owner accepted the member's own field")
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: b.account, db: b.db),
                       ["token-of-ana-phone-000000"])
        XCTAssertEqual(GroupNoticeData.myTokens(groupId: g1, me: b.account, db: b.db), ["token-of-bruno-phone-0000"])
        _ = zone
    }

    func testAMemberCanNotSetTheNoticeKeyOrAnotherMembersAddress() throws {
        _ = try sharedGroup()
        let ownerKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db), "the owner's run made it")
        try a.sync(g1)
        try b.sync(g1)
        // Bruno's phone tries to change the key and Ana's addresses.
        b.db.runStatement("UPDATE FamilyGroups SET notice_key = ? WHERE uuid = ?;",
                          [Data(repeating: 2, count: 32).base64EncodedString(), g1])
        b.db.runStatement("UPDATE FamilyGroupMembers SET push_tokens = ? WHERE uuid = ?;",
                          [GroupNoticeData.encodeTokens([a.deviceId: "token-of-a-thief-0000000"]),
                           GroupWire.memberRowUuid(groupId: g1, uid: a.account)])
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: g1, db: a.db), ownerKey)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: b.account, db: a.db), [])
    }

    func testGroupRunsMakeTheKeyOnTheOwnerAndPutEachPhonesAddressOnItsRow() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        let key = GroupNoticeData.noticeKey(groupId: g1, db: a.db)
        XCTAssertNotNil(key, "the owner's run made the key")
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: g1, db: b.db), key)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), ["token-of-bruno-phone-0000"])
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: b.account, db: b.db), ["token-of-ana-phone-000000"])
    }

    /// "Member alerts" off on a phone (Arthur 2026-12-16): its address leaves the member row, so the
    /// other phones stop sending to it. On again: it comes back.
    func testMemberAlertsOffTakesThisPhonesAddressOffTheGroup() throws {
        let alerts = UserDefaults(suiteName: "alerts-\(UUID().uuidString)")!
        b.controller.alertDefaults = alerts
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), ["token-of-bruno-phone-0000"])

        GroupActivityNotifier.setEnabled(false, groupId: g1, account: b.account, defaults: alerts)
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), [],
                       "Ana's phone has no address of Bruno's phone to send to")
        a.noticeSpy.sent.removeAll()
        _ = try a.addTransaction("Pharmacy", group: g1)
        try a.sync(g1)
        XCTAssertTrue(a.noticeSpy.sent.allSatisfy { $0.tokens.isEmpty }, "no alert to a muted phone")

        GroupActivityNotifier.setEnabled(true, groupId: g1, account: b.account, defaults: alerts)
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), ["token-of-bruno-phone-0000"])
    }

    func testAViewOnlyPhoneWithMemberAlertsOffAsksTheOwnerToRemoveItsAddress() throws {
        let alerts = UserDefaults(suiteName: "alerts-\(UUID().uuidString)")!
        b.controller.alertDefaults = alerts
        a.pushToken = "token-of-ana-phone-000000"
        _ = try sharedGroup()
        try a.sync(g1)
        try makeBrunoViewOnly()
        b.pushToken = "token-of-bruno-phone-0000"
        try b.sync(g1)
        let key = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: b.db))
        let first = try XCTUnwrap(b.noticeSpy.addresses.last)
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: try GroupNoticeData.addressBox(groupId: g1, address: first.address, noticeKey: key),
                                                     account: a.account, db: a.db), .written(groupId: g1))
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), ["token-of-bruno-phone-0000"])

        GroupActivityNotifier.setEnabled(false, groupId: g1, account: b.account, defaults: alerts)
        try b.sync(g1)
        let removal = try XCTUnwrap(b.noticeSpy.addresses.last)
        XCTAssertEqual(removal.address.t, "", "a signed empty address: \"remove my phone\"")
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: try GroupNoticeData.addressBox(groupId: g1, address: removal.address, noticeKey: key),
                                                     account: a.account, db: a.db), .written(groupId: g1))
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), [])
        let count = b.noticeSpy.addresses.count
        try b.sync(g1)
        XCTAssertEqual(b.noticeSpy.addresses.count, count, "removed: nothing more to send")
    }

    /// The add screen's own path: the repository, with the group as the open space.
    /// App open: the group on screen is fetched by itself, before the run over every group.
    func testTheShownGroupIsFetchedOnItsOwn() throws {
        let shared = try sharedGroup()
        try b.sync(g1)
        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET title = ? WHERE uuid = ?;",
                                        ["Market", shared.groceries]))
        try a.sync(g1)
        XCTAssertEqual(b.title(shared.groceries), "Groceries")
        UIDUserDefaultsManager.shared.currentUserUID = b.account
        let changed = b.controller.runShownGroup(groupId: g1, account: b.account)
        XCTAssertEqual(b.title(shared.groceries), "Market")
        XCTAssertTrue(SyncController.showsAsUpdate(changed), "new data is told")
        XCTAssertFalse(SyncController.showsAsUpdate(b.controller.runShownGroup(groupId: g1, account: b.account)),
                       "nothing new, nothing told")
    }

    func testARealGroupAddAndDeleteSendAnAlert() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        a.noticeSpy.sent.removeAll()
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let previous = ActiveSpace.shared
        defer { ActiveSpace.shared = previous }
        let phoneDb = a.db
        let suite = "add-alert-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        ActiveSpace.shared = ActiveSpace(db: phoneDb, defaults: UserDefaults(suiteName: suite)!,
                                         account: { [account = self.a.account] in account }, isHydrated: { _, _ in true })
        XCTAssertTrue(ActiveSpace.shared.switchTo(.group(g1)))
        let id = try TransactionRepository(db: a.db)
            .insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(title: "Pharmacy"))
        try a.sync(g1)
        XCTAssertEqual(a.noticeSpy.sent.last?.tokens, ["token-of-bruno-phone-0000"], "add")
        a.noticeSpy.sent.removeAll()
        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [id]))
        try a.sync(g1)
        XCTAssertEqual(a.noticeSpy.sent.last?.tokens, ["token-of-bruno-phone-0000"], "delete")
        // What the other phone's extension shows: the box opens with real text, not the generic one.
        let sent = try XCTUnwrap(a.noticeSpy.sent.last)
        let key = Data(repeating: 7, count: 32)
        let content = try XCTUnwrap(GroupNoticeOutgoing.contents(groupId: g1, notices: sent.notices, rows: sent.rows).first)
        let opened = try GroupNoticeBox.open(try GroupNoticeBox.seal(content, noticeKey: key), noticeKey: key)
        XCTAssertNil(opened.a)
        XCTAssertTrue(opened.b.contains("Pharmacy"), "delete notice body: \(opened.b)")
    }

    /// Arthur 2026-12-16: "this is the 5th change, it triggered 5 times". Each change is told once;
    /// earlier changes are not told again, and a run with nothing new tells nothing.
    func testTheFifthChangeSendsOneAlertNotFive() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        let shared = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        a.noticeSpy.sent.removeAll()
        for number in 1...5 {
            XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET title = ? WHERE uuid = ?;",
                                            ["Groceries \(number)", shared.groceries]))
            try a.sync(g1)
            XCTAssertEqual(a.noticeSpy.sent.count, number, "change \(number)")
            XCTAssertEqual(a.noticeSpy.sent.last?.notices.count, 1, "one call to the relay, change \(number)")
        }
        try a.sync(g1)
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.noticeSpy.sent.count, 5, "nothing new, nothing told")
    }

    /// Coordinator 2026-12-16: a group add, edit and delete through the app's own repository signals
    /// a local edit by itself (SyncController starts the run from that signal), and a group change
    /// not sent yet counts as work left for the resume task.
    func testAGroupTransactionWriteSignalsASyncAndCountsAsUnsent() throws {
        _ = try sharedGroup()
        try a.sync(g1)
        XCTAssertFalse(a.controller.hasUnsentChanges(account: a.account), "all sent")
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let previous = ActiveSpace.shared
        let suite = "signal-\(UUID().uuidString)"
        let phoneDb = a.db
        let account = a.account
        var signals = 0
        defer {
            ActiveSpace.shared = previous
            DBHelper.onLocalEdit = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        ActiveSpace.shared = ActiveSpace(db: phoneDb, defaults: UserDefaults(suiteName: suite)!,
                                         account: { account }, isHydrated: { _, _ in true })
        XCTAssertTrue(ActiveSpace.shared.switchTo(.group(g1)))
        DBHelper.onLocalEdit = { helper in if helper === phoneDb { signals += 1 } }
        let repository = TransactionRepository(db: phoneDb)

        let id = try repository.insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(title: "Pharmacy"))
        XCTAssertGreaterThan(signals, 0, "add")
        XCTAssertTrue(a.controller.hasUnsentChanges(account: account))
        try a.sync(g1)
        XCTAssertFalse(a.controller.hasUnsentChanges(account: account))

        signals = 0
        repository.updateDescriptors(transactionId: id, title: "Drugstore", category: "food", type: "expense")
        XCTAssertGreaterThan(signals, 0, "edit")
        XCTAssertTrue(a.controller.hasUnsentChanges(account: account))
        try a.sync(g1)

        signals = 0
        try repository.delete(id: id)
        XCTAssertGreaterThan(signals, 0, "delete")
        XCTAssertTrue(a.controller.hasUnsentChanges(account: account))
        try a.sync(g1)

        signals = 0
        let batch = try repository.insertImportedBatch(
            [TransactionTestFixtures.makeTransactionModel(title: "Imported")], batchUuid: UUID().uuidString,
            appliedAt: Date())
        XCTAssertEqual(batch.inserted.count, 1)
        XCTAssertGreaterThan(signals, 0, "import")
    }

    func testAChangeAlertsTheOtherMembersPhonesOnlyWithTheSentence() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(a.noticeSpy.registered.last, g1, "the owner keeps the group on the relay")
        XCTAssertTrue(b.noticeSpy.registered.isEmpty, "a member never registers")
        b.noticeSpy.sent.removeAll()

        let id = try b.addTransaction("Pharmacy", group: g1, maker: b.account)
        try b.sync(g1)

        let sent = try XCTUnwrap(b.noticeSpy.sent.last)
        XCTAssertEqual(sent.tokens, ["token-of-ana-phone-000000"], "never the maker's own phone")
        XCTAssertTrue(sent.rows.contains(key(id)))
        let body = try XCTUnwrap(sent.notices.first?.body)
        XCTAssertTrue(body.contains("Pharmacy"), body)
        XCTAssertTrue(body.contains("Bruno"), body)
    }

    /// A row deleted on another phone loses its reminder (Arthur 2026-12-16: one fired at 08:00
    /// the next day for a deleted group transaction).
    func testADeleteFromTheCloudCancelsTheRowsReminder() throws {
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        let single = try a.addTransaction("Gym", group: g1, maker: a.account)
        let head = try a.addTransaction("Sofa", group: g1, maker: a.account)
        let part = try a.addTransaction("Sofa 2/3", group: g1, maker: a.account)
        let live = try a.addTransaction("Rent", group: g1, maker: a.account)
        func localId(_ device: Device, _ uuid: String) throws -> Int {
            try XCTUnwrap((device.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]) as? NSNumber)?.intValue)
        }
        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET has_installments = 1 WHERE uuid = ?;", [head]))
        XCTAssertTrue(a.db.runStatement("""
            UPDATE Transactions SET parent_transaction_uuid = ?, installment_number = 2, total_installments = 3
             WHERE uuid = ?;
            """, [head, part]))
        try a.sync(g1)
        try b.sync(g1)
        let headOnB = try localId(b, head)
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET parent_transaction_id = ? WHERE uuid = ?;", [headOnB, part]))

        try a.db.deleteTransaction(id: try localId(a, single))
        try a.db.deleteTransaction(id: try localId(a, part))
        try a.sync(g1)
        try b.sync(g1)

        let plan = SyncNotificationPlan.make(uuids: [single, part, live], db: b.db)
        XCTAssertEqual(plan.cancelIds, [try localId(b, single)], "the deleted one-time transaction's reminder goes")
        let date = try XCTUnwrap((b.scalar("SELECT date FROM Transactions WHERE uuid = ?;", [part]) as? NSNumber)?.doubleValue)
        XCTAssertEqual(plan.installmentMonths, [SyncNotificationPlan.monthKey(Date(timeIntervalSince1970: date))])
        XCTAssertEqual(plan.installmentParents, [headOnB], "the series' months are made again from what is left")
        XCTAssertEqual(plan.liveIds, [try localId(b, live)])
    }

    /// A phone sends the WHOLE row (`DatabaseSyncStore.dirtyChanges`). The notice must still tell an
    /// edit from a new row, and a delete must make a notice (Arthur 2026-12-16: his wife got none).
    func testTheMakersPhoneTellsEditsAndDeletesToTheOthers() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        let id = try b.addTransaction("Pharmacy", group: g1, maker: b.account)
        try b.sync(g1)
        b.noticeSpy.sent.removeAll()

        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET amount = amount + 100 WHERE uuid = ?;", [id]))
        try b.sync(g1)
        let group = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: b.db))
        let amountNow = abs(try XCTUnwrap((b.scalar("SELECT amount FROM Transactions WHERE uuid = ?;", [id]) as? NSNumber)?.intValue))
        let money = amountNow.currencyString(in: group.currency)
        let edit = try XCTUnwrap(b.noticeSpy.sent.last?.notices.first?.body)
        XCTAssertEqual(edit, "groups.activity.transaction.edited".localized("Bruno", "Pharmacy", money, group.name),
                       "an edit, not a new row")
        b.noticeSpy.sent.removeAll()

        let rowId = try XCTUnwrap((b.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [id]) as? NSNumber)?.intValue)
        try b.db.deleteTransaction(id: rowId)
        try b.sync(g1)
        let delete = try XCTUnwrap(b.noticeSpy.sent.last?.notices.first?.body, "a delete makes a notice")
        XCTAssertTrue(delete.contains("Pharmacy"), delete)
        XCTAssertEqual(delete, "groups.activity.transaction.deleted".localized("Bruno", "Pharmacy", money, group.name))
    }

    /// Arthur 2027-01-01: "Julia made 6 changes, 6 added", for budget months the app itself added when
    /// the new month came. A month of a repeating budget line is not news, and it stays a month of its
    /// series on the other phone (it used to arrive as a new series there, and grew months of its own).
    func testAMonthTheAppAddsToARepeatingAllocationIsNoAlertAndStaysInItsSeries() throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        let previous = ActiveSpace.shared
        defer { ActiveSpace.shared = previous }
        let thisMonth = Date().monthAnchor
        let last = Date.fromMonthAnchor(thisMonth).monthAnchor(offsetByMonths: SeriesMonths.horizonMonths)
        let food = TransactionCategory.allCases[0].key

        // Ana's repeating line, one month short of today's last month.
        let parent: Int = try inGroup(a) { repo in
            let id = try repo.insertAllocation(BudgetAllocationModel(monthDate: thisMonth, categoryKey: food,
                                                                     allocatedAmount: 50_000, isRecurring: true))
            XCTAssertGreaterThan(repo.materializeSeries(
                parentId: id, endMonth: Date.fromMonthAnchor(last).monthAnchor(offsetByMonths: -1)), 1)
            return id
        }
        let parentUuid = try XCTUnwrap(a.scalar("SELECT uuid FROM BudgetAllocations WHERE id = ?;", [parent]) as? String)
        try a.sync(g1)
        try b.sync(g1)
        try a.sync(g1)
        b.noticeSpy.sent.removeAll()

        // A new month: Bruno's phone opens first and adds the last one.
        XCTAssertEqual(try inGroup(b) { $0.materializeAllSeries() }, 1)
        let added = "SELECT COUNT(*) AS n FROM BudgetAllocations WHERE month_date = ? AND parent_allocation_uuid = ?;"
        XCTAssertEqual((b.scalar(added, [last, parentUuid]) as? NSNumber)?.intValue, 1)
        try b.sync(g1)
        XCTAssertEqual(b.noticeSpy.sent.flatMap(\.notices).map(\.body), [], "nobody did anything")

        try a.sync(g1)
        XCTAssertEqual((a.scalar(added, [last, parentUuid]) as? NSNumber)?.intValue, 1)
        XCTAssertEqual(try inGroup(a) { $0.materializeAllSeries() }, 0, "no months after the last one")
    }

    /// What an older build already sent: a generated month with no link. It is put back in its series.
    func testAGeneratedAllocationMonthThatCameWithoutItsSeriesIsLinkedAgain() throws {
        _ = try sharedGroup()
        let previous = ActiveSpace.shared
        defer { ActiveSpace.shared = previous }
        let thisMonth = Date().monthAnchor
        let food = TransactionCategory.allCases[0].key
        try inGroup(a) { repo in
            let id = try repo.insertAllocation(BudgetAllocationModel(monthDate: thisMonth, categoryKey: food,
                                                                     allocatedAmount: 50_000, isRecurring: true))
            repo.materializeSeries(parentId: id)
        }
        try a.sync(g1)
        XCTAssertTrue(a.db.runStatement("""
            UPDATE BudgetAllocations SET parent_allocation_uuid = NULL, parent_allocation_id = NULL
             WHERE month_date > ?;
            """, [Date.fromMonthAnchor(thisMonth).monthAnchor(offsetByMonths: 30)]))
        let loose = "SELECT COUNT(*) AS n FROM BudgetAllocations WHERE parent_allocation_uuid IS NULL;"
        XCTAssertEqual((a.scalar(loose) as? NSNumber)?.intValue, 7)
        // And a month that such a lost month grew (its uuid comes from the lost one, not from the series).
        let last = try XCTUnwrap((a.scalar("SELECT MAX(month_date) FROM BudgetAllocations;") as? NSNumber)?.intValue)
        let lost = try XCTUnwrap(a.scalar("SELECT uuid FROM BudgetAllocations WHERE month_date = ?;", [last]) as? String)
        let grown = Date.fromMonthAnchor(last).monthAnchor(offsetByMonths: 1)
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO BudgetAllocations (uuid, month_date, category_key, allocated_amount, is_recurring, user_id, shared_group_id)
            VALUES (?, ?, ?, 50000, 1, ?, ?);
            """, [DeterministicIdentity.allocationInstance(parentUuid: lost, monthDate: grown), grown, food, a.account, g1]))
        XCTAssertEqual(try inGroup(a) { $0.materializeAllSeries() }, 0, "the series does not grow")
        XCTAssertEqual((a.scalar(loose) as? NSNumber)?.intValue, 1, "only the first month has no parent")
    }

    /// Runs `body` with this phone's login and the group on screen.
    private func inGroup<T>(_ phone: Device, _ body: (BudgetAllocationRepository) throws -> T) throws -> T {
        UIDUserDefaultsManager.shared.currentUserUID = phone.account
        let suite = "in-group-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        ActiveSpace.shared = ActiveSpace(db: phone.db, defaults: UserDefaults(suiteName: suite)!,
                                         account: { [account = phone.account] in account }, isHydrated: { _, _ in true })
        XCTAssertTrue(ActiveSpace.shared.switchTo(.group(g1)))
        return try body(BudgetAllocationRepository(db: phone.db))
    }

    // MARK: - View only members (read-only in iCloud) keep their alerts through the owner

    private func makeBrunoViewOnly() throws {
        var bruno = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: a.db)?.activeMember(b.account))
        bruno.permissions = .viewOnly
        XCTAssertTrue(GroupSpaceStore.saveMember(bruno, groupId: g1, db: a.db, account: a.account))
        try a.sync(g1)
        try b.sync(g1)
    }

    func testAReadOnlyICloudMemberSendsTheAddressToTheOwnerWhoWritesIt() throws {
        a.pushToken = "token-of-ana-phone-000000"
        _ = try sharedGroup()
        try a.sync(g1)
        try makeBrunoViewOnly()

        b.pushToken = "token-of-bruno-phone-0000"
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), [],
                       "a read-only participant writes nothing to the zone")
        let sent = try XCTUnwrap(b.noticeSpy.addresses.last)
        XCTAssertEqual(sent.tokens, ["token-of-ana-phone-000000"], "only to the owner's phones")

        let key = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: b.db))
        let box = try GroupNoticeData.addressBox(groupId: g1, address: sent.address, noticeKey: key)
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: box, account: a.account, db: a.db), .written(groupId: g1))
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), ["token-of-bruno-phone-0000"])
        XCTAssertEqual(GroupNoticeData.myTokens(groupId: g1, me: b.account, db: b.db), ["token-of-bruno-phone-0000"],
                       "Bruno's phone accepts the owner's write of his address")

        // Alerts now reach him: Ana's change goes to his phone.
        a.noticeSpy.sent.removeAll()
        _ = try a.addTransaction("Pharmacy", group: g1)
        try a.sync(g1)
        XCTAssertEqual(a.noticeSpy.sent.last?.tokens, ["token-of-bruno-phone-0000"])
    }

    func testAReadOnlyMembersOwnAddressFieldIsNeverSent() throws {
        _ = try sharedGroup()
        try makeBrunoViewOnly()
        GroupNoticeData.setMyToken("token-of-bruno-phone-0000", groupId: g1, uid: b.account, deviceId: b.deviceId, db: b.db)
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db), [])
    }

    private func signedBox(_ address: GroupNoticeAddress, key signing: P256.Signing.PrivateKey,
                           group: String = "group-one", noticeKey: Data, now: Date = Date()) throws -> String {
        try GroupNoticeData.addressBox(groupId: group,
                                       address: GroupDeviceKeys.signed(address, groupId: group, key: signing, now: now),
                                       noticeKey: noticeKey)
    }

    func testAPhoneWritesItsSigningKeyWhileItCanWrite() throws {
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        let key = try XCTUnwrap(b.controller.deviceKeys.signingKey(groupId: g1, account: b.account))
        XCTAssertEqual(GroupNoticeData.deviceKeys(groupId: g1, uid: b.account, db: a.db)[b.deviceId],
                       GroupDeviceKeys.publicKeyText(key), "the owner's phone accepted Bruno's own save")
    }

    func testTheOwnerRefusesForgedUnsignedOldAndForeignAddresses() throws {
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        let noticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        let brunoKey = try XCTUnwrap(b.controller.deviceKeys.signingKey(groupId: g1, account: b.account))
        let address = GroupNoticeAddress(u: b.account, d: b.deviceId, t: "token-of-bruno-phone-0000")
        func accept(_ box: String, as account: String? = nil, db: DBHelper? = nil) -> GroupNoticeData.AddressOutcome {
            GroupNoticeData.acceptAddress(box: box, account: account ?? a.account, db: db ?? a.db)
        }
        // A changed app holds the notice key but not Bruno's phone key.
        XCTAssertEqual(accept(try signedBox(address, key: P256.Signing.PrivateKey(), noticeKey: noticeKey)), .refused,
                       "another key for Bruno's phone")
        XCTAssertEqual(accept(try GroupNoticeData.addressBox(groupId: g1, address: address, noticeKey: noticeKey)), .refused,
                       "not signed")
        XCTAssertEqual(accept(try signedBox(address, key: brunoKey, noticeKey: noticeKey,
                                            now: Date().addingTimeInterval(-GroupDeviceKeys.maxAge - 60))), .refused, "too old")
        var stranger = address
        stranger.u = "stranger"
        XCTAssertEqual(accept(try signedBox(stranger, key: brunoKey, noticeKey: noticeKey)), .refused, "not a member")
        XCTAssertEqual(accept(try signedBox(address, key: brunoKey, noticeKey: Data(repeating: 9, count: 32))), .refused,
                       "another group's key")
        XCTAssertEqual(accept(try signedBox(address, key: brunoKey, noticeKey: noticeKey), as: b.account, db: b.db), .refused,
                       "only the owner's phone writes")
        XCTAssertEqual(accept(try signedBox(address, key: brunoKey, noticeKey: noticeKey)), .written(groupId: g1))
        XCTAssertEqual(accept(try signedBox(address, key: brunoKey, noticeKey: noticeKey)), .unchanged,
                       "sent again within the day: the same real address")
    }

    func testAPhoneWithNoKeyWaitsForTheOwnersCodeCheckAndIsNeverTrustedOnFirstArrival() throws {
        a.pushToken = "token-of-ana-phone-000000"
        _ = try sharedGroup()
        try a.sync(g1)
        try makeBrunoViewOnly()
        // Bruno's NEW phone: View only, so it can not write its device id or its key.
        let newPhone = "0000beef"
        let noticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        let newKey = P256.Signing.PrivateKey()
        let address = GroupNoticeAddress(u: b.account, d: newPhone, t: "token-of-bruno-new-phone")
        let box = try signedBox(address, key: newKey, noticeKey: noticeKey)

        XCTAssertEqual(GroupNoticeData.acceptAddress(box: box, account: a.account, db: a.db),
                       .waitingForOwner(groupId: g1, uid: b.account))
        XCTAssertFalse(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db).contains(address.t),
                       "nothing written before the owner checks the code")
        let request = try XCTUnwrap(GroupNoticeData.addressRequests(groupId: g1, db: a.db).first)
        XCTAssertEqual(request.code, GroupDeviceKeys.confirmCode(groupId: g1, uid: b.account, device: newPhone,
                                                                 publicKey: GroupDeviceKeys.publicKeyText(newKey)),
                       "the same code the new phone shows")
        // A forger who sent first gets a request with ITS key: another code, which the owner refuses.
        GroupNoticeData.refuseAddress(request, db: a.db)
        XCTAssertTrue(GroupNoticeData.addressRequests(groupId: g1, db: a.db).isEmpty)

        _ = GroupNoticeData.acceptAddress(box: box, account: a.account, db: a.db)
        XCTAssertTrue(GroupNoticeData.confirmAddress(try XCTUnwrap(GroupNoticeData.addressRequests(groupId: g1, db: a.db).first),
                                                     db: a.db))
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertTrue(GroupNoticeData.otherMembersTokens(groupId: g1, me: a.account, db: a.db).contains(address.t))
        XCTAssertEqual(GroupNoticeData.deviceKeys(groupId: g1, uid: b.account, db: b.db)[newPhone],
                       GroupDeviceKeys.publicKeyText(newKey), "Bruno's phones accept the owner's write")
        // From now on the new phone's own key is required: another key is refused.
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: try signedBox(address, key: P256.Signing.PrivateKey(), noticeKey: noticeKey),
                                                     account: a.account, db: a.db), .refused)
    }

    func testTheCodeIsLongEnoughThatAKeySearchCanNotMatchIt() {
        let key = GroupDeviceKeys.publicKeyText(P256.Signing.PrivateKey())
        let code = GroupDeviceKeys.confirmCode(groupId: g1, uid: "bruno", device: "0000beef", publicKey: key)
        XCTAssertEqual(code.split(separator: " ").map(\.count), [4, 4, 4, 4], "16 digits in 4 groups")
        XCTAssertTrue(code.replacingOccurrences(of: " ", with: "").allSatisfy(\.isNumber))
        XCTAssertEqual(code, GroupDeviceKeys.confirmCode(groupId: g1, uid: "bruno", device: "0000beef", publicKey: key),
                       "both phones get the same code")
        // A small search (what made a 6-digit code unsafe) finds no key with the same code.
        let tries = (0..<300).map { _ in
            GroupDeviceKeys.confirmCode(groupId: g1, uid: "bruno", device: "0000beef",
                                        publicKey: GroupDeviceKeys.publicKeyText(P256.Signing.PrivateKey()))
        }
        XCTAssertFalse(tries.contains(code))
        XCTAssertEqual(Set(tries).count, tries.count)
    }

    func testAWaitingPhoneExpiresAfterADay() throws {
        _ = try sharedGroup()
        try a.sync(g1)
        try makeBrunoViewOnly()
        let noticeKey = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        let address = GroupNoticeAddress(u: b.account, d: "0000beef", t: "token-of-bruno-new-phone")
        let now = Date()
        _ = GroupNoticeData.acceptAddress(box: try signedBox(address, key: P256.Signing.PrivateKey(), noticeKey: noticeKey, now: now),
                                          account: a.account, db: a.db, now: now)
        XCTAssertEqual(GroupNoticeData.addressRequests(groupId: g1, db: a.db, now: now).count, 1)
        XCTAssertTrue(GroupNoticeData.addressRequests(groupId: g1, db: a.db,
                                                      now: now.addingTimeInterval(GroupDeviceKeys.maxAge + 60)).isEmpty)
        XCTAssertTrue(GroupNoticeData.addressRequests(groupId: g1, db: a.db, now: now).isEmpty, "it is gone for good")
    }

    func testTheMembersPhoneShowsTheCodeOnlyWhileItWaits() throws {
        _ = try sharedGroup()
        try makeBrunoViewOnly()
        let viewModel = GroupDetailsViewModel(groupId: g1, account: b.account, db: b.db, hydrated: { _, _ in true })
        XCTAssertNil(viewModel.myAlertsCode(keys: b.controller.deviceKeys),
                     "its key is in the row (written while it could write)")
        XCTAssertNotNil(viewModel.myAlertsCode(keys: MemoryGroupDeviceKeys()), "a phone whose key is not in the row")
    }

    func testTheAddressIsSentAgainOnlyForANewAddressOrAfterSixHours() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(GroupNoticeData.addressDue(groupId: g1, token: "token-a-000000000000", db: a.db, now: t0))
        GroupNoticeData.noteAddressSent(groupId: g1, token: "token-a-000000000000", db: a.db, now: t0)
        XCTAssertFalse(GroupNoticeData.addressDue(groupId: g1, token: "token-a-000000000000", db: a.db, now: t0 + 60))
        XCTAssertTrue(GroupNoticeData.addressDue(groupId: g1, token: "token-b-000000000000", db: a.db, now: t0 + 60))
        XCTAssertTrue(GroupNoticeData.addressDue(groupId: g1, token: "token-a-000000000000", db: a.db,
                                                 now: t0 + GroupNoticeData.addressResendSeconds))
    }

    func testNoNoticeWithoutTheKeyOrOtherPhones() throws {
        _ = try sharedGroup()
        b.noticeSpy.sent.removeAll()
        _ = try b.addTransaction("Pharmacy", group: g1, maker: b.account)
        try b.sync(g1)
        XCTAssertTrue(b.noticeSpy.sent.isEmpty, "Ana's phone gave no push address")
    }

    func testTheOutgoingRunTellsAddedEditedAndDeletedApart() {
        let key = SyncRowKey(table: "transactions", id: "t1")
        let row = SyncRowState(values: ["title": .text("Rent"), "amount": .int(100)])
        func kind(_ fields: [String], _ state: SyncRowState) -> GroupActivityNotifier.Kind? {
            let change = SyncChange(table: "transactions", id: "t1",
                                    values: Dictionary(uniqueKeysWithValues: fields.map { ($0, state.values[$0] ?? .null) }),
                                    clocks: [:], schema: 1)
            let run = GroupNoticeOutgoing.run(groupId: "G", sent: [change], me: "me") { _ in state }
            return GroupActivityNotifier.kind(before: run.before[key] ?? nil, after: run.after[key])
        }
        XCTAssertEqual(kind(["title", "amount"], row), .added)
        XCTAssertEqual(kind(["amount"], row), .edited)
        var deleted = row
        deleted.values[syncDeletedField] = .bool(true)
        XCTAssertEqual(kind([syncDeletedField], deleted), .deleted)
    }

    func testRemovingAMemberMakesANewNoticeKeyForTheOthersAndTheRelay() throws {
        _ = try sharedGroup()
        try a.sync(g1)
        try b.sync(g1)
        let old = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: g1, db: a.db), old, "no new key without a change of members")

        let backend = FakeGroupBackend("_ana")
        backend.hasShares = true
        try service(a, backend, exitDefaults())
            .removeMember(groupId: g1, memberUid: b.account, account: a.account)

        let new = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        XCTAssertNotEqual(new, old, "Bruno's copy of the old key stops working")
        XCTAssertEqual(a.noticeSpy.registeredKeys.last, new, "the relay gets the new join proof")
        try a.sync(g1)
        XCTAssertEqual(GroupNoticeData.noticeKey(groupId: g1, db: a.db), new, "one new key, not one per run")
    }

    func testAMemberWhoLeavesByThemselfGetsANewKeyMadeByTheOwner() throws {
        _ = try sharedGroup()
        try a.sync(g1)
        try b.sync(g1)
        let old = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))

        try service(b, FakeGroupBackend("_bruno"), exitDefaults()).leave(groupId: g1, account: b.account)
        try a.sync(g1)

        let new = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(a.noticeSpy.registeredKeys.last, new)
    }

    func testAKeyFirstSeenAfterARemovalIsReplacedOnce() throws {
        _ = try sharedGroup()
        try a.sync(g1)
        let old = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        // As on a phone that updates to this build after Bruno was already removed.
        a.db.runStatement("UPDATE FamilyGroupMembers SET is_removed = 1 WHERE uuid = ?;",
                          [GroupWire.memberRowUuid(groupId: g1, uid: b.account)])
        a.db.runStatement("DELETE FROM SyncState WHERE key = ?;", ["notice_members:\(g1)"])
        XCTAssertTrue(GroupNoticeData.rotateIfMemberLeft(groupId: g1, db: a.db))
        let new = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: g1, db: a.db))
        XCTAssertNotEqual(new, old)
        XCTAssertFalse(GroupNoticeData.rotateIfMemberLeft(groupId: g1, db: a.db), "only once")
    }

    func testAnOwnerAccountDeleteOfflineStillQueuesTheNoticeRelayDelete() throws {
        _ = try sharedGroup()
        let backend = FakeGroupBackend("_ana")
        let defaults = exitDefaults()
        let owner = service(a, backend, defaults)
        try owner.prepareForAccountDeletion(account: a.account)
        XCTAssertEqual(a.noticeSpy.deleted, [], "nothing before the account is gone")

        backend.offline = true
        XCTAssertNotNil(owner.finishAccountDeletion(account: a.account), "the zone could not go")
        XCTAssertEqual(a.noticeSpy.deleted, [g1], "the relay delete is queued (synced keychain) before any cloud step")
        XCTAssertEqual(backend.deletedZones, [])
    }

    func testDeletingTheGroupRemovesItFromTheNoticeRelay() throws {
        _ = try sharedGroup()
        try service(a, FakeGroupBackend("_ana"), exitDefaults()).deleteGroup(groupId: g1, account: a.account)
        XCTAssertEqual(a.noticeSpy.deleted, [g1])
    }

    func testAPhoneThatLeftTheMemberRowLosesItsAddress() throws {
        _ = try sharedGroup()
        let uuid = GroupWire.memberRowUuid(groupId: g1, uid: b.account)
        b.db.runStatement("UPDATE FamilyGroupMembers SET push_tokens = ? WHERE uuid = ?;",
                          [GroupNoticeData.encodeTokens(["old-phone": "token-of-an-old-phone-000"]), uuid])
        GroupNoticeData.setMyToken("token-of-bruno-phone-0000", groupId: g1, uid: b.account, deviceId: b.deviceId, db: b.db)
        XCTAssertEqual(GroupNoticeData.myTokens(groupId: g1, me: b.account, db: b.db), ["token-of-bruno-phone-0000"],
                       "a phone not in device_ids drops out")
    }

    func testOwnerAccountDeleteDeletesTheGroupOnlyOnceTheAccountIsGone() throws {
        _ = try sharedGroup()
        let mine = try a.addTransaction("A personal")
        let backend = FakeGroupBackend("_ana")
        let defaults = exitDefaults()
        let owner = service(a, backend, defaults)

        try owner.prepareForAccountDeletion(account: a.account)
        XCTAssertEqual(backend.deletedZones, [], "a refused account delete must leave the group")
        XCTAssertNotNil(GroupSpaceStore.load(groupId: g1, db: a.db))

        XCTAssertNil(owner.finishAccountDeletion(account: a.account))
        XCTAssertEqual(backend.deletedZones.map(\.zoneName), ["Group-\(g1)"])
        XCTAssertEqual(backend.left, [])
        XCTAssertNil(GroupSpaceStore.load(groupId: g1, db: a.db))
        XCTAssertEqual(a.title(mine), "A personal")
        XCTAssertNil(PendingGroupExits(defaults: defaults).all[a.account])
    }

    func testMemberAccountDeleteOnlyLeavesAndDeletesNothingOfTheGroup() throws {
        let (zone, groceries) = try sharedGroup()
        let mine = try b.addTransaction("B personal")
        let backend = FakeGroupBackend("_bruno")
        let member = service(b, backend, exitDefaults())

        try member.prepareForAccountDeletion(account: b.account)
        XCTAssertNil(member.finishAccountDeletion(account: b.account))

        XCTAssertEqual(backend.deletedZones, [], "never delete a group of someone else")
        XCTAssertEqual(backend.left.map(\.ownerName), ["_ana"])
        XCTAssertEqual(zone.row(key(groceries))?.isDeleted, false)
        let row = zone.row(SyncRowKey(table: GroupWire.membersTable,
                                      id: GroupWire.memberRowUuid(groupId: g1, uid: b.account)))
        XCTAssertEqual(row?.values["name"], .text(GroupMember.formerMemberKey))
        XCTAssertNil(b.title(groceries))
        XCTAssertEqual(b.title(mine), "B personal")
    }

    func testARetryAfterTheDataIsGoneNeverRunsAgainstAnotherICloud() throws {
        let defaults = exitDefaults()
        let exits = [GroupExit(groupId: g1, zoneOwner: CKCurrentUserDefaultName, deletes: true, cloudUser: "_ana"),
                     GroupExit(groupId: g2, zoneOwner: "_carla", deletes: false, cloudUser: "_ana")]
        PendingGroupExits(defaults: defaults).set(a.account, exits)
        let backend = FakeGroupBackend("_other")
        let owner = service(a, backend, defaults)

        XCTAssertNotNil(OwnedGroupSpaces.deleteOwnedGroupSpaces(account: a.account, defaults: defaults,
                                                                service: { owner }))
        XCTAssertEqual(backend.deletedZones, [])
        XCTAssertEqual(backend.left, [])
        XCTAssertEqual(PendingGroupExits(defaults: defaults).all[a.account], exits)

        backend.userRecordName = "_ana"
        XCTAssertNil(OwnedGroupSpaces.deleteOwnedGroupSpaces(account: a.account, defaults: defaults,
                                                             service: { owner }))
        XCTAssertEqual(backend.deletedZones.map(\.zoneName), ["Group-\(g1)"])
        XCTAssertEqual(backend.left.map(\.zoneName), ["Group-\(g2)"])
        XCTAssertNil(PendingGroupExits(defaults: defaults).all[a.account])
    }

    func testAGroupMadeOnAnotherPhoneIsDeletedAndAnotherLoginsGroupIsNot() throws {
        let mineZone = StampedZone()
        let theirZone = StampedZone()
        _ = makeGroup(g1, withB: false)
        a.reach(g1, mineZone, owner: nil)
        try a.sync(g1)
        // Another Nituva login that used the same iCloud made g2.
        let other = Device(id: "0000000d", account: "acct-d-\(UUID().uuidString)", cloudId: "_ana")
        defer { other.remove() }
        var theirs = FamilyGroup(id: g2, name: "Outra", ownerUid: other.account, ownerName: "Duda",
                                 createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        theirs.members[0].deviceIds = [other.deviceId]
        theirs.members[0].cloudId = "_ana"
        XCTAssertTrue(GroupSpaceStore.save(theirs, db: other.db, account: other.account,
                                           zoneOwner: CKCurrentUserDefaultName))
        other.reach(g2, theirZone, owner: nil)
        try other.sync(g2)

        // A second phone of A that never saw either group.
        let phone = Device(id: "0000000e", account: a.account, cloudId: "_ana")
        defer { phone.remove() }
        phone.zones = [g1: mineZone, g2: theirZone]
        let backend = FakeGroupBackend("_ana")
        backend.owned = [g1, g2].map { GroupZoneTarget(groupId: $0, zoneOwner: CKCurrentUserDefaultName).zoneID }
        let owner = service(phone, backend, exitDefaults())

        try owner.prepareForAccountDeletion(account: a.account, listCloud: true)
        XCTAssertNil(owner.finishAccountDeletion(account: a.account))
        XCTAssertEqual(backend.deletedZones.map(\.zoneName), ["Group-\(g1)"])
        XCTAssertEqual(backend.left, [])
    }

    func testARefusedAccountDeleteKeepsAGroupThisLoginDoesNotOwn() throws {
        let (_, groceries) = try sharedGroup()
        // Another login's group in this iCloud user's own zone, already held by this phone.
        var theirs = FamilyGroup(id: g2, name: "Outra", ownerUid: "someone-else", ownerName: "Duda",
                                 createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        theirs.members[0].cloudId = "_bruno"
        XCTAssertTrue(GroupSpaceStore.save(theirs, db: b.db, account: b.account,
                                           zoneOwner: CKCurrentUserDefaultName))
        b.reach(g2, StampedZone(), owner: nil)
        let backend = FakeGroupBackend("_bruno")

        // Preparing is all that runs when Firebase then refuses the delete.
        try service(b, backend, exitDefaults()).prepareForAccountDeletion(account: b.account)

        XCTAssertNotNil(GroupSpaceStore.load(groupId: g2, db: b.db))
        XCTAssertNotNil(GroupLocalStore.zone(groupId: g2, account: b.account, db: b.db))
        XCTAssertEqual(b.title(groceries), "Groceries")
        XCTAssertEqual(backend.left, [])
        XCTAssertEqual(backend.deletedZones, [])
    }

    func testAMemberIsToldOnceWhenTheOwnersGroupIsGone() throws {
        let (zone, _) = try sharedGroup()
        let poster = SpyPoster()
        let notifier = GroupActivityNotifier(db: b.db, poster: poster, defaults: exitDefaults())
        b.controller.onGroupRemoved = { notifier.groupGone(groupId: $0, name: $1, ownerUid: $2, account: $3) }

        zone.deleted = true
        try b.sync(g1)

        XCTAssertEqual(poster.posted.map(\.groupId), [g1])
        XCTAssertEqual(poster.posted.first?.body, "groups.activity.group.gone".localized("Casa"))
    }

    // MARK: - Series edits, end to end (Arthur 2026-12-18, Rios Family 08:18-08:19)

    /// A in the group space, with a monthly series of `months` rows made the app's way.
    private func groupSeries(_ title: String, amount: Int) throws -> (manager: RecurringTransactionManager, parentId: Int) {
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let repo = TransactionRepository(db: a.db)
        let manager = RecurringTransactionManager(transactionRepo: repo, db: a.db)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        var parts = cal.dateComponents([.year, .month], from: Date())
        parts.day = 5
        parts.hour = 12
        let start = try XCTUnwrap(cal.date(from: parts))
        let id = try repo.insertTransactionAndGetId(TransactionModel(
            title: title, category: "utilities", amount: amount, type: "expense",
            dateTimestamp: Int(start.timeIntervalSince1970), budgetMonthDate: start.monthAnchor, isRecurring: true,
            unadjustedDateTimestamp: Int(start.timeIntervalSince1970), seriesPeriod: start.monthAnchor))
        try repo.updateParentTransactionId(transactionId: id, parentId: id)
        manager.materializeSeries(parentId: id)
        TransactionRepository.invalidateCache()
        return (manager, id)
    }

    func testSeriesEditThisAndFutureReachesTheOtherPhoneAsOneThing() throws {
        try assertSeriesEditIsOneThing(orphans: 0)
    }

    /// Months that lost their link on the maker's phone (a cross-device id mismatch): the edit
    /// relinks them inside the same write (`RecurringSeriesLinker`, before the scoped update).
    func testSeriesEditWithOrphanMonthsReachesTheOtherPhoneAsOneThing() throws {
        try assertSeriesEditIsOneThing(orphans: 4)
    }

    /// A makes a monthly series in the group, B gets it, then A edits "this and future" from the
    /// fourth month (title Investimento -> Investments). What A pushes, and what B's own pull would
    /// tell, must be ONE series edit.
    private func assertSeriesEditIsOneThing(orphans: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        a.pushToken = "token-of-ana-phone-000000"
        b.pushToken = "token-of-bruno-phone-0000"
        _ = try sharedGroup()
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)
        let previous = ActiveSpace.shared
        defer { ActiveSpace.shared = previous }
        let phoneDb = a.db
        let suite = "series-edit-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        ActiveSpace.shared = ActiveSpace(db: phoneDb, defaults: UserDefaults(suiteName: suite)!,
                                         account: { [account = self.a.account] in account }, isHydrated: { _, _ in true })
        XCTAssertTrue(ActiveSpace.shared.switchTo(.group(g1)))
        let (manager, parentId) = try groupSeries("Investimento", amount: 1_900_000)
        let repo = TransactionRepository(db: a.db)
        let rows = repo.fetchAllTransactions()
            .filter { $0.parentTransactionId == parentId || $0.id == parentId }.sorted { $0.seriesPeriod < $1.seriesPeriod }
        // Break the link of some later months the way another phone's id leaves it: a parent id that
        // does not exist here and no parent uuid.
        for row in rows.dropFirst(5).prefix(orphans) {
            let id = try XCTUnwrap(row.id)
            try repo.updateParentTransactionId(transactionId: id, parentId: 999_999)
            XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET parent_transaction_uuid = NULL WHERE id = ?;", [id]))
        }
        TransactionRepository.invalidateCache()
        try a.sync(g1)
        try b.sync(g1)
        a.noticeSpy.sent.removeAll()
        var bRuns: [GroupRunChanges] = []
        b.controller.onChanges = { bRuns.append($0) }

        let pick = rows[3]
        try manager.editRecurringTransactionsFromDate(
            parentTransactionId: parentId, selectedTransactionDate: pick.unadjustedDate, editOption: .futureOnly,
            newData: TransactionModel(id: pick.id, title: "Investments", category: "utilities", amount: 1_900_000,
                                      type: "expense", dateTimestamp: pick.dateTimestamp, budgetMonthDate: pick.budgetMonthDate,
                                      isRecurring: true, hasInstallments: false, parentTransactionId: parentId,
                                      originalAmount: 1_900_000, seriesPeriod: pick.seriesPeriod))
        var told: [GroupActivityNotice] = []
        for _ in 1...3 {
            try a.sync(g1)
            try b.sync(g1)
            told += a.noticeSpy.sent.flatMap(\.notices)
            a.noticeSpy.sent.removeAll()
        }
        let group = try XCTUnwrap(GroupSpaceStore.load(groupId: g1, db: b.db))
        // One series edit = one alert with the series sentence, and no second push of "N edited".
        XCTAssertEqual(told.map(\.body), ["groups.activity.recurring.edited".localized("Ana", "Investments", "Casa")],
                       file: file, line: line)
        let local = bRuns.flatMap { GroupActivityNotifier.notices(for: $0, group: group) }
        XCTAssertEqual(local.map(\.body), ["groups.activity.recurring.edited".localized("Ana", "Investments", "Casa")],
                       file: file, line: line)
    }
}
