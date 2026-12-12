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
    let userRecordName: String
    var created: [CKRecordZone.ID] = []
    var deletedZones: [CKRecordZone.ID] = []
    var left: [CKRecordZone.ID] = []
    var savedShares = 0
    init(_ name: String) { userRecordName = name }
    func currentUserRecordName() throws -> String { userRecordName }
    func createZone(_ zoneID: CKRecordZone.ID) throws { created.append(zoneID) }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws { deletedZones.append(zoneID) }
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { nil }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { savedShares += 1; return share }
    func leaveShare(zoneID: CKRecordZone.ID) throws { left.append(zoneID) }
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("not used in tests") }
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
        lazy var controller = GroupSyncController(
            db: db, backend: nil, backup: { [unowned self] in self.backups.append($0); return true },
            cloudIdentity: { [cloudId] in cloudId },
            makeCloud: { [unowned self] target in StampedZoneView(self.zones[target.groupId]!, saver: self.cloudId) })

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

    private var a: Device!
    private var b: Device!
    private let g1 = "group-one"
    private let g2 = "group-two"

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        a = Device(id: "0000000a", account: "acct-a-\(UUID().uuidString)", cloudId: "_ana")
        b = Device(id: "0000000b", account: "acct-b-\(UUID().uuidString)", cloudId: "_bruno")
    }

    override func tearDown() {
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
}
