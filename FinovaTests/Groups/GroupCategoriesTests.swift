//
//  GroupCategoriesTests.swift
//  FinovaTests
//
//  Family groups 7.2: custom categories in a group. The bug seen on two phones: member B used a
//  custom category in a group transaction, owner A's details said "unknown" (the category row was
//  personal only). Now a group has its own category rows (same key, `shared_group_id`,
//  `created_by_uid`), they sync in the group space, and personal rows are never touched.
//

import CloudKit
import XCTest
@testable import Finova

/// One group zone in "iCloud", stamping every save with the saver (as CloudKit does).
private final class StampedZone {
    let inner = MergingFakeCloud()
    private(set) var savers: [SyncRowKey: String] = [:]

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

private final class StampedZoneView: GroupZoneCloud {
    let zone: StampedZone
    let saver: String
    init(_ zone: StampedZone, saver: String) { self.zone = zone; self.saver = saver }
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws { try zone.push(changes, saver: saver, device: device) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try zone.pull(after: token, limit: limit) }
    var zoneWasDeleted: Bool { false }
    func clearFlags() {}
    func beginRun() {}
}

final class GroupCategoriesTests: XCTestCase {

    private final class Phone {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let cloudId: String
        var zone: StampedZone?
        lazy var controller = GroupSyncController(
            db: db, backend: nil, backup: { _ in true }, cloudIdentity: { [cloudId] in cloudId },
            makeCloud: { [unowned self] _ in StampedZoneView(self.zone!, saver: self.cloudId) })

        init(id: String, account: String, cloudId: String) {
            self.account = account
            deviceId = id
            self.cloudId = cloudId
            path = FileManager.default.temporaryDirectory.appendingPathComponent("GroupCategories-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
        }

        func reach(_ groupId: String, _ zone: StampedZone, owner: String?) {
            self.zone = zone
            GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: owner ?? CKCurrentUserDefaultName),
                                         account: account, db: db)
        }

        @discardableResult
        func sync(_ groupId: String) throws -> SyncRunReport {
            try controller.run(try XCTUnwrap(GroupLocalStore.zone(groupId: groupId, account: account, db: db)), account: account)
        }

        /// A personal custom category of this login. Returns its key.
        @discardableResult
        func addPersonalCategory(_ name: String, icon: String = "lucide_iconDog", color: Int = 3) -> String {
            let uuid = UUID().uuidString.lowercased()
            let key = "custom_" + uuid
            XCTAssertTrue(db.runStatement("""
                INSERT INTO Categories (key, uuid, is_builtin, name, icon_asset, color_index, sort_order, user_id)
                VALUES (?, ?, 0, ?, ?, ?, 40, ?);
                """, [key, uuid, name, icon, color, account]))
            return key
        }

        func addGroupTransaction(_ title: String, category: String, group: String) -> String {
            let uuid = UUID().uuidString
            XCTAssertTrue(db.runStatement("""
                INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id,
                                          shared_group_id, created_by_uid)
                VALUES (?, ?, ?, 'expense', 4200, ?, ?, ?, ?, ?);
                """, [uuid, title, category, 1_790_000_000, Date(timeIntervalSince1970: 1_790_000_000).monthAnchor,
                      account, group, account]))
            return uuid
        }

        func catalog(group: String?) -> CategoryCatalog {
            CategoryCatalog(repository: CategoryRepository(db: db, user: { [account] in account }, group: { group }))
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var a: Phone!   // owner
    private var b: Phone!   // member, Member default
    private let g1 = "group-cats"
    private var savedShared: ActiveSpace!
    private var savedUid: String?
    private var suite: String!

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        a = Phone(id: "0000000a", account: "acct-a-\(UUID().uuidString)", cloudId: "_ana")
        b = Phone(id: "0000000b", account: "acct-b-\(UUID().uuidString)", cloudId: "_bruno")
        savedShared = ActiveSpace.shared
        savedUid = UIDUserDefaultsManager.shared.currentUserUID
        suite = "GroupCategoriesTests-\(UUID().uuidString)"
    }

