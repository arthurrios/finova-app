//
//  GroupActivityNotifierTests.swift
//  FinovaTests
//
//  Family groups step 5: group activity notices (docs/family-groups-plan.md section 10). Real
//  databases and group runs through `GroupSyncController`; the zone is a fake that stamps every save
//  with the saver's iCloud user; notices go to a fake poster.
//

import CloudKit
import UserNotifications
import XCTest
@testable import Finova

private final class FakeActivityPoster: GroupActivityPosting {
    private(set) var posted: [GroupActivityNotice] = []
    func post(_ notices: [GroupActivityNotice]) { posted.append(contentsOf: notices) }
    func clear() { posted = [] }
}

/// One group zone in "iCloud": rows plus who saved each record last.
private final class ActivityZone {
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
}

private final class ActivityZoneView: GroupZoneCloud {
    let zone: ActivityZone
    let saver: String
    init(_ zone: ActivityZone, saver: String) { self.zone = zone; self.saver = saver }
    func accountMarker() throws -> String? { try zone.inner.accountMarker() }
    func claim(account: String) throws { try zone.inner.claim(account: account) }
    func push(_ changes: [SyncChange], from device: String) throws { try zone.push(changes, saver: saver, device: device) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try zone.pull(after: token, limit: limit) }
    var zoneWasDeleted: Bool { false }
    func clearFlags() {}
    func beginRun() {}
}

final class GroupActivityNotifierTests: XCTestCase {
    private final class Device {
        let db: DBHelper
        let path: URL
        let account: String
        let deviceId: String
        let cloudId: String
        let poster = FakeActivityPoster()
        let defaults: UserDefaults
        let suiteName: String
        var zone: ActivityZone?
        /// Rows the encrypted notice extension already showed on this phone.
        var shownRows: Set<String> = []
        lazy var notifier = GroupActivityNotifier(db: db, poster: poster, defaults: defaults,
                                                  shownRows: { [unowned self] in self.shownRows })
        lazy var controller: GroupSyncController = {
            let controller = GroupSyncController(
                db: db, backend: nil, backup: { _ in true }, cloudIdentity: { [cloudId] in cloudId },
                makeCloud: { [unowned self] _ in ActivityZoneView(self.zone!, saver: self.cloudId) })
            controller.onChanges = { [unowned self] in self.notifier.handle($0) }
            return controller
        }()

        init(id: String, account: String, cloudId: String) {
            self.account = account
            deviceId = id
            self.cloudId = cloudId
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaGroupActivity-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            suiteName = "FinovaGroupActivity-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
        }

