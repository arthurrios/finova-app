//
//  DatabaseSyncStoreTests.swift
//  FinovaTests
//
//  Plan step 5: the sync session on two REAL database files (two devices of one account), with a
//  fake cloud that merges field by field by clock, like the CloudKit adapter does on a conflict.
//  No network. Every test uses its own throw-away files.
//

import CloudKit
import XCTest
@testable import Finova

/// A cloud that keeps one whole row per key and merges each save by clock
/// (`SyncCloudRecordFormat.merge`), the way `CloudKitSyncCloud` saves after a conflict.
final class MergingFakeCloud: SyncCloud {
    var marker: String?
    private(set) var rows: [SyncRowKey: (row: SyncRowState, seq: Int)] = [:]
    private var seq = 0

    func accountMarker() throws -> String? { marker }
    func claim(account: String) throws { marker = account }

    func push(_ changes: [SyncChange], from device: String) throws {
        for change in changes {
            let key = SyncRowKey(table: change.table, id: change.id)
            let merged = SyncCloudRecordFormat.merge(server: rows[key]?.row ?? SyncRowState(), ours: change)
            seq += 1
            rows[key] = (merged, seq)
        }
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let from = Int(token ?? "0") ?? 0
        let newer = rows.filter { $0.value.seq > from }.sorted { $0.value.seq < $1.value.seq }
        let page = newer.prefix(limit)
        return SyncPullPage(
            changes: page.map { SyncChange(table: $0.key.table, id: $0.key.id, values: $0.value.row.values,
                                           clocks: $0.value.row.clocks, schema: 1) },
            nextToken: String(page.last?.value.seq ?? from),
            hasMore: newer.count > limit)
    }
}

/// Runs `afterFirstPush` once, right after the first push: another device writes in between.
final class EchoInterleavingCloud: SyncCloud {
    let inner: MergingFakeCloud
    var afterFirstPush: (() -> Void)?
    init(inner: MergingFakeCloud) { self.inner = inner }
    func accountMarker() throws -> String? { try inner.accountMarker() }
    func claim(account: String) throws { try inner.claim(account: account) }
    func push(_ changes: [SyncChange], from device: String) throws {
        try inner.push(changes, from: device)
        let hook = afterFirstPush
        afterFirstPush = nil
        hook?()
    }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { try inner.pull(after: token, limit: limit) }
}

final class DatabaseSyncStoreTests: XCTestCase {
    private final class Device {
        let db: DBHelper
        let path: URL
        let store: DatabaseSyncStore
        var backups: [String] = []
        let clock: HybridLogicalClockGenerator

        init(id: String, account: String) {
            path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaSync-\(id)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: id)
            var taken: [String] = []
            store = DatabaseSyncStore(db: db, account: account, backup: { taken.append($0); return true })
            clock = HybridLogicalClockGenerator(device: id)
            _ = taken
            backupsBox = { taken }
        }

        var backupsBox: () -> [String] = { [] }

        func sync(_ cloud: SyncCloud, _ options: SyncRunOptions = SyncRunOptions()) throws -> SyncRunReport {
            if let local = store.currentLocalClock() { clock.observe(local) }
            return try SyncSession(store: store, cloud: cloud, clock: clock).run(options)
        }

