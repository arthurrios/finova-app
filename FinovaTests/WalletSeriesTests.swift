//
//  WalletSeriesTests.swift
//  FinovaTests
//
//  Repeat and installments in a wallet (docs/wallet-series-plan.md §3): the 36-month rows, the
//  remainder on installment 1, the business-day shift that keeps the month, the edit and delete
//  scopes, and the top-up that never remakes a deleted month or runs past a stopped series.
//

import XCTest

@testable import Finova

final class WalletSeriesTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!
  private var walletUuid: String!

  private var cal: Calendar { WalletService.calendar }
  private var current: Int { Date().monthAnchor }
  private func month(_ offset: Int) -> Int { WalletService.month(current, plus: offset) }
  private func day(_ offset: Int, _ d: Int) -> Date {
    var c = cal.dateComponents([.year, .month], from: Date.fromMonthAnchor(month(offset)))
    c.day = d; c.hour = 12
    return cal.date(from: c)!
  }

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "wseries_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("FinovaWalletSeries-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    suiteName = "wseries-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults)
    walletUuid = try! wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0).uuid
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
    }
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  private func draft(_ amount: Int, on date: Date, kind: WalletEntryKind = .expense,
                     rule: BusinessDayRule = .exact) -> WalletService.SeriesDraft {
    WalletService.SeriesDraft(walletUuid: walletUuid, kind: kind, amountMinor: amount, pickedDate: date,
                              rule: rule, title: "Gym", category: nil)
  }

  private func rowCount(_ series: String, deleted: Bool? = nil) -> Int {
    let filter = deleted.map { " AND is_deleted = \($0 ? 1 : 0)" } ?? ""
    return db.fetchSingleInt("SELECT COUNT(*) FROM WalletEntries WHERE series_uuid = '\(series)'\(filter);") ?? -1
  }

  // MARK: - Create

  func testOneOffEntriesStayUnchanged() throws {
    let e = try wallets.addEntry(walletUuid: walletUuid, kind: .expense, amountMinor: 4_290, date: day(0, 10),
                                 title: "Cafe NY", category: nil)
    try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    XCTAssertEqual(wallets.topUpSeries(), 0)
    let read = try XCTUnwrap(wallets.entry(uuid: e.uuid))
    XCTAssertEqual(read, e)
    XCTAssertNil(read.series)
  }

  func testRepeatMakesEveryMonthToTheHorizon() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    let seriesUuid = rows[0].uuid
    XCTAssertEqual(rows.count, SeriesMonths.horizonMonths + 1)
    XCTAssertEqual(rows.map { $0.series?.period }, (0...SeriesMonths.horizonMonths).map { month($0) })
    XCTAssertTrue(rows.allSatisfy { $0.series?.uuid == seriesUuid && $0.amountMinor == 1_000 })
    XCTAssertEqual(Set(rows.map(\.uuid)).count, rows.count)
    XCTAssertEqual(rows[3].uuid, DeterministicIdentity.walletRecurringInstance(seriesUuid: seriesUuid, monthDate: month(3)))
    XCTAssertEqual(rowCount(seriesUuid), rows.count)
    // Nothing is missing, so a top-up writes nothing.
    XCTAssertEqual(wallets.topUpSeries(), 0)
  }

  func testDay31FallsBackToTheMonthsLastDay() throws {
    // Find a month ahead with 31 days and a following month with fewer.
    let offset = (0..<12).first { cal.range(of: .day, in: .month, for: day($0, 1))?.count == 31
      && cal.range(of: .day, in: .month, for: day($0 + 1, 1))!.count < 31 }!
    let rows = try wallets.addRecurring(draft(1_000, on: day(offset, 31)))
    let next = Date(timeIntervalSince1970: TimeInterval(rows[1].date))
    XCTAssertEqual(next.monthAnchor, month(offset + 1))
    XCTAssertEqual(cal.component(.day, from: next), cal.range(of: .day, in: .month, for: next)!.count)
  }

  func testInstallmentsPutTheRemainderOnTheFirst() throws {
    let rows = try wallets.addInstallments(draft(10_000, on: day(0, 10)), count: 3)
    XCTAssertEqual(rows.map(\.amountMinor), [3_334, 3_333, 3_333])
    XCTAssertEqual(rows.map(\.amountMinor).reduce(0, +), 10_000)
    XCTAssertEqual(rows.map { $0.series?.installmentNumber }, [1, 2, 3])
    XCTAssertEqual(rows.map { $0.series?.period }, [month(0), month(1), month(2)])
    XCTAssertTrue(rows.allSatisfy { $0.series?.totalInstallments == 3 && $0.series?.originalAmountMinor == 10_000 })
    XCTAssertThrowsError(try wallets.addInstallments(draft(10_000, on: day(0, 10)), count: 1))
    // Installments never get topped up.
    XCTAssertEqual(wallets.topUpSeries(), 0)
  }

  func testWeekendShiftKeepsTheMonth() throws {
    // A month ahead whose last day is a Saturday or Sunday: "next business day" moves it out.
    guard let offset = (1..<60).first(where: { o in
      let last = cal.range(of: .day, in: .month, for: day(o, 1))!.count
      return cal.isDateInWeekend(day(o, last))
    }) else { return XCTFail("no weekend month end in 5 years") }
    let last = cal.range(of: .day, in: .month, for: day(offset, 1))!.count
    let rows = try wallets.addRecurring(draft(1_000, on: day(offset, last), rule: .nextBusinessDay))
    let first = rows[0]
    let shifted = Date(timeIntervalSince1970: TimeInterval(first.date))
    XCTAssertEqual(shifted.monthAnchor, month(offset + 1), "the date moved into the next month")
    XCTAssertEqual(first.series?.period, month(offset), "the row still belongs to its month")
    XCTAssertEqual(first.monthAnchor, month(offset))
    XCTAssertEqual(first.businessDayRule, .nextBusinessDay)
    XCTAssertEqual(Date(timeIntervalSince1970: TimeInterval(first.unadjustedDate!)).monthAnchor, month(offset))
  }

  func testFutureIncomeMonthsHaveNoRate() throws {
    var d = draft(200_000, on: day(0, 5), kind: .income)
    d.rateMicros = 5_000_000
    d.counterAmountMinor = 1_000_000
    let rows = try wallets.addRecurring(d)
    XCTAssertEqual(rows[0].rateMicros, 5_000_000)
    XCTAssertEqual(rows[0].counterCurrency, "BRL")
    XCTAssertTrue(rows.dropFirst().allSatisfy { $0.rateMicros == nil && $0.counterAmountMinor == nil })
  }

  // MARK: - Top-up

  func testTopUpRemakesAMissingMonthFromTheLatestEarlierMonth() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    let seriesUuid = rows[0].uuid
    try wallets.editSeries(entryUuid: rows[2].uuid, scope: .futureOnly, amountMinor: 1_500, pickedDate: day(2, 5),
                           rule: .exact, title: "Gym+", category: nil, kind: .expense)
    // A month vanishes with no tombstone (e.g. an old build): the top-up makes it again.
    XCTAssertTrue(db.runStatement("DELETE FROM WalletEntries WHERE uuid = ?;", [rows[10].uuid]))
    XCTAssertEqual(wallets.topUpSeries(), 1)
    let remade = try XCTUnwrap(wallets.entry(uuid: rows[10].uuid))
    XCTAssertEqual(remade.amountMinor, 1_500)
    XCTAssertEqual(remade.title, "Gym+")
    XCTAssertEqual(remade.series?.period, month(10))
    XCTAssertEqual(rowCount(seriesUuid), rows.count)
  }

  func testTopUpSkipsADeletedMonth() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    try wallets.deleteSeries(entryUuid: rows[4].uuid, scope: .currentSelection)
    XCTAssertEqual(wallets.topUpSeries(), 0)
    XCTAssertNil(wallets.entry(uuid: rows[4].uuid))
    XCTAssertEqual(db.fetchSingleInt("SELECT is_deleted FROM WalletEntries WHERE uuid = '\(rows[4].uuid)';"), 1)
    XCTAssertEqual(wallets.seriesEntries(seriesUuid: rows[0].uuid).count, rows.count - 1)
  }

  func testTopUpAddsMonthsWhenTimePasses() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    let later = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { self.day(3, 15) })
    XCTAssertEqual(later.topUpSeries(), 3)
    XCTAssertEqual(rowCount(rows[0].uuid), rows.count + 3)
    XCTAssertEqual(later.topUpSeries(), 0)
  }

  // MARK: - Edit

  func testEditThisMonthOnlyChangesOneRow() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    try wallets.editSeries(entryUuid: rows[1].uuid, scope: .currentSelection, amountMinor: 2_000, pickedDate: day(1, 20),
                           rule: .exact, title: "Gym", category: nil, kind: .expense)
    let live = wallets.seriesEntries(seriesUuid: rows[0].uuid)
    XCTAssertEqual(live.filter { $0.amountMinor == 2_000 }.map(\.uuid), [rows[1].uuid])
    XCTAssertEqual(cal.component(.day, from: Date(timeIntervalSince1970: TimeInterval(live[1].date))), 20)
    XCTAssertEqual(cal.component(.day, from: Date(timeIntervalSince1970: TimeInterval(live[2].date))), 5)
  }

  func testEditThisAndNextLeavesEarlierMonths() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    try wallets.editSeries(entryUuid: rows[3].uuid, scope: .futureOnly, amountMinor: 3_000, pickedDate: day(3, 8),
                           rule: .exact, title: "Gym", category: nil, kind: .expense)
    let live = wallets.seriesEntries(seriesUuid: rows[0].uuid)
    XCTAssertEqual(live.prefix(3).map(\.amountMinor), [1_000, 1_000, 1_000])
    XCTAssertTrue(live.dropFirst(3).allSatisfy { $0.amountMinor == 3_000 })
    XCTAssertTrue(live.dropFirst(3).allSatisfy {
      self.cal.component(.day, from: Date(timeIntervalSince1970: TimeInterval($0.date))) == 8 })
  }

  func testEditInstallmentsChangesTheTotalForAll() throws {
    let rows = try wallets.addInstallments(draft(9_000, on: day(0, 10)), count: 3)
    // The sheet hands over the date of installment 1, as on the main account.
    try wallets.editSeries(entryUuid: rows[1].uuid, scope: .currentSelection, amountMinor: 10_000, pickedDate: day(0, 10),
                           rule: .exact, title: "TV", category: nil, kind: .expense)
    let live = wallets.seriesEntries(seriesUuid: rows[0].uuid)
    XCTAssertEqual(live.map(\.amountMinor), [3_334, 3_333, 3_333])
    XCTAssertTrue(live.allSatisfy { $0.title == "TV" && $0.series?.originalAmountMinor == 10_000 })
    XCTAssertEqual(live.map { $0.series?.period }, [month(0), month(1), month(2)])
  }

  func testEditInstallmentsChangesTheCount() throws {
    let rows = try wallets.addInstallments(draft(9_000, on: day(0, 10)), count: 3)
    let seriesUuid = rows[0].uuid
    try wallets.editSeries(entryUuid: rows[0].uuid, scope: .all, amountMinor: 10_000, pickedDate: day(0, 10),
                           rule: .exact, title: "TV", category: nil, kind: .expense, installmentCount: 5)
    var live = wallets.seriesEntries(seriesUuid: seriesUuid)
    XCTAssertEqual(live.map(\.amountMinor), [2_000, 2_000, 2_000, 2_000, 2_000])
    XCTAssertTrue(live.allSatisfy { $0.series?.totalInstallments == 5 })
    XCTAssertEqual(live.map { $0.series?.period }, (0..<5).map { month($0) })

    try wallets.editSeries(entryUuid: rows[0].uuid, scope: .all, amountMinor: 10_000, pickedDate: day(0, 10),
                           rule: .exact, title: "TV", category: nil, kind: .expense, installmentCount: 2)
    live = wallets.seriesEntries(seriesUuid: seriesUuid)
    XCTAssertEqual(live.map(\.amountMinor), [5_000, 5_000])
    XCTAssertEqual(rowCount(seriesUuid), 5, "rows past the new count stay as deleted rows")

    // Back up to 3: number 3 comes back on its own row, no duplicate.
    try wallets.editSeries(entryUuid: rows[0].uuid, scope: .all, amountMinor: 9_000, pickedDate: day(0, 10),
                           rule: .exact, title: "TV", category: nil, kind: .expense, installmentCount: 3)
    XCTAssertEqual(wallets.seriesEntries(seriesUuid: seriesUuid).map(\.uuid), rows.map(\.uuid))
    XCTAssertEqual(rowCount(seriesUuid), 5)
  }

  // MARK: - Delete

  func testDeleteThisAndNextStopsTheSeries() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    try wallets.deleteSeries(entryUuid: rows[5].uuid, scope: .futureOnly)
    let live = wallets.seriesEntries(seriesUuid: rows[0].uuid)
    XCTAssertEqual(live.map { $0.series?.period }, (0..<5).map { month($0) })
    XCTAssertEqual(live.first?.series?.endPeriod, month(4))
    // Months later, the top-up still makes nothing past the end.
    let later = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { self.day(12, 15) })
    XCTAssertEqual(later.topUpSeries(), 0)
  }

  func testDeleteAllLeavesNothingToTopUp() throws {
    let rows = try wallets.addRecurring(draft(1_000, on: day(0, 5)))
    try wallets.deleteSeries(entryUuid: rows[7].uuid, scope: .all)
    XCTAssertTrue(wallets.seriesEntries(seriesUuid: rows[0].uuid).isEmpty)
    XCTAssertEqual(rowCount(rows[0].uuid, deleted: true), rows.count)
    XCTAssertEqual(wallets.topUpSeries(), 0)
  }

  func testDeleteInstallmentsThisAndNext() throws {
    let rows = try wallets.addInstallments(draft(10_000, on: day(0, 10)), count: 4)
    try wallets.deleteSeries(entryUuid: rows[2].uuid, scope: .futureOnly)
    XCTAssertEqual(wallets.seriesEntries(seriesUuid: rows[0].uuid).map { $0.series?.installmentNumber }, [1, 2])
  }

  // MARK: - Balance

  func testBalanceTodayIgnoresFutureMonths() throws {
    try wallets.addRecurring(draft(1_000, on: day(-1, 1), kind: .income))
    XCTAssertEqual(wallets.balance(walletUuid: walletUuid, asOf: Date()), 2_000)
  }
}
