//
//  WalletAllocationPlanTests.swift
//  FinovaTests
//
//  One-month and repeating allocations in a wallet's currency: create, edit and delete with the
//  same month choices as the main account. Android: `WalletAllocationPlanTest.kt`, the same cases.
//

import XCTest

@testable import Finova

final class WalletAllocationPlanTests: XCTestCase {
  /// Months are plain numbers here. Rows: (month, repeats, amount), oldest first.
  private func plan(_ rows: (Int, Bool, Int)...) -> WalletAllocationPlan {
    WalletAllocationPlan(
      rows: rows.enumerated().map { .init(id: $0 + 1, month: $1.0, isRecurring: $1.1, amount: $1.2) },
      next: { $0 + 1 })
  }

  private func amounts(_ plan: WalletAllocationPlan, _ months: ClosedRange<Int> = 1...8) -> [Int] {
    months.map { plan.amount(in: $0) }
  }

  // MARK: - Create

  func testOnceCoversOnlyItsMonth() {
    var p = plan()
    p.createOnce(50, in: 3)
    XCTAssertEqual(amounts(p), [0, 0, 50, 0, 0, 0, 0, 0])
    XCTAssertNil(p.series(at: 3))
  }

  func testRepeatingWithAndWithoutAnEnd() {
    var p = plan()
    p.createRepeating(50, from: 3, through: nil, overwrite: false)
    XCTAssertEqual(amounts(p), [0, 0, 50, 50, 50, 50, 50, 50])
    XCTAssertEqual(p.series(at: 5), .init(start: 3, end: nil))

    p = plan()
    p.createRepeating(50, from: 3, through: 5, overwrite: false)
    XCTAssertEqual(amounts(p), [0, 0, 50, 50, 50, 0, 0, 0])
    XCTAssertEqual(p.series(at: 5), .init(start: 3, end: 6))
    XCTAssertEqual(p.seriesMonths(from: 4, limit: 36), [4, 5])
  }

  func testRepeatingMeetsLaterAllocations() {
    let old = plan((4, false, 10), (6, true, 20))
    XCTAssertEqual(old.conflicts(from: 2, through: nil, limit: 6), [4, 6, 7, 8])
    XCTAssertEqual(old.conflicts(from: 2, through: 5, limit: 6), [4])

    var keep = old
    keep.createRepeating(50, from: 2, through: nil, overwrite: false)
    XCTAssertEqual(amounts(keep), [0, 50, 50, 10, 50, 20, 20, 20])

    var overwrite = old
    overwrite.createRepeating(50, from: 2, through: nil, overwrite: true)
    XCTAssertEqual(amounts(overwrite), [0, 50, 50, 50, 50, 50, 50, 50])

    var bounded = old
    bounded.createRepeating(50, from: 2, through: 6, overwrite: true)
    XCTAssertEqual(amounts(bounded), [0, 50, 50, 50, 50, 50, 20, 20], "the months after the end stay")
  }

  func testRepeatingFillsTheGapsOfOtherSeries() {
    // 20 in months 3-4 (ended at 5), month 4 deleted on its own.
    let old = plan((3, true, 20), (5, true, 0), (4, false, 0))
    var p = old
    p.createRepeating(50, from: 1, through: 6, overwrite: false)
    XCTAssertEqual(amounts(p), [50, 50, 20, 50, 50, 50, 0, 0])
  }

  func testCreateInAMonthDeletedFromASeries() {
    var p = plan((1, true, 20), (3, false, 0))
    p.createOnce(50, in: 3)
    XCTAssertEqual(amounts(p, 1...5), [20, 20, 50, 20, 20])
  }

  // MARK: - Edit

  func testEditScopes() {
    let old = plan((2, true, 20), (4, false, 30), (5, false, 0), (7, true, 0))
    XCTAssertEqual(amounts(old), [0, 20, 20, 30, 0, 20, 0, 0])
    func edited(_ month: Int, _ option: AllocationEditOption) -> [Int] {
      var p = old
      p.edit(90, at: month, option: option)
      return amounts(p)
    }
    XCTAssertEqual(edited(3, .currentOnly), [0, 20, 90, 30, 0, 20, 0, 0])
    XCTAssertEqual(edited(3, .futureOnly), [0, 20, 90, 90, 0, 90, 0, 0], "a deleted month stays deleted")
    XCTAssertEqual(edited(3, .throughMonth(4)), [0, 20, 90, 90, 0, 20, 0, 0])
    XCTAssertEqual(edited(3, .throughMonth(6)), [0, 20, 90, 90, 0, 90, 0, 0])
    XCTAssertEqual(edited(6, .all), [0, 90, 90, 90, 0, 90, 0, 0])
  }