        func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
            db.queryRows(sql, bindings).first?.values.first
        }

        func remove() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var account: String!
    private var a: Device!
    private var b: Device!
    private var cloud: MergingFakeCloud!

    override func setUp() {
        super.setUp()
        account = "sync_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
        a = Device(id: "0000000a", account: account)
        b = Device(id: "0000000b", account: account)
        cloud = MergingFakeCloud()
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        a.remove()
        b.remove()
        a = nil
        b = nil
        super.tearDown()
    }

    private func addTransaction(on device: Device, title: String, amount: Int = 5_000) throws -> String {
        let id = try TransactionRepository(db: device.db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: title, amount: amount))
        return device.scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
    }

    private func value(_ device: Device, _ column: String, uuid: String) -> Any? {
        device.scalar("SELECT \(column) FROM Transactions WHERE uuid = ?;", [uuid])
    }

    private func dirty(_ device: Device) -> Int { device.store.dirtyFieldCount() }

    // MARK: - Dead series pointers (real-device run 5, 2026-12-10)

    /// Old data: repeat rows that point to a parent id that no longer exists. Before this fix they
    /// travelled with no parent, the other device took each one for a new series and made its
    /// months again. Now the sender fixes them first, and both devices read the same thing.
    /// Budget months whose series head was deleted make no months on the device that has them (the
    /// top-up only extends a row with no parent). They must not arrive elsewhere as open series
    /// either: the other device extended them for years (real run, 2026-12-11: 141 rows).
    /// Installments whose parent id is dead: here they count on their statement, but the link did not
    /// travel, so the other device took each one for a header and left it out (real run, 2026-12-11:
    /// R$ 1,409.71 apart). Now they join their header again, or a new one, on both devices.
    func testInstallmentsWithADeadParentJoinAHeaderOnBothDevices() throws {
        func addRow(_ title: String, number: Int?, parent: Int?, amount: Int) -> String {
            a.db.runStatement("""
                INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, is_recurring,
                    has_installments, parent_transaction_id, installment_number, total_installments, user_id, is_deleted)
                VALUES (?, 'education', 'expense', ?, ?, ?, 0, 1, ?, ?, 3, ?, 0);
                """, [title, amount, 1_741_748_400 + (number ?? 0) * 2_592_000, 1_740_798_000 + (number ?? 0) * 2_592_000,
                      parent, number, account!])
            return a.scalar("SELECT uuid FROM Transactions ORDER BY id DESC LIMIT 1;") as! String
        }
        // A purchase whose header still exists, and one whose header is gone.
        let header = addRow("JStack - Installment Parent", number: nil, parent: nil, amount: 0)
        let kept = (1...3).map { addRow("JStack", number: $0, parent: 3631, amount: 11_014) }
        let lost = (2...3).map { addRow("Seguro", number: $0, parent: 7630, amount: 21_291) }

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for device in [a!, b!] {
            for uuid in kept {
                XCTAssertEqual(device.scalar("SELECT parent_transaction_uuid FROM Transactions WHERE uuid = ?;", [uuid]) as? String,
                               header, "joins the header that is still there")
            }
            let made = lost.compactMap {
                device.scalar("SELECT parent_transaction_uuid FROM Transactions WHERE uuid = ?;", [$0]) as? String
            }
            XCTAssertEqual(made.count, 2)
            XCTAssertEqual(Set(made).count, 1, "one new header for the whole purchase")
            XCTAssertEqual(device.scalar("SELECT title FROM Transactions WHERE uuid = ?;", [made.first ?? ""]) as? String,
                           "Seguro - Installment Parent")
            XCTAssertEqual(device.scalar("SELECT amount FROM Transactions WHERE uuid = ?;", [made.first ?? ""]) as? Int, 0,
                           "a header moves no totals")
            XCTAssertEqual(device.scalar("SELECT installment_number FROM Transactions WHERE uuid = ?;", [made.first ?? ""]) as? Int, nil)
        }
        XCTAssertEqual(try a.sync(cloud).pushedChanges, 0, "settled after one run")
    }

    /// 2026-12-12: the iPad listed 3 card purchases month by month. Their rows had has_installments = 0,
    /// and one pointed at a parent uuid no device has; the repair skipped both kinds.
    func testOldInstallmentsWithNoFlagOrADeadParentUuidJoinAHeader() throws {
        func addRow(_ title: String, number: Int, parent: Int, parentUuid: String?) -> String {
            a.db.runStatement("""
                INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, is_recurring,
                    has_installments, parent_transaction_id, parent_transaction_uuid, installment_number,
                    total_installments, credit_card_id, user_id, is_deleted)
                VALUES (?, 'shopping', 'expense', 5000, ?, ?, 0, 0, ?, ?, ?, 10, 5, ?, 0);
                """, [title, 1_741_748_400 + number * 2_592_000, 1_740_798_000 + number * 2_592_000,
                      parent, parentUuid, number, account!])
            return a.scalar("SELECT uuid FROM Transactions ORDER BY id DESC LIMIT 1;") as! String
        }
        let noFlag = (1...3).map { addRow("Seguro Song", number: $0, parent: 32342, parentUuid: nil) }
        let deadUuid = (1...3).map { addRow("Adam Audio", number: $0, parent: 38188, parentUuid: "55C4C76D-0000-4000-8000-000000000000") }

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for device in [a!, b!] {
            for rows in [noFlag, deadUuid] {
                let parents = rows.compactMap {
                    device.scalar("SELECT parent_transaction_uuid FROM Transactions WHERE uuid = ?;", [$0]) as? String
                }
                XCTAssertEqual(parents.count, 3)
                XCTAssertEqual(Set(parents).count, 1, "one header per purchase")
                XCTAssertNotEqual(parents.first, "55C4C76D-0000-4000-8000-000000000000", "a dead uuid is replaced")
                XCTAssertNotNil(device.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [parents.first ?? ""]),
                                "the header exists on \(device === a ? "A" : "B")")
                XCTAssertNotNil(device.scalar("SELECT parent_transaction_id FROM Transactions WHERE uuid = ?;", [rows[0]]),
                                "the local link is set, so the list folds the purchase")
            }
        }
    }

    func testBudgetMonthsWithADeadParentArriveAsOneOffs() throws {
        func addAllocation(month: Int, parent: Int?, recurring: Int) -> String {
            a.db.runStatement("""
                INSERT INTO BudgetAllocations (month_date, category_key, allocated_amount, is_recurring, parent_allocation_id, user_id)
                VALUES (?, 'clothing', 45500, ?, ?, ?);
                """, [month, recurring, parent, account!])
            return a.scalar("SELECT uuid FROM BudgetAllocations ORDER BY id DESC LIMIT 1;") as! String
        }
        func field(_ d: Device, _ column: String, _ uuid: String) -> Any? {
            d.scalar("SELECT \(column) FROM BudgetAllocations WHERE uuid = ?;", [uuid])
        }
        // Two months of a series whose head (4898) is gone, and a live series for contrast.
        let june = addAllocation(month: 1780272000, parent: 4898, recurring: 1)
        let july = addAllocation(month: 1782864000, parent: 4898, recurring: 1)
        let live = addAllocation(month: 1780272000, parent: nil, recurring: 1)

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for month in [june, july] {
            XCTAssertNil(field(b, "parent_allocation_uuid", month))
            XCTAssertEqual(field(b, "is_recurring", month) as? Int, 0, "a one-off month: no device extends it")
            XCTAssertEqual(field(a, "is_recurring", month) as? Int, 0, "the sender reads the same")
            XCTAssertNil(field(a, "parent_allocation_id", month), "no dead pointer is left")
        }
        XCTAssertEqual(field(b, "is_recurring", live) as? Int, 1, "a live series is left alone")
    }

    func testRowsWithADeadParentPointerArriveLinkedOrAsOneOffs() throws {
        func id(_ uuid: String) -> Int { a.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]) as! Int }
        func set(_ uuid: String, _ sql: String, _ bindings: [Any?] = []) {
            XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET \(sql) WHERE uuid = ?;", bindings + [uuid]))
        }
        // A live series and a month of it whose pointer is dead.
        let rent = try addTransaction(on: a, title: "Rent")
        set(rent, "is_recurring = 1, parent_transaction_id = NULL, series_period = 100, date = 1700000000, unadjusted_date = NULL")
        let lostRent = try addTransaction(on: a, title: "Rent")
        set(lostRent, "is_recurring = 1, parent_transaction_id = 99999, parent_transaction_uuid = NULL, series_period = 200, date = 1702592000, unadjusted_date = NULL")
        // A series head whose own pointer is dead, and one of its months.
        let gym = try addTransaction(on: a, title: "Gym")
        set(gym, "is_recurring = 1, parent_transaction_id = 88888, parent_transaction_uuid = NULL, series_period = 100")
        let gymMonth = try addTransaction(on: a, title: "Gym")
        set(gymMonth, "is_recurring = 0, parent_transaction_id = ?, series_period = 200", [id(gym)])
        // A month of a series that is gone.
        let old = try addTransaction(on: a, title: "Old plan")
        set(old, "is_recurring = 1, parent_transaction_id = 77777, parent_transaction_uuid = NULL, series_period = 300")

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        XCTAssertEqual(value(b, "parent_transaction_uuid", uuid: lostRent) as? String, rent, "rejoined its series")
        XCTAssertNil(value(b, "parent_transaction_uuid", uuid: gym), "a series head has no parent")
        XCTAssertEqual(value(b, "is_recurring", uuid: gym) as? Int, 0,
                       "A made no months from it (its pointer was dead), so B must not either")
        XCTAssertEqual(value(b, "parent_transaction_uuid", uuid: gymMonth) as? String, gym, "its months stay with it")
        XCTAssertNil(value(b, "parent_transaction_uuid", uuid: old))
        XCTAssertEqual(value(b, "is_recurring", uuid: old) as? Int, 0, "a one-off row: no device makes months from it")
        // The sender reads the same thing, and nothing is left with a dead pointer.
        XCTAssertEqual(value(a, "parent_transaction_uuid", uuid: lostRent) as? String, rent)
        XCTAssertEqual(value(a, "is_recurring", uuid: old) as? Int, 0)
        XCTAssertEqual(a.scalar("""
            SELECT COUNT(*) FROM Transactions c WHERE c.parent_transaction_id IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM Transactions p WHERE p.id = c.parent_transaction_id);
            """) as? Int, 0)
        XCTAssertEqual(dirty(a), 0)
    }

    func testAnOrphanNeverTakesAMonthItsSeriesAlreadyFills() throws {
        func id(_ uuid: String) -> Int { a.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]) as! Int }
        func set(_ uuid: String, _ sql: String, _ bindings: [Any?] = []) {
            XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET \(sql) WHERE uuid = ?;", bindings + [uuid]))
        }
        let plan = try addTransaction(on: a, title: "Investimento")
        set(plan, "is_recurring = 1, parent_transaction_id = NULL, series_period = 100")
        let march = try addTransaction(on: a, title: "Investimento", amount: 2_000)
        set(march, "is_recurring = 0, parent_transaction_id = ?, series_period = 300", [id(plan)])
        // An old orphan for the same month: joining would give the series two rows in March, and the
        // duplicate cleanup would then remove one of them.
        let orphan = try addTransaction(on: a, title: "Investimento", amount: 1_300)
        set(orphan, "is_recurring = 0, parent_transaction_id = 99999, parent_transaction_uuid = NULL, series_period = 300")
        // Two orphans with no month at all: the cleanup reads both as month 0.
        let noMonth1 = try addTransaction(on: a, title: "Investimento")
        set(noMonth1, "is_recurring = 0, parent_transaction_id = 99998, parent_transaction_uuid = NULL, series_period = NULL, budget_month_date = NULL")
        let noMonth2 = try addTransaction(on: a, title: "Investimento")
        set(noMonth2, "is_recurring = 0, parent_transaction_id = 99997, parent_transaction_uuid = NULL, series_period = NULL, budget_month_date = NULL")
        // A series whose head is dated in the orphan's calendar month: the ledger cleanup deletes any
        // child dated in its head's month, whatever its slot.
        let salary = try addTransaction(on: a, title: "Salário")
        set(salary, "is_recurring = 1, parent_transaction_id = NULL, series_period = 100, date = 1700000000, unadjusted_date = NULL")
        let headMonth = try addTransaction(on: a, title: "Salário")
        set(headMonth, "is_recurring = 0, parent_transaction_id = 99996, parent_transaction_uuid = NULL, series_period = 900, date = 1700003600, unadjusted_date = NULL")

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for device in [a!, b!] {
            XCTAssertEqual(value(device, "parent_transaction_uuid", uuid: march) as? String, plan)
            for uuid in [orphan, noMonth1, noMonth2, headMonth] {
                XCTAssertNil(value(device, "parent_transaction_uuid", uuid: uuid), "stays a one-off row")
                XCTAssertNotEqual(value(device, "is_deleted", uuid: uuid) as? Int, 1)
            }
            XCTAssertEqual(RecurringDuplicateCleanup.findDuplicates(db: device.db).count, 0,
                           "no month holds two rows, so the cleanup removes nothing")
        }
    }

    // MARK: - Round trip

    func testATransactionTravelsToTheOtherDeviceAndLeavesNothingToSend() throws {
        let uuid = try addTransaction(on: a, title: "Coffee", amount: 1_250)

        XCTAssertEqual(try a.sync(cloud).pushedChanges, 1)
        XCTAssertEqual(dirty(a), 0, "A sent everything")
        XCTAssertEqual(cloud.marker, account)

        let report = try b.sync(cloud)
        XCTAssertEqual(report.status, .ok)
        XCTAssertEqual(value(b, "title", uuid: uuid) as? String, "Coffee")
        XCTAssertEqual(value(b, "amount", uuid: uuid) as? Int, 1_250)
        XCTAssertEqual(value(b, "user_id", uuid: uuid) as? String, account)
        XCTAssertEqual(dirty(b), 0, "an inbound row is not sent back")
        XCTAssertEqual(b.scalar("SELECT applying FROM SyncClock;") as? Int, 0)
        XCTAssertEqual(b.store.row(SyncRowKey(table: "transactions", id: uuid)),
                       a.store.row(SyncRowKey(table: "transactions", id: uuid)), "same values and clocks")
    }

    func testAFirstSyncOnADeviceWithDataTakesABackup() throws {
        _ = try addTransaction(on: a, title: "Rent")
        _ = try a.sync(cloud)
        XCTAssertEqual(a.backupsBox(), ["pre-first-sync"])
        _ = try b.sync(cloud)
        XCTAssertEqual(b.backupsBox(), [], "an empty device has nothing to back up")
    }

    // MARK: - Merge (plan cases C1, C2, C4)

    func testEditsOfDifferentFieldsOnTwoDevicesBothSurvive() throws {
        let uuid = try addTransaction(on: a, title: "Market", amount: 3_000)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        a.db.runStatement("UPDATE Transactions SET amount = 4500 WHERE uuid = ?;", [uuid])
        b.db.runStatement("UPDATE Transactions SET title = 'Supermarket' WHERE uuid = ?;", [uuid])
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)

        for device in [a!, b!] {
            XCTAssertEqual(value(device, "amount", uuid: uuid) as? Int, 4_500)
            XCTAssertEqual(value(device, "title", uuid: uuid) as? String, "Supermarket")
            XCTAssertEqual(dirty(device), 0)
        }
    }

    func testTheLaterEditOfTheSameFieldWinsInEitherOrder() throws {
        let uuid = try addTransaction(on: a, title: "Gym", amount: 1_000)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        a.db.runStatement("UPDATE Transactions SET amount = 5000 WHERE uuid = ?;", [uuid])
        Thread.sleep(forTimeInterval: 0.01)
        b.db.runStatement("UPDATE Transactions SET amount = 7000 WHERE uuid = ?;", [uuid])
        // The later edit is sent first; the older one must not overwrite it in the cloud.
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        XCTAssertEqual(value(a, "amount", uuid: uuid) as? Int, 7_000)
        XCTAssertEqual(value(b, "amount", uuid: uuid) as? Int, 7_000)
    }

    func testADeleteTravelsAsATombstone() throws {
        let uuid = try addTransaction(on: a, title: "Old")
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        let id = a.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]) as! Int
        try TransactionRepository(db: a.db).delete(id: id)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        XCTAssertEqual(value(b, "is_deleted", uuid: uuid) as? Int, 1)
        TransactionRepository.invalidateCache()
        XCTAssertFalse(TransactionRepository(db: b.db).fetchAllTransactions().contains { $0.title == "Old" })
    }

    // MARK: - Links and old rows

    func testALinkArrivesAsAUuidAndGetsTheLocalId() throws {
        a.db.runStatement("""
            INSERT INTO CreditCards (name, last_four_digits, card_brand, closing_day, due_day, card_color,
                                     user_id, created_at, updated_at, uuid)
            VALUES ('Visa', '1234', 'visa', 5, 12, 'blue', ?, 1, 1, 'CARD-1');
            """, [account])
        let uuid = try addTransaction(on: a, title: "Shoes")
        let cardId = a.scalar("SELECT id FROM CreditCards WHERE uuid = 'CARD-1';") as! Int
        a.db.runStatement("UPDATE Transactions SET credit_card_id = ?, credit_card_uuid = 'CARD-1' WHERE uuid = ?;", [cardId, uuid])

        // B already has a card of its own, so the local ids differ.
        b.db.runStatement("""
            INSERT INTO CreditCards (name, last_four_digits, card_brand, closing_day, due_day, card_color,
                                     user_id, created_at, updated_at, uuid)
            VALUES ('Other', '9999', 'visa', 1, 8, 'red', ?, 1, 1, 'CARD-B');
            """, [account])
        _ = try a.sync(cloud)
        // B has data of its own and joins a space with data: it adds its data (the join question).
        try b.store.setJoinChoice(.addMine)
        _ = try b.sync(cloud)

        let cardOnB = b.scalar("SELECT id FROM CreditCards WHERE uuid = 'CARD-1';") as? Int
        XCTAssertNotNil(cardOnB)
        XCTAssertEqual(value(b, "credit_card_id", uuid: uuid) as? Int, cardOnB)
    }

    /// Arthur, 2026-12-11: an EMPTY device connects first, then the device with the data. An empty
    /// cloud is not a delete: only a `_deleted` change removes a row. The full device keeps every
    /// row and sends them; the empty device then gets them.
    func testAnEmptyDeviceSyncingFirstNeverDeletesTheFullDevicesData() throws {
        let rent = try addTransaction(on: a, title: "Rent", amount: 150_000)
        let food = try addTransaction(on: a, title: "Food", amount: 3_000)
        a.db.runStatement("DELETE FROM SyncFieldState;", [])   // data from before sync: no clocks
        let live = "SELECT COUNT(*) FROM Transactions WHERE is_deleted = 0 AND uuid IN (?, ?);"

        _ = try b.sync(cloud)   // the empty device: nothing to send, nothing to delete
        _ = try a.sync(cloud)   // the full device joins second
        XCTAssertEqual(a.scalar(live, [rent, food]) as? Int, 2, "the full device lost nothing")

        _ = try b.sync(cloud)
        XCTAssertEqual(value(b, "title", uuid: rent) as? String, "Rent")
        XCTAssertEqual(value(b, "title", uuid: food) as? String, "Food")
        _ = try a.sync(cloud)
        XCTAssertEqual(a.scalar(live, [rent, food]) as? Int, 2, "still all there after a second round")
    }

    // MARK: - A device with old data joins a space that has data (2026-12-11)

    private func cloudTitles() -> Set<String> {
        Set(cloud.rows.compactMap { key, row -> String? in
            guard key.table == "transactions", case .text(let title)? = row.row.values["title"] else { return nil }
            return title
        })
    }

    func testADeviceWithOwnDataAsksBeforeJoiningASpaceWithData() throws {
        let rent = try addTransaction(on: a, title: "Rent")
        _ = try a.sync(cloud)
        _ = try addTransaction(on: b, title: "Old")

        let report = try b.sync(cloud)
        XCTAssertEqual(report.status, .needsJoinChoice)
        XCTAssertFalse(cloudTitles().contains("Old"), "nothing was sent")
        XCTAssertNil(value(b, "title", uuid: rent), "nothing was written")
        XCTAssertFalse(b.store.firstPullDone)
        XCTAssertEqual(try b.sync(cloud).status, .needsJoinChoice, "asks again until the user answers")
    }

    func testUseTheCloudsDataKeepsOldRowsOffEveryDevice() throws {
        let rent = try addTransaction(on: a, title: "Rent")
        _ = try a.sync(cloud)
        let old = try addTransaction(on: b, title: "Old")
        XCTAssertEqual(try b.sync(cloud).status, .needsJoinChoice)

        try b.store.setJoinChoice(.useCloud)
        XCTAssertEqual(try b.sync(cloud).status, .ok)
        XCTAssertEqual(value(b, "title", uuid: rent) as? String, "Rent", "the cloud's data arrived")
        XCTAssertNil(value(b, "title", uuid: old), "this device's old row is gone here")
        XCTAssertFalse(cloudTitles().contains("Old"), "and never reached the cloud")
        XCTAssertTrue(b.backupsBox().contains("pre-use-cloud"), "a backup was taken first")
        XCTAssertEqual(b.store.joinChoice, .done)

        _ = try a.sync(cloud)
        XCTAssertNil(value(a, "title", uuid: old))
        XCTAssertEqual(a.scalar("SELECT COUNT(*) FROM Transactions WHERE is_deleted = 0;") as? Int, 1, "the first device lost nothing")
        _ = try b.sync(cloud)
        XCTAssertEqual(value(b, "title", uuid: rent) as? String, "Rent", "later runs are normal")
    }

    func testAddThisDevicesDataMergesBoth() throws {
        let rent = try addTransaction(on: a, title: "Rent")
        _ = try a.sync(cloud)
        let old = try addTransaction(on: b, title: "Old")
        XCTAssertEqual(try b.sync(cloud).status, .needsJoinChoice)

        try b.store.setJoinChoice(.addMine)
        XCTAssertEqual(try b.sync(cloud).status, .ok)
        _ = try a.sync(cloud)
        XCTAssertEqual(value(a, "title", uuid: old) as? String, "Old")
        XCTAssertEqual(value(b, "title", uuid: rent) as? String, "Rent")
    }

    /// No question when the cloud holds no user data: an empty device that connected first must not
    /// lead a full device to "use the cloud's data" and lose everything.
    func testNoQuestionWhenTheCloudHasNoUserData() throws {
        _ = try b.sync(cloud)
        _ = try addTransaction(on: a, title: "Rent")
        XCTAssertEqual(try a.sync(cloud).status, .ok)
        XCTAssertTrue(cloudTitles().contains("Rent"))
    }

    func testNoQuestionForAnEmptyDevice() throws {
        _ = try addTransaction(on: a, title: "Rent")
        _ = try a.sync(cloud)
        XCTAssertEqual(try b.sync(cloud).status, .ok)
    }

    /// Own iCloud space per login (2026-12-11): a test login and a real login get different zones.
    func testEachLoginHasItsOwnICloudZone() {
        let test = SyncCloudRecordFormat.zoneName(account: "sync-test-uid")
        let real = SyncCloudRecordFormat.zoneName(account: "real-uid")
        XCTAssertNotEqual(test, real)
        XCTAssertEqual(test, SyncCloudRecordFormat.zoneName(account: "sync-test-uid"), "stable")
        XCTAssertTrue(test.hasPrefix("FinovaSync-"))
        XCTAssertFalse(test.contains("sync-test-uid"), "the uid is not in the name")
    }

    /// The saved change tag of a record in one login's zone is never used for the same record name in
    /// another login's zone (the cached record carries its zone; saving it would write there).
    func testTheChangeTagCacheKeepsZonesApart() {
        let cache = SyncSystemFieldsCache(db: a.db)
        let zoneA = CKRecordZone.ID(zoneName: SyncCloudRecordFormat.zoneName(account: "a"))
        let zoneB = CKRecordZone.ID(zoneName: SyncCloudRecordFormat.zoneName(account: "b"))
        let inA = CKRecord.ID(recordName: "transactions.X", zoneID: zoneA)
        let inB = CKRecord.ID(recordName: "transactions.X", zoneID: zoneB)
        cache.save(CKRecord(recordType: SyncCloudRecordFormat.rowType, recordID: inA))
        XCTAssertEqual(cache.record(for: inA)?.recordID, inA)
        XCTAssertNil(cache.record(for: inB), "zone B never gets zone A's copy")
        cache.removeAll(zone: zoneB)
        XCTAssertNotNil(cache.record(for: inA), "clearing zone B keeps zone A")
        cache.removeAll(zone: zoneA)
        XCTAssertNil(cache.record(for: inA))
    }

    func testRowsFromBeforeSyncAreSentAfterTheFirstPull() throws {
        let uuid = try addTransaction(on: a, title: "Legacy")
        a.db.runStatement("DELETE FROM SyncFieldState;", [])
        XCTAssertNil(a.store.row(SyncRowKey(table: "transactions", id: uuid))?.clocks["title"])

        _ = try a.sync(cloud)
        XCTAssertNotNil(cloud.rows[SyncRowKey(table: "transactions", id: uuid)])
        _ = try b.sync(cloud)
        XCTAssertEqual(value(b, "title", uuid: uuid) as? String, "Legacy")
    }

    /// Old rows whose link exists only as a local integer, and one with a dead link. The repairs
    /// before sending write single fields; they used to run before the whole-row stamp, so these rows
    /// went out with one field and the other device dropped them as incomplete (real-copy run,
    /// 2026-12-10: 613 transactions never arrived).
    func testOldRowsThatTheRepairsTouchArriveWhole() throws {
        let head = try addTransaction(on: a, title: "Rent", amount: 90_000)
        let month = try addTransaction(on: a, title: "Rent", amount: 90_000)
        let lost = try addTransaction(on: a, title: "Lost", amount: 1_500)
        let headId = a.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [head]) as! Int
        a.db.runStatement("UPDATE Transactions SET is_recurring = 1 WHERE uuid = ?;", [head])
        a.db.runStatement("UPDATE Transactions SET parent_transaction_id = ?, parent_transaction_uuid = NULL WHERE uuid = ?;", [headId, month])
        a.db.runStatement("UPDATE Transactions SET is_recurring = 1, parent_transaction_id = 99999, parent_transaction_uuid = NULL WHERE uuid = ?;", [lost])
        a.db.runStatement("DELETE FROM SyncFieldState;", [])

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for uuid in [head, month, lost] {
            XCTAssertNotNil(value(b, "title", uuid: uuid), "\(uuid) arrived whole")
            XCTAssertNotNil(value(b, "amount", uuid: uuid))
        }
        XCTAssertEqual(value(b, "parent_transaction_uuid", uuid: month) as? String, head, "the integer link travelled as a uuid")
        XCTAssertEqual(value(b, "is_recurring", uuid: lost) as? Int, 0, "a dead link arrives as a one-off")
    }

    /// A row from before sync that an app pass edited before the first sync (the USD reprice) has a
    /// clock for the edited field only. It must still arrive whole (real run: 76 such rows were
    /// skipped as incomplete on the Mac). The filled-in fields never beat a real edit elsewhere.
    func testAnOldRowEditedBeforeTheFirstSyncArrivesWhole() throws {
        let repriced = try addTransaction(on: a, title: "Salary", amount: 1_000)
        a.db.runStatement("DELETE FROM SyncFieldState;", [])
        a.db.runStatement("UPDATE Transactions SET amount = 1100 WHERE uuid = ?;", [repriced])
        XCTAssertEqual(a.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = ?;", [repriced]) as? Int, 1,
                       "only the edited field has a clock, as on the real phone")

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(value(b, "title", uuid: repriced) as? String, "Salary", "arrived whole")
        XCTAssertEqual(value(b, "amount", uuid: repriced) as? Int, 1_100)

        // The filled-in fields carry the oldest clock: a later rename on B beats them on A.
        b.db.runStatement("UPDATE Transactions SET title = 'Pay' WHERE uuid = ?;", [repriced])
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        for device in [a!, b!] {
            XCTAssertEqual(value(device, "title", uuid: repriced) as? String, "Pay")
            XCTAssertEqual(value(device, "amount", uuid: repriced) as? Int, 1_100)
        }
        XCTAssertEqual(dirty(a), 0)
    }

    /// The cloud sends a device its own upload back. The run that uploaded takes it right away, so
    /// the next run has nothing to bring (no second "Bringing your data" screen).
    func testTheUploadingRunTakesItsOwnUploadBack() throws {
        _ = try addTransaction(on: a, title: "Rent")
        _ = try addTransaction(on: a, title: "Gym")
        let first = try a.sync(cloud)
        XCTAssertEqual(first.pushedChanges, 2)
        XCTAssertEqual(first.ownUploadsReceived, 2, "the echo is taken inside the upload")
        let next = try a.sync(cloud)
        XCTAssertEqual(next.pulledChanges, 0, "nothing left to bring")
        XCTAssertEqual(dirty(a), 0)
    }

    /// A change from another device that lands between the upload and its echo is not taken by the
    /// quiet pass: the next run takes it with every check.
    func testAnotherDevicesChangeIsLeftForTheNextRun() throws {
        _ = try b.sync(cloud)
        let echoing = EchoInterleavingCloud(inner: cloud)
        echoing.afterFirstPush = { [unowned self] in
            _ = try? self.addTransaction(on: self.b, title: "From B")
            _ = try? self.b.sync(self.cloud)
        }
        _ = try addTransaction(on: a, title: "From A")
        let first = try a.sync(echoing)
        XCTAssertEqual(first.ownUploadsReceived, 0, "a page with news is left alone")
        XCTAssertNil(a.scalar("SELECT 1 FROM Transactions WHERE title = 'From B';"))
        let next = try a.sync(cloud)
        XCTAssertGreaterThan(next.pulledChanges, 0)
        XCTAssertNotNil(a.scalar("SELECT 1 FROM Transactions WHERE title = 'From B';"), "the next run takes it")
    }

    /// A synced statement that looks empty here (its rows are still on their way, or never came) is
    /// not deleted for it: the delete would reach every device. A statement no other device has
    /// seen is still cleaned up.
    func testAnEmptyLookingSyncedStatementIsNotDeleted() throws {
        func addStatement(on device: Device) -> String {
            device.db.runStatement("""
                INSERT INTO CreditCardStatements (credit_card_id, closing_date, due_date, user_id, created_at, updated_at)
                VALUES (1, 1700000000, 1700600000, ?, 1700000000, 1700000000);
                """, [account!])
            return device.scalar("SELECT uuid FROM CreditCardStatements ORDER BY id DESC LIMIT 1;") as! String
        }
        func emptyCleanup(on device: Device, uuid: String) {
            let id = device.scalar("SELECT id FROM CreditCardStatements WHERE uuid = ?;", [uuid]) as! Int
            CreditCardService(stmtRepo: StatementRepository(db: device.db),
                              transactionRepo: TransactionRepository(db: device.db))
                .recalculateStatementTotal(statementId: id)
        }
        func deleted(_ device: Device, _ uuid: String) -> Int? {
            device.scalar("SELECT is_deleted FROM CreditCardStatements WHERE uuid = ?;", [uuid]) as? Int
        }
        let synced = addStatement(on: a)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(deleted(b, synced), 0, "arrived")
        emptyCleanup(on: b, uuid: synced)
        XCTAssertEqual(deleted(b, synced), 0, "a synced statement stays")
        XCTAssertEqual(dirty(b), 0, "and no delete goes out")

        let local = addStatement(on: b)
        emptyCleanup(on: b, uuid: local)
        XCTAssertEqual(deleted(b, local), 1, "a statement only this device has is still cleaned up")
    }

    /// The months of a stopped series (its first row lost its own parent, so the repair keeps it
    /// but stops it) are still repeat months for the edit and delete choices, not installments.
    func testMonthsOfAStoppedSeriesStayRepeatMonths() throws {
        let head = try addTransaction(on: a, title: "Gym")
        let month = try addTransaction(on: a, title: "Gym")
        let headId = a.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [head]) as! Int
        a.db.runStatement("UPDATE Transactions SET is_recurring = 1, parent_transaction_id = 88888 WHERE uuid = ?;", [head])
        a.db.runStatement("UPDATE Transactions SET parent_transaction_id = ? WHERE uuid = ?;", [headId, month])
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        for device in [a!, b!] {
            TransactionRepository.invalidateCache()
            let all = TransactionRepository(db: device.db).fetchAllTransactions()
            let childId = device.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [month]) as? Int
            let child = try XCTUnwrap(all.first { $0.id == childId })
            let parent = try XCTUnwrap(all.first { $0.id == child.parentTransactionId })
            XCTAssertEqual(TransactionComplexityType.instance(of: child, parent: parent), .recurringInstance)
            XCTAssertEqual(child.mode, .recurring)
        }
    }

    /// Months whose first row is gone, and months the user linked with "Only link", reach the other
    /// phone as the same rows with the same links. Neither phone makes a new month from them.
    func testAStoppedSeriesMadeFromLooseMonthsAddsNoMonthOnEitherDevice() throws {
        func addMonth(_ title: String, _ month: Int) throws -> Int {
            let anchor = Date().monthAnchor(offsetByMonths: month)
            let id = try TransactionRepository(db: a.db).insertTransactionAndGetId(
                TransactionModel(title: title, category: "utilities", amount: 5_000, type: "expense",
                                 dateTimestamp: anchor + 9 * 86_400, budgetMonthDate: anchor,
                                 isRecurring: nil, parentTransactionId: nil, seriesPeriod: anchor))
            TransactionRepository.invalidateCache()
            return id
        }
        func rows(_ device: Device) -> Set<String> {
            Set(device.db.queryRows("""
                SELECT uuid || '|' || title || '|' || amount || '|' || date || '|' || budget_month_date || '|'
                    || COALESCE(is_recurring, 0) || '|' || COALESCE(parent_transaction_uuid, '-') AS r
                FROM Transactions;
                """, []).compactMap { $0["r"] as? String })
        }
        func headIds(_ device: Device) -> [Int] {
            device.db.queryRows("SELECT DISTINCT parent_transaction_id AS p FROM Transactions;", []).compactMap { $0["p"] as? Int }
        }

        // The first row of "Lost" is gone: the sync repair keeps its months as one stopped series.
        for month in 1...4 {
            let id = try addMonth("Lost", month)
            XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET parent_transaction_id = 99999, parent_transaction_uuid = NULL WHERE id = ?;", [id]))
        }
        // "Linked" are single rows that the user links without repeating.
        let first = try addMonth("Linked", 1)
        for month in 2...4 { _ = try addMonth("Linked", month) }
        let linker = LooseSeriesLinker(repo: TransactionRepository(db: a.db), db: a.db)
        try linker.link(try XCTUnwrap(linker.plan(from: first)), repeats: false)

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)

        let sent = rows(a)
        XCTAssertEqual(sent.count, 8)
        XCTAssertEqual(rows(b), sent, "same rows, same links")
        for device in [a!, b!] {
            TransactionRepository.invalidateCache()
            let heads = headIds(device)
            XCTAssertEqual(heads.count, 2, "each name is one series")
            let manager = RecurringTransactionManager(transactionRepo: TransactionRepository(db: device.db), db: device.db)
            for head in heads {
                XCTAssertEqual(manager.materializeSeries(parentId: head), 0)
            }
            XCTAssertEqual(rows(device), sent, "no month was added, changed or removed")
            XCTAssertTrue(RecurringDuplicateCleanup.findDuplicates(db: device.db).isEmpty)
        }
    }

    /// A repeat on two days: the other phone gets the rows and the rule, and both make the same later
    /// months. A changed rule moves both phones, also when each made months on its own.
    func testARepeatOnTwoDaysIsTheSameOnBothDevices() throws {
        let now = RepeatCalendar.date(20270120)!
        func series(_ device: Device, _ at: Date) -> RepeatSeries {
            RepeatSeries(repo: TransactionRepository(db: device.db), db: device.db, now: at)
        }
        func rows(_ device: Device) -> Set<String> {
            Set(device.db.queryRows("""
                SELECT uuid || '|' || amount || '|' || date || '|' || series_period || '|' || COALESCE(repeat_rule, '-')
                    || '|' || COALESCE(parent_transaction_uuid, '-') AS r
                FROM Transactions WHERE COALESCE(is_deleted, 0) = 0;
                """, []).compactMap { $0["r"] as? String })
        }
        func syncAll() throws {
            for device in [a!, b!, a!, b!] { _ = try device.sync(cloud); TransactionRepository.invalidateCache() }
        }
        let first = RepeatCalendar.date(20270115)!
        let model = TransactionModel(
            title: "Salary", category: "salary", amount: 1_000, type: "income",
            dateTimestamp: Int(first.timeIntervalSince1970), budgetMonthDate: first.monthAnchor, isRecurring: true,
            unadjustedDateTimestamp: Int(first.timeIntervalSince1970), seriesPeriod: first.monthAnchor)
        TransactionRepository.invalidateCache()
        try series(a, now).create(model, pattern: RepeatPattern(days: [.day(15), .lastWorkday]))
        try syncAll()
        XCTAssertFalse(rows(a).isEmpty)
        XCTAssertEqual(rows(b), rows(a))

        // Both phones add the next months alone, then meet.
        let later = RepeatCalendar.date(20270420)!
        for device in [a!, b!] {
            TransactionRepository.invalidateCache()
            XCTAssertGreaterThan(series(device, later).topUp(), 0)
        }
        XCTAssertEqual(rows(b), rows(a), "the same months get the same ids")
        try syncAll()
        XCTAssertEqual(rows(b), rows(a))

        // The second phone changes the rule: every two months, one day.
        TransactionRepository.invalidateCache()
        let target = try XCTUnwrap(TransactionRepository(db: b.db).fetchAllTransactions()
            .first { RepeatCalendar.number($0.unadjustedDate) == 20270515 }?.id)
        let may = RepeatCalendar.date(20270515)!
        try series(b, later).edit(
            id: target,
            newData: TransactionModel(
                title: "Salary", category: "salary", amount: 1_000, type: "income",
                dateTimestamp: Int(may.timeIntervalSince1970), budgetMonthDate: may.monthAnchor, isRecurring: true,
                unadjustedDateTimestamp: Int(may.timeIntervalSince1970), seriesPeriod: may.monthAnchor),
            option: .currentSelection,
            change: RepeatChange(pattern: RepeatPattern(every: 2, days: [.day(15)])))
        try syncAll()
        XCTAssertEqual(rows(b), rows(a))
        for device in [a!, b!] {
            TransactionRepository.invalidateCache()
            let days = TransactionRepository(db: device.db).fetchAllTransactions()
                .map { RepeatCalendar.number($0.unadjustedDate) }.filter { $0 > 20270501 }.sorted()
            XCTAssertEqual(Array(days.prefix(3)), [20270515, 20270715, 20270915])
            XCTAssertEqual(series(device, later).topUp(), 0, "nothing comes back")
            XCTAssertTrue(RecurringDuplicateCleanup.findDuplicates(db: device.db).isEmpty)
        }
    }

    func testAFieldThisAppDoesNotKnowIsKeptAndSentAgain() throws {
        let uuid = try addTransaction(on: a, title: "Future")
        _ = try a.sync(cloud)
        let key = SyncRowKey(table: "transactions", id: uuid)
        let newer = HybridLogicalClock(millis: Int64(Date().timeIntervalSince1970 * 1000) + 1_000, counter: 0, device: "0000000c")
        try cloud.push([SyncChange(table: "transactions", id: uuid, values: ["future_field": .text("x")],
                                   clocks: ["future_field": newer], schema: 2)], from: "0000000c")
        _ = try b.sync(cloud)
        XCTAssertEqual(b.store.row(key)?.values["future_field"], .text("x"))

        b.db.runStatement("UPDATE Transactions SET title = 'Edited' WHERE uuid = ?;", [uuid])
        XCTAssertTrue(b.store.dirtyChanges().first { $0.id == uuid }?.values.keys.contains("future_field") == true)
    }

    // MARK: - Account (plan case C12)

    func testRowsOfAnotherAccountOnTheDeviceAreNotSent() throws {
        _ = try addTransaction(on: a, title: "Mine")
        UIDUserDefaultsManager.shared.currentUserUID = "someone_else"
        _ = try addTransaction(on: a, title: "Theirs")
        UIDUserDefaultsManager.shared.currentUserUID = account

        _ = try a.sync(cloud)
        let titles = cloud.rows.values.compactMap { $0.row.values["title"] }
        XCTAssertEqual(titles, [.text("Mine")])
    }

    /// A device kept the rows of an account deleted on another device (it only signed out), some
    /// still pending. A DIFFERENT login then signs in here: none of those rows is sent to its space.
    func testPendingRowsOfADeletedAccountNeverReachTheNextLogin() throws {
        UIDUserDefaultsManager.shared.currentUserUID = "deleted_account"
        _ = try addTransaction(on: a, title: "Deleted account, pending")
        UIDUserDefaultsManager.shared.currentUserUID = account
        _ = try addTransaction(on: a, title: "New login")

        _ = try a.sync(cloud)
        let titles = cloud.rows.values.compactMap { $0.row.values["title"] }
        XCTAssertEqual(titles, [.text("New login")])
        XCTAssertFalse(a.store.dirtyChanges().contains { $0.values["title"] == .text("Deleted account, pending") })
    }

    func testACloudOfAnotherAccountIsNotRead() throws {
        cloud.marker = "another_account"
        _ = try addTransaction(on: a, title: "Mine")
        XCTAssertEqual(try a.sync(cloud).status, .accountMismatch)
        XCTAssertTrue(cloud.rows.isEmpty)
    }

    // MARK: - CloudKit record format

    func testTheServerMergeKeepsTheNewerFieldOfEachSide() {
        let old = HybridLogicalClock(millis: 100, counter: 0, device: "0000000a")
        let new = HybridLogicalClock(millis: 200, counter: 0, device: "0000000b")
        let server = SyncRowState(values: ["amount": .int(7), "title": .text("A")], clocks: ["amount": new, "title": old])
        let ours = SyncChange(table: "transactions", id: "X", values: ["amount": .int(5), "title": .text("B")],
                              clocks: ["amount": old, "title": new], schema: 1)
        let merged = SyncCloudRecordFormat.merge(server: server, ours: ours)
        XCTAssertEqual(merged.values["amount"], .int(7))
        XCTAssertEqual(merged.values["title"], .text("B"))
    }

    func testRecordNamesSplitAtTheFirstDot() {
        XCTAssertEqual(SyncCloudRecordFormat.split(recordName: "categories.builtin.meals")?.id, "builtin.meals")
        XCTAssertEqual(SyncCloudRecordFormat.split(recordName: "categories.builtin.meals")?.table, "categories")
        XCTAssertNil(SyncCloudRecordFormat.split(recordName: "owner"))
    }

    func testPayloadAndClocksRoundTrip() {
        let clock = HybridLogicalClock(millis: 1_765_300_000_000, counter: 3, device: "a1b2c3d4")
        let values: [String: SyncValue] = ["amount": .int(5_000), "title": .text("Coffee"), "is_paid": .bool(true), "x": .null]
        let row = SyncCloudRecordFormat.decode(
            payload: SyncCloudRecordFormat.encodePayload(values),
            clocks: SyncCloudRecordFormat.encodeClocks(["amount": clock]))
        XCTAssertEqual(row?.values, values)
        XCTAssertEqual(row?.clocks["amount"], clock)
    }

    // MARK: - Entitlements (test plan rule 3)

    func testDebugUsesCloudKitDevelopmentAndReleaseUsesProduction() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Finova")
        func plist(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            return try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        }
        let debug = try plist("FinovaDebug.entitlements")
        XCTAssertEqual(debug["com.apple.developer.icloud-container-environment"] as? String, "Development")
        XCTAssertEqual(debug["com.apple.developer.icloud-container-identifiers"] as? [String],
                       ["iCloud.com.arthurrios.FinanceApp.sync"])
        // The app target's Debug config must use that file, and Release must not.
        let project = try String(contentsOf: folder.deletingLastPathComponent()
            .appendingPathComponent("Finova.xcodeproj/project.pbxproj"), encoding: .utf8)
        let blocks = project.components(separatedBy: "isa = XCBuildConfiguration;")
            .filter { $0.contains("PRODUCT_BUNDLE_IDENTIFIER = com.arthurrios.FinanceApp;") }
        func entitlements(_ config: String) -> String? {
            blocks.first { $0.contains("name = \(config);") }?
                .components(separatedBy: "\n")
                .first { $0.contains("CODE_SIGN_ENTITLEMENTS") }?
                .trimmingCharacters(in: .whitespaces)
        }
        XCTAssertEqual(entitlements("Debug"), "CODE_SIGN_ENTITLEMENTS = Finova/FinovaDebug.entitlements;")
        XCTAssertEqual(entitlements("Release"), "CODE_SIGN_ENTITLEMENTS = Finova/Finova.entitlements;")
        // 2.0: App Store and TestFlight builds sync (Arthur, 2026-12-11). They reach only the sync
        // container, with no environment key, so the store build uses CloudKit Production.
        let release = try plist("Finova.entitlements")
        XCTAssertEqual(release["com.apple.developer.icloud-container-identifiers"] as? [String],
                       ["iCloud.com.arthurrios.FinanceApp.sync"])
        XCTAssertNil(release["com.apple.developer.icloud-container-environment"], "Release must use Production")
        // The screenshot build never reaches iCloud.
        XCTAssertNil(try plist("FinovaDemo.entitlements")["com.apple.developer.icloud-container-identifiers"])

        // Nituva Sync (config SyncTest) runs on a real phone next to the real app: it must have its
        // own bundle id (own sandbox) and reach only the sync container, in Development.
        let syncTest = try plist("FinovaSyncTest.entitlements")
        XCTAssertEqual(syncTest["com.apple.developer.icloud-container-environment"] as? String, "Development")
        XCTAssertEqual(syncTest["com.apple.developer.icloud-container-identifiers"] as? [String],
                       ["iCloud.com.arthurrios.FinanceApp.sync"])
        let syncBlock = project.components(separatedBy: "isa = XCBuildConfiguration;")
            // The app's block: the notice extension (4d8f8384) has a SyncTest block too.
            .first { $0.contains("name = SyncTest;") && $0.contains("Finova/FinovaSyncTest.entitlements") }
        XCTAssertTrue(syncBlock?.contains("PRODUCT_BUNDLE_IDENTIFIER = com.arthurrios.FinanceApp.synctest;") == true)
        XCTAssertTrue(syncBlock?.contains("CODE_SIGN_ENTITLEMENTS = Finova/FinovaSyncTest.entitlements;") == true)
    }

    // MARK: - Links

    /// Real-device bug (2026-12-10): demo-seeded series months linked to their series only by
    /// the local integer id. The uuid twin was empty, so the other device got months with no series,
    /// rebuilt every month and sent 611 copies back. The send path must fill the uuid first.
    func testASeriesLinkKeptOnlyAsALocalIdTravelsAsAUuid() throws {
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, is_recurring, user_id)
            VALUES ('Rent', 'housing', 0, 100000, 1796000000, 1795000000, 1, ?);
            """, [account]))
        let parentId = a.scalar("SELECT id FROM Transactions WHERE title = 'Rent';") as! Int
        XCTAssertTrue(a.db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, parent_transaction_id, user_id)
            VALUES ('Rent', 'housing', 0, 100000, 1798600000, 1798000000, ?, ?);
            """, [parentId, account]))
        let parentUuid = a.scalar("SELECT uuid FROM Transactions WHERE id = ?;", [parentId]) as! String
        // Since 2026-12-14 a trigger fills the uuid at insert; rows made by older builds have only
        // the local id, so take it away again to test those.
        XCTAssertTrue(a.db.runStatement("UPDATE Transactions SET parent_transaction_uuid = NULL WHERE parent_transaction_id = ?;", [parentId]))
        XCTAssertNil(a.scalar("SELECT parent_transaction_uuid FROM Transactions WHERE parent_transaction_id = ?;", [parentId]))

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        let childOnB = b.db.queryRows("SELECT parent_transaction_uuid, parent_transaction_id FROM Transactions WHERE budget_month_date = 1798000000;", []).first
        XCTAssertEqual(childOnB?["parent_transaction_uuid"] as? String, parentUuid)
        let parentOnB = b.scalar("SELECT id FROM Transactions WHERE uuid = ?;", [parentUuid]) as? Int
        XCTAssertEqual(childOnB?["parent_transaction_id"] as? Int, parentOnB, "B links the month to its series")
    }

    // MARK: - Settings (balance offset, balance start)

    private func setting(_ device: Device, _ name: String) -> Int? {
        device.scalar("SELECT value FROM SyncSettings WHERE uuid = ? AND user_id = ?;",
                      [SyncedSettings.uuid(name), account]) as? Int
    }

    private func clockCount(_ device: Device, _ name: String) -> Int {
        device.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ?;",
                      [SyncedSettings.uuid(name)]) as? Int ?? 0
    }

    /// The old bug: phone has the real offset, a new device joins with its default and the
    /// phone's value must survive on both.
    func testTheBalanceOffsetOfTheFullDeviceReachesTheNewDeviceAndSurvives() throws {
        SyncedSettings.recordEdit(SyncedSettings.balanceOffset, value: 12_345, uid: account, db: a.db)
        XCTAssertGreaterThan(clockCount(a, SyncedSettings.balanceOffset), 0, "an edit gets a clock")
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)
        XCTAssertEqual(setting(a, SyncedSettings.balanceOffset), 12_345)
        XCTAssertEqual(setting(b, SyncedSettings.balanceOffset), 12_345)
    }

    /// The empty device turns sync on FIRST. Its decided balance start has no clock, so the full
    /// device's values still win when it joins.
    func testTheFullDevicesBalanceStartWinsWhenTheEmptyDeviceSyncsFirst() throws {
        // The empty device decided "all history" (offset 0): a default, so it writes no row.
        let defaults = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        defaults.set(BalanceHistoryStart.allHistory,
                     forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceHistoryStart, uid: account))
        SyncedSettings.backfill(uid: account, defaults: defaults, db: b.db)
        XCTAssertNil(setting(b, SyncedSettings.balanceHistoryStart))
        // The full device had adjusted its balance: a fixed start, decided, no clock.
        SyncedSettings.recordUnclocked(SyncedSettings.balanceHistoryStart, value: 1_790_000_000, uid: account, db: a.db)
        XCTAssertEqual(clockCount(a, SyncedSettings.balanceHistoryStart), 0, "a decided value has no clock")
        SyncedSettings.recordEdit(SyncedSettings.balanceOffset, value: 500, uid: account, db: a.db)

        _ = try b.sync(cloud)   // empty device first
        _ = try a.sync(cloud)   // full device second
        _ = try b.sync(cloud)

        XCTAssertEqual(setting(a, SyncedSettings.balanceHistoryStart), 1_790_000_000)
        XCTAssertEqual(setting(b, SyncedSettings.balanceHistoryStart), 1_790_000_000)
        XCTAssertEqual(setting(a, SyncedSettings.balanceOffset), 500)
        XCTAssertEqual(setting(b, SyncedSettings.balanceOffset), 500)
        XCTAssertTrue(SyncedSettings.applyToDefaults(uid: account, defaults: defaults, db: b.db))
        XCTAssertEqual(defaults.integer(forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceHistoryStart, uid: account)),
                       1_790_000_000, "the empty device's 'all history' is replaced")
    }

    func testANewDeviceNeverSendsAZeroOffsetFromBeforeSync() throws {
        let defaults = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        defaults.set(0, forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceOffset, uid: account))
        SyncedSettings.backfill(uid: account, defaults: defaults, db: b.db)
        XCTAssertNil(setting(b, SyncedSettings.balanceOffset), "a zero offset is the default, not a value")

        defaults.set(700, forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceOffset, uid: account))
        SyncedSettings.backfill(uid: account, defaults: defaults, db: b.db)
        XCTAssertEqual(setting(b, SyncedSettings.balanceOffset), 700)
        XCTAssertEqual(clockCount(b, SyncedSettings.balanceOffset), 0, "backfilled values have no clock")
    }

    /// A setting's uuid comes from its name, and the table holds a uuid once: the second person who
    /// used a phone could save none of these settings. Each has their own row now, sends the same
    /// uuid as on any other phone, and never touches the other's value or clocks.
    func testTwoPeopleOnOnePhoneKeepAndSyncTheirOwnSettings() throws {
        let name = SyncedSettings.mainAccountName
        let second = "second_\(account!)"
        let otherPhone = Device(id: "0000000c", account: second)
        defer { otherPhone.remove() }
        let secondCloud = MergingFakeCloud()
        let secondStore = DatabaseSyncStore(db: a.db, account: second, backup: { _ in true })
        func syncSecond() throws {
            let clock = HybridLogicalClockGenerator(device: "0000000a")
            if let local = secondStore.currentLocalClock() { clock.observe(local) }
            _ = try SyncSession(store: secondStore, cloud: secondCloud, clock: clock).run(SyncRunOptions())
        }
        func text(_ db: DBHelper, _ uid: String) -> String? { SyncedSettings.text(name, uid: uid, db: db) }
        let key = SyncRowKey(table: "settings", id: SyncedSettings.uuid(name))

        SyncedSettings.recordTextEdit(name, value: "Itau", uid: account, db: a.db)
        _ = try a.sync(cloud)
        let firstClock = cloud.rows[key]?.row.clocks["value"]
        XCTAssertNotNil(firstClock)

        SyncedSettings.recordTextEdit(name, value: "Nubank", uid: second, db: a.db)
        XCTAssertEqual(text(a.db, account), "Itau")
        XCTAssertEqual(text(a.db, second), "Nubank")

        // The first person's sync sends nothing of it, and their clock stays.
        _ = try a.sync(cloud)
        XCTAssertEqual(cloud.rows.keys.filter { $0.table == "settings" }, [key])
        XCTAssertEqual(cloud.rows[key]?.row.values["value"], .text("Itau"))
        XCTAssertEqual(cloud.rows[key]?.row.clocks["value"], firstClock)

        // The second person's goes out under the plain uuid, and their other phone reads it.
        try syncSecond()
        XCTAssertEqual(secondCloud.rows.keys.filter { $0.table == "settings" }, [key])
        XCTAssertEqual(secondStore.unsentFields(key), [])
        _ = try otherPhone.sync(secondCloud)
        XCTAssertEqual(text(otherPhone.db, second), "Nubank")

        // And back: an edit there reaches only the second person's row here.
        Thread.sleep(forTimeInterval: 0.01)
        SyncedSettings.recordTextEdit(name, value: "Inter", uid: second, db: otherPhone.db)
        _ = try otherPhone.sync(secondCloud)
        try syncSecond()
        XCTAssertEqual(text(a.db, second), "Inter")
        XCTAssertEqual(text(a.db, account), "Itau")
        XCTAssertEqual(secondStore.allRows()[key]?.values["value"], .text("Inter"))

        // "Use the cloud's data" for the second person leaves the first one's clocks alone.
        _ = try secondStore.dropLocalDataForCloud()
        XCTAssertEqual(a.store.row(key)?.clocks["value"], firstClock)
    }

    /// The second person's setting can also arrive from the cloud first.
    func testASecondPersonsSettingArrivesOnAPhoneThatHasTheFirstPersons() throws {
        let name = SyncedSettings.walletSplit
        let second = "second_\(account!)"
        let otherPhone = Device(id: "0000000c", account: second)
        defer { otherPhone.remove() }
        let secondCloud = MergingFakeCloud()
        SyncedSettings.recordTextEdit(name, value: "equal", uid: account, db: a.db)
        SyncedSettings.recordTextEdit(name, value: "main", uid: second, db: otherPhone.db)
        _ = try otherPhone.sync(secondCloud)

        let store = DatabaseSyncStore(db: a.db, account: second, backup: { _ in true })
        _ = try SyncSession(store: store, cloud: secondCloud, clock: HybridLogicalClockGenerator(device: "0000000a"))
            .run(SyncRunOptions())
        XCTAssertEqual(SyncedSettings.text(name, uid: second, db: a.db), "main")
        XCTAssertEqual(SyncedSettings.text(name, uid: account, db: a.db), "equal")
        XCTAssertTrue(store.skippedRows.filter { $0.0.table == "settings" }.isEmpty)
    }

    /// The demo seeder's reset to 0 must not write a clocked row that would beat another
    /// device's real offset; Adjust balance must.
    func testAResetOffsetWritesNoSyncedRowButAnEditDoes() {
        let shared = DBHelper.shared
        let row = { shared.queryRows("SELECT value FROM SyncSettings WHERE uuid = ? AND user_id = ?;",
                                     [SyncedSettings.uuid(SyncedSettings.balanceOffset), self.account!]).first }
        defer {
            shared.runStatement("DELETE FROM SyncSettings WHERE user_id = ?;", [account!])
            UserDefaults.standard.removeObject(forKey: "balanceOffset_\(account!)")
            UserDefaults.standard.removeObject(forKey: "balanceOffset_\(account!)_localTs")
        }
        UIDUserDefaultsManager.shared.setCurrentUserBalanceOffset(0, syncs: false)
        XCTAssertNil(row(), "a reset writes no synced row")
        UIDUserDefaultsManager.shared.setCurrentUserBalanceOffset(300)
        XCTAssertEqual(row()?["value"] as? Int, 300, "Adjust balance writes the synced row")
    }

    /// Both devices adjusted their balance before sync and decided different start months. Each
    /// offset was calibrated against its own start, so the pair must travel together: both devices
    /// end with the offset AND start of the same device (the latest edit), never a mix.
    func testTwoDevicesThatDecidedDifferentStartsEndWithOnePair() throws {
        let defaultsA = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        let defaultsB = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        let startKey = SyncedSettings.defaultsKey(SyncedSettings.balanceHistoryStart, uid: account)
        defaultsA.set(1_780_000_000, forKey: startKey)
        defaultsB.set(1_790_000_000, forKey: startKey)
        SyncedSettings.recordUnclocked(SyncedSettings.balanceHistoryStart, value: 1_780_000_000, uid: account, db: a.db)
        SyncedSettings.recordUnclocked(SyncedSettings.balanceHistoryStart, value: 1_790_000_000, uid: account, db: b.db)
        SyncedSettings.recordOffsetEdit(111, uid: account, defaults: defaultsA, db: a.db)
        Thread.sleep(forTimeInterval: 0.01)
        SyncedSettings.recordOffsetEdit(222, uid: account, defaults: defaultsB, db: b.db)   // the latest edit

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)

        for device in [a!, b!] {
            XCTAssertEqual(setting(device, SyncedSettings.balanceOffset), 222)
            XCTAssertEqual(setting(device, SyncedSettings.balanceHistoryStart), 1_790_000_000,
                           "the start of the device whose offset won")
        }
        // And in the other order of joining, the same pair wins.
        XCTAssertEqual(SyncedSettings.applyToDefaults(uid: account, defaults: defaultsA, db: a.db), true)
        XCTAssertEqual(defaultsA.integer(forKey: startKey), 1_790_000_000)
    }

    /// An offset edit with start "all history" still sends the start, so the other device's fixed
    /// start can not pair with this offset.
    func testAnOffsetEditSendsTheAllHistoryStartWithIt() throws {
        let defaultsA = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        defaultsA.set(BalanceHistoryStart.allHistory,
                      forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceHistoryStart, uid: account))
        SyncedSettings.recordUnclocked(SyncedSettings.balanceHistoryStart, value: 1_790_000_000, uid: account, db: b.db)
        SyncedSettings.recordOffsetEdit(333, uid: account, defaults: defaultsA, db: a.db)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(setting(b, SyncedSettings.balanceOffset), 333)
        XCTAssertEqual(setting(b, SyncedSettings.balanceHistoryStart), BalanceHistoryStart.allHistory)
    }

    /// Real-device run 3 (2026-12-10): the Mac kept an old offset in UserDefaults after wipe-local.
    /// Its first sync must take the phone's edited offset, never send the old one back.
    func testAWipedDeviceWithAnOldOffsetInDefaultsTakesTheEditedOffset() throws {
        let defaultsA = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        SyncedSettings.recordOffsetEdit(1_268_284, uid: account, defaults: defaultsA, db: a.db)
        _ = try a.sync(cloud)

        let defaultsB = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        defaultsB.set(159_712, forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceOffset, uid: account))
        SyncedSettings.backfill(uid: account, defaults: defaultsB, db: b.db)
        _ = try b.sync(cloud)
        SyncedSettings.applyToDefaults(uid: account, defaults: defaultsB, db: b.db)
        SyncedSettings.backfill(uid: account, defaults: defaultsB, db: b.db)
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)

        XCTAssertEqual(setting(b, SyncedSettings.balanceOffset), 1_268_284)
        XCTAssertEqual(setting(a, SyncedSettings.balanceOffset), 1_268_284, "the phone keeps its edit")
        XCTAssertEqual(defaultsB.integer(forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceOffset, uid: account)), 1_268_284)
    }

    func testPulledSettingsReachUserDefaults() throws {
        SyncedSettings.recordEdit(SyncedSettings.balanceOffset, value: 4_200, uid: account, db: a.db)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        let defaults = UserDefaults(suiteName: "SyncedSettingsTests-\(UUID().uuidString)")!
        XCTAssertTrue(SyncedSettings.applyToDefaults(uid: account, defaults: defaults, db: b.db))
        XCTAssertEqual(defaults.integer(forKey: SyncedSettings.defaultsKey(SyncedSettings.balanceOffset, uid: account)), 4_200)
        XCTAssertFalse(SyncedSettings.applyToDefaults(uid: account, defaults: defaults, db: b.db), "no change the second time")
    }

    // MARK: - Clocks of a uuid no row has (the "dirty 5495" on the test devices)

    private func fieldStates(_ device: Device, uuid: String) -> [String: Int] {
        var out: [String: Int] = [:]
        for row in device.db.queryRows("SELECT field, dirty FROM SyncFieldState WHERE tbl = 'transactions' AND uuid = ?;", [uuid]) {
            out[row["field"] as! String] = row["dirty"] as? Int
        }
        return out
    }

    func testANewRowThatTakesAnotherUuidLeavesNoClocksForTheOldOne() throws {
        let first = try addTransaction(on: a, title: "Parcela 1/3")
        XCTAssertEqual(fieldStates(a, uuid: first)["*"], 1)
        let fixed = UUID().uuidString
        a.db.runStatement("UPDATE Transactions SET uuid = ? WHERE uuid = ?;", [fixed, first])

        XCTAssertEqual(fieldStates(a, uuid: first), [:], "never sent: nothing to tell other devices")
        XCTAssertEqual(fieldStates(a, uuid: fixed)["*"], 1)
        XCTAssertEqual(a.store.dirtyChanges().map(\.id), [fixed])
    }

    func testASentRowThatTakesAnotherUuidSendsADeleteForTheOldOne() throws {
        let old = try addTransaction(on: a, title: "Mercado")
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [old]) as? Int, 1)

        let fixed = UUID().uuidString
        a.db.runStatement("UPDATE Transactions SET uuid = ? WHERE uuid = ?;", [fixed, old])
        XCTAssertEqual(fieldStates(a, uuid: old), [syncDeletedField: 1], "only a delete is left to send")

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(fieldStates(a, uuid: old)[syncDeletedField], 0, "the delete was sent")
        XCTAssertFalse(fieldStates(a, uuid: old).values.contains(1), "nothing of the old uuid is left to send")
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [old]) as? Int, 0,
                       "the other device drops the old copy")
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [fixed]) as? Int, 1)
    }

    func testOldOrphanClocksArePrunedButAHardDeleteIsStillSent() throws {
        let gone = try addTransaction(on: a, title: "Apagada")
        a.db.runStatement("DELETE FROM Transactions WHERE uuid = ?;", [gone])
        a.db.runStatement("""
            INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty)
            VALUES ('transactions', 'GHOST-ROW', '*', '0001796918217879-0000-0000000a', 1);
            """, [])
        _ = try a.sync(cloud)  // first pull done, so later runs send

        let changes = a.store.dirtyChanges()
        XCTAssertEqual(fieldStates(a, uuid: "GHOST-ROW"), [:])
        XCTAssertFalse(changes.contains { $0.id == "GHOST-ROW" })
        XCTAssertEqual(fieldStates(a, uuid: gone)[syncDeletedField], 0, "the hard delete went out in the first sync")
        XCTAssertEqual(cloud.rows[SyncRowKey(table: "transactions", id: gone)]?.row.values[syncDeletedField], .bool(true))
    }

    // MARK: - Built-in categories (one uuid shared by this account's row and the no-user template)

    private func hidden(_ device: Device, _ key: String) -> Int? {
        device.scalar("SELECT is_hidden FROM Categories WHERE uuid = ? AND user_id = ?;", ["builtin." + key, account]) as? Int
    }

    private func categoryDirty(_ device: Device) -> Int {
        device.scalar("SELECT COUNT(*) FROM SyncFieldState WHERE tbl = 'categories' AND dirty = 1;") as? Int ?? -1
    }

    func testABuiltInCategoryHiddenOnOneDeviceIsHiddenOnTheOther() throws {
        for device in [a!, b!] {
            CategoryRepository(db: device.db, user: { nil }).ensureBuiltIns()
        }
        CategoryRepository(db: a.db, user: { self.account }).ensureBuiltIns()
        a.db.runStatement("UPDATE Categories SET is_hidden = 1 WHERE uuid = 'builtin.meals' AND user_id = ?;", [account])
        _ = try a.sync(cloud)

        // B joins later: its defaults are seeded after A's edit, and still lose to it.
        CategoryRepository(db: b.db, user: { self.account }).ensureBuiltIns()
        _ = try b.sync(cloud)
        _ = try a.sync(cloud)

        XCTAssertEqual(hidden(b, "meals"), 1, "the hide reached the other device")
        XCTAssertEqual(hidden(a, "meals"), 1, "a later device's defaults never undo it")
        XCTAssertEqual(categoryDirty(a), 0)
        XCTAssertEqual(categoryDirty(b), 0, "built-ins no longer stay dirty forever")
    }

    func testRunsThatStartOnTheirOwnWaitForTheLogin() {
        // Without Face ID the app shows the login at each start while the Firebase session stays.
        var gate = SyncLoginGate()
        for reason in ["launch", "foreground", "poll"] {
            XCTAssertFalse(gate.allows(reason: reason), "\(reason) waits behind the login screen")
        }
        XCTAssertTrue(gate.allows(reason: "signed in"), "a run the user asked for is not held")
        XCTAssertTrue(gate.open(), "the dashboard is the launch's run")
        XCTAssertFalse(gate.open(), "later visits do not ask again")
        XCTAssertTrue(gate.allows(reason: "poll"))
        gate.close()
        XCTAssertFalse(gate.allows(reason: "foreground"), "back at the login screen")
    }

    /// 2026-12-12: a device whose app currency was USD rewrote the account's dollar incomes. The
    /// account currency travels like a setting, and a device on another currency converts nothing.
    func testTheAccountCurrencyReachesTheOtherDeviceAndGatesConversion() throws {
        XCTAssertEqual(SyncedSettings.packCurrency("BRL"), 0x42524C, "same wire value as Android")
        XCTAssertEqual(SyncedSettings.unpackCurrency(0x42524C), "BRL")
        XCTAssertNil(SyncedSettings.packCurrency("R$"))
        XCTAssertTrue(SyncedSettings.allowsAutomaticConversion(appCurrency: "USD", uid: account, db: b.db),
                      "no account currency yet: as before sync")

        // A device only offering its currency (no clock) does not count as a pick: a device with its
        // own pick keeps it (two existing devices each offer theirs on their first sync).
        SyncedSettings.recordUnclocked(SyncedSettings.accountCurrency, value: SyncedSettings.packCurrency("USD")!,
                                       uid: account, db: a.db)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(SyncedSettings.storedAccountCurrency(uid: account, db: b.db), "USD")
        XCTAssertFalse(SyncedSettings.isCurrencyEdited(uid: account, db: b.db), "an offer, not a pick")

        SyncedSettings.recordCurrencyEdit("BRL", uid: account, db: a.db)
        _ = try a.sync(cloud)
        _ = try b.sync(cloud)

        XCTAssertEqual(SyncedSettings.storedAccountCurrency(uid: account, db: b.db), "BRL")
        XCTAssertTrue(SyncedSettings.isCurrencyEdited(uid: account, db: b.db), "a pick beats the offer everywhere")
        XCTAssertTrue(SyncedSettings.allowsAutomaticConversion(appCurrency: "BRL", uid: account, db: b.db))
        XCTAssertFalse(SyncedSettings.allowsAutomaticConversion(appCurrency: "USD", uid: account, db: b.db),
                       "a device on dollars writes no converted amount")
    }

    func testUntouchedBuiltInsAreNeverSent() throws {
        // Every install seeds the same 27 rows with the same fixed uuids. Sent, each new install put
        // 27 more records in the cloud (a reinstall read them back as "received 54").
        CategoryRepository(db: a.db, user: { self.account }).ensureBuiltIns()
        _ = try a.sync(cloud)
        CategoryRepository(db: b.db, user: { self.account }).ensureBuiltIns()
        _ = try b.sync(cloud)

        XCTAssertFalse(cloud.rows.keys.contains { $0.table == "categories" }, "no seed reached the cloud")
        XCTAssertEqual(categoryDirty(a), 0)
        XCTAssertEqual(categoryDirty(b), 0)
        XCTAssertEqual(b.scalar("SELECT COUNT(*) FROM Categories WHERE uuid LIKE 'builtin.%' AND user_id = ?;", [account]) as? Int,
                       BuiltInCategory.allCases.count, "each device still has every default")
    }

    func testABuiltInEditReachesADeviceThatHasOnlyTheTemplate() throws {
        CategoryRepository(db: a.db, user: { self.account }).ensureBuiltIns()
        a.db.runStatement("UPDATE Categories SET name = 'Comida' WHERE uuid = 'builtin.meals' AND user_id = ?;", [account])
        CategoryRepository(db: b.db, user: { nil }).ensureBuiltIns()
        XCTAssertEqual(categoryDirty(b), 0, "a template made before login never syncs")

        _ = try a.sync(cloud)
        _ = try b.sync(cloud)
        XCTAssertEqual(b.scalar("SELECT name FROM Categories WHERE uuid = 'builtin.meals' AND user_id = ?;", [account]) as? String,
                       "Comida")
        XCTAssertNil(b.scalar("SELECT name FROM Categories WHERE uuid = 'builtin.meals' AND user_id IS NULL;"),
                     "the template is left as it was")
    }
}