        /// Reaches the group's zone; `owner` = the zone owner's iCloud user (nil = this login).
        func reach(_ groupId: String, _ zone: ActivityZone, owner: String?) {
            self.zone = zone
            GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: owner ?? CKCurrentUserDefaultName),
                                         account: account, db: db)
        }

        @discardableResult
        func sync(_ groupId: String) throws -> SyncRunReport {
            try controller.run(try XCTUnwrap(GroupLocalStore.zone(groupId: groupId, account: account, db: db)),
                               account: account)
        }

        func addTransaction(_ title: String, amount: Int = 5000, group: String) throws -> String {
            UIDUserDefaultsManager.shared.currentUserUID = account
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title, amount: amount))
            let uuid = db.queryRows("SELECT uuid FROM Transactions WHERE id = ?;", [id]).first?["uuid"] as! String
            XCTAssertTrue(db.runStatement(
                "UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE uuid = ?;",
                [group, account, account, uuid]))
            return uuid
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
    }

    private var a: Device!
    private var b: Device!
    private var c: Device!
    private let g1 = "group-activity"
    private var zone: ActivityZone!

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        a = Device(id: "0000000a", account: "acct-a-\(UUID().uuidString)", cloudId: "_ana")
        b = Device(id: "0000000b", account: "acct-b-\(UUID().uuidString)", cloudId: "_bruno")
        c = Device(id: "0000000c", account: "acct-c-\(UUID().uuidString)", cloudId: "_carla")
        zone = ActivityZone()
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        [a, b, c].forEach { $0?.remove() }
        a = nil
        b = nil
        c = nil
        zone = nil
        super.tearDown()
    }

    /// A owns the group "Casa"; B (Bruno) and, when asked, C (Carla) are Member default members.
    /// `ownerPhones` adds more phones of A to A's member row. Every device does its first pull.
    private func startGroup(withC: Bool = false, ownerPhones: [Device] = []) throws {
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = Set([a.deviceId] + ownerPhones.map(\.deviceId))
        group.members[0].cloudId = a.cloudId
        group.members.append(GroupMember(uid: b.account, name: "Bruno", joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: [b.deviceId], cloudId: b.cloudId))
        if withC {
            group.members.append(GroupMember(uid: c.account, name: "Carla", joinedAt: Date(timeIntervalSince1970: 1_790_000_200),
                                             deviceIds: [c.deviceId], cloudId: c.cloudId))
        }
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account, zoneOwner: CKCurrentUserDefaultName))
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)
        for phone in ownerPhones {
            phone.reach(g1, zone, owner: nil)
            try phone.sync(g1)
        }
        b.reach(g1, zone, owner: "_ana")
        try b.sync(g1)
        if withC {
            c.reach(g1, zone, owner: "_ana")
            try c.sync(g1)
        }
        try a.sync(g1)
        for device in [a!, b!, c!] + ownerPhones { device.poster.clear() }
    }

    private var amount50: String { 5000.currencyString(in: "BRL") }

    // MARK: - Tests

    func testOtherMembersAddGivesOneNoticeWithTheFullText() throws {
        try startGroup()
        _ = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        XCTAssertTrue(b.poster.posted.isEmpty, "the maker gets no notice")
        try a.sync(g1)

        XCTAssertEqual(a.poster.posted.count, 1)
        let notice = try XCTUnwrap(a.poster.posted.first)
        XCTAssertEqual(notice.groupId, g1)
        XCTAssertEqual(notice.memberUid, b.account)
        XCTAssertEqual(notice.body, "groups.activity.transaction.added".localized("Bruno", "Groceries", amount50, "Casa"))
        XCTAssertFalse(notice.body.contains("groups.activity"), "the key resolves to text")
        for part in ["Bruno", "Groceries", amount50, "Casa"] { XCTAssertTrue(notice.body.contains(part), part) }
    }

    func testRowsTheEncryptedNoticeShowedGiveNoSecondNotice() throws {
        try startGroup()
        let shown = try b.addTransaction("Groceries", group: g1)
        let other = try b.addTransaction("Pharmacy", group: g1)
        try b.sync(g1)
        a.shownRows = ["transactions|\(shown)"]
        try a.sync(g1)

        XCTAssertEqual(a.poster.posted.count, 1)
        let notice = try XCTUnwrap(a.poster.posted.first)
        XCTAssertTrue(notice.body.contains("Pharmacy"), notice.body)
        XCTAssertFalse(notice.body.contains("Groceries"), "already shown by the extension")
        XCTAssertEqual(notice.rows, ["transactions|\(other)"], "the extension can remove this one later")
    }

    func testAllRowsShownGivesNoNotice() throws {
        try startGroup()
        let shown = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        a.shownRows = ["transactions|\(shown)"]
        try a.sync(g1)
        XCTAssertTrue(a.poster.posted.isEmpty)
    }

    func testAMembersWalletExpenseTellsTheOthers() throws {
        try startGroup()
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO Wallets (uuid, name, currency, opening_date, user_id, shared_group_id, created_by_uid)
            VALUES ('w-trip', 'Viagem', 'USD', 0, ?, ?, ?);
            """, [a.account, g1, a.account]))
        try a.sync(g1)
        try b.sync(g1)
        a.poster.clear()

        XCTAssertTrue(b.db.runStatement("""
            INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date, user_id, shared_group_id,
                                       created_by_uid)
            VALUES ('e-hotel', 'w-trip', 'expense', 1000, 0, ?, ?, ?);
            """, [b.account, g1, b.account]))
        try b.sync(g1)
        try a.sync(g1)

        XCTAssertEqual(a.poster.posted.map(\.body),
                       ["groups.activity.entry.added".localized(
                           "Bruno", "groups.activity.anExpense".localized, 1000.currencyString(in: "USD"), "Viagem", "Casa")])
    }

    /// Test row 22: A changes the amount, B then changes the title of the same row. B's own later
    /// title is in the record B pulls; it must not hide A's change.
    func testBothEditOneRowAndEachIsTold() throws {
        try startGroup()
        let uuid = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        try a.sync(g1)
        a.poster.clear()
        b.poster.clear()

        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET amount = 7000 WHERE uuid = ?;", [uuid]))
        Thread.sleep(forTimeInterval: 0.01)
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET title = 'Market' WHERE uuid = ?;", [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        try b.sync(g1)

        XCTAssertEqual(a.poster.posted.map(\.memberUid), [b.account], "A hears of B's title")
        XCTAssertEqual(b.poster.posted.map(\.memberUid), [a.account], "B hears of A's amount")
    }

    // MARK: - The app's own follow-up writes (Arthur 2026-12-17: 69 "Julia edited" lines)

    /// B made a US$ row. A's phone applies it, then a rate move by B (amount and rate only) is not
    /// news on A, and A's own rate pass leaves B's row alone, so A sends nothing under its name.
    func testARateMoveIsNotNewsAndOnlyTheMakersPhonesMoveTheRate() throws {
        try startGroup()
        let uuid = try b.addTransaction("Chargeblast", amount: 1_700_000, group: g1)
        XCTAssertTrue(b.db.runStatement("""
            UPDATE Transactions SET fx_currency = 'USD', fx_amount = 325000, fx_rate_micros = 5230000
             WHERE uuid = ?;
            """, [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        a.poster.clear()

        let onA = try XCTUnwrap(a.db.queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int)
        XCTAssertTrue(ForeignCurrencyService.groupRowsOfOthers(me: a.account, db: a.db).contains(onA),
                      "A's rate pass skips B's row: no write, so nothing goes out under A's name")
        let onB = try XCTUnwrap(b.db.queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int)
        XCTAssertFalse(ForeignCurrencyService.groupRowsOfOthers(me: b.account, db: b.db).contains(onB),
                       "the maker's phone moves its own row")

        XCTAssertTrue(b.db.runStatement("""
            UPDATE Transactions SET amount = 1760000, fx_rate_micros = 5415000, fx_rate_date = '2026-12-17'
             WHERE uuid = ?;
            """, [uuid]))
        try b.sync(g1)
        let pushedByA = try a.sync(g1).pushedChanges
        XCTAssertTrue(a.poster.posted.isEmpty, "a new rate is not news: \(a.poster.posted.map(\.body))")
        XCTAssertEqual(pushedByA, 0, "A applies B's row and sends nothing back")

        XCTAssertTrue(b.db.runStatement(
            "UPDATE Transactions SET fx_amount = 350000, amount = 1895250 WHERE uuid = ?;", [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.poster.posted.map(\.memberUid), [b.account], "a new typed US$ amount is still news")
    }

    /// The legs of a split follow their income: only the income is news. A plain transfer still is.
    func testSplitLegsAreNotNewsButAPlainTransferIs() throws {
        try startGroup()
        let leg = try b.addTransaction("To BTG Internacional", amount: 277_025, group: g1)
        let plain = try b.addTransaction("To Nomad", amount: 100_000, group: g1)
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET wallet_transfer_uuid = 't-split' WHERE uuid = ?;", [leg]))
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET wallet_transfer_uuid = 't-plain' WHERE uuid = ?;", [plain]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date, transfer_uuid, split_of_tx_uuid)
            VALUES ('e-split', 'w-btg', 'transferIn', 50000, 0, 't-split', 'income-uuid'),
                   ('e-plain', 'w-nomad', 'transferIn', 18000, 0, 't-plain', NULL);
            """, []))
        a.poster.clear()

        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET amount = 280293 WHERE uuid = ?;", [leg]))
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET amount = 120000 WHERE uuid = ?;", [plain]))
        try b.sync(g1)
        try a.sync(g1)

        let bodies = a.poster.posted.map(\.body)
        XCTAssertEqual(bodies.count, 1, "\(bodies)")
        XCTAssertTrue(bodies.first?.contains("To Nomad") == true, "the plain transfer is told: \(bodies)")
        XCTAssertFalse(bodies.joined().contains("BTG"), "the split leg is not")
    }

    /// After a series edit, A's phone re-prices the split parts of its own incomes and of the series
    /// A edited, never another member's other incomes (a write there would go out as A's).
    func testASeriesEditResyncsOnlyMyIncomesAndTheEditedSeries() throws {
        try startGroup()
        let bOther = try b.addTransaction("Chargeblast", group: g1)
        let bEdited = try b.addTransaction("Bonus", group: g1)
        try b.sync(g1)
        try a.sync(g1)
        let mine = try a.addTransaction("Salary", group: g1)
        func id(_ uuid: String) throws -> Int {
            try XCTUnwrap(a.db.queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int)
        }
        let result = ForeignCurrencyService.splitIncomesToResync(
            all: [try id(bOther), try id(bEdited), try id(mine)], editedId: try id(bEdited), db: a.db, me: a.account)
        XCTAssertEqual(result, [try id(bEdited), try id(mine)].sorted())
    }

    func testOnlyARateChangeCountsAsARateMove() {
        let before = SyncRowState(values: ["fx_currency": .text("USD"), "fx_amount": .int(325000),
                                           "amount": .int(1_700_000), "fx_rate_micros": .int(5_230_000)])
        var moved = before
        moved.values["amount"] = .int(1_760_000)
        moved.values["fx_rate_micros"] = .int(5_415_000)
        XCTAssertTrue(GroupActivityNotifier.onlyRateMoved(before: before, after: moved))

        var typed = moved
        typed.values["fx_amount"] = .int(350000)
        XCTAssertFalse(GroupActivityNotifier.onlyRateMoved(before: before, after: typed), "the person typed a new amount")

        var local = before
        local.values["fx_currency"] = nil
        var localMoved = local
        localMoved.values["amount"] = .int(1)
        XCTAssertFalse(GroupActivityNotifier.onlyRateMoved(before: local, after: localMoved), "a BRL row's amount is news")
        XCTAssertFalse(GroupActivityNotifier.onlyRateMoved(before: before, after: before), "nothing changed")
    }

    func testTheMakerOrElseTheOwnerMovesAGroupRowsRate() {
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: "ana", ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members.append(GroupMember(uid: "bruno", name: "Bruno", joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: [], cloudId: nil))
        XCTAssertTrue(ForeignCurrencyService.movesRates(me: "bruno", maker: "bruno", group: group))
        XCTAssertFalse(ForeignCurrencyService.movesRates(me: "ana", maker: "bruno", group: group),
                       "the owner leaves an active member's row to that member")
        XCTAssertFalse(ForeignCurrencyService.movesRates(me: "bruno", maker: "ana", group: group))
        XCTAssertTrue(ForeignCurrencyService.movesRates(me: "ana", maker: "carla", group: group),
                      "a maker who left: the owner's phones take over")
        XCTAssertFalse(ForeignCurrencyService.movesRates(me: "bruno", maker: "carla", group: group))
        XCTAssertTrue(ForeignCurrencyService.movesRates(me: "ana", maker: nil, group: group))
        XCTAssertFalse(ForeignCurrencyService.movesRates(me: "ana", maker: "ana", group: nil), "no group on this phone yet")
    }

    func testEditAndDeleteAreWordedAsSuch() throws {
        try startGroup()
        let uuid = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        try a.sync(g1)
        a.poster.clear()

        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET title = 'Market' WHERE uuid = ?;", [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.poster.posted.map(\.body),
                       ["groups.activity.transaction.edited".localized("Bruno", "Market", amount50, "Casa")])
        a.poster.clear()

        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE uuid = ?;", [uuid]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.poster.posted.map(\.body),
                       ["groups.activity.transaction.deleted".localized("Bruno", "Market", amount50, "Casa")])
    }

    func testOwnChangeFromMyOtherPhoneGivesNoNotice() throws {
        let a2 = Device(id: "000000a2", account: a.account, cloudId: "_ana")
        defer { a2.remove() }
        try startGroup(ownerPhones: [a2])
        _ = try a2.addTransaction("Rent", group: g1)
        try a2.sync(g1)
        let report = try a.sync(g1)
        XCTAssertFalse(report.changed.isEmpty, "the row did reach this phone")
        XCTAssertTrue(a.poster.posted.isEmpty)
        // Other members still hear about it.
        try b.sync(g1)
        XCTAssertEqual(b.poster.posted.map(\.memberUid), [a.account])
    }

    func testSixChangesByOnePersonGiveOneSummary() throws {
        try startGroup()
        for index in 1...6 { _ = try b.addTransaction("Item \(index)", group: g1) }
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.poster.posted.count, 1)
        XCTAssertEqual(a.poster.posted.first?.body, "groups.activity.summary".localized("Bruno", "6", "Casa"))
        let details = a.poster.posted.first?.details ?? []
        XCTAssertEqual(details.count, 6, "each change is a line under the summary")
        XCTAssertTrue(details.contains("groups.activity.transaction.added".localized("Bruno", "Item 3", amount50, "Casa")))
    }

    func testHistoryKeepsTheSummaryWithASublistAndSkipsLineNotices() {
        let summary = UNMutableNotificationContent()
        summary.body = "Bruno made 2 changes in Casa"
        summary.userInfo = [GroupActivityNotifier.detailsKey: ["Bruno added Gas", "Bruno added Pharmacy"]]
        XCTAssertEqual(NotificationHistoryManager.historyBody(for: summary),
                       "Bruno made 2 changes in Casa\n• Bruno added Gas\n• Bruno added Pharmacy")
        let line = UNMutableNotificationContent()
        line.body = "Bruno added Gas"
        line.userInfo = [GroupActivityNotifier.detailKey: true]
        XCTAssertNil(NotificationHistoryManager.historyBody(for: line))
        let plain = UNMutableNotificationContent()
        plain.body = "Bill due"
        XCTAssertEqual(NotificationHistoryManager.historyBody(for: plain), "Bill due")
    }

    func testTwoMembersGiveOneNoticeEach() throws {
        try startGroup(withC: true)
        _ = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        _ = try c.addTransaction("Gas", group: g1)
        _ = try c.addTransaction("Pharmacy", group: g1)
        try c.sync(g1)
        try a.sync(g1)

        XCTAssertEqual(a.poster.posted.count, 2)
        XCTAssertEqual(Set(a.poster.posted.map(\.memberUid)), [b.account, c.account])
        let bodies = Set(a.poster.posted.map(\.body))
        XCTAssertTrue(bodies.contains("groups.activity.transaction.added".localized("Bruno", "Groceries", amount50, "Casa")))
        XCTAssertTrue(bodies.contains("groups.activity.summary".localized("Carla", "2", "Casa")))
    }

    func testSwitchOffGivesNoNotice() throws {
        try startGroup()
        XCTAssertTrue(GroupActivityNotifier.isEnabled(groupId: g1, account: a.account, defaults: a.defaults), "default ON")
        GroupActivityNotifier.setEnabled(false, groupId: g1, account: a.account, defaults: a.defaults)
        XCTAssertFalse(GroupActivityNotifier.isEnabled(groupId: g1, account: a.account, defaults: a.defaults))
        XCTAssertTrue(GroupActivityNotifier.isEnabled(groupId: g1, account: b.account, defaults: a.defaults),
                      "the switch is per login")

        _ = try b.addTransaction("Groceries", group: g1)
        try b.sync(g1)
        let report = try a.sync(g1)
        XCTAssertFalse(report.changed.isEmpty)
        XCTAssertTrue(a.poster.posted.isEmpty)
    }

    func testFirstPullGivesNoNotice() throws {
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana",
                                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        group.members[0].deviceIds = [a.deviceId]
        group.members[0].cloudId = a.cloudId
        group.members.append(GroupMember(uid: b.account, name: "Bruno", deviceIds: [b.deviceId], cloudId: b.cloudId))
        XCTAssertTrue(GroupSpaceStore.save(group, db: a.db, account: a.account, zoneOwner: CKCurrentUserDefaultName))
        for index in 1...5 { _ = try a.addTransaction("Row \(index)", group: g1) }
        a.reach(g1, zone, owner: nil)
        try a.sync(g1)

        b.reach(g1, zone, owner: "_ana")
        let report = try b.sync(g1)
        XCTAssertGreaterThanOrEqual(report.changed.count, 5, "B downloaded the group")
        XCTAssertTrue(b.poster.posted.isEmpty)
    }

    func testRefusedChangeGivesNoNotice() throws {
        try startGroup()
        let groceries = try a.addTransaction("Groceries", group: g1)
        try a.sync(g1)
        try b.sync(g1)
        b.poster.clear()

        // B (Member default: edit own only) edits A's row: refused on A's phone.
        XCTAssertTrue(b.db.runStatement("UPDATE Transactions SET title = 'Hacked' WHERE uuid = ?;", [groceries]))
        try b.sync(g1)
        try a.sync(g1)
        XCTAssertEqual(a.db.queryRows("SELECT title FROM Transactions WHERE uuid = ?;", [groceries]).first?["title"] as? String,
                       "Groceries")
        XCTAssertTrue(a.poster.posted.isEmpty)
    }

    func testJoinAndLeaveAreOneLineEach() {
        let group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana")
        let key = SyncRowKey(table: GroupWire.membersTable, id: GroupWire.memberRowUuid(groupId: g1, uid: b.account))
        let joined = SyncRowState(values: [GroupWire.uid: .text(b.account), "name": .text("Bruno"),
                                           GroupWire.isRemoved: .bool(false)])
        var left = joined
        left.values[GroupWire.isRemoved] = .bool(true)

        let join = GroupRunChanges(groupId: g1, account: a.account, changed: [key], makers: [key: b.account],
                                   wasFirstPull: false, before: [key: nil], after: [key: joined])
        XCTAssertEqual(GroupActivityNotifier.notices(for: join, group: group).map(\.body),
                       ["groups.activity.member.joined".localized("Bruno", "Casa")])

        let leave = GroupRunChanges(groupId: g1, account: a.account, changed: [key], makers: [key: b.account],
                                    wasFirstPull: false, before: [key: joined], after: [key: left])
        XCTAssertEqual(GroupActivityNotifier.notices(for: leave, group: group).map(\.body),
                       ["groups.activity.member.left".localized("Bruno", "Casa")])

        // About me: nothing.
        let me = GroupRunChanges(groupId: g1, account: b.account, changed: [key], makers: [key: a.account],
                                 wasFirstPull: false, before: [key: nil], after: [key: joined])
        XCTAssertTrue(GroupActivityNotifier.notices(for: me, group: group).isEmpty)
    }

    func testGeneratedRecurringMonthsAreNotNews() {
        let group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana")
        let month = SyncRowKey(table: "transactions", id: "month-1")
        let row = SyncRowState(values: ["title": .text("Rent"), "amount": .int(100_000),
                                        "parent_transaction_uuid": .text("series-1")])
        let run = GroupRunChanges(groupId: g1, account: a.account, changed: [month], makers: [month: b.account],
                                  wasFirstPull: false, before: [month: nil], after: [month: row])
        XCTAssertTrue(GroupActivityNotifier.notices(for: run, group: group).isEmpty)
    }

    // 2026-12-14: a repeating transaction made 37 rows and the iPad listed "added Recurring test" 37 times.
    private func seriesRun(_ rows: [(String, SyncRowState?, SyncRowState)]) -> GroupRunChanges {
        var changed: Set<SyncRowKey> = []
        var makers: [SyncRowKey: String] = [:]
        var before: [SyncRowKey: SyncRowState?] = [:]
        var after: [SyncRowKey: SyncRowState] = [:]
        for (id, old, new) in rows {
            let key = SyncRowKey(table: "transactions", id: id)
            changed.insert(key)
            makers[key] = b.account
            before[key] = .some(old)
            after[key] = new
        }
        return GroupRunChanges(groupId: g1, account: a.account, changed: changed, makers: makers,
                               wasFirstPull: false, before: before, after: after)
    }

    private func seriesGroup() -> FamilyGroup {
        var group = FamilyGroup(id: g1, name: "Casa", ownerUid: a.account, ownerName: "Ana")
        group.members.append(GroupMember(uid: b.account, name: "Bruno"))
        return group
    }

    private func month(_ i: Int, parent: String?, amount: Int = 15_000, title: String = "Recurring test") -> SyncRowState {
        var values: [String: SyncValue] = ["title": .text(title), "amount": .int(Int64(amount)), "series_period": .int(Int64(i))]
        if let parent { values["parent_transaction_uuid"] = .text(parent) }
        return SyncRowState(values: values)
    }

    func testANewRepeatingSeriesIsOneLine() {
        let group = seriesGroup()
        var head = month(0, parent: "head")
        head.values["is_recurring"] = .bool(true)
        let rows = [("head", nil, head)] + (1...36).map { ("m\($0)", nil as SyncRowState?, month($0, parent: "head")) }
        let notices = GroupActivityNotifier.notices(for: seriesRun(rows), group: group)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].details.isEmpty, "one change, so no sublist")
        XCTAssertTrue(notices[0].body.contains("Recurring test"), notices[0].body)
        XCTAssertEqual(notices[0].body, "groups.activity.recurring.added".localized(
            "Bruno", "Recurring test", 15_000.currencyString(in: "BRL"), "Casa"))
    }

    func testMonthsWithoutTheLinkFromAnOlderBuildAreStillOneLine() {
        let group = seriesGroup()
        var head = month(0, parent: nil)
        head.values["is_recurring"] = .bool(true)
        let rows = [("head", nil, head)] + (1...36).map { ("m\($0)", nil as SyncRowState?, month($0, parent: nil)) }
        let notices = GroupActivityNotifier.notices(for: seriesRun(rows), group: group)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].details.isEmpty)
    }

    func testNewInstallmentsAreOneLineWithTheTotal() {
        let group = seriesGroup()
        let parent = SyncRowState(values: ["title": .text("TV - Installment Parent"), "amount": .int(0),
                                           "has_installments": .bool(true), "original_amount": .int(120_000),
                                           "total_installments": .int(12)])
        let rows = [("p", nil, parent)] + (1...12).map { n in
            ("i\(n)", nil as SyncRowState?, SyncRowState(values: [
                "title": .text("TV"), "amount": .int(10_000), "parent_transaction_uuid": .text("p"),
                "installment_number": .int(Int64(n)), "total_installments": .int(12)]))
        }
        let notices = GroupActivityNotifier.notices(for: seriesRun(rows), group: group)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices[0].body, "groups.activity.installments.added".localized(
            "Bruno", "TV", 120_000.currencyString(in: "BRL"), "12", "Casa"))
    }

    func testEditingMonthsFromHereOnIsOneLineAndOtherChangesStayApart() {
        let group = seriesGroup()
        var rows = (5...12).map { ("m\($0)", Optional(month($0, parent: "head")), month($0, parent: "head", amount: 20_000)) }
        rows.append(("rent", nil, SyncRowState(values: ["title": .text("Rent"), "amount": .int(100_000)])))
        let notices = GroupActivityNotifier.notices(for: seriesRun(rows), group: group)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices[0].details.count, 2, "the series edit and the one-time add")
        XCTAssertTrue(notices[0].details.contains("groups.activity.recurring.edited".localized("Bruno", "Recurring test", "Casa")))
    }

    // 2026-12-14 (Arthur chose A): a big delete made on purpose carries a note, so the other
    // phones apply it; the same delete with no note still stops and asks.
    private func sixtyRows() throws -> [String] {
        try startGroup()
        let ids = try (1...60).map { try a.addTransaction("Row \($0)", group: g1) }
        try a.sync(g1)
        try b.sync(g1)
        XCTAssertEqual(b.db.queryRows("SELECT 1 FROM Transactions WHERE shared_group_id = ? AND is_deleted = 0;", [g1]).count, 60)
        return ids
    }

    func testABigDeleteWithANoteReachesTheOtherPhone() throws {
        _ = try sixtyRows()
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let rows = a.db.queryRows("SELECT id FROM Transactions WHERE title LIKE 'Row %' AND shared_group_id = ?;", [g1]).compactMap { $0["id"] as? Int }
        XCTAssertEqual(rows.count, 60)
        try TransactionRepository(db: a.db).deleteBatch(ids: rows)
        let note = a.db.queryRows("SELECT rows, shared_group_id FROM DeleteActs;", [])
        XCTAssertEqual(note.first?["rows"] as? Int, 60)
        XCTAssertEqual(note.first?["shared_group_id"] as? String, g1)
        try a.sync(g1)

        let report = try b.sync(g1)
        XCTAssertEqual(report.status, .ok)
        XCTAssertEqual(b.db.queryRows("SELECT 1 FROM Transactions WHERE shared_group_id = ? AND is_deleted = 0;", [g1]).count, 0)
    }

    func testABigDeleteWithNoNoteStillAsks() throws {
        _ = try sixtyRows()
        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE shared_group_id = ?;", [g1]))
        XCTAssertTrue(a.db.queryRows("SELECT 1 FROM DeleteActs;", []).isEmpty)
        try a.sync(g1)

        let report = try b.sync(g1)
        XCTAssertEqual(report.status, .needsConfirmation)
        XCTAssertEqual(b.db.queryRows("SELECT 1 FROM Transactions WHERE shared_group_id = ? AND is_deleted = 0;", [g1]).count, 60)
    }

    func testAFewDeletesWriteNoNote() throws {
        _ = try sixtyRows()
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let rows = a.db.queryRows("SELECT id FROM Transactions WHERE title LIKE 'Row %' AND shared_group_id = ?;", [g1]).compactMap { $0["id"] as? Int }
        try TransactionRepository(db: a.db).deleteBatch(ids: Array(rows.prefix(3)))
        XCTAssertTrue(a.db.queryRows("SELECT 1 FROM DeleteActs;", []).isEmpty)
    }

    func testANoteCoversOnlyItsOwnDeletes() throws {
        try startGroup()
        _ = try (1...120).map { try a.addTransaction("Row \($0)", group: g1) }
        try a.sync(g1)
        try b.sync(g1)
        UIDUserDefaultsManager.shared.currentUserUID = a.account
        let ids = a.db.queryRows("SELECT id FROM Transactions WHERE title LIKE 'Row %' AND shared_group_id = ? ORDER BY id;", [g1])
            .compactMap { $0["id"] as? Int }
        try TransactionRepository(db: a.db).deleteBatch(ids: Array(ids.prefix(60)))   // on purpose: a note
        XCTAssertTrue(a.db.runStatement(                                               // a "bug": no note
            "UPDATE Transactions SET is_deleted = 1 WHERE shared_group_id = ? AND is_deleted = 0;", [g1]))
        try a.sync(g1)

        let report = try b.sync(g1)
        XCTAssertEqual(report.status, .needsConfirmation, "60 deletes with no note still stop the run")
    }
}
