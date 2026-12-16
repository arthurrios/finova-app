//
//  SyncFieldClocksTests.swift
//  FinovaTests
//
//  Plan step 3a: SQL triggers stamp a clock on every change to a synced field.
//  Every test uses its own throw-away database file. Nothing is sent anywhere.
//

import SQLite3
import XCTest
@testable import Finova

final class SyncFieldClocksTests: XCTestCase {
    private var dbPath: URL!
    private var db: DBHelper!
    private let device = "0a1b2c3d"

    override func setUp() {
        super.setUp()
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaSyncClocks-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath, syncDeviceId: device)
    }

    override func tearDown() {
        db = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath.path + suffix)
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private func insertTransaction(uuid: String, title: String = "Coffee") {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, uuid)
            VALUES (?, 'food', 1, 500, 1796000000, 1795000000, ?);
            """, [title, uuid]))
    }

    private func states(_ uuid: String, table: String = "transactions") -> [String: (clock: String, dirty: Int)] {
        var result: [String: (String, Int)] = [:]
        for row in db.queryRows("SELECT field, clock, dirty FROM SyncFieldState WHERE tbl = ? AND uuid = ?;",
                                [table, uuid]) {
            result[row["field"] as! String] = (row["clock"] as! String, row["dirty"] as! Int)
        }
        return result
    }

    private func setApplying(_ on: Bool) {
        XCTAssertTrue(db.runStatement("UPDATE SyncClock SET applying = ? WHERE id = 1;", [on ? 1 : 0]))
    }

    private func assertClockShape(_ clock: String, file: StaticString = #filePath, line: UInt = #line) {
        let pattern = "^[0-9]{16}-[0-9a-f]{4}-\(device)$"
        XCTAssertNotNil(clock.range(of: pattern, options: .regularExpression),
                        "bad clock \(clock)", file: file, line: line)
    }

    // MARK: - Tests

    func testEverySyncedTableHasItsFourTriggers() {
        let names = Set(db.queryRows("SELECT name FROM sqlite_master WHERE type = 'trigger';", [])
            .compactMap { $0["name"] as? String })
        for table in SyncFieldClocks.tables {
            for name in SyncFieldClocks.triggerNames(for: table) {
                XCTAssertTrue(names.contains(name), "missing trigger \(name)")
            }
        }
    }

    func testEveryTravellingColumnExistsOnAFreshDatabase() {
        for table in SyncFieldClocks.tables {
            let columns = Set(db.queryRows("SELECT name FROM pragma_table_info(?);", [table.local])
                .compactMap { $0["name"] as? String })
            XCTAssertTrue(columns.contains("uuid"), "\(table.local) has no uuid")
            for column in table.columns {
                XCTAssertTrue(columns.contains(column), "\(table.local).\(column) is missing")
            }
        }
    }

    func testClockRowCarriesThisDatabasesDeviceId() {
        let row = db.queryRows("SELECT device, applying FROM SyncClock WHERE id = 1;", []).first
        XCTAssertEqual(row?["device"] as? String, device)
        XCTAssertEqual(row?["applying"] as? Int, 0)
    }

    func testInsertWritesOneAllFieldsRow() {
        insertTransaction(uuid: "TX-1")
        let s = states("TX-1")
        XCTAssertEqual(Array(s.keys), ["*"])
        XCTAssertEqual(s["*"]?.dirty, 1)
        assertClockShape(s["*"]!.clock)
    }

    func testInsertWithoutUuidIsStampedWhenTheBackstopFillsIt() throws {
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date)
            VALUES ('No uuid', 'food', 1, 100, 1796000000, 1795000000);
            """, []))
        let uuid = try XCTUnwrap(db.queryRows("SELECT uuid FROM Transactions WHERE title = 'No uuid';", [])
            .first?["uuid"] as? String)
        XCTAssertEqual(Array(states(uuid).keys), ["*"])
    }

    func testRepeatedEditsThroughOrAbortKeepOneRowWithRisingClocks() {
        insertTransaction(uuid: "TX-2")
        var clocks: [String] = []
        for (i, verb) in ["UPDATE OR ABORT", "UPDATE OR ROLLBACK", "UPDATE", "UPDATE OR ABORT", "UPDATE"].enumerated() {
            XCTAssertTrue(db.runStatement("\(verb) Transactions SET title = ? WHERE uuid = 'TX-2';", ["T\(i)"]),
                          "\(verb) failed")
            clocks.append(states("TX-2")["title"]!.clock)
        }
        XCTAssertEqual(clocks, clocks.sorted())
        XCTAssertEqual(Set(clocks).count, clocks.count, "a clock was given twice")
        XCTAssertGreaterThan(clocks.last!, states("TX-2")["*"]!.clock)
        XCTAssertEqual(db.queryRows("SELECT COUNT(*) AS n FROM SyncFieldState WHERE uuid = 'TX-2';", [])
            .first?["n"] as? Int, 2)
    }

    func testOnlyChangedSyncedFieldsGetAClock() {
        insertTransaction(uuid: "TX-3")
        // Local-only columns and same-value writes do not count as changes.
        db.runStatement("UPDATE Transactions SET sync_status = 'synced', updated_at = 5, rev = 9 WHERE uuid = 'TX-3';", [])
        db.runStatement("UPDATE Transactions SET title = 'Coffee' WHERE uuid = 'TX-3';", [])
        XCTAssertEqual(Array(states("TX-3").keys), ["*"])

        db.runStatement("UPDATE Transactions SET amount = 900, category = 'home' WHERE uuid = 'TX-3';", [])
        let s = states("TX-3")
        XCTAssertEqual(Set(s.keys), ["*", "amount", "category"])
        XCTAssertEqual(s["amount"]?.clock, s["category"]?.clock, "one row change gives one clock")
    }

    func testSoftDeleteTravelsAsDeletedField() {
        insertTransaction(uuid: "TX-4")
        db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE uuid = 'TX-4';", [])
        XCTAssertNotNil(states("TX-4")["_deleted"])
        XCTAssertNil(states("TX-4")["is_deleted"])
    }

    func testHardDeleteLeavesADeletedRecord() {
        insertTransaction(uuid: "TX-5")
        db.runStatement("DELETE FROM Transactions WHERE uuid = 'TX-5';", [])
        let s = states("TX-5")
        XCTAssertNotNil(s["_deleted"])
        XCTAssertGreaterThan(s["_deleted"]!.clock, s["*"]!.clock)
    }

    func testApplyingFlagStopsStamping() {
        setApplying(true)
        insertTransaction(uuid: "TX-6")
        db.runStatement("UPDATE Transactions SET title = 'X' WHERE uuid = 'TX-6';", [])
        db.runStatement("DELETE FROM Transactions WHERE uuid = 'TX-6';", [])
        setApplying(false)
        XCTAssertTrue(states("TX-6").isEmpty)
    }

    func testUuidChangeStampsTheNewIdentity() {
        insertTransaction(uuid: "TX-7")
        db.runStatement("UPDATE Transactions SET uuid = 'TX-7-derived' WHERE uuid = 'TX-7';", [])
        XCTAssertNotNil(states("TX-7-derived")["*"])
    }

    func testCounterNeverPrintsAFifthDigit() {
        // A clock ahead of the phone's time keeps `now` behind it, so only the counter moves.
        let future = Int(Date().timeIntervalSince1970 * 1000) + 3_600_000
        db.runStatement("UPDATE SyncClock SET last_ms = ?, counter = 65534 WHERE id = 1;", [future])
        insertTransaction(uuid: "TX-8")
        db.runStatement("UPDATE Transactions SET title = 'next' WHERE uuid = 'TX-8';", [])
        let s = states("TX-8")
        assertClockShape(s["*"]!.clock)
        assertClockShape(s["title"]!.clock)
        XCTAssertTrue(s["*"]!.clock.hasPrefix(String(format: "%016ld-ffff", future)))
        XCTAssertTrue(s["title"]!.clock.hasPrefix(String(format: "%016ld-0000", future + 1)))
        XCTAssertGreaterThan(s["title"]!.clock, s["*"]!.clock)
    }

    func testEverySyncedTableStampsInsertsAndEdits() {
        // One plain row per table, then an edit of its first travelling column.
        let inserts: [String: String] = [
            "Budgets": "INSERT INTO Budgets (uuid, month_date, amount) VALUES ('U-budgets', 1795000000, 100);",
            "CreditCards": "INSERT INTO CreditCards (uuid, name, last_four_digits, card_brand, closing_day, due_day, credit_limit, card_color, user_id, created_at, updated_at) VALUES ('U-credit_cards', 'Card', '1234', 'visa', 1, 10, 1000, 'red', 'u', 1, 1);",
            "CreditCardStatements": "INSERT INTO CreditCardStatements (uuid, credit_card_id, closing_date, due_date, total_amount, user_id, created_at, updated_at) VALUES ('U-credit_card_statements', 1, 1, 2, 0, 'u', 1, 1);",
            "BudgetAllocations": "INSERT INTO BudgetAllocations (uuid, month_date, category_key, allocated_amount) VALUES ('U-budget_allocations', 1795000000, 'food', 100);",
            "Wallets": "INSERT INTO Wallets (uuid, name, currency, opening_balance_minor, opening_date) VALUES ('U-wallets', 'W', 'USD', 0, 1);",
            "WalletEntries": "INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date) VALUES ('U-wallet_entries', 'U-wallets', 'deposit', 100, 1);",
            "CurrencyBudgets": "INSERT INTO CurrencyBudgets (uuid, currency, month_date, amount) VALUES ('U-currency_budgets', 'USD', 1795000000, 100);",
            "CurrencyBudgetAllocations": "INSERT INTO CurrencyBudgetAllocations (uuid, currency, month_date, category_key, allocated_amount) VALUES ('U-currency_budget_allocations', 'USD', 1795000000, 'food', 100);",
            "Categories": "INSERT INTO Categories (uuid, key, name) VALUES ('U-categories', 'custom-x', 'X');",
            "SyncSettings": "INSERT INTO SyncSettings (uuid, user_id, name, value) VALUES ('U-settings', 'u', 'balanceOffset', 5);",
            "FamilyGroups": "INSERT INTO FamilyGroups (uuid, name, currency, owner_uid, shared_group_id) VALUES ('U-groups', 'Casa', 'BRL', 'u', 'U-groups');",
            "DeleteActs": "INSERT INTO DeleteActs (uuid, user_id, rows, made_ms) VALUES ('U-delete_acts', 'u', 12, 1);",
            "FamilyGroupMembers": "INSERT INTO FamilyGroupMembers (uuid, uid, name, role, shared_group_id) VALUES ('U-group_members', 'u', 'Ana', 'owner', 'G');",
        ]
        // Every saved table starts a sync: add, edit and delete (2026-12-16).
        var signals = 0
        DBHelper.onLocalEdit = { helper in if helper === self.db { signals += 1 } }
        defer { DBHelper.onLocalEdit = nil }
        for table in SyncFieldClocks.tables where table.local != "Transactions" {
            let uuid = "U-\(table.wire)"
            signals = 0
            XCTAssertTrue(db.runStatement(inserts[table.local]!, []), "insert into \(table.local) failed")
            XCTAssertGreaterThan(signals, 0, "an add in \(table.local) starts a sync")
            XCTAssertEqual(Array(states(uuid, table: table.wire).keys), ["*"], table.local)
            signals = 0
            XCTAssertTrue(db.runStatement("UPDATE \(table.local) SET is_deleted = 1 WHERE uuid = ?;", [uuid]))
            XCTAssertGreaterThan(signals, 0, "a delete in \(table.local) starts a sync")
            XCTAssertNotNil(states(uuid, table: table.wire)["_deleted"], table.local)
        }
    }

    /// 2026-12-14: every local change starts a sync, whatever wrote it; an inbound apply never does.
    func testALocalEditSignalsAndAnInboundApplyDoesNot() {
        var signals = 0
        DBHelper.onLocalEdit = { helper in if helper === self.db { signals += 1 } }
        defer { DBHelper.onLocalEdit = nil }
        insertTransaction(uuid: "TX-SIG")
        XCTAssertGreaterThan(signals, 0, "a local insert signals")
        signals = 0
        db.runStatement("UPDATE Transactions SET title = 'edited' WHERE uuid = 'TX-SIG';", [])
        XCTAssertGreaterThan(signals, 0, "a local edit signals")
        signals = 0
        setApplying(true)
        db.runStatement("UPDATE Transactions SET title = 'from the cloud' WHERE uuid = 'TX-SIG';", [])
        setApplying(false)
        XCTAssertEqual(signals, 0, "an inbound apply does not")
    }

    func testReopenRestampsDeviceAndClearsApplyingAndKeepsTriggers() {
        insertTransaction(uuid: "TX-9")
        setApplying(true)
        db = nil
        db = DBHelper(path: dbPath, syncDeviceId: "ffff0000")
        let row = db.queryRows("SELECT device, applying FROM SyncClock WHERE id = 1;", []).first
        XCTAssertEqual(row?["device"] as? String, "ffff0000")
        XCTAssertEqual(row?["applying"] as? Int, 0)
        db.runStatement("UPDATE Transactions SET title = 'after reopen' WHERE uuid = 'TX-9';", [])
        XCTAssertTrue(states("TX-9")["title"]!.clock.hasSuffix("-ffff0000"))
    }

    func testOldDatabaseWithRowsGetsTriggersAndKeepsItsRows() {
        // Make the file look like a database from before step 3a.
        insertTransaction(uuid: "OLD-1", title: "Old row")
        var raw: OpaquePointer?
        db = nil
        XCTAssertEqual(sqlite3_open(dbPath.path, &raw), SQLITE_OK)
        var drop = "DROP TABLE SyncClock; DROP TABLE SyncFieldState; DROP TABLE SyncState;"
        for table in SyncFieldClocks.tables {
            for name in SyncFieldClocks.triggerNames(for: table) { drop += " DROP TRIGGER \(name);" }
        }
        XCTAssertEqual(sqlite3_exec(raw, drop, nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        db = DBHelper(path: dbPath, syncDeviceId: device)
        XCTAssertEqual(db.queryRows("SELECT title FROM Transactions WHERE uuid = 'OLD-1';", [])
            .first?["title"] as? String, "Old row")
        // Rows from before have no clock yet: the first sync uploads them (step 4).
        XCTAssertTrue(states("OLD-1").isEmpty)
        db.runStatement("UPDATE Transactions SET title = 'Edited' WHERE uuid = 'OLD-1';", [])
        XCTAssertEqual(Array(states("OLD-1").keys), ["title"])
    }
}
