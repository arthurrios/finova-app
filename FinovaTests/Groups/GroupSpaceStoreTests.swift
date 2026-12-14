//
//  GroupSpaceStoreTests.swift
//  FinovaTests
//
//  Family groups step 2: the local sync store works per SPACE (docs/family-groups-build.md, rules
//  1 and 2). Real database files, the same fake cloud as the sync tests (`MergingFakeCloud`).
//

import XCTest
@testable import Finova

/// A group's cloud for these tests: the space belongs to no single login, so it shows no account
/// marker (the real group cloud wrapper decides its own marker in a later step).
private final class GroupFakeCloud: SyncCloud {
    let inner = MergingFakeCloud()
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws { try inner.push(changes, from: device) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try inner.pull(after: token, limit: limit) }
}

final class GroupSpaceStoreTests: XCTestCase {
    private final class Device {
        let db: DBHelper
        let path: URL
        let account: String
        let clock: HybridLogicalClockGenerator
        let personal: DatabaseSyncStore

        init(id: String, account: String) {
            self.account = account
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaGroups-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            clock = HybridLogicalClockGenerator(device: id)
            personal = DatabaseSyncStore(db: db, account: account, backup: { _ in true })
        }

        func group(_ id: String) -> DatabaseSyncStore {
            GroupSpaceStore.syncStore(db: db, account: account, groupId: id, backup: { _ in true })
        }

        @discardableResult
        func sync(_ store: DatabaseSyncStore, _ cloud: SyncCloud) throws -> SyncRunReport {
            if let local = store.currentLocalClock() { clock.observe(local) }
            return try SyncSession(store: store, cloud: cloud, clock: clock).run()
        }

