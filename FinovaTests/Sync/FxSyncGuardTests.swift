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
        XCTAssertFalse(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateQuotedAt: 1_796_993_400))
        XCTAssertFalse(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateQuotedAt: nil))
    }

    func testARateFetchedAfterTheLastAmountChangeMovesTheRow() {
        let phoneWrite: Int64 = 1_796_993_521_000
        XCTAssertTrue(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateQuotedAt: 1_796_993_600))
        XCTAssertTrue(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: nil, rateQuotedAt: nil), "no clock: free to move")
    }

    /// The lookup reads the amount clock the database trigger stamped when the row was saved.
    func testALateFetchOfAnOldQuoteIsRefused() {
        // Fetched after the phone's write, but quoted before it (an ECB rate dated yesterday).
        let phoneWrite: Int64 = 1_796_993_521_000
        XCTAssertFalse(ForeignCurrencyService.rateMayReplace(lastAmountWriteMs: phoneWrite, rateQuotedAt: 1_796_900_000))
    }

    // MARK: - The whole pass, on its own database

    private final class FixedProvider: FxRateProvider {
        var quote: FxQuote
        init(_ quote: FxQuote) { self.quote = quote }
        func latest(base: String, quote: String) async throws -> FxQuote { self.quote }
        func historical(base: String, quote: String, day: String) async throws -> FxQuote { self.quote }
    }

    /// A live foreign row (paid in the future) re-priced by the pass: a quote made before the row's
    /// last amount change leaves it alone; a quote made after it moves it.
    func testThePassMovesALiveRowOnlyWithANewerQuote() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FxPass-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        let db = DBHelper(path: path, syncDeviceId: "0000000e")
        UIDUserDefaultsManager.shared.currentUserUID = "sync_\(UUID().uuidString)"
        UserDefaults.standard.set(false, forKey: LegacySyncState.firstDownloadRunningKey)
        TransactionRepository.invalidateCache()
        defer { TransactionRepository.invalidateCache() }

        let service = ForeignCurrencyService(provider: FixedProvider(FxQuote(base: "X", quote: "Y", date: "2026-12-11", rateMicros: 1)), db: db)
        let foreignCode = service.appCurrency == "USD" ? "EUR" : "USD"
        let model = TransactionTestFixtures.makeTransactionModel(
            title: "Salary", amount: 500_000, type: "income",
            dateTimestamp: Int(Date().timeIntervalSince1970) + 40 * 86_400)   // payday ahead: live
        let id = try TransactionRepository(db: db).insertTransactionAndGetId(model)
        let live = ForeignAmount(currency: foreignCode, amount: 100_000, rateMicros: nil, rateDate: nil, lockedAt: nil,
                                 entryRateMicros: 5_000_000, entryRateDate: nil)
        XCTAssertTrue(db.updateForeign(transactionId: id, foreign: live, amount: 500_000))
        let amount = { db.queryRows("SELECT amount FROM Transactions WHERE id = ?;", [id]).first?["amount"] as? Int }
        let now = Int(Date().timeIntervalSince1970)

        // Quoted an hour ago, before the row's amount was written: refused.
        let stale = FixedProvider(FxQuote(base: foreignCode, quote: service.appCurrency, date: "2026-12-11",
                                          rateMicros: 6_000_000, source: .market, quotedAt: now - 3_600))
        await ForeignCurrencyService(provider: stale, db: db).refresh(force: true)
        XCTAssertEqual(amount(), 500_000, "an older quote must not re-price the row")

        // Quoted after the write: the row moves.
        let fresh = FixedProvider(FxQuote(base: foreignCode, quote: service.appCurrency, date: "2026-12-11",
                                          rateMicros: 6_000_000, source: .market, quotedAt: now + 120))
        await ForeignCurrencyService(provider: fresh, db: db).refresh(force: true)
        XCTAssertNotEqual(amount(), 500_000, "a newer quote re-prices the row")
    }

    /// Arthur 2026-12-31: a final value typed while the rates download is not overwritten.
    func testAFinalValueTypedDuringThePassStays() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FxTyped-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        let db = DBHelper(path: path, syncDeviceId: "0000000e")
        UIDUserDefaultsManager.shared.currentUserUID = "sync_\(UUID().uuidString)"
        UserDefaults.standard.set(false, forKey: LegacySyncState.firstDownloadRunningKey)
        TransactionRepository.invalidateCache()
        defer { TransactionRepository.invalidateCache() }
        let app = ForeignCurrencyService(db: db).appCurrency
        let code = app == "USD" ? "EUR" : "USD"
        let id = try TransactionRepository(db: db).insertTransactionAndGetId(TransactionTestFixtures.makeTransactionModel(
            title: "Salary", amount: 500_000, type: "income",
            dateTimestamp: Int(Date().timeIntervalSince1970) + 40 * 86_400))
        let live = ForeignAmount(currency: code, amount: 100_000, entryRateMicros: 5_000_000)
        XCTAssertTrue(db.updateForeign(transactionId: id, foreign: live, amount: 500_000))

        final class TypingProvider: FxRateProvider {
            let quote: FxQuote
            let type: () -> Void
            init(_ quote: FxQuote, type: @escaping () -> Void) { self.quote = quote; self.type = type }
            func latest(base: String, quote: String) async throws -> FxQuote { type(); return self.quote }
            func historical(base: String, quote: String, day: String) async throws -> FxQuote { self.quote }
        }
        let quote = FxQuote(base: code, quote: app, date: "2026-12-31", rateMicros: 6_000_000, source: .market,
                            quotedAt: Int(Date().timeIntervalSince1970) + 120)
        let service = ForeignCurrencyService(provider: TypingProvider(quote) {
            guard let typed = FxEditPlanner.received(old: live, typedAmount: 545_000, appCurrency: app) else { return }
            db.updateForeign(transactionId: id, foreign: typed.foreign, amount: typed.amount)
        }, db: db)
        await service.refresh(force: true)
        await ForeignCurrencyService(provider: FixedProvider(quote), db: db).refresh(force: true)
        XCTAssertEqual(db.fetchSingleInt("SELECT amount FROM Transactions WHERE id = ?;", intBindings: [id]), 545_000)
        XCTAssertEqual(db.fetchForeignAmounts()[id]?.isReceivedAmount, true)
    }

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

    func testALiveRowFollowsTheRateOnlyPastHalfAPercent() {
        XCTAssertFalse(FxRowPlanner.movedEnough(old: 500_000, new: 500_000))
        XCTAssertFalse(FxRowPlanner.movedEnough(old: 500_000, new: 502_499), "0.4998%: stays")
        XCTAssertTrue(FxRowPlanner.movedEnough(old: 500_000, new: 502_500), "0.5%: moves")
        XCTAssertTrue(FxRowPlanner.movedEnough(old: 500_000, new: 497_500), "down 0.5%: moves")
        XCTAssertFalse(FxRowPlanner.movedEnough(old: -500_000, new: -501_000), "negative amounts too")
        XCTAssertTrue(FxRowPlanner.movedEnough(old: 0, new: 1))
    }

    func testThePlanSkipsASmallLiveMove() {
        let app = "BRL"
        let live = ForeignAmount(currency: "USD", amount: 100_000, rateMicros: nil, rateDate: nil, lockedAt: nil,
                                 entryRateMicros: 5_000_000, entryRateDate: nil)
        let future = Int(Date().timeIntervalSince1970) + 40 * 86_400
        let row = FxRowPlanner.Row(id: 1, dateTimestamp: future, amount: 500_000, foreign: live)
        let today = FxDay.string(from: Date(), calendar: .current)
        func plan(rate: Int) -> FxRowPlanner.Change? {
            FxRowPlanner.plan(row: row, appCurrency: app, today: today,
                              latest: FxQuote(base: "USD", quote: app, date: today, rateMicros: rate),
                              historical: nil, now: Int(Date().timeIntervalSince1970))
        }
        XCTAssertNil(plan(rate: 5_010_000), "0.2% move: no write, no sync")
        XCTAssertEqual(plan(rate: 5_100_000)?.isLiveMove, true, "2% move: written")
    }

    /// 2026-12-12: a device whose app currency was USD turned 101 synced dollar incomes
    /// into reais rows. A row in this device's own app currency is never rewritten by the pass.
    func testARowInThisDevicesAppCurrencyIsNeverRewritten() {
        let today = FxDay.string(from: Date(), calendar: .current)
        let now = Int(Date().timeIntervalSince1970)
        let locked = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_000_000, rateDate: nil, lockedAt: 1,
                                   entryRateMicros: nil, entryRateDate: nil)
        let live = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_000_000, rateDate: nil, lockedAt: nil,
                                 entryRateMicros: nil, entryRateDate: nil)
        for fx in [locked, live] {
            let row = FxRowPlanner.Row(id: 1, dateTimestamp: now, amount: 2_500_000, foreign: fx)
            XCTAssertNil(FxRowPlanner.plan(row: row, appCurrency: "USD", today: today,
                                           latest: FxQuote(base: "USD", quote: "USD", date: today, rateMicros: 1_000_000),
                                           historical: nil, now: now))
        }
    }
}