  func testEditOfOneMonthNeverRepeats() {
    var p = plan((3, false, 20))
    p.edit(90, at: 3, option: .futureOnly)
    XCTAssertEqual(amounts(p), [0, 0, 90, 0, 0, 0, 0, 0])
  }

  // MARK: - Delete

  func testDeleteScopes() {
    // Two series, 20 in 2-5 with 30 in month 4, and 40 from 7 on.
    let old = plan((2, true, 20), (4, false, 30), (6, true, 0), (7, true, 40))
    XCTAssertEqual(amounts(old), [0, 20, 20, 30, 20, 0, 40, 40])
    func deleted(_ month: Int, _ option: AllocationDeleteOption) -> [Int] {
      var p = old
      p.delete(at: month, option: option)
      return amounts(p)
    }
    XCTAssertEqual(deleted(3, .currentOnly), [0, 20, 0, 30, 20, 0, 40, 40])
    XCTAssertEqual(deleted(4, .currentOnly), [0, 20, 20, 0, 20, 0, 40, 40])
    XCTAssertEqual(deleted(3, .futureOnly), [0, 20, 0, 0, 0, 0, 40, 40], "the other series stays")
    XCTAssertEqual(deleted(2, .futureOnly), [0, 0, 0, 0, 0, 0, 40, 40])
    XCTAssertEqual(deleted(5, .all), [0, 0, 0, 0, 0, 0, 40, 40])
    XCTAssertEqual(deleted(8, .all), [0, 20, 20, 30, 20, 0, 0, 0])
  }

  func testDeleteOfOneMonth() {
    var p = plan((3, false, 20))
    p.delete(at: 3, option: .currentOnly)
    XCTAssertTrue(p.rows.isEmpty)
    // A series of one month asks nothing and leaves nothing.
    p = plan((3, true, 20), (4, true, 0))
    XCTAssertNil(p.series(at: 3))
    p.delete(at: 3, option: .currentOnly)
    XCTAssertEqual(amounts(p), [0, 0, 0, 0, 0, 0, 0, 0])
  }

  // MARK: - Rows older builds wrote (one more row for every change)

  func testRowsOfOlderBuildsReadAndChangeRight() {
    let old = plan((1, true, 10), (1, true, 20), (4, true, 30), (4, true, 0))
    XCTAssertEqual(amounts(old, 1...5), [20, 20, 20, 0, 0])
    var p = old
    p.edit(90, at: 2, option: .all)
    XCTAssertEqual(amounts(p, 1...5), [90, 90, 90, 0, 0])
    p = old
    p.delete(at: 2, option: .all)
    XCTAssertEqual(amounts(p, 1...5), [0, 0, 0, 0, 0])
  }

  // MARK: - Stored

  func testTheServiceStoresOneMonthAndSeriesChanges() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("alloc-\(UUID().uuidString).sqlite")
    let suite = "alloc-\(UUID().uuidString)"
    defer {
      UserDefaults().removePersistentDomain(forName: suite)
      for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + s) }
    }
    let wallets = WalletService(
      db: DBHelper(path: path), mainCurrency: { "BRL" }, user: { "u" }, defaults: UserDefaults(suiteName: suite)!)
    let key = TransactionCategory.travel.key
    let start = Date().monthAnchor
    func month(_ i: Int) -> Int { BudgetsViewModel.monthAnchor(start, plusMonths: i) }
    func stored(_ currency: String = "USD") -> [Int] {
      (0..<5).map { wallets.categoryLines(currency: currency, month: month($0)).first?.allocated ?? 0 }
    }

    try wallets.createAllocation(currency: "USD", month: month(1), categoryKey: key, amount: 50, isRecurring: false)
    XCTAssertEqual(stored(), [0, 50, 0, 0, 0])
    try wallets.deleteAllocation(currency: "USD", month: month(1), categoryKey: key, option: .currentOnly)
    XCTAssertEqual(stored(), [0, 0, 0, 0, 0])

    try wallets.createAllocation(currency: "EUR", month: month(0), categoryKey: key, amount: 7, isRecurring: true)
    try wallets.createAllocation(
      currency: "USD", month: month(0), categoryKey: key, amount: 20, isRecurring: true, through: month(3))
    XCTAssertEqual(stored(), [20, 20, 20, 20, 0])
    try wallets.editAllocation(currency: "USD", month: month(1), categoryKey: key, amount: 30, option: .currentOnly)
    try wallets.deleteAllocation(currency: "USD", month: month(2), categoryKey: key, option: .currentOnly)
    XCTAssertEqual(stored(), [20, 30, 0, 20, 0])
    try wallets.deleteAllocation(currency: "USD", month: month(1), categoryKey: key, option: .futureOnly)
    XCTAssertEqual(stored(), [20, 0, 0, 0, 0])
    XCTAssertEqual(stored("EUR"), [7, 7, 7, 7, 7], "another currency is never touched")
  }
}