    override func tearDown() {
        ActiveSpace.shared = savedShared
        UIDUserDefaultsManager.shared.currentUserUID = savedUid
        UserDefaults().removePersistentDomain(forName: suite)
        TransactionRepository.invalidateCache()
        a.remove()
        b.remove()
        a = nil
        b = nil
        super.tearDown()
    }

    @discardableResult
    private func makeGroup(bPermissions: GroupPermissions = .memberDefault) -> FamilyGroup {
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [a.deviceId]
        group.members[0].cloudId = a.cloudId
        group.members.append(GroupMember(uid: b.account, name: "Bruno", permissions: bPermissions,
                                         joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: [b.deviceId], cloudId: b.cloudId))
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account, zoneOwner: CKCurrentUserDefaultName))
        return group
    }

    /// A and B both in the group, both fully pulled.
    private func joinedZone(bPermissions: GroupPermissions = .memberDefault) throws -> StampedZone {
        let zone = StampedZone()
        makeGroup(bPermissions: bPermissions)
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)
        XCTAssertTrue(b.controller.isHydrated(groupId: g1, account: b.account))
        return zone
    }

    /// The app's own ActiveSpace on a test phone, with `group` picked.
    private func activate(_ phone: Phone, group: String?) {
        let defaults = UserDefaults(suiteName: suite)!
        UIDUserDefaultsManager.shared.currentUserUID = phone.account
        ActiveSpace.shared = ActiveSpace(db: phone.db, defaults: defaults, account: { [account = phone.account] in account },
                                         isHydrated: { _, _ in true })
        if let group { XCTAssertTrue(ActiveSpace.shared.switchTo(.group(group))) }
    }

    // MARK: - The bug from the two phones

    func testOwnerSeesTheMembersCustomCategoryInAGroupTransaction() throws {
        let zone = try joinedZone()
        let pets = b.addPersonalCategory("Pets")
        let tx = b.addGroupTransaction("Vet", category: pets, group: g1)
        try b.sync(g1)

        // The zone holds a GROUP copy of the category, made by B, not B's personal row.
        let copyUuid = GroupCategoryCopies.copyUuid(groupId: g1, key: pets)
        let cloudCopy = try XCTUnwrap(zone.row(SyncRowKey(table: "categories", id: copyUuid)))
        XCTAssertEqual(cloudCopy.values["name"], .text("Pets"))
        XCTAssertEqual(cloudCopy.values[GroupWire.createdBy], .text(b.account))
        let personalUuid = try XCTUnwrap(b.scalar("SELECT uuid FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [pets]) as? String)
        XCTAssertNil(zone.row(SyncRowKey(table: "categories", id: personalUuid)), "personal rows never go to the group")

        try a.sync(g1)
        XCTAssertEqual(a.scalar("SELECT category FROM Transactions WHERE uuid = ?;", [tx]) as? String, pets)
        XCTAssertEqual(a.controller.status(groupId: g1)?.refusedFields, 0, "the guard accepts B's copy")
        let groupCatalog = a.catalog(group: g1)
        XCTAssertEqual(groupCatalog.displayName(for: TransactionCategory(key: pets)), "Pets")
        XCTAssertEqual(groupCatalog.iconName(for: TransactionCategory(key: pets)), "lucide_iconDog")
        XCTAssertTrue(groupCatalog.pickable().contains(TransactionCategory(key: pets)), "the group's picker offers it")
        // Read anywhere on A's phone (a published copy, a list in another space): still its name.
        XCTAssertEqual(a.catalog(group: nil).displayName(for: TransactionCategory(key: pets)), "Pets")
        XCTAssertFalse(a.catalog(group: nil).pickable().contains(TransactionCategory(key: pets)),
                       "A's personal picker does not offer a group category")
    }

    func testBsPersonalRowIsNeverChangedAndBothRowsLiveSideBySide() throws {
        _ = try joinedZone()
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        let before = b.db.queryRows("SELECT * FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [pets])
        try b.sync(g1)

        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Categories WHERE key = ? AND user_id = ?;", [pets, b.account]) as? Int, 2,
                       "the same user and key: one personal row and one group row")
        let after = b.db.queryRows("SELECT * FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [pets])
        XCTAssertEqual(before.count, 1)
        XCTAssertEqual(after.count, 1)
        for column in ["uuid", "name", "icon_asset", "color_index", "is_deleted", "is_hidden", "updated_at"] {
            XCTAssertEqual("\(before[0][column] ?? "nil")", "\(after[0][column] ?? "nil")", column)
        }
        // B's personal list is as before: the group copy is not in it.
        XCTAssertEqual(b.catalog(group: nil).allEntries.filter { $0.category.key == pets }.map(\.groupId), [nil])

        // Renaming the personal category does not reach the group copy, and the reverse.
        let personal = b.catalog(group: nil)
        try personal.update(TransactionCategory(key: pets), name: "Bichos", iconAsset: nil, colorIndex: nil)
        XCTAssertEqual(b.scalar("SELECT name FROM Categories WHERE key = ? AND shared_group_id = ?;", [pets, g1]) as? String, "Pets")
    }

    func testAViewOnlyMemberMakesNoCopy() throws {
        _ = try joinedZone(bPermissions: .viewOnly)
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 0)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Categories WHERE shared_group_id = ?;", [g1]) as? Int, 0)
    }

    func testNoCopyBeforeTheFirstFullPull() throws {
        makeGroup()
        let zone = StampedZone()
        // B reaches the zone but its pull fails: the store is not hydrated, the run makes no copy.
        b.reach(g1, zone, owner: "_ana")
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        XCTAssertFalse(GroupSpaceStore.syncStore(db: b.db, account: b.account, groupId: g1).firstPullDone)
        // The rule the controller follows: ensure runs only when `firstPullDone`. B has no group row
        // yet, so the copy step itself refuses too (no group to judge against).
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 0)
    }

    func testADeletedGroupCategoryIsNotBroughtBack() throws {
        _ = try joinedZone()
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 1)
        XCTAssertTrue(b.db.runStatement("UPDATE Categories SET is_deleted = 1 WHERE shared_group_id = ? AND key = ?;", [g1, pets]))
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 0)
        XCTAssertEqual(b.scalar("SELECT is_deleted FROM Categories WHERE shared_group_id = ? AND key = ?;", [g1, pets]) as? Int, 1)
    }

    func testBuiltInsAndAnotherMembersKeysGetNoCopy() throws {
        _ = try joinedZone()
        _ = b.addGroupTransaction("Market", category: "market", group: g1)
        _ = b.addGroupTransaction("Ana's", category: "custom_someone-elses", group: g1)
        XCTAssertEqual(GroupCategoryCopies.missingKeys(groupId: g1, db: b.db), ["custom_someone-elses"])
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 0,
                       "only the member who has the category adds its copy")
    }

    // MARK: - Pickers and new categories in a group

    func testANewCategoryMadeInAGroupIsTheGroupsAndSyncs() throws {
        let zone = try joinedZone()
        activate(b, group: g1)
        let catalog = b.catalog(group: g1)
        let made = try catalog.create(name: "Feira", iconAsset: nil, colorIndex: 2)

        let entry = try XCTUnwrap(catalog.entry(for: made))
        XCTAssertEqual(entry.groupId, g1)
        XCTAssertEqual(entry.createdBy, b.account)
        XCTAssertNil(b.scalar("SELECT 1 FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [made.key]),
                     "no personal row")
        XCTAssertFalse(b.catalog(group: nil).pickable().contains(made))

        try b.sync(g1)
        XCTAssertEqual(zone.row(SyncRowKey(table: "categories", id: entry.uuid))?.values["name"], .text("Feira"))
        try a.sync(g1)
        XCTAssertEqual(a.catalog(group: g1).displayName(for: made), "Feira")
    }

    func testAGroupsPickerShowsBuiltInsAndTheGroupsCategoriesNotPersonalOnes() throws {
        _ = try joinedZone()
        let mine = a.addPersonalCategory("Only mine")
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO Categories (key, uuid, is_builtin, name, user_id, shared_group_id, created_by_uid)
            VALUES ('custom_g', 'uuid-g', 0, 'Casa', ?, ?, ?);
            """, [b.account, g1, b.account]))
        let group = a.catalog(group: g1).pickable().map(\.key)
        XCTAssertTrue(group.contains("custom_g"))
        XCTAssertFalse(group.contains(mine))
        XCTAssertTrue(group.contains("market"))
        let personal = a.catalog(group: nil).pickable().map(\.key)
        XCTAssertTrue(personal.contains(mine))
        XCTAssertFalse(personal.contains("custom_g"))
    }

    func testAMemberMayNotRenameAnotherMembersGroupCategory() throws {
        _ = try joinedZone()
        XCTAssertTrue(b.db.runStatement("""
            INSERT INTO Categories (key, uuid, is_builtin, name, user_id, shared_group_id, created_by_uid)
            VALUES ('custom_a', 'uuid-a', 0, 'Aluguel', ?, ?, ?);
            """, [a.account, g1, a.account]))
        activate(b, group: g1)
        let catalog = b.catalog(group: g1)
        XCTAssertThrowsError(try catalog.update(TransactionCategory(key: "custom_a"), name: "Mine", iconAsset: nil, colorIndex: nil)) {
            guard case CategoryError.groupDenied(let denied)? = $0 as? CategoryError else { return XCTFail("\($0)") }
            XCTAssertEqual(denied.denial, .noPermission)
        }
        XCTAssertEqual(b.scalar("SELECT name FROM Categories WHERE uuid = 'uuid-a';") as? String, "Aluguel")
        XCTAssertThrowsError(try catalog.delete(TransactionCategory(key: "custom_a")))
    }

    func testTheGuardRefusesACategoryEditByAMemberWithoutTheSwitch() throws {
        let zone = try joinedZone()
        // A (owner) makes a group category; B edits it on B's phone and sends it.
        activate(a, group: g1)
        let rent = try a.catalog(group: g1).create(name: "Aluguel", iconAsset: nil, colorIndex: nil)
        try a.sync(g1)
        try b.sync(g1)
        let uuid = try XCTUnwrap(b.scalar("SELECT uuid FROM Categories WHERE key = ? AND shared_group_id = ?;", [rent.key, g1]) as? String)
        XCTAssertTrue(b.db.runStatement("UPDATE Categories SET name = 'Hacked' WHERE uuid = ?;", [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.scalar("SELECT name FROM Categories WHERE uuid = ?;", [uuid]) as? String, "Aluguel")
        XCTAssertEqual(zone.row(SyncRowKey(table: "categories", id: uuid))?.values["name"], .text("Aluguel"),
                       "the owner sent the allowed name back")
    }

    func testAFullAccessMemberMayRenameAnotherMembersGroupCategory() throws {
        let zone = try joinedZone(bPermissions: .fullAccess)
        activate(a, group: g1)
        let rent = try a.catalog(group: g1).create(name: "Aluguel", iconAsset: nil, colorIndex: nil)
        try a.sync(g1)
        try b.sync(g1)
        activate(b, group: g1)
        try b.catalog(group: g1).update(rent, name: "Aluguel da casa", iconAsset: nil, colorIndex: nil)
        try b.sync(g1)
        try a.sync(g1)
        let uuid = try XCTUnwrap(a.scalar("SELECT uuid FROM Categories WHERE key = ? AND shared_group_id = ?;", [rent.key, g1]) as? String)
        XCTAssertEqual(a.scalar("SELECT name FROM Categories WHERE uuid = ?;", [uuid]) as? String, "Aluguel da casa")
        XCTAssertEqual(zone.row(SyncRowKey(table: "categories", id: uuid))?.values["name"], .text("Aluguel da casa"))
        XCTAssertEqual(a.controller.status(groupId: g1)?.refusedFields, 0)
    }

    // MARK: - One merged record

    /// CloudKit keeps one merged record per row. Cadu's phone pulls for the first time and gets
    /// Ana's new row and Bruno's later edit in one record: the row lands, with Bruno's amount.
    func testAPhoneThatPullsANewRowAndAnotherMembersEditAtOnceKeepsBoth() throws {
        let zone = StampedZone()
        makeGroup(bPermissions: .fullAccess)
        let c = Phone(id: "0000000c", account: "acct-c-\(UUID().uuidString)", cloudId: "_cadu")
        defer { c.remove() }
        XCTAssertTrue(GroupSpaceStore.saveMember(GroupMember(uid: c.account, name: "Cadu", joinedAt: Date(timeIntervalSince1970: 1_790_000_200),
                                               deviceIds: [c.deviceId], cloudId: c.cloudId),
                                   groupId: g1, db: a.db, account: a.account))
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)
        let vet = a.addGroupTransaction("Vet", category: "healthcare", group: g1)
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET amount = 9900 WHERE uuid = ?;", [vet]))
        try b.sync(g1)

        c.reach(g1, zone, owner: "_ana")
        try c.sync(g1)
        XCTAssertEqual(c.scalar("SELECT amount FROM Transactions WHERE uuid = ?;", [vet]) as? Int, 9900)
        XCTAssertEqual(c.scalar("SELECT created_by_uid FROM Transactions WHERE uuid = ?;", [vet]) as? String, a.account)
        XCTAssertEqual(c.controller.status(groupId: g1)?.refusedFields, 0)
    }

    // MARK: - Start from my personal data, leaving

    func testStartFromMyPersonalDataBringsTheCustomCategoriesItUses() throws {
        makeGroup()
        let used = a.addPersonalCategory("Pets")
        let unused = a.addPersonalCategory("Never used")
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id)
            VALUES ('p1', 'Vet', ?, 'expense', 100, 1790000000, ?, ?);
            """, [used, Date(timeIntervalSince1970: 1_790_000_000).monthAnchor, a.account]))
        let summary = try GroupPersonalCopy.copyRows(groupId: g1, account: a.account, db: a.db)
        XCTAssertEqual(summary.categories, 1)
        XCTAssertEqual(a.scalar("SELECT name FROM Categories WHERE key = ? AND shared_group_id = ?;", [used, g1]) as? String, "Pets")
        XCTAssertNil(a.scalar("SELECT 1 FROM Categories WHERE key = ? AND shared_group_id = ?;", [unused, g1]))
        XCTAssertEqual(a.scalar("SELECT COUNT(*) FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [used]) as? Int, 1)
    }

    func testLeavingAGroupRemovesItsCategoriesAndKeepsPersonalOnes() throws {
        _ = try joinedZone()
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        try b.sync(g1)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Categories WHERE shared_group_id = ?;", [g1]) as? Int, 1)

        try GroupLocalStore.removeGroupLocally(groupId: g1, account: b.account, db: b.db, backup: { _ in true }, reason: "test")
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Categories WHERE shared_group_id = ?;", [g1]) as? Int, 0)
        XCTAssertEqual(b.scalar("SELECT name FROM Categories WHERE key = ? AND shared_group_id IS NULL;", [pets]) as? String, "Pets")
    }

    func testThePersonalStoreNeverSendsAGroupCategory() throws {
        _ = try joinedZone()
        let pets = b.addPersonalCategory("Pets")
        _ = b.addGroupTransaction("Vet", category: pets, group: g1)
        XCTAssertEqual(try GroupCategoryCopies.ensure(groupId: g1, account: b.account, db: b.db), 1)
        let personal = DatabaseSyncStore(db: b.db, account: b.account, backup: { _ in true })
        let sent = personal.dirtyChanges().filter { $0.table == "categories" }.map(\.id)
        XCTAssertFalse(sent.contains(GroupCategoryCopies.copyUuid(groupId: g1, key: pets)))
        XCTAssertNil(personal.row(SyncRowKey(table: "categories", id: GroupCategoryCopies.copyUuid(groupId: g1, key: pets))))
    }
}
