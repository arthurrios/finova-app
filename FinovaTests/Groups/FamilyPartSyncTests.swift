//
//  FamilyPartSyncTests.swift
//  FinovaTests
//
//  Private family sharing between phones: each limited person's own part of an iCloud group, filled and read
//  by the real sync (`GroupSyncController`, `FamilyPartService`). CloudKit can not run in tests, so iCloud is
//  a fake with zones, shares, people let in and out, and records that can be taken out.
//

import CloudKit
import XCTest
@testable import Finova

/// iCloud as all phones share it. A zone is known by its name; its owner is who made it.
private final class PretendICloud {
    final class Zone {
        let owner: String
        private(set) var rows: [SyncRowKey: (row: SyncRowState, saver: String, seq: Int)] = [:]
        private var removals: [SyncRowKey: Int] = [:]
        private var seq = 0
        var invited: Set<String> = []
        var accepted: Set<String> = []
        init(owner: String) { self.owner = owner }

        func push(_ changes: [SyncChange], saver: String) {
            for change in changes {
                let key = SyncRowKey(table: change.table, id: change.id)
                seq += 1
                rows[key] = (SyncCloudRecordFormat.merge(server: rows[key]?.row ?? SyncRowState(), ours: change), saver, seq)
                removals[key] = nil
            }
        }

        func remove(_ keys: [SyncRowKey]) {
            for key in keys where rows[key] != nil {
                seq += 1
                rows[key] = nil
                removals[key] = seq
            }
        }

        func pull(after token: String?) -> SyncPullPage {
            let from = Int(token ?? "0") ?? 0
            var page = SyncPullPage(
                changes: rows.filter { $0.value.seq > from }.sorted { $0.value.seq < $1.value.seq }.map {
                    SyncChange(table: $0.key.table, id: $0.key.id, values: $0.value.row.values, clocks: $0.value.row.clocks,
                               schema: 1, savedBy: $0.value.saver)
                }, nextToken: String(seq), hasMore: false)
            page.removed = token == nil ? [] : removals.filter { $0.value > from }.map(\.key)
            return page
        }
    }

    var zones: [String: Zone] = [:]

    func open(_ name: String, as user: String) throws -> Zone {
        guard let zone = zones[name], zone.owner == user || zone.accepted.contains(user) else { throw CKError(.zoneNotFound) }
        return zone
    }
}

private final class PretendZone: GroupZoneCloud {
    let cloud: PretendICloud
    let name: String
    let user: String
    let fails: () -> Bool
    init(_ cloud: PretendICloud, name: String, user: String, fails: @escaping () -> Bool = { false }) {
        self.cloud = cloud
        self.name = name
        self.fails = fails
        self.user = user
    }
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws {
        if fails() { throw CKError(.networkFailure) }
        try cloud.open(name, as: user).push(changes, saver: user)
    }
    /// As `CloudKitSyncCloud`: a zone that is gone is a mark, not an error.
    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        guard let zone = try? cloud.open(name, as: user) else {
            zoneWasDeleted = true
            return SyncPullPage(changes: [], nextToken: token ?? "0", hasMore: false)
        }
        return zone.pull(after: token)
    }
    func removeRows(_ keys: [SyncRowKey]) throws { try cloud.open(name, as: user).remove(keys) }
    private(set) var zoneWasDeleted = false
    func clearFlags() { zoneWasDeleted = false }
    func beginRun() {}
}

private final class PretendBackend: GroupCloudBackend {
    let cloud: PretendICloud
    let user: String
    /// The next call that lets someone in, or takes them out, fails once.
    var failsOnce = false
    var listFails = false
    init(_ cloud: PretendICloud, user: String) {
        self.cloud = cloud
        self.user = user
    }
    private func id(_ name: String, _ zone: PretendICloud.Zone) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: name, ownerName: zone.owner == user ? CKCurrentUserDefaultName : zone.owner)
    }
    private func failOnce() throws {
        guard failsOnce else { return }
        failsOnce = false
        throw CKError(.networkFailure)
    }
    func currentUserRecordName() throws -> String { user }
    func createZone(_ zoneID: CKRecordZone.ID) throws {
        if cloud.zones[zoneID.zoneName] == nil { cloud.zones[zoneID.zoneName] = .init(owner: user) }
    }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws { cloud.zones[zoneID.zoneName] = nil }
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { nil }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { share }
    func leaveShare(zoneID: CKRecordZone.ID) throws { cloud.zones[zoneID.zoneName]?.accepted.remove(user) }
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] {
        if listFails { throw CKError(.networkFailure) }
        return cloud.zones.filter { $0.value.accepted.contains(user) }.map { id($0.key, $0.value) }
    }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] {
        cloud.zones.filter { $0.value.owner == user && $0.key.hasPrefix("Group-") }.map { id($0.key, $0.value) }
    }
    func ownPartZoneIDs(groupId: String) throws -> [CKRecordZone.ID] {
        cloud.zones.filter { $0.value.owner == user && FamilyParts.groupId(ofZone: $0.key) == groupId }.map { id($0.key, $0.value) }
    }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("no iCloud in tests") }
    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws {
        try failOnce()
        cloud.zones[zoneID.zoneName]?.invited.insert(userRecordName)
    }
    func acceptShare(url: URL) throws -> CKRecordZone.ID {
        guard let zone = cloud.zones[url.lastPathComponent], zone.invited.contains(user) else { throw CKError(.unknownItem) }
        zone.accepted.insert(user)
        return id(url.lastPathComponent, zone)
    }
    func groupShareURL(zoneID: CKRecordZone.ID, title: String) throws -> URL {
        URL(string: "https://www.icloud.com/share/\(zoneID.zoneName)")!
    }
    func hasAccepted(userRecordName: String, zoneID: CKRecordZone.ID) throws -> Bool {
        cloud.zones[zoneID.zoneName]?.accepted.contains(userRecordName) ?? false
    }
    func removeShareParticipant(userRecordName: String, zoneID: CKRecordZone.ID) throws {
        try failOnce()
        cloud.zones[zoneID.zoneName]?.invited.remove(userRecordName)
        cloud.zones[zoneID.zoneName]?.accepted.remove(userRecordName)
    }
}

final class FamilyPartSyncTests: XCTestCase {
    private final class Phone {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let user: String
        let backend: PretendBackend
        let controller: GroupSyncController
        let keys = MemoryGroupKeyStore()
        let google: MoveDriveUser?
        private(set) var backups: [String] = []
        /// Sending fails (no internet).
        var pushFails = false

        init(_ deviceId: String, account: String, user: String, cloud: PretendICloud, google: MoveDriveUser? = nil) {
            self.google = google
            self.deviceId = deviceId
            self.account = account
            self.user = user
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaPart-\(deviceId)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: deviceId)
            backend = PretendBackend(cloud, user: user)
            var note: (String) -> Void = { _ in }
            var fails: () -> Bool = { false }
            controller = GroupSyncController(
                db: db, backend: backend, backup: { note($0); return true }, cloudIdentity: { user },
                driveBackend: google, keys: keys, driveIdentity: { google?.me }, driveConnected: { google != nil },
                makeCloud: { [keys] target in
                    if target.isDrive, let google {
                        return DriveGroupCloud(target: target, backend: google, keys: keys, device: deviceId, seqStore: nil)
                    }
                    return PretendZone(cloud, name: target.zoneID.zoneName, user: user, fails: { fails() })
                })
            fails = { [unowned self] in self.pushFails }
            controller.familyLedgers = { [db] in FamilyLedgerReader.ledgers(groupId: $0, account: $1, withBalance: $2, db: db) }
            note = { [unowned self] in self.backups.append($0) }
        }

