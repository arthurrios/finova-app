//
//  FxSyncGuardTests.swift
//  FinovaTests
//
//  Two synced devices must not keep re-pricing each other's foreign rows with their own rates
//  (real run, 2026-12-11: the Mac's older rate replaced the phone's newer one).
//

import XCTest
@testable import Finova

final class FxSyncGuardTests: XCTestCase {

    func testARateFetchedBeforeTheLastAmountChangeNeverReplacesIt() {
        // The phone moved the row at 09:52:01 with a fresh rate; the Mac's rate was fetched 09:50.
        let phoneWrite: Int64 = 1_796_993_521_000
        XCTAssertFalse(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateFetchedAt: 1_796_993_400))
        XCTAssertFalse(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateFetchedAt: nil))
    }

    func testARateFetchedAfterTheLastAmountChangeMovesTheRow() {
        let phoneWrite: Int64 = 1_796_993_521_000
        XCTAssertTrue(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateFetchedAt: 1_796_993_600))
        XCTAssertTrue(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: nil, rateFetchedAt: nil), "no clock: free to move")
    }

    /// The lookup reads the amount clock the database trigger stamped when the row was saved.
    func testTheAmountClockOfALocalRowIsFound() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FxGuard-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        let db = DBHelper(path: path, syncDeviceId: "0000000f")
        let account = "sync_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = account
        TransactionRepository.invalidateCache()
        defer { TransactionRepository.invalidateCache() }
        let before = Int64(Date().timeIntervalSince1970 * 1000) - 1
        let id = try TransactionRepository(db: db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: "Salary", amount: 500_000))
        let ms = try XCTUnwrap(db.syncClockMs(table: "transactions", localTable: "Transactions", localId: id, field: "amount"))
        XCTAssertGreaterThanOrEqual(ms, before)
        XCTAssertNil(db.syncClockMs(table: "transactions", localTable: "Transactions", localId: id + 999, field: "amount"))
    }
}