        /// A personal transaction (group nil) or a group one made by `maker`.
        func addTransaction(_ title: String, group: String? = nil, maker: String? = nil) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title))
            let uuid = scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
            if let group {
                // Not travelling columns: no clock changes, the insert's `*` clock stays.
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
        a = Device(id: "0000000a", account: "acct-a-\(UUID().uuidString)")
        b = Device(id: "0000000b", account: "acct-b-\(UUID().uuidString)")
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

    private func sentIds(_ store: DatabaseSyncStore) -> Set<String> {
        Set(store.dirtyChanges().map(\.id))
    }

    // MARK: - Rule 1: separation

    func testPersonalStoreNeverReadsCountsSendsOrDropsAGroupRow() throws {
        let mine = try a.addTransaction("Mine")
        let countBefore = a.personal.liveRowCount()
        let dirtyBefore = a.personal.dirtyFieldCount()
        let shared = try a.addTransaction("Shared", group: g1)

        XCTAssertNil(a.personal.row(key(shared)))
        XCTAssertNotNil(a.personal.row(key(mine)))
        XCTAssertEqual(a.personal.liveRowCount(), countBefore)
        XCTAssertEqual(a.personal.dirtyFieldCount(), dirtyBefore)
        XCTAssertTrue(sentIds(a.personal).contains(mine))
        XCTAssertFalse(sentIds(a.personal).contains(shared))
        XCTAssertNil(a.personal.allRows()[key(shared)])

        let clocksBefore = a.db.queryRows("SELECT field, clock FROM SyncFieldState WHERE uuid = ?;", [shared]).count
        try a.personal.restampAll(newClock: a.clock.next)
        XCTAssertEqual(a.db.queryRows("SELECT field, clock FROM SyncFieldState WHERE uuid = ?;", [shared]).count, clocksBefore)

        let dropped = try a.personal.dropLocalDataForCloud()
        XCTAssertTrue(dropped.contains(key(mine)))
        XCTAssertFalse(dropped.contains(key(shared)))
        XCTAssertEqual(a.title(shared), "Shared")
        XCTAssertNil(a.title(mine))
    }

    func testOnlyGroupRowsAreNotOwnDataForTheJoinChoice() throws {
        _ = try a.addTransaction("Shared", group: g1)
        XCTAssertFalse(a.personal.hasOwnData)
        _ = try a.addTransaction("Mine")
        XCTAssertTrue(a.personal.hasOwnData)
        let group = a.group(g1)
        XCTAssertFalse(group.hasOwnData)
        try group.setJoinChoice(.useCloud)
        XCTAssertNil(group.joinChoice)
        XCTAssertNil(a.personal.joinChoice)
    }

    func testGroupStoreSendsOnlyItsOwnGroupsRowsAndTwoGroupsStayApart() throws {
        let mine = try a.addTransaction("Mine")
        let one = try a.addTransaction("One", group: g1)
        let two = try a.addTransaction("Two", group: g2, maker: "someone-else")
        let s1 = a.group(g1)
        let s2 = a.group(g2)

        XCTAssertEqual(sentIds(s1), [one])
        XCTAssertEqual(sentIds(s2), [two])
        XCTAssertEqual(s1.liveRowCount(), 1)
        XCTAssertEqual(s2.liveRowCount(), 1)
        XCTAssertNil(s1.row(key(mine)))
        XCTAssertNil(s1.row(key(two)))
        XCTAssertNotNil(s2.row(key(two)), "a group reads every member's rows")
        XCTAssertEqual(Set(s1.allRows().keys), [key(one)])
        // created_by_uid travels in a group, never in personal.
        XCTAssertEqual(s2.row(key(two))?.values[GroupWire.createdBy], .text("someone-else"))
        XCTAssertNil(a.personal.row(key(mine))?.values[GroupWire.createdBy])
        // A personal-only table does not exist in a group space.
        XCTAssertNil(s1.row(SyncRowKey(table: "settings", id: "w")))
    }

    // MARK: - Rule 2: inbound group rows

    func testInboundGroupRowIsInsertedWithTheGroupAndItsMakerAsOwner() throws {
        let cloud = GroupFakeCloud()
        let shared = try a.addTransaction("Shared", group: g1)
        try a.sync(a.group(g1), cloud)

        let bGroup = b.group(g1)
        try b.sync(bGroup, cloud)
        let row = b.db.queryRows("SELECT title, user_id, shared_group_id, created_by_uid FROM Transactions WHERE uuid = ?;",
                                 [shared]).first
        XCTAssertEqual(row?["title"] as? String, "Shared")
        XCTAssertEqual(row?["shared_group_id"] as? String, g1)
        XCTAssertEqual(row?["user_id"] as? String, a.account)
        XCTAssertEqual(row?["created_by_uid"] as? String, a.account)
        XCTAssertNil(b.personal.row(key(shared)), "B's personal space does not see the group row")
        XCTAssertNotNil(bGroup.row(key(shared)))
    }

    func testUuidOfAnotherSpaceIsSkippedNeverOverwritten() throws {
        let groupCloud = GroupFakeCloud()
        let personalCloud = MergingFakeCloud()
        let bMine = try b.addTransaction("B personal")
        let aShared = try a.addTransaction("A shared", group: g1)
        let aGroupChange = try XCTUnwrap(a.group(g1).dirtyChanges().first)

        // A group row that claims B's personal uuid.
        try groupCloud.push([SyncChange(table: "transactions", id: bMine, values: aGroupChange.values,
                                        clocks: aGroupChange.clocks, schema: 1)], from: "0000000a")
        let bGroup = b.group(g1)
        try b.sync(bGroup, groupCloud)
        XCTAssertTrue(bGroup.skippedRows.contains { $0.key == key(bMine) })
        XCTAssertEqual(b.title(bMine), "B personal")
        XCTAssertNil(b.scalar("SELECT shared_group_id FROM Transactions WHERE uuid = ?;", [bMine]))

        // The reverse: B holds a group row, and B's personal cloud brings the same uuid.
        try a.sync(a.group(g1), groupCloud)
        try b.sync(bGroup, groupCloud)
        XCTAssertEqual(b.scalar("SELECT shared_group_id FROM Transactions WHERE uuid = ?;", [aShared]) as? String, g1)
        personalCloud.marker = b.account
        try b.personal.setJoinChoice(.addMine)
        try personalCloud.push([SyncChange(table: "transactions", id: aShared, values: aGroupChange.values
                                    .merging(["title": .text("hijack")]) { $1 },
                                           clocks: aGroupChange.clocks.mapValues { _ in b.clock.next() }, schema: 1)],
                               from: "0000000c")
        try b.sync(b.personal, personalCloud)
        XCTAssertTrue(b.personal.skippedRows.contains { $0.key == key(aShared) })
        XCTAssertEqual(b.title(aShared), "A shared")
        XCTAssertEqual(b.scalar("SELECT shared_group_id FROM Transactions WHERE uuid = ?;", [aShared]) as? String, g1)
    }

    func testGroupOnlyTablesAreNeverInThePersonalSpace() throws {
        let group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana")
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account))
        let changes = a.personal.dirtyChanges()
        XCTAssertFalse(changes.contains { SyncSpace.groupOnlyTables.contains($0.table) })
        XCTAssertNil(a.personal.row(SyncRowKey(table: GroupWire.groupsTable, id: g1)))
        XCTAssertEqual(Set(a.group(g1).dirtyChanges().map(\.table)), [GroupWire.groupsTable, GroupWire.membersTable])
    }

    // MARK: - State per space

    func testStateKeysAndSentMarksAreSeparatePerSpace() throws {
        let cloud = GroupFakeCloud()
        let mine = try a.addTransaction("Mine")
        let one = try a.addTransaction("One", group: g1)
        let two = try a.addTransaction("Two", group: g2)
        let personalDirty = a.personal.dirtyFieldCount()
        let s2Dirty = a.group(g2).dirtyFieldCount()

        try a.sync(a.group(g1), cloud)

        XCTAssertTrue(a.group(g1).firstPullDone)
        XCTAssertFalse(a.group(g2).firstPullDone)
        XCTAssertFalse(a.personal.firstPullDone)
        XCTAssertFalse(a.personal.anyPlacePulled)
        XCTAssertNotNil(a.group(g1).pullToken)
        XCTAssertNil(a.personal.pullToken)
        XCTAssertEqual(a.scalar("SELECT value FROM SyncState WHERE key = ?;",
                                ["sync_first_pull_done@icloud:group:\(g1):\(a.account)"]) as? String, "1")

        XCTAssertEqual(a.group(g1).dirtyFieldCount(), 0)
        XCTAssertEqual(a.personal.dirtyFieldCount(), personalDirty, "personal still has its rows to send")
        XCTAssertEqual(a.group(g2).dirtyFieldCount(), s2Dirty)
        let tag = "icloud:group:\(g1)"
        let places = Set(a.db.queryRows("SELECT DISTINCT place FROM SyncSent WHERE uuid IN (?, ?, ?);", [one, two, mine])
            .compactMap { $0["place"] as? String })
        XCTAssertEqual(places, [tag])
        XCTAssertEqual(Set(a.db.queryRows("SELECT DISTINCT uuid FROM SyncSent WHERE place = ?;", [tag])
            .compactMap { $0["uuid"] as? String }), [one])
        XCTAssertFalse(cloud.inner.rows.keys.contains(key(two)))

        // The same group on the other cloud has its own marks: it still has everything to send.
        let onDrive = GroupSpaceStore.syncStore(db: a.db, account: a.account, groupId: g1, place: .drive)
        XCTAssertFalse(onDrive.firstPullDone)
        XCTAssertGreaterThan(onDrive.dirtyFieldCount(), 0)
    }

    // MARK: - Round trip

    func testTwoMembersConvergeThroughTheGroupCloudAndPersonalRowsNeverTravel() throws {
        let groupCloud = GroupFakeCloud()
        let aPersonalCloud = MergingFakeCloud()
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = ["0000000a"]
        group.members.append(GroupMember(uid: b.account, name: "Bruno",
                                         joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: ["0000000b"], cloudId: "_bruno"))
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account, zoneOwner: "_ana"))
        let aMine = try a.addTransaction("A personal")
        let bMine = try b.addTransaction("B personal")
        let shared = try a.addTransaction("Groceries", group: g1)
        let bPersonalBefore = b.personal.allRows()

        try a.sync(a.personal, aPersonalCloud)
        try a.sync(a.group(g1), groupCloud)
        try b.sync(b.group(g1), groupCloud)

        XCTAssertEqual(GroupSpaceStore.load(groupId: g1, db: b.db), GroupSpaceStore.load(groupId: g1, db: a.db))
        XCTAssertEqual(GroupSpaceStore.load(groupId: g1, db: b.db)?.members.count, 2)
        XCTAssertEqual(GroupSpaceStore.zoneOwner(groupId: g1, db: a.db), "_ana")
        XCTAssertEqual(b.title(shared), "Groceries")

        // B edits the shared row and adds one; A takes both.
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET title = 'Groceries + bread' WHERE uuid = ?;", [shared]))
        let bShared = try b.addTransaction("Pharmacy", group: g1)
        try b.sync(b.group(g1), groupCloud)
        try a.sync(a.group(g1), groupCloud)
        try b.sync(b.group(g1), groupCloud)

        XCTAssertEqual(a.title(shared), "Groceries + bread")
        XCTAssertEqual(a.title(bShared), "Pharmacy")
        XCTAssertEqual(a.scalar("SELECT user_id FROM Transactions WHERE uuid = ?;", [bShared]) as? String, b.account)
        let aRows = a.group(g1).allRows()
        let bRows = b.group(g1).allRows()
        XCTAssertEqual(Set(aRows.keys), Set(bRows.keys))
        for (rowKey, row) in aRows { XCTAssertEqual(row.values, bRows[rowKey]?.values, "\(rowKey)") }
        XCTAssertEqual(a.group(g1).dirtyFieldCount(), 0)
        XCTAssertEqual(b.group(g1).dirtyFieldCount(), 0)

        // Personal rows never travel through the group, and group rows never through personal.
        let groupIds = Set(groupCloud.inner.rows.keys.map(\.id))
        XCTAssertFalse(groupIds.contains(aMine))
        XCTAssertFalse(groupIds.contains(bMine))
        XCTAssertTrue(aPersonalCloud.rows.keys.contains(key(aMine)))
        XCTAssertFalse(aPersonalCloud.rows.keys.contains(key(shared)))
        XCTAssertFalse(aPersonalCloud.rows.keys.contains { SyncSpace.groupOnlyTables.contains($0.table) })
        XCTAssertNil(b.title(aMine))
        XCTAssertNil(a.title(bMine))
        XCTAssertEqual(b.personal.allRows(), bPersonalBefore)
        XCTAssertTrue(b.personal.skippedRows.isEmpty)
    }
}