        /// The group in Google Drive, by the real service.
        lazy var drive = GroupDriveService(db: db, backend: { [google] in google }, keys: keys, relay: NoWakeRelay(), backup: { _ in true },
                                           runGroup: { [unowned self] in try self.controller.run($0, account: $1) },
                                           notices: NoGroupNoticeSender(), pickFiles: { _ in })

        func sync() { controller.runAll(account: account, refreshList: true) }

        @discardableResult
        func add(_ title: String, _ amount: Int, _ category: TransactionCategory = .groceries, type: String = "expense",
                 group: String) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title, category: category.key, amount: amount, type: type))
            XCTAssertTrue(db.runStatement(
                "UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE id = ?;", [group, account, account, id]))
            return value("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
        }

        func value(_ sql: String, _ bindings: [Any?] = []) -> Any? { db.queryRows(sql, bindings).first?.values.first }
        func titles(_ group: String) -> Set<String> {
            Set(db.queryRows("SELECT title FROM Transactions WHERE shared_group_id = ? AND is_deleted = 0;", [group]).compactMap { $0["title"] as? String })
        }
        func zone(_ group: String) -> String? { GroupLocalStore.zone(groupId: group, account: account, db: db)?.zoneID.zoneName }
        func remove() { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
    }

    private let group = "group-one"
    private var cloud: PretendICloud!
    private var dad: Phone!
    private var ana: Phone!
    private var extra: [Phone] = []
    private var mainZone: String { "Group-\(group)" }
    private var partZone: String { FamilyParts.zoneName(groupId: group, uid: ana.account) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        GroupOwnershipGate.ownerForTests = true
        TransactionRepository.invalidateCache()
        cloud = PretendICloud()
        dad = Phone("0000000a", account: "acct-dad-\(UUID().uuidString)", user: "_dad", cloud: cloud)
        ana = Phone("0000000b", account: "acct-ana-\(UUID().uuidString)", user: "_ana", cloud: cloud)
        // Today's group: both hold all of it.
        var family = FamilyGroup(id: group, name: "Casa", ownerUid: dad.account, ownerName: "Dad", currency: AppConfig.currencyCode,
                                 createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        family.members[0].deviceIds = [dad.deviceId]
        family.members[0].cloudId = dad.user
        family.members.append(GroupMember(uid: ana.account, name: "Ana", joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                          deviceIds: [ana.deviceId], cloudId: ana.user))
        XCTAssertTrue(GroupSpaceStore.save(family, db: dad.db, account: dad.account, zoneOwner: CKCurrentUserDefaultName))
        cloud.zones[mainZone] = .init(owner: dad.user)
        cloud.zones[mainZone]?.invited = [ana.user]
        cloud.zones[mainZone]?.accepted = [ana.user]
        try dad.add("Salary", 912_345, .salary, type: "income", group: group)
        try dad.add("Rent", 300_000, .utilities, group: group)
        try dad.add("Market", 20_000, .groceries, group: group)
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market"], "before: everyone has everything")
    }

    override func tearDown() {
        FamilyPartService.partStays = 24 * 3600
        GroupOwnershipGate.ownerForTests = nil
        TransactionRepository.invalidateCache()
        ([dad, ana] + extra).forEach { $0?.remove() }
        extra = []
        dad = nil
        ana = nil
        cloud = nil
        super.tearDown()
    }

    private func access(_ key: String = TransactionCategory.groceries.key, others: Bool = true) -> FamilyAccess {
        var access = FamilyAccess(preset: .teen)
        access.seesOthersExpenses = others
        access.setShare(.ownLimit(50_000), for: key)
        return access
    }

    /// Dad limits Ana, and the phones meet often enough for the move to end.
    private func limit(_ access: FamilyAccess? = nil) {
        XCTAssertTrue(FamilyGroupStore.save(access ?? self.access(), uid: ana.account, groupId: group, db: dad.db))
        for _ in 0..<2 { dad.sync(); ana.sync() }
        dad.sync()
    }

    private func everyText(in zone: String) -> String {
        (cloud.zones[zone]?.rows.values.map { SyncCloudRecordFormat.encodePayload($0.row.values) } ?? []).joined()
    }

    func testALimitedPersonsPhoneMovesToItsPartAndKeepsNothingElse() throws {
        limit()
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertEqual(ana.titles(group), ["Market"])
        XCTAssertFalse(everyText(in: partZone).contains("Salary"))
        XCTAssertFalse(everyText(in: partZone).contains("Rent"))
        XCTAssertFalse(everyText(in: partZone).contains("912345"))
        XCTAssertEqual(cloud.zones[mainZone]?.accepted, [], "no longer in the group's own share")
        XCTAssertEqual(cloud.zones[mainZone]?.invited, [])
        XCTAssertEqual(ana.backups.filter { $0.contains("family") || $0.contains("gone") }, [], "no copy of what they may not see")
        XCTAssertEqual(dad.titles(group), ["Salary", "Rent", "Market"])
        // Nothing left to do: the phones stay quiet.
        let before = cloud.zones.mapValues { $0.pull(after: nil).nextToken }
        for _ in 0..<3 { dad.sync(); ana.sync() }
        XCTAssertEqual(cloud.zones.mapValues { $0.pull(after: nil).nextToken }, before)
    }

    func testTheirPhoneHoldsNothingHiddenAnywhere() throws {
        limit()
        for table in ana.db.queryRows("SELECT name FROM sqlite_master WHERE type = 'table';", []).compactMap({ $0["name"] as? String }) {
            for row in ana.db.queryRows("SELECT * FROM \"\(table)\";", []) {
                let text = row.values.map { "\($0)" }.joined(separator: " ")
                XCTAssertFalse(text.contains("Salary") || text.contains("Rent"), "\(table): \(text.prefix(200))")
            }
        }
    }

    func testTheirExpenseReachesTheGroupAndOthersExpensesReachThem() throws {
        limit()
        let snack = try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync()
        dad.sync()
        XCTAssertEqual(dad.titles(group), ["Salary", "Rent", "Market", "Snack"])
        XCTAssertEqual(dad.value("SELECT created_by_uid FROM Transactions WHERE uuid = ?;", [snack]) as? String, ana.account)
        XCTAssertTrue(everyText(in: mainZone).contains("Snack"), "for the people who see everything")

        try dad.add("Bakery", 900, .groceries, group: group)
        try dad.add("Gift for Ana", 8_000, .utilities, group: group)
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market", "Snack", "Bakery"])

        // An edit and a delete of their own.
        XCTAssertTrue(ana.db.runStatement("UPDATE Transactions SET amount = 1700 WHERE uuid = ?;", [snack]))
        ana.sync()
        dad.sync()
        XCTAssertEqual(dad.value("SELECT amount FROM Transactions WHERE uuid = ?;", [snack]) as? Int, 1_700)
        XCTAssertTrue(ana.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE uuid = ?;", [snack]))
        ana.sync()
        dad.sync()
        XCTAssertFalse(dad.titles(group).contains("Snack"))
    }

    func testTheyCannotChangeSomeoneElsesExpenseOrTheirOwnLimits() throws {
        limit()
        XCTAssertTrue(ana.db.runStatement("UPDATE Transactions SET amount = 1 WHERE title = 'Market';", []))
        XCTAssertTrue(FamilyGroupStore.save(FamilyAccess(preset: .partner), uid: ana.account, groupId: group, db: ana.db))
        ana.sync()
        dad.sync()
        XCTAssertEqual(dad.value("SELECT amount FROM Transactions WHERE title = 'Market';") as? Int, 20_000)
        XCTAssertTrue(FamilyGroupStore.isLimited(uid: ana.account, groupId: group, db: dad.db))
        XCTAssertFalse(everyText(in: partZone).contains("Salary"))
    }

    func testAnExpenseHiddenLaterLeavesTheirPhone() throws {
        limit()
        let market = try XCTUnwrap(dad.value("SELECT uuid FROM Transactions WHERE title = 'Market';") as? String)
        XCTAssertTrue(FamilyGroupStore.setVisibility(false, of: market, for: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), [])
        XCTAssertFalse(everyText(in: partZone).contains("Market"))
        dad.sync()
        XCTAssertTrue(dad.titles(group).contains("Market"), "it only left Ana's phone")
        // And shown again.
        XCTAssertTrue(FamilyGroupStore.setVisibility(nil, of: market, for: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market"])
    }

    func testSeeingEverythingAgainBringsBackTheWholeGroup() throws {
        limit()
        try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync()
        XCTAssertTrue(FamilyGroupStore.save(FamilyAccess(preset: .partner), uid: ana.account, groupId: group, db: dad.db))
        for _ in 0..<3 { dad.sync(); ana.sync() }
        XCTAssertEqual(ana.zone(group), mainZone)
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market", "Snack"])
        XCTAssertNotNil(cloud.zones[partZone], "the part waits a day for their other phones")
        FamilyPartService.partStays = 0
        for _ in 0..<2 { dad.sync() }
        XCTAssertNil(cloud.zones[partZone], "the part is gone")
        XCTAssertEqual(cloud.zones[mainZone]?.accepted, [ana.user])
        // And limited once more.
        limit()
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertEqual(ana.titles(group), ["Market", "Snack"])
    }

    /// The same with nothing waiting to be sent, and a phone whose personal sync is off: only a login that
    /// holds a group is run.
    func testPartnerAgainSoonAfterTeenWithNothingToSend() throws {
        for stays in [FamilyPartService.partStays, 0] {
            FamilyPartService.partStays = stays
            XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
            dad.sync()
            ana.sync()
            XCTAssertEqual(ana.zone(group), partZone)
            XCTAssertTrue(FamilyGroupStore.save(FamilyAccess(preset: .partner), uid: ana.account, groupId: group, db: dad.db))
            for _ in 0..<2 { dad.sync() }
            XCTAssertEqual(cloud.zones[partZone] == nil, stays == 0)
            XCTAssertTrue(ana.controller.holdsGroup(account: ana.account))
            ana.controller.runAll(account: ana.account)
            XCTAssertEqual(ana.zone(group), mainZone)
            XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market"])
            XCTAssertFalse(ana.backups.contains("pre-group-gone"))
            for _ in 0..<2 { dad.sync() }
        }
    }

    /// The owner's older build deletes the part at once. What Ana's phone had not sent, and what reached only
    /// the part, both come along.
    func testAPartDeletedTooEarlyLosesNothing() throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync()
        try ana.add("Bus", 400, .groceries, group: group)
        cloud.zones[partZone] = nil
        ana.controller.runAll(account: ana.account)
        XCTAssertEqual(ana.zone(group), mainZone)
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market", "Snack", "Bus"])
        ana.sync()
        XCTAssertTrue(cloud.zones[mainZone]!.rows.values.contains { $0.row.values["title"] == .text("Bus") })
        XCTAssertTrue(cloud.zones[mainZone]!.rows.values.contains { $0.row.values["title"] == .text("Snack") })
    }

    /// The app stops right after the old copy went: the next run downloads the group and still has the row.
    func testAMoveThatStopsHalfWayLosesNothing() throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        try ana.add("Bus", 400, .groceries, group: group)
        cloud.zones[partZone] = nil
        ana.pushFails = true
        ana.controller.runAll(account: ana.account)
        XCTAssertEqual(ana.zone(group), mainZone)
        ana.pushFails = false
        for _ in 0..<2 { ana.controller.runAll(account: ana.account) }
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market", "Bus"])
        XCTAssertTrue(cloud.zones[mainZone]!.rows.values.contains { $0.row.values["title"] == .text("Bus") })
    }

    /// No answer about where the group is must never remove it.
    func testAFailedListNeverRemovesTheGroup() throws {
        limit()
        cloud.zones[partZone] = nil
        ana.backend.listFails = true
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market"])
        XCTAssertEqual(ana.zone(group), partZone)
    }

    /// A phone that lost the group keeps looking, and it comes back by itself. Not after the two weeks.
    func testALostGroupComesBackByItself() throws {
        cloud.zones[mainZone]?.accepted = []
        ana.sync()
        XCTAssertNil(ana.zone(group))
        XCTAssertTrue(ana.controller.holdsGroup(account: ana.account))
        XCTAssertFalse(GroupLocalStore.looksForLostGroup(account: ana.account, db: ana.db, now: Date(timeIntervalSinceNow: 15 * 86_400)))
        cloud.zones[mainZone]?.accepted = [ana.user]
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market"])
        XCTAssertFalse(GroupLocalStore.looksForLostGroup(account: ana.account, db: ana.db))
        // A phone that lost it before this build: only the group its screens were on is known.
        ana.db.runStatement("DELETE FROM SyncState WHERE key = ?;", ["group_zone:\(ana.account):\(group)"])
        XCTAssertFalse(ana.controller.holdsGroup(account: ana.account))
        ana.controller.shownGroup = { [group] _ in group }
        XCTAssertTrue(ana.controller.holdsGroup(account: ana.account))
    }

    /// Back and forth, with the phones meeting at every point in between.
    func testAnyOrderOfChangesEndsInTheRightPlace() throws {
        for pattern in 0..<32 {
            for step in 0..<4 {
                let access = step % 2 == 0 ? self.access() : FamilyAccess(preset: .partner)
                XCTAssertTrue(FamilyGroupStore.save(access, uid: ana.account, groupId: group, db: dad.db))
                dad.sync()
                if pattern & (1 << step) != 0 { ana.controller.runAll(account: ana.account) }
                if pattern & 16 != 0 { dad.sync() }
            }
            for _ in 0..<3 { ana.controller.runAll(account: ana.account); dad.sync() }
            XCTAssertEqual(ana.zone(group), mainZone, "pattern \(pattern)")
            XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market"], "pattern \(pattern)")
            limit()
            XCTAssertEqual(ana.zone(group), partZone, "pattern \(pattern)")
            XCTAssertEqual(ana.titles(group), ["Market"], "pattern \(pattern)")
            XCTAssertEqual(cloud.zones[mainZone]?.accepted, [], "pattern \(pattern)")
        }
    }

    /// The full sync screen: one start, one end, whatever happens inside.
    func testAMoveAndASaveShowTheirSteps() throws {
        var steps: [SyncProgress] = []
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.controller.onProgress = { steps.append($0) }
        XCTAssertNil(dad.controller.runForSave(groupId: group, account: dad.account))
        XCTAssertEqual(steps.first, .started(firstSync: true))
        XCTAssertEqual(steps.last, .finished)
        XCTAssertEqual(steps.filter { $0 == .finished }.count, 1)
        XCTAssertTrue(steps.contains { if case .sending(let sent, let total) = $0 { return sent == total && total > 0 } else { return false } })
        steps = []
        dad.sync()
        XCTAssertEqual(steps, [], "a normal run shows nothing")
        ana.controller.onProgress = { steps.append($0) }
        ana.sync()
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertEqual(steps.first, .started(firstSync: true))
        XCTAssertEqual(steps.last, .finished)
        XCTAssertEqual(steps.filter { $0 == .started(firstSync: true) }.count, 1)
        steps = []
        ana.sync()
        XCTAssertEqual(steps, [])
    }

    /// Save waits for iCloud, says when it did not work, and never longer than the limit.
    func testSaveWaitsUntilEverythingIsSent() async throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        try dad.add("Bakery", 900, .groceries, group: group)
        dad.pushFails = true
        let failed = await dad.controller.sendSavedAccess(groupId: group, account: dad.account)
        XCTAssertEqual(failed, .offline)
        dad.pushFails = false
        let sent = await dad.controller.sendSavedAccess(groupId: group, account: dad.account)
        XCTAssertNil(sent)
        XCTAssertNotNil(cloud.zones[partZone])
        let started = Date()
        let slow = await dad.controller.sendSavedAccess(groupId: group, account: dad.account, limit: 0.2) { Thread.sleep(forTimeInterval: 1) }
        XCTAssertNil(slow)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.9)
        try await Task.sleep(nanoseconds: 1_500_000_000)  // the run ends before the phones are removed
    }

    func testAHiddenSyncScreenStaysAwayUntilTheNextRun() {
        var shown: [SyncProgressDisplay?] = []
        let screen = GroupSyncScreen { shown.append($0) }
        screen.handle(.started(firstSync: true))
        XCTAssertNotNil(shown.last ?? nil)
        screen.hide()
        screen.handle(.sending(sent: 1, total: 2))
        XCTAssertEqual(shown.count, 2)
        XCTAssertNil(shown[1])
        screen.handle(.finished)
        screen.handle(.started(firstSync: true))
        XCTAssertNotNil(shown.last ?? nil)
    }

    /// Arthur, 2027-01-01: Partner, then Teen, then Partner again before Dad's phone had seen that Ana's
    /// phone took its part. The part went at once, and with it the group on Ana's phone.
    func testPartnerAgainSoonAfterTeenKeepsTheGroup() throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.zone(group), partZone)
        try ana.add("Snack", 1_500, .groceries, group: group)  // not sent yet
        XCTAssertTrue(FamilyGroupStore.save(FamilyAccess(preset: .partner), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        // A normal run of Ana's phone: no fresh list of zones.
        for _ in 0..<2 { ana.controller.runAll(account: ana.account); dad.sync() }
        XCTAssertEqual(ana.zone(group), mainZone)
        XCTAssertEqual(ana.titles(group), ["Salary", "Rent", "Market", "Snack"])
        XCTAssertTrue(dad.titles(group).contains("Snack"))
    }

    func testAnExpenseMadeDuringTheMoveIsNotLost() throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        try ana.add("Snack", 1_500, .groceries, group: group)
        for _ in 0..<3 { ana.sync(); dad.sync() }
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertTrue(dad.titles(group).contains("Snack"))
        XCTAssertTrue(ana.titles(group).contains("Snack"))
    }

    func testAFailedCallIsTriedAgain() throws {
        dad.backend.failsOnce = true
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        XCTAssertEqual(ana.zone(group), mainZone)
        for _ in 0..<2 { dad.sync(); ana.sync() }
        dad.backend.failsOnce = true
        for _ in 0..<2 { dad.sync(); ana.sync() }
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertEqual(cloud.zones[mainZone]?.accepted, [])
    }

    func testTheOwnersOtherPhoneFillsThePartToo() throws {
        let tablet = Phone("0000000c", account: dad.account, user: dad.user, cloud: cloud)
        extra = [tablet]
        tablet.sync()
        dad.sync()
        limit()
        for _ in 0..<2 { tablet.sync(); dad.sync() }
        try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync()
        tablet.sync()
        XCTAssertTrue(tablet.titles(group).contains("Snack"))
        try tablet.add("Bakery", 900, .groceries, group: group)
        tablet.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market", "Snack", "Bakery"])
        dad.sync()
        XCTAssertEqual(dad.titles(group), tablet.titles(group))
    }

    func testTheirOtherPhoneFollows() throws {
        let ipad = Phone("0000000d", account: ana.account, user: ana.user, cloud: cloud)
        extra = [ipad]
        ipad.sync()
        dad.sync()
        XCTAssertEqual(ipad.titles(group), ["Salary", "Rent", "Market"])
        limit()
        ipad.sync()
        XCTAssertEqual(ipad.zone(group), partZone)
        XCTAssertEqual(ipad.titles(group), ["Market"])
    }

    func testRemovingALimitedPersonDeletesTheirPart() throws {
        limit()
        XCTAssertTrue(dad.db.runStatement("UPDATE FamilyGroupMembers SET is_removed = 1 WHERE uid = ?;", [ana.account]))
        dad.sync()
        XCTAssertNil(cloud.zones[partZone])
        ana.sync()
        XCTAssertNil(ana.zone(group))
        XCTAssertEqual(ana.titles(group), [])
        XCTAssertEqual(dad.titles(group), ["Salary", "Rent", "Market"])
    }

    func testSomeoneWhoSeesEverythingIsNotTouched() throws {
        let mom = Phone("0000000e", account: "acct-mom-\(UUID().uuidString)", user: "_mom", cloud: cloud)
        extra = [mom]
        var family = try XCTUnwrap(GroupSpaceStore.load(groupId: group, db: dad.db))
        family.members.append(GroupMember(uid: mom.account, name: "Mom", joinedAt: Date(timeIntervalSince1970: 1_790_000_200),
                                          deviceIds: [mom.deviceId], cloudId: mom.user))
        XCTAssertTrue(GroupSpaceStore.save(family, db: dad.db, account: dad.account, zoneOwner: CKCurrentUserDefaultName))
        cloud.zones[mainZone]?.accepted.insert(mom.user)
        dad.sync()
        mom.sync()
        limit()
        try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync()
        dad.sync()
        mom.sync()
        XCTAssertEqual(mom.zone(group), mainZone)
        XCTAssertEqual(mom.titles(group), ["Salary", "Rent", "Market", "Snack"])
        XCTAssertEqual(cloud.zones[mainZone]?.accepted, [mom.user])
    }

    func testWhatTheirCardShowsIsWorkedOutOnTheOwnersPhone() throws {
        var mine = access()
        mine.seesBalance = true
        limit(mine)
        let view = FamilyGroupStore.partView(groupId: group, db: ana.db).months[FamilyPartView.monthKey(Date())]
        XCTAssertEqual(view?.forecast, 912_345 - 300_000 - 20_000)
        XCTAssertEqual(view?.balance, 912_345 - 300_000 - 20_000)
        XCTAssertNil(FamilyGroupStore.partView(groupId: group, db: dad.db).months.first, "only the part carries it")
    }

    // MARK: - What the screens read

    private func space(_ phone: Phone) -> ActiveSpace {
        let space = ActiveSpace(db: phone.db, defaults: UserDefaults(suiteName: "FamilyPartSyncTests-\(UUID().uuidString)")!,
                                account: { phone.account }, isHydrated: { _, _ in true })
        XCTAssertTrue(space.switchTo(.group(group)))
        return space
    }

    func testTheirScreensReadOnlyTheirPart() throws {
        let anas = space(ana)
        XCTAssertNil(FamilySpace.load(anas), "nobody is limited yet")
        limit()
        try ana.add("Snack", 1_500, .groceries, group: group)
        XCTAssertEqual(anas.current, .group(group), "the move never throws them out of the group")

        let part = try XCTUnwrap(FamilySpace.load(anas))
        XCTAssertTrue(FamilySpace.isLimited(anas))
        XCTAssertTrue(part.hasArrived)
        XCTAssertEqual(part.ownerName, "Dad")
        // The limit needs the allocation in the group, which this month does not have.
        XCTAssertEqual(part.view(Date()).limits, [])
        XCTAssertNil(part.card(Date()).balance)
        XCTAssertNil(part.card(Date()).forecast)
        XCTAssertNil(part.detail(TransactionCategory.utilities.key, month: Date()), "not even the name")

        let dads = space(dad)
        XCTAssertFalse(FamilySpace.isLimited(dads))
        XCTAssertNil(FamilySpace.load(dads))
    }

    func testTheirLimitCountsTheirOwnExpensesAtOnce() throws {
        let month = Date().monthAnchor
        XCTAssertTrue(dad.db.runStatement("""
            INSERT INTO BudgetAllocations (month_date, category_key, allocated_amount, is_recurring, shared_group_id)
            VALUES (?, ?, 120000, 0, ?);
            """, [month, TransactionCategory.groceries.key, group]))
        limit()
        try ana.add("Snack", 1_500, .groceries, group: group)
        let part = try XCTUnwrap(FamilySpace.load(space(ana)))
        let limit = try XCTUnwrap(part.view(Date()).limits.first)
        XCTAssertEqual([limit.limit, limit.used], [50_000, 1_500], "Dad's Market is not Ana's")
        let card = part.card(Date())
        XCTAssertEqual([card.limit, card.used], [50_000, 1_500])
        let detail = part.detail(TransactionCategory.groceries.key, month: Date())
        XCTAssertEqual(detail?.amounts, .own(limit: 50_000, used: 1_500))
        XCTAssertEqual(detail?.parts, [], "how it is divided is not theirs to see")
    }

    func testBeforeThePartArrivesTheScreensWait() throws {
        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: ana.db))
        let part = try XCTUnwrap(FamilySpace.load(space(ana)))
        XCTAssertFalse(part.hasArrived)
        XCTAssertTrue(part.view(Date()).isSettingUp)
    }

    func testTheOwnersChoicesWaitForSave() async throws {
        let store = try XCTUnwrap(GroupFamilyStore(groupId: group, account: dad.account, db: dad.db))
        XCTAssertTrue(store.mayLimit)
        XCTAssertEqual(store.plan.owner.id, dad.account)
        XCTAssertEqual(store.plan.invited.map(\.id), [ana.account])
        XCTAssertTrue(store.changed.isEmpty)
        store.update { $0.setPreset(.teen, for: self.ana.account) }
        store.update { $0.updateAccess(of: self.ana.account) { $0.setShare(.ownLimit(7_000), for: "groceries") } }
        XCTAssertEqual(store.newlyLimited.map(\.id), [ana.account])
        XCTAssertNil(FamilyGroupStore.member(ana.account, groupId: group, db: dad.db)?.access, "one tap moves nobody's phone")
        store.discard()
        XCTAssertTrue(store.changed.isEmpty)

        store.update { $0.setPreset(.teen, for: self.ana.account) }
        try await store.save()
        XCTAssertTrue(store.changed.isEmpty)
        XCTAssertTrue(FamilyGroupStore.isLimited(uid: ana.account, groupId: group, db: dad.db))
        store.update { $0.updateAccess(of: self.ana.account) { $0.canAdd = false } }
        XCTAssertEqual(store.changed.count, 1)
        XCTAssertTrue(store.newlyLimited.isEmpty, "the warning is only for the first time")

        // Only the owner chooses.
        XCTAssertFalse(try XCTUnwrap(GroupFamilyStore(groupId: group, account: ana.account, db: ana.db)).mayLimit)
    }

    // MARK: - Alerts

    private final class Spy: GroupActivityPosting {
        var told: [String] = []
        func post(_ notices: [GroupActivityNotice]) { told += notices.map { $0.headline ?? $0.body } }
    }

    private func listen(_ phone: Phone) -> (spy: Spy, notifier: GroupActivityNotifier) {
        let spy = Spy()
        let notifier = GroupActivityNotifier(db: phone.db, poster: spy, shownRows: { [] }, keepInList: { _ in })
        phone.controller.onChanges = { notifier.handle($0) }
        return (spy, notifier)
    }

    func testTheirAlertsSayOnlyWhatTheyMaySee() throws {
        XCTAssertTrue(dad.db.runStatement("""
            INSERT INTO BudgetAllocations (month_date, category_key, allocated_amount, is_recurring, shared_group_id)
            VALUES (?, ?, 120000, 0, ?);
            """, [Date().monthAnchor, TransactionCategory.groceries.key, group]))
        let (spy, notifier) = listen(ana)
        var access = access()
        access.setAlert(.activity, true)
        limit(access)
        XCTAssertEqual(spy.told, [], "the move itself is not news")

        try dad.add("Bakery", 900, .groceries, group: group)
        try dad.add("Secret", 8_000, .utilities, group: group)
        dad.sync()
        ana.sync()
        XCTAssertEqual(spy.told.count, 1, "\(spy.told)")
        XCTAssertFalse(spy.told.joined().contains("Secret"))

        // Their own expense, at once and once.
        spy.told = []
        try ana.add("Shoes", 45_000, .groceries, group: group)
        notifier.checkFamily(groupId: group, account: ana.account)
        notifier.checkFamily(groupId: group, account: ana.account)
        XCTAssertEqual(spy.told.count, 1, "\(spy.told)")
        ana.sync()
        dad.sync()
        ana.sync()
        XCTAssertEqual(spy.told.count, 1, "\(spy.told)")

        // A new limit, then everything off.
        spy.told = []
        access.setShare(.ownLimit(90_000), for: TransactionCategory.groceries.key)
        XCTAssertTrue(FamilyGroupStore.save(access, uid: ana.account, groupId: group, db: dad.db))
        dad.sync()
        ana.sync()
        XCTAssertEqual(spy.told.count, 1, "\(spy.told)")
        spy.told = []
        access.setAlerts(false)
        access.setShare(.ownLimit(10_000), for: TransactionCategory.groceries.key)
        XCTAssertTrue(FamilyGroupStore.save(access, uid: ana.account, groupId: group, db: dad.db))
        try dad.add("Cake", 900, .groceries, group: group)
        dad.sync()
        ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market", "Bakery", "Shoes", "Cake"])
        XCTAssertEqual(spy.told, [])
    }

    func testNewsAboutOthersIsOffUntilTheOwnerTurnsItOn() throws {
        let (spy, _) = listen(ana)
        limit()
        try dad.add("Bakery", 900, .groceries, group: group)
        dad.sync()
        ana.sync()
        XCTAssertTrue(ana.titles(group).contains("Bakery"))
        XCTAssertEqual(spy.told, [])
    }

    func testBeforeTheMoveAnAlertHidesWhatTheyMayNotSee() throws {
        let (spy, _) = listen(ana)
        var access = access()
        access.setAlert(.activity, true)
        XCTAssertTrue(FamilyGroupStore.save(access, uid: ana.account, groupId: group, db: ana.db))
        try dad.add("Secret", 8_000, .utilities, group: group)
        let secret = try XCTUnwrap(dad.value("SELECT uuid FROM Transactions WHERE title = 'Secret';") as? String)
        let key = SyncRowKey(table: "transactions", id: secret)
        let row = SyncRowState(values: ["title": .text("Secret"), "category": .text(TransactionCategory.utilities.key),
                                        "type": .text("expense"), "amount": .int(8_000), "date": .int(1_798_000_000),
                                        GroupWire.createdBy: .text(dad.account)], clocks: [:])
        var run = GroupRunChanges(groupId: group, account: ana.account, changed: [key], makers: [key: dad.account], wasFirstPull: false)
        run.after = [key: row]
        ana.controller.onChanges?(run)
        XCTAssertEqual(spy.told, [])
    }

    func testOneExpenseIsHiddenAtOnceAndNeverDeleted() throws {
        let store = try XCTUnwrap(GroupFamilyStore(groupId: group, account: dad.account, db: dad.db))
        let market = try XCTUnwrap(store.ledger.entries.first { $0.title == "Market" })
        store.setVisibility(false, of: market.id, for: ana.account)
        XCTAssertEqual(FamilyGroupStore.visibility(groupId: group, db: dad.db), [market.id: [ana.account: false]])
        XCTAssertEqual(store.ledger(in: Date()).entries.first { $0.id == market.id }?.visibility, [ana.account: false])
        XCTAssertEqual(try XCTUnwrap(GroupFamilyStore(groupId: group, account: dad.account, db: dad.db))
            .ledger(in: Date()).entries.first { $0.id == market.id }?.visibility, [ana.account: false])
        store.remove(market.id)
        XCTAssertTrue(dad.titles(group).contains("Market"))
    }

    // MARK: - An adult with their own money

    /// What this phone's screens do, with its own login.
    private func money<T>(_ phone: Phone, _ body: (FamilyMoneyService) throws -> T) rethrows -> T {
        UIDUserDefaultsManager.shared.currentUserUID = phone.account
        return try body(FamilyMoneyService(account: phone.account, db: phone.db, space: space(phone)))
    }

    private func meet(_ times: Int = 2) { for _ in 0..<times { dad.sync(); ana.sync() }; dad.sync() }

    private func independent(_ change: (inout FamilyAccess) -> Void = { _ in }) {
        var access = FamilyAccess(preset: .independent)
        change(&access)
        limit(access)
        XCTAssertEqual(ana.zone(group), partZone, "a limited person, in their own part")
    }

    /// Amounts of the live rows, income plus: the group's (`group`) or this phone's Personal (nil).
    private func sums(_ phone: Phone, _ group: String?) -> Int {
        phone.db.queryRows("SELECT amount, type FROM Transactions WHERE shared_group_id IS ? AND is_deleted = 0 AND family_transfer IS NOT NULL;",
                           [group]).reduce(0) { $0 + (($1["type"] as? String) == "income" ? 1 : -1) * ($1["amount"] as? Int ?? 0) }
    }

    func testMoneySentFromPersonalIsTwoRowsThatStayTheSame() throws {
        independent()
        let link = try money(ana) { try $0.move(.personalToGroup, groupId: group, amount: 30_000, date: Date(), note: "Rent help") }
        XCTAssertEqual(sums(ana, nil), -30_000)
        XCTAssertEqual(sums(ana, group), 30_000)
        meet()
        XCTAssertEqual(sums(dad, group), 30_000)
        XCTAssertEqual(sums(dad, nil), 0, "Dad's own money is not in it")
        XCTAssertFalse(everyText(in: mainZone).contains(link.personalRow))

        // Changed by Ana: both rows, and Dad's.
        try money(ana) { try $0.change(link, amount: 25_000, date: Date(), note: nil) }
        XCTAssertEqual(sums(ana, nil), -25_000)
        meet()
        XCTAssertEqual(sums(dad, group), 25_000)
        // Changed by Dad: Ana's Personal follows.
        try money(dad) { try $0.change(link, amount: 26_000, date: Date(), note: nil) }
        meet()
        XCTAssertEqual(sums(ana, nil), -26_000)
        XCTAssertEqual(sums(ana, group), 26_000)
        // Deleted by Dad: Ana has the money again.
        let id = try XCTUnwrap(dad.value("SELECT id FROM Transactions WHERE uuid = ?;", [link.groupRow]) as? Int)
        XCTAssertEqual(try money(dad) { try $0.alsoDelete([id]) }, [])
        XCTAssertTrue(dad.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [id]))
        meet()
        XCTAssertEqual(sums(ana, nil), 0)
        XCTAssertEqual(sums(ana, group), 0)
    }

    func testDeletingEitherSideTakesTheOtherWithIt() throws {
        independent()
        for personal in [true, false] {
            let link = try money(ana) { try $0.move(.personalToGroup, groupId: group, amount: 5_000, date: Date(), note: nil) }
            let id = try XCTUnwrap(ana.value("SELECT id FROM Transactions WHERE uuid = ?;", [personal ? link.personalRow : link.groupRow]) as? Int)
            try money(ana) { _ in
                let previous = ActiveSpace.shared
                defer { ActiveSpace.shared = previous }
                ActiveSpace.shared = space(ana)
                try TransactionRepository(db: ana.db).deleteBatch(ids: [id])
            }
            XCTAssertEqual(sums(ana, nil), 0, "personal: \(personal)")
            XCTAssertEqual(sums(ana, group), 0, "personal: \(personal)")
            meet()
            XCTAssertEqual(sums(dad, group), 0)
        }
    }

    func testOnlyTheOwnerAndAPartnerTakeMoneyOutEveryoneElseAsks() throws {
        independent()
        XCTAssertThrowsError(try money(ana) { try $0.move(.groupTo(ana.account), groupId: group, amount: 100, date: Date(), note: nil) })
        let request = try money(ana) { try $0.ask(groupId: group, amount: 12_000, date: Date(), note: "Books") }
        XCTAssertEqual(money(ana) { $0.requests(groupId: group).map(\.state) }, [.waiting])
        meet()
        let asked = try XCTUnwrap(money(dad) { $0.asked(groupId: group) }.first)
        XCTAssertEqual(asked.request, request)
        XCTAssertEqual(asked.uid, ana.account)
        XCTAssertEqual(money(ana) { $0.asked(groupId: group) }.count, 0, "they can not answer themselves")

        try money(dad) { try $0.approve(asked) }
        XCTAssertEqual(money(dad) { $0.asked(groupId: group) }, [])
        XCTAssertEqual(sums(dad, group), -12_000)
        meet()
        XCTAssertEqual(money(ana) { $0.requests(groupId: group).map(\.state) }, [.sent])
        // It waits for Ana: only their phone writes in their Personal.
        XCTAssertEqual(money(ana) { $0.waiting(groupId: group) }, money(ana) { $0.incoming(groupId: group) }.map(FamilyMoneyItem.incoming))
        XCTAssertEqual(sums(ana, nil), 0)
        let coming = try XCTUnwrap(money(ana) { $0.incoming(groupId: group) }.first)
        XCTAssertEqual(coming.amount, 12_000)
        XCTAssertTrue(money(dad) { $0.isWaiting(coming.link) })
        try money(ana) { try $0.answer(coming, add: true) }
        XCTAssertEqual(sums(ana, nil), 12_000)
        XCTAssertEqual(money(ana) { $0.incoming(groupId: group) }, [])
        meet()
        XCTAssertFalse(money(dad) { $0.isWaiting(coming.link) })
        XCTAssertEqual(sums(dad, group), -12_000)
    }

    func testARefusedQuestionAndMoneySentBack() throws {
        independent()
        try money(ana) { _ = try $0.ask(groupId: group, amount: 90_000, date: Date(), note: nil) }
        meet()
        try money(dad) { try $0.refuse(try XCTUnwrap($0.asked(groupId: group).first)) }
        XCTAssertEqual(money(dad) { $0.asked(groupId: group) }, [])
        meet()
        XCTAssertEqual(money(ana) { $0.requests(groupId: group).map(\.state) }, [.refused])

        try money(dad) { _ = try $0.move(.groupTo(ana.account), groupId: group, amount: 7_000, date: Date(), note: nil) }
        meet()
        try money(ana) { try $0.answer(try XCTUnwrap($0.incoming(groupId: group).first), add: false) }
        XCTAssertEqual(sums(ana, nil), 0)
        meet()
        XCTAssertEqual(sums(dad, group), 0, "back in the group")
        XCTAssertEqual(sums(ana, group), 0)
        XCTAssertEqual(money(ana) { $0.incoming(groupId: group) }, [])
    }

    func testOnlyTheOwnerSeesWhatAnAdultSharesAndItNeverEntersTheGroup() throws {
        independent()
        UIDUserDefaultsManager.shared.currentUserUID = ana.account
        let id = try TransactionRepository(db: ana.db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: "Secret hobby", category: TransactionCategory.groceries.key, amount: 4_321, type: "expense"))
        XCTAssertTrue(ana.db.runStatement("UPDATE Transactions SET shared_group_id = NULL, user_id = ?, date = ?, budget_month_date = ? WHERE id = ?;",
                                          [ana.account, Int(Date().timeIntervalSince1970), Date().monthAnchor, id]))
        meet()
        XCTAssertFalse(everyText(in: partZone).contains("Secret hobby"), "nothing by default")
        XCTAssertEqual(money(dad) { $0.sharedWithMe(groupId: group) }.count, 0)

        let month = FamilyPartView.monthKey(Date())
        try money(ana) { try $0.share(.totals, groupId: group) }
        meet()
        let totals = try XCTUnwrap(money(dad) { $0.sharedWithMe(groupId: group) }.first)
        XCTAssertEqual(totals.person.uid, ana.account)
        XCTAssertEqual(totals.shared.months?[month]?.expenses, 4_321)
        XCTAssertFalse(everyText(in: partZone).contains("Secret hobby"), "totals only")

        try money(ana) { try $0.share(.everything, groupId: group) }
        meet()
        XCTAssertEqual(money(dad) { $0.sharedWithMe(groupId: group) }.first?.shared.months?[month]?.entries?.map(\.title), ["Secret hobby"])
        XCTAssertFalse(everyText(in: mainZone).contains("Secret hobby"), "the Partners read this zone")
        XCTAssertFalse(cloud.zones[mainZone]!.rows.values.contains { FamilyParts.text($0.row.values[GroupWire.share]) != nil })

        try money(ana) { try $0.share(.nothing, groupId: group) }
        meet()
        XCTAssertEqual(money(dad) { $0.sharedWithMe(groupId: group) }.count, 0)
        XCTAssertFalse(everyText(in: partZone).contains("Secret hobby"))
    }

    func testTheOwnerAsksToSeeAndTheAnswerIsKept() throws {
        independent()
        try money(dad) { try $0.askToSee(ana.account, groupId: group) }
        meet()
        let asked = try XCTUnwrap(FamilyGroupStore.member(ana.account, groupId: group, db: ana.db)?.access?.askedToSee)
        XCTAssertNotEqual(money(ana) { $0.shared(groupId: group).answered }, asked)
        try money(ana) { try $0.share(.nothing, groupId: group) }
        XCTAssertEqual(money(ana) { $0.shared(groupId: group).answered }, asked)
    }

    func testASharedCardShowsTheirOwnPurchasesAndInstallmentsOnly() throws {
        // A card of the group's, with one purchase each.
        UIDUserDefaultsManager.shared.currentUserUID = dad.account
        XCTAssertTrue(dad.db.runStatement("""
            INSERT INTO CreditCards (uuid, name, last_four_digits, card_brand, credit_limit, closing_day, due_day, created_at, updated_at,
                                     user_id, created_by_uid, shared_group_id)
            VALUES ('card-1', 'Family card', '1234', 'visa', 800000, 5, 12, 1, 1, ?, ?, ?);
            """, [dad.account, dad.account, group]))
        let card = try XCTUnwrap(dad.value("SELECT id FROM CreditCards WHERE uuid = 'card-1';") as? Int)
        let dads = try dad.add("Dad's tools", 77_000, .groceries, group: group)
        XCTAssertTrue(dad.db.runStatement("UPDATE Transactions SET credit_card_id = ?, credit_card_uuid = 'card-1' WHERE uuid = ?;", [card, dads]))
        dad.sync()
        ana.sync()
        independent { $0.setCard("card-1", true) }
        XCTAssertEqual(ana.value("SELECT name FROM CreditCards WHERE uuid = 'card-1';") as? String, "Family card")
        XCTAssertFalse(everyText(in: partZone).contains("800000"), "no card limit")
        XCTAssertFalse(everyText(in: partZone).contains("Dad's tools"))

        let anas = try ana.add("Notebook", 60_000, .groceries, group: group)
        let held = try XCTUnwrap(ana.value("SELECT id FROM CreditCards WHERE uuid = 'card-1';") as? Int)
        XCTAssertTrue(ana.db.runStatement("UPDATE Transactions SET credit_card_id = ?, credit_card_uuid = 'card-1' WHERE uuid = ?;", [held, anas]))
        meet()
        XCTAssertEqual(dad.value("SELECT credit_card_uuid FROM Transactions WHERE uuid = ?;", [anas]) as? String, "card-1")

        // The card is taken away again: their purchase stays, the card leaves their phone.
        limit(FamilyAccess(preset: .independent))
        XCTAssertNil(ana.value("SELECT uuid FROM CreditCards WHERE uuid = 'card-1' AND is_deleted = 0;"))
        XCTAssertEqual(dad.value("SELECT credit_card_uuid FROM Transactions WHERE uuid = ?;", [anas]) as? String, "card-1")
    }

    // MARK: - What waits, its alerts, and a shared card

    private func alerts(_ phone: Phone) -> [String] {
        FamilyMoneyAlerts.notices(groupId: group, account: phone.account, db: phone.db).map(\.memberUid)
    }

    func testEachWaitingThingIsToldAndOpenedOnce() throws {
        independent()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "family-money-\(UUID().uuidString)"))
        XCTAssertEqual(alerts(dad), [])
        XCTAssertEqual(alerts(ana), [])
        try money(ana) { _ = try $0.ask(groupId: group, amount: 12_000, date: Date(), note: "Books") }
        XCTAssertEqual(alerts(ana), [], "nothing about their own question")
        meet()
        XCTAssertEqual(alerts(dad), [ana.account])
        XCTAssertEqual(alerts(dad), [], "once")
        guard case .asked(let asked)? = money(dad, { $0.takeUnseen(defaults: defaults) }) else { return XCTFail("Dad's dashboard opens the question") }
        XCTAssertNil(money(dad) { $0.takeUnseen(defaults: defaults) })
        XCTAssertEqual(money(dad) { $0.waiting(groupId: group).count }, 1, "the group's screen still lists it")
        try money(dad) { try $0.refuse(asked) }
        meet()
        XCTAssertEqual(alerts(ana), [dad.account], "it was not approved")
        XCTAssertEqual(alerts(ana), [])

        try money(dad) { _ = try $0.move(.groupTo(ana.account), groupId: group, amount: 7_000, date: Date(), note: nil) }
        try money(dad) { try $0.askToSee(ana.account, groupId: group) }
        meet()
        XCTAssertEqual(alerts(ana), [dad.account, dad.account])
        XCTAssertEqual(money(ana) { $0.waiting(groupId: group).count }, 2)
        XCTAssertEqual(money(dad) { $0.moved(with: ana.account, groupId: group).map(\.amount) }, [7_000])
        try money(ana) { try $0.share(.nothing, groupId: group) }
        XCTAssertEqual(money(ana) { $0.waiting(groupId: group).count }, 1, "an answered question goes")
    }

    func testAPersonWithAlertsOffIsNotToldButStillSeesIt() throws {
        independent { $0.alertNames = [] }
        XCTAssertEqual(alerts(ana), [])
        try money(dad) { _ = try $0.move(.groupTo(ana.account), groupId: group, amount: 7_000, date: Date(), note: nil) }
        meet()
        XCTAssertEqual(alerts(ana), [])
        XCTAssertEqual(money(ana) { $0.waiting(groupId: group).count }, 1)
    }

    func testTheCardScreenCountsTheirPurchasesMonthByMonth() throws {
        func row(_ id: Int, _ amount: Int, month: Int, by: String, card: Int? = 7, number: Int? = nil, type: TransactionType = .expense) -> Transaction {
            let date = Calendar.current.date(byAdding: .month, value: month, to: Date())!
            return Transaction(data: UITransactionData(
                id: id, title: "Row \(id)", amount: amount, dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor,
                isRecurring: nil, hasInstallments: number == nil ? nil : true, parentTransactionId: number == nil ? nil : 1,
                installmentNumber: number, totalInstallments: number == nil ? nil : 10, originalAmount: nil, creditCardId: card,
                createdByUid: by, category: .groceries, type: type))
        }
        let rows = [row(2, 10_000, month: 0, by: "ana", number: 4), row(3, 10_000, month: 1, by: "ana", number: 5),
                    row(4, 2_500, month: 0, by: "ana"), row(5, 500, month: 0, by: "ana", type: .income),
                    row(6, 99_000, month: 0, by: "dad"), row(7, 99_000, month: 0, by: "ana", card: 8), row(8, 99_000, month: -1, by: "ana")]
        let use = FamilyCardUse.make(rows, cardId: 7, person: "ana")
        XCTAssertEqual(use.current.total, 12_000)
        XCTAssertEqual(Set(use.current.purchases.map(\.id)), [2, 4, 5])
        XCTAssertEqual(use.current.purchases.first { $0.id == 2 }?.number, 4)
        XCTAssertEqual(use.next.map(\.total), [10_000])
        XCTAssertEqual(use.next.first?.purchases.first?.of, 10)
    }

    /// A group in iCloud and in Google Drive (`GroupDriveCopy`), with a limited person in iCloud and someone
    /// with full access on Drive: each gets what is theirs, and nothing goes around the limits.
    func testALimitedPersonAndAPersonOnDriveInOneGroup() throws {
        let google = MoveDrive()
        google.makesSlots = true
        google.emails = ["joe@gmail.com": "g-joe"]
        let owner = Phone("000000a1", account: dad.account, user: "_dad", cloud: cloud, google: MoveDriveUser(google, me: "g-dad"))
        let joe = Phone("000000d1", account: "acct-joe-\(UUID().uuidString)", user: "_joe", cloud: cloud, google: MoveDriveUser(google, me: "g-joe"))
        extra = [owner, joe]
        // Dad's phone with Google: a phone of his own that reads iCloud.
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: group, zoneOwner: CKCurrentUserDefaultName), account: owner.account, db: owner.db)
        owner.sync()
        try owner.drive.keepInDriveToo(groupId: group, account: owner.account)
        let invite = try owner.drive.invite(groupId: group, email: "joe@gmail.com", account: owner.account)
        try joe.drive.join(invite, account: joe.account, memberName: "Joe")
        XCTAssertEqual(joe.titles(group), ["Salary", "Rent", "Market"])

        XCTAssertTrue(FamilyGroupStore.save(access(), uid: ana.account, groupId: group, db: owner.db))
        for _ in 0..<3 { owner.sync(); ana.sync() }
        XCTAssertEqual(ana.zone(group), partZone)
        XCTAssertEqual(ana.titles(group), ["Market"])

        // Ana's expense reaches Joe, and what Joe adds reaches her only as far as she may see it.
        try ana.add("Snack", 1_500, .groceries, group: group)
        ana.sync(); owner.sync(); joe.sync()
        XCTAssertEqual(joe.titles(group), ["Salary", "Rent", "Market", "Snack"])
        try joe.add("Fruit", 700, .groceries, group: group)
        try joe.add("Secret gift", 9_000, .utilities, group: group)
        joe.sync(); owner.sync(); ana.sync()
        XCTAssertEqual(ana.titles(group), ["Market", "Snack", "Fruit"])
        XCTAssertFalse(everyText(in: partZone).contains("Secret gift"))
        XCTAssertFalse(everyText(in: partZone).contains("slots:"), "not even where the Drive files are")
        XCTAssertNil(google.folders.values.first?.access["g-ana"])
    }
}
