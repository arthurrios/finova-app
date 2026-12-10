//
//  SyncTombstonesTests.swift
//  FinovaTests
//
//  Plan step 3b: deletes leave tombstones, rows with a natural key get derived uuids, links travel
//  as uuids, and duplicate cleanup keeps the same copy on every device.
//  Every test uses its own throw-away database file. Nothing is sent anywhere.
//

import XCTest
@testable import Finova

final class SyncTombstonesTests: XCTestCase {
    private var dbPath: URL!
    private var db: DBHelper!
    private var txRepo: TransactionRepository!
    private var budgetRepo: BudgetRepository!
    private var userUID: String!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        userUID = "tomb_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = userUID
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaTombstones-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath, syncDeviceId: "00c0ffee")
        TransactionRepository.invalidateCache()
        txRepo = TransactionRepository(db: db)
        budgetRepo = BudgetRepository(db: db)
        suiteName = "tombstones-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        defaults.removePersistentDomain(forName: suiteName)
        db = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath.path + suffix)
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
        db.queryRows(sql, bindings).first?.values.first
    }

    private func insertTransaction(title: String, amount: Int = 5_000) throws -> Int {
        try txRepo.insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: title, amount: amount))
    }

    private func uuid(ofTransaction id: Int) -> String {
        scalar("SELECT uuid FROM Transactions WHERE id = ?;", [id]) as! String
    }

    // MARK: - Transactions

    func testDeletingANeverSyncedTransactionLeavesATombstone() throws {
        let id = try insertTransaction(title: "Coffee")
        let uuid = uuid(ofTransaction: id)
        try txRepo.delete(id: id)
        TransactionRepository.invalidateCache()

        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [id]) as? Int, 1)
        XCTAssertFalse(txRepo.fetchAllTransactions().contains { $0.id == id }, "a tombstone must be hidden")
        XCTAssertNotNil(scalar("SELECT clock FROM SyncFieldState WHERE tbl = 'transactions' AND uuid = ? AND field = '_deleted';", [uuid]))
    }

    func testStatementCountIgnoresTombstones() throws {
        let id = try insertTransaction(title: "Card purchase")
        db.runStatement("UPDATE Transactions SET statement_id = 77, is_credit_card_statement = 0 WHERE id = ?;", [id])
        XCTAssertEqual(try db.getTransactionCountForStatement(statementId: 77), 1)
        try txRepo.delete(id: id)
        XCTAssertEqual(try db.getTransactionCountForStatement(statementId: 77), 0)
    }

    // MARK: - Duplicate cleanup

    func testDuplicateCleanupKeepsTheSmallestUuidNotTheLowestId() throws {
        let first = try insertTransaction(title: "Rent", amount: 150_000)
        let second = try insertTransaction(title: "Rent", amount: 150_000)
        // Same date for an exact duplicate.
        db.runStatement("UPDATE Transactions SET date = 1796000000 WHERE id IN (?, ?);", [first, second])
        // The lower id gets the larger uuid, so "keep the lowest id" and "keep the smallest uuid" differ.
        db.runStatement("UPDATE Transactions SET uuid = 'FFFFFFFF-0000-4000-8000-000000000001' WHERE id = ?;", [first])
        db.runStatement("UPDATE Transactions SET uuid = '00000000-0000-4000-8000-000000000002' WHERE id = ?;", [second])
        TransactionRepository.invalidateCache()

        TransactionLedgerService(transactionRepo: txRepo, budgetRepo: budgetRepo).cleanupDuplicateTransactions()

        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [first]) as? Int, 1)
        XCTAssertEqual(scalar("SELECT COALESCE(is_deleted, 0) FROM Transactions WHERE id = ?;", [second]) as? Int, 0)
    }

    // MARK: - Budgets

    func testBudgetGetsTheDerivedUuidAndADeletedMonthComesBack() throws {
        let month = 1_796_000_000
        try db.insertBudget(monthDate: month, amount: 100_000)
        let derived = DeterministicIdentity.budget(userId: userUID, sharedGroupId: "", monthDate: month)
        XCTAssertEqual(scalar("SELECT uuid FROM Budgets WHERE month_date = ?;", [month]) as? String, derived)

        try budgetRepo.delete(monthDate: month)
        XCTAssertEqual(scalar("SELECT is_deleted FROM Budgets WHERE month_date = ?;", [month]) as? Int, 1)
        XCTAssertFalse(try db.exists(monthDate: month), "a deleted month must read as free")

        try db.insertBudget(monthDate: month, amount: 250_000)
        let rows = db.queryRows("SELECT uuid, amount, is_deleted FROM Budgets WHERE month_date = ?;", [month])
        XCTAssertEqual(rows.count, 1, "the tombstone comes back; no second row")
        XCTAssertEqual(rows.first?["uuid"] as? String, derived)
        XCTAssertEqual(rows.first?["amount"] as? Int, 250_000)
        XCTAssertEqual(rows.first?["is_deleted"] as? Int, 0)
    }

    func testCurrencyBudgetSetDeleteSetKeepsOneUuid() throws {
        let wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults)
        let month = 1_796_000_000
        try wallets.setBudget(currency: "USD", month: month, amount: 50_000)
        try wallets.deleteBudget(currency: "USD", month: month)
        try wallets.setBudget(currency: "USD", month: month, amount: 70_000)

        let derived = DeterministicIdentity.currencyBudget(userId: userUID, currency: "USD", monthDate: month)
        let rows = db.queryRows("SELECT uuid, amount, is_deleted FROM CurrencyBudgets WHERE uuid = ?;", [derived])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["amount"] as? Int, 70_000)
        XCTAssertEqual(rows.first?["is_deleted"] as? Int, 0)
        XCTAssertEqual(wallets.budgetRows(currency: "USD").map(\.amount), [70_000])
    }

    func testExistingBudgetsAreReKeyedOnceWithoutClocks() throws {
        let month = 1_796_000_000
        db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
        db.runStatement("""
            INSERT INTO Budgets (month_date, amount, user_id, uuid) VALUES (?, 1000, ?, 'RANDOM-OLD-UUID');
            """, [month, userUID])
        db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", [])
        db.runStatement("DELETE FROM SyncState WHERE key = 'natural_key_uuids_v1';", [])

        db = DBHelper(path: dbPath, syncDeviceId: "00c0ffee")

        let derived = DeterministicIdentity.budget(userId: userUID, sharedGroupId: "", monthDate: month)
        XCTAssertEqual(scalar("SELECT uuid FROM Budgets WHERE month_date = ?;", [month]) as? String, derived)
        XCTAssertNil(scalar("SELECT 1 FROM SyncFieldState WHERE tbl = 'budgets';"), "a migration stamps no clocks")
        XCTAssertEqual(scalar("SELECT applying FROM SyncClock WHERE id = 1;") as? Int, 0)
    }

    // MARK: - Allocations

    func testDeletingAOneOffAllocationLeavesATombstone() throws {
        let repo = BudgetAllocationRepository(db: db)
        let id = try repo.insertAllocation(BudgetAllocationModel(
            monthDate: 1_796_000_000, categoryKey: "market", allocatedAmount: 30_000, isRecurring: false))
        try repo.deleteAllocation(id: id)
        XCTAssertEqual(scalar("SELECT is_deleted FROM BudgetAllocations WHERE id = ?;", [id]) as? Int, 1)
    }

    // MARK: - Derived names

    func testDerivedNamesUseTheCalendarMonthNotTheAnchor() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 1
        let anchor = Int(Calendar.current.date(from: parts)!.timeIntervalSince1970)
        XCTAssertEqual(DeterministicIdentity.monthKey(anchor), 202612)
        XCTAssertEqual(DeterministicIdentity.budget(userId: "u", sharedGroupId: "", monthDate: anchor),
                       DeterministicIdentity.v5("budget|u||202612"), "the same name Android makes")
    }

    // MARK: - Links and installments

    func testSplitLinkTravelsAsUuid() throws {
        let income = try insertTransaction(title: "Salary", amount: 900_000)
        db.runStatement("""
            INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date, split_of_tx_id)
            VALUES ('WE-1', 'W-1', 'deposit', 100, 1, ?);
            """, [income])
        XCTAssertEqual(scalar("SELECT split_of_tx_uuid FROM WalletEntries WHERE uuid = 'WE-1';") as? String,
                       uuid(ofTransaction: income))
        db.runStatement("UPDATE WalletEntries SET split_of_tx_id = NULL WHERE uuid = 'WE-1';", [])
        XCTAssertNil(scalar("SELECT split_of_tx_uuid FROM WalletEntries WHERE uuid = 'WE-1';"))
        XCTAssertNotNil(scalar("""
            SELECT 1 FROM SyncFieldState WHERE tbl = 'wallet_entries' AND uuid = 'WE-1' AND field = 'split_of_tx_uuid';
            """))
    }

    func testARowMadeAgainTakesOverTheTombstonesUuid() throws {
        let derived = "D0D0D0D0-0000-5000-8000-000000000001"
        let first = try insertTransaction(title: "Installment 2/3")
        XCTAssertTrue(db.assignDeterministicUuid(table: "Transactions", localId: first, uuid: derived))
        try txRepo.delete(id: first)

        let again = try insertTransaction(title: "Installment 2/3")
        XCTAssertTrue(db.assignDeterministicUuid(table: "Transactions", localId: again, uuid: derived))
        XCTAssertEqual(uuid(ofTransaction: again), derived)
        XCTAssertNil(scalar("SELECT id FROM Transactions WHERE id = ?;", [first]), "the old tombstone gives way")
        XCTAssertEqual(scalar("SELECT applying FROM SyncClock WHERE id = 1;") as? Int, 0)
    }

    func testInstallmentGetsTheDerivedUuid() throws {
        let parent = try insertTransaction(title: "TV", amount: 300_000)
        let child = try txRepo.insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(
            title: "TV", amount: 100_000, parentTransactionId: parent, installmentNumber: 2, totalInstallments: 3))
        txRepo.assignInstallmentIdentity(installmentId: child, parentId: parent, installmentNumber: 2)
        XCTAssertEqual(uuid(ofTransaction: child),
                       DeterministicIdentity.installment(parentUuid: uuid(ofTransaction: parent), installmentNumber: 2))
    }
}
