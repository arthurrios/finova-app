//
//  AllocationRepeatTests.swift
//  FinovaTests
//
//  Allocations with the repeat options of a transaction, and what a new repeat does to the
//  category's other allocations.
//

import XCTest

@testable import Finova

final class AllocationRepeatTests: XCTestCase {
  private var dbPath: URL!
  private var db: DBHelper!
  /// 20 January 2027, noon.
  private let now = RepeatCalendar.date(20270120)!
  private let key = "utilities"

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "test_alloc_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("alloc-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: dbPath)
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  // MARK: - Helpers

  private func engine(_ ledger: AllocationRepeat.Ledger = .main, at day: Int = 20270120) -> AllocationRepeat {
    AllocationRepeat(ledger, db: db, now: RepeatCalendar.date(day)!)
  }

  private func months(_ every: Int, _ days: [RepeatDay] = [.day(1)], until: Int? = nil) -> RepeatPattern {
    RepeatPattern(unit: .month, every: every, days: days, until: until)
  }

  /// Live amounts by month (yyyymm), through `last`.
  private func live(_ table: String = "BudgetAllocations", through last: Int = 202712) -> [Int: Int] {
    let rows = db.queryRows(
      "SELECT month_date, allocated_amount FROM \(table) WHERE IFNULL(is_deleted, 0) = 0 AND allocated_amount > 0;", [])
    let keys = rows.map { DeterministicIdentity.monthKey($0["month_date"] as! Int) }
    XCTAssertEqual(Set(keys).count, keys.count, "one allocation per month")
    return Dictionary(zip(keys, rows.map { $0["allocated_amount"] as! Int }), uniquingKeysWith: +)
      .filter { $0.key <= last }
  }

  private func id(_ month: Int, _ table: String = "BudgetAllocations") throws -> Int {
    try XCTUnwrap(db.queryRows(
      "SELECT id FROM \(table) WHERE month_date = ? AND IFNULL(is_deleted, 0) = 0 ORDER BY id DESC;",
      [AllocationRepeat.anchor(month)]).first?["id"] as? Int)
  }

  private func rule(_ month: Int) throws -> RepeatRule? {
    try XCTUnwrap(engine().row(id: id(month))).rule
  }

  @discardableResult
  private func add(_ month: Int, _ amount: Int, recurring: Bool = false, parent: Int? = nil) -> Int {
    db.insertBudgetAllocation(BudgetAllocationModel(
      monthDate: AllocationRepeat.anchor(month), categoryKey: key, allocatedAmount: amount, isRecurring: recurring,
      parentAllocationId: parent))
  }

  /// A plain monthly series, as the app made it before repeat rules.
  private func addSeries(_ amount: Int, from first: Int, through last: Int) -> Int {
    let head = add(first, amount, recurring: true)
    for month in (first + 1)...last { add(month, amount, recurring: true, parent: head) }
    return head
  }

  private func create(
    _ pattern: RepeatPattern, each: Int = 100, start: Int = 20270101, overwrite: Bool = true, spending: [Int: Int] = [:]
  ) throws {
    try engine().create(
      category: key, each: each, pattern: pattern, start: start, overwrite: overwrite, spending: spending)
  }

  // MARK: - From a transaction

  func testADraftFromATransactionKeepsItsMonths() throws {
    // Every 2 months since December 2026: the next one is February, not this month.
    let draft = try XCTUnwrap(AllocationDraft.from(
      title: "Cleaning", category: .utilities, amount: 100, pattern: months(2, [.day(10)]),
      date: RepeatCalendar.date(20261210)!, now: now))
    XCTAssertEqual(draft.month, AllocationRepeat.anchor(202702))
    try create(draft.pattern, start: draft.start)
    XCTAssertEqual(live(through: 202708), [202702: 100, 202704: 100, 202706: 100, 202708: 100])
  }

  func testInstallmentsEndWithTheLastOne() throws {
    // 100 in 3: 34 + 33 + 33. From December, so January and February are left.
    let draft = try XCTUnwrap(AllocationDraft.installments(
      title: "Phone", category: .utilities, total: 100, count: 3, date: RepeatCalendar.date(20261231)!, now: now))
    XCTAssertEqual(draft.amount, 34)
    try create(draft.pattern, each: draft.amount, start: draft.start)
    XCTAssertEqual(live(), [202701: 34, 202702: 34])
  }

  func testInstallmentsAlreadyOverHaveNoDraft() {
    XCTAssertNil(AllocationDraft.installments(
      title: "Phone", category: .utilities, total: 100, count: 2, date: RepeatCalendar.date(20261110)!, now: now))
  }

  func testADraftFromAnExistingRepeatStartsInTheMonthShown() throws {
    let monthly = try XCTUnwrap(AllocationDraft.existing(
      title: "Cleaning", category: .utilities, amounts: [100, 51], pattern: months(2, [.day(5), .day(31)]),
      day: 20270405, month: AllocationRepeat.anchor(202704)))
    // By months the allocation has no days: it holds the month's total.
    XCTAssertEqual(monthly.amount, 151)
    XCTAssertEqual(monthly.pattern, months(2))
    try create(monthly.pattern, each: monthly.amount, start: monthly.start)
    XCTAssertEqual(live(through: 202709), [202704: 151, 202706: 151, 202708: 151])

    let weekly = try XCTUnwrap(AllocationDraft.existing(
      title: "Class", category: .utilities, amounts: [10, 11], pattern: RepeatPattern(unit: .week, every: 2, days: []),
      day: 20270412, month: AllocationRepeat.anchor(202704)))
    XCTAssertEqual(weekly.start, 20270412)
    XCTAssertEqual(weekly.amount, 11)
  }

  func testADraftFromSeveralDaysAMonth() throws {
    // The 5th and the 20th until 10 March: March is the last month, and both days are in the amount.
    let draft = try XCTUnwrap(AllocationDraft.from(
      title: "Class", category: .utilities, amount: 100, pattern: months(1, [.day(5), .day(20)], until: 20270310),
      date: RepeatCalendar.date(20270106)!, now: now))
    XCTAssertEqual(draft.amount, 200)
    XCTAssertEqual(draft.start, 20270101)
    XCTAssertEqual(draft.pattern, months(1, until: 20270331))
    // Only the 20th: the last one is in February.
    let ending = try XCTUnwrap(AllocationDraft.from(
      title: "Class", category: .utilities, amount: 100, pattern: months(1, [.day(20)], until: 20270310),
      date: RepeatCalendar.date(20270120)!, now: now))
    XCTAssertEqual(ending.pattern.until, 20270228)
  }

  // MARK: - Create

  func testEveryTwoMonthsHasNoRowInBetween() throws {
    try create(months(2))
    XCTAssertEqual(live(), [202701: 100, 202703: 100, 202705: 100, 202707: 100, 202709: 100, 202711: 100])
    let row = db.queryRows("SELECT * FROM BudgetAllocations WHERE id = ?;", [try id(202703)])[0]
    XCTAssertEqual(row["is_recurring"] as? Int, 0)
    XCTAssertNil(row["parent_allocation_id"])
    let rule = try XCTUnwrap(RepeatRule(text: row["repeat_rule"] as? String))
    XCTAssertEqual(row["uuid"] as? String, DeterministicIdentity.allocationRepeat(group: rule.group, month: 202703))
    XCTAssertEqual(rule.lane, "100", "the amount per time")
    // 36 months ahead, like every other series.
    XCTAssertEqual(live(through: 999_999).keys.max(), 203001)
  }

  func testAmountIsPerTime() throws {
    // Fridays: 5 in January and April 2027, 4 in the others.
    try create(RepeatPattern(unit: .week, every: 1), start: 20270101)
    XCTAssertEqual(live(through: 202704), [202701: 500, 202702: 400, 202703: 400, 202704: 500])
    let january = try XCTUnwrap(engine().row(id: id(202701)))
    XCTAssertEqual(january.each, 100)
  }

  func testByMonthsTheDaysMakeNoDifference() throws {
    try create(months(1, [.day(15), .lastWorkday], until: 20270310), start: 20270120)
    XCTAssertEqual(live(), [202701: 100, 202702: 100, 202703: 100])
    let saved = try XCTUnwrap(rule(202701))
    XCTAssertEqual(saved.pattern, months(1, until: 20270331))
    XCTAssertEqual(saved.from, 20270101)
    XCTAssertEqual(saved.lane, "100")
  }

  func testARuleSavedWithSeveralDaysKeepsItsMonthAmount() throws {
    // As the first version saved it: two days, 100 each.
    try create(months(2))
    let old = RepeatRule(group: "old", pattern: months(2, [.day(1), .day(15)]), from: 20270101, lane: "100")
    db.runStatement("UPDATE BudgetAllocations SET repeat_rule = ?, allocated_amount = 200;", [old.text])
    XCTAssertEqual(try XCTUnwrap(engine().row(id: id(202701))).each, 200)
    engine(at: 20270320).topUp()
    XCTAssertEqual(live(through: 999_999)[203003], 200)
    try engine().edit(id: id(202703), each: 50, option: .futureOnly)
    XCTAssertEqual(live(through: 202705), [202701: 200, 202703: 50, 202705: 50])
    XCTAssertEqual(try rule(202705)?.pattern, months(2))
    XCTAssertEqual(try rule(202705)?.lane, "50")
  }

  func testAPatternWithoutDatesIsRefused() {
    XCTAssertThrowsError(try create(months(1, [.day(15)], until: 20261210)))
    XCTAssertTrue(live().isEmpty)
  }

  // MARK: - Other allocations of the category

  func testANewRepeatReplacesLaterAllocations() throws {
    for month in [202612, 202702, 202703, 202704] { add(month, 70) }
    let effect = engine().effect(
      category: key, pattern: months(2), start: 20270101, spending: [202704: 45, 202706: 30])
    XCTAssertEqual(effect.replaced, [202703].map(AllocationRepeat.anchor))
    XCTAssertEqual(effect.erased, [202702].map(AllocationRepeat.anchor))
    XCTAssertEqual(effect.ownExpenses, [202704, 202706].map(AllocationRepeat.anchor))

    let march = try id(202703)
    try create(months(2), spending: [202704: 45, 202706: 30])
    XCTAssertEqual(live(through: 202707), [
      202612: 70, 202701: 100, 202703: 100, 202704: 45, 202705: 100, 202706: 30, 202707: 100,
    ])
    XCTAssertEqual(try id(202703), march, "the row is changed, not made again")
    XCTAssertNil(try rule(202704))
  }

  func testKeepExistingOnlyFillsEmptyMonths() throws {
    add(202702, 70)
    add(202703, 70)
    try create(months(2), overwrite: false, spending: [202704: 45])
    XCTAssertEqual(live(through: 202705), [202701: 100, 202702: 70, 202703: 70, 202705: 100])
  }

  func testAnErasedOldSeriesDoesNotGrowBack() throws {
    let head = addSeries(70, from: 202609, through: 202612)
    for month in 202701...202706 { add(month, 70, recurring: true, parent: head) }
    try create(months(2))
    XCTAssertEqual(live(through: 202704), [
      202609: 70, 202610: 70, 202611: 70, 202612: 70, 202701: 100, 202703: 100,
    ])
    XCTAssertEqual(db.queryRows("SELECT is_recurring FROM BudgetAllocations WHERE id = ?;", [head])[0]["is_recurring"] as? Int, 0)
  }

  func testMonthsAfterTheEndAreNotTouched() throws {
    let head = addSeries(70, from: 202701, through: 202706)
    try create(months(2, until: 20270331))
    XCTAssertEqual(live(), [202701: 100, 202703: 100, 202704: 70, 202705: 70, 202706: 70])
    XCTAssertEqual(db.queryRows("SELECT 1 AS x FROM BudgetAllocations WHERE parent_allocation_id = ? AND IFNULL(is_deleted, 0) = 0;", [head]).count, 0)
  }

  func testAnotherRepeatEndsWhenItLosesItsMonths() throws {
    try create(months(1), each: 10)
    try engine(at: 20270310).create(
      category: key, each: 100, pattern: months(2), start: 20270301, overwrite: true, spending: [:])
    XCTAssertEqual(live(through: 202705), [202701: 10, 202702: 10, 202703: 100, 202705: 100])
    XCTAssertEqual(try rule(202702)?.pattern.until, 20270228)
    // Two years on, only the new one grows.
    engine(at: 20290310).topUp()
    let grown = live(through: 999_999)
    XCTAssertEqual(grown.keys.max(), 203203)
    XCTAssertNil(grown[203202])
  }

  // MARK: - Top-up

  func testTopUpKeepsDeletedMonthsAndForeignOnes() throws {
    try create(months(1))
    let last = try id(203001)
    try engine().delete(id: last, option: .currentOnly)
    add(203002, 70)
    XCTAssertEqual(engine(at: 20270320).topUp(), 1)
    let rows = live(through: 999_999)
    XCTAssertNil(rows[203001])
    XCTAssertEqual(rows[203002], 70)
    XCTAssertEqual(rows[203003], 100)
    XCTAssertEqual(engine(at: 20270320).topUp(), 0)
  }

  func testTopUpDoesNotCopyAMonthEditedByItself() throws {
    try create(months(1))
    try engine().edit(id: id(203001), each: 7, option: .currentOnly)
    engine(at: 20270220).topUp()
    XCTAssertEqual(live(through: 999_999)[203002], 100)
    try engine().edit(id: id(202703), each: 50, option: .futureOnly)
    engine(at: 20270320).topUp()
    XCTAssertEqual(live(through: 999_999)[203003], 50)
  }

  func testAMonthThatComesBackKeepsItsIdentity() throws {
    try create(months(1))
    let uuid = { try XCTUnwrap(self.db.queryRows("SELECT uuid FROM BudgetAllocations WHERE id = ?;", [try self.id(202702)]).first?["uuid"] as? String) }
    let before = try uuid()
    try engine().change(id: id(202701), to: months(2), start: 20270101, newEach: nil, spending: [:])
    XCTAssertNil(live()[202702])
    try engine().change(id: id(202701), to: months(1), start: 20270101, newEach: nil, spending: [:])
    XCTAssertEqual(try uuid(), before)
  }

  // MARK: - Edit and delete

  func testEditIsPerTime() throws {
    try create(RepeatPattern(unit: .week, every: 1))
    try engine().edit(id: id(202702), each: 200, option: .futureOnly)
    XCTAssertEqual(live(through: 202704), [202701: 500, 202702: 800, 202703: 800, 202704: 1_000])
    try engine().edit(id: id(202702), each: 10, option: .throughMonth(AllocationRepeat.anchor(202703)))
    XCTAssertEqual(live(through: 202704), [202701: 500, 202702: 40, 202703: 40, 202704: 1_000])
    try engine().edit(id: id(202703), each: 1, option: .all)
    XCTAssertEqual(live(through: 202704), [202701: 5, 202702: 4, 202703: 4, 202704: 5])
  }

  func testDeleteThisAndLaterStaysDeleted() throws {
    try create(months(2))
    try engine().delete(id: id(202705), option: .futureOnly)
    XCTAssertEqual(live(through: 999_999), [202701: 100, 202703: 100])
    XCTAssertEqual(engine(at: 20280101).topUp(), 0)
  }

  // MARK: - Change the repeat

  func testChangeNeverMovesPastMonths() throws {
    try create(months(1))
    let later = engine(at: 20270415)
    try later.delete(id: id(202705), option: .currentOnly)
    try later.change(id: id(202702), to: months(2), start: 20270401, newEach: nil, spending: [:])
    XCTAssertEqual(live(through: 202708), [202701: 100, 202702: 100, 202703: 100, 202704: 100, 202706: 100, 202708: 100])
    XCTAssertEqual(try rule(202703)?.group, try rule(202704)?.group)
    XCTAssertEqual(try rule(202703)?.pattern.until, 20270331)
    // The month deleted by hand stays deleted.
    try later.change(id: id(202704), to: months(1), start: 20270401, newEach: 30, spending: [:])
    XCTAssertEqual(live(through: 202706), [202701: 100, 202702: 100, 202703: 100, 202704: 30, 202706: 30])
  }

  func testAnOldSeriesGetsARule() throws {
    let head = addSeries(70, from: 202609, through: 202612)
    for month in [202701, 202702, 202704, 202705] { add(month, 70, recurring: true, parent: head) }
    let gone = add(202703, 70, recurring: true, parent: head)
    db.runStatement("UPDATE BudgetAllocations SET is_deleted = 1 WHERE id = ?;", [gone])
    try engine().change(id: id(202702), to: months(1), start: 20270201, newEach: nil, spending: [:])
    XCTAssertEqual(live(through: 202705), [
      202609: 70, 202610: 70, 202611: 70, 202612: 70, 202701: 70, 202702: 70, 202704: 70, 202705: 70,
    ])
    XCTAssertEqual(try rule(202609)?.text, try rule(202701)?.text)
    XCTAssertEqual(try rule(202609)?.from, 20260901)
    XCTAssertTrue(db.queryRows("SELECT 1 AS x FROM BudgetAllocations WHERE parent_allocation_id IS NOT NULL AND IFNULL(is_deleted, 0) = 0;", []).isEmpty)
    try engine().edit(id: id(202704), each: 50, option: .all)
    XCTAssertEqual(live(through: 202609), [202609: 50])
  }

  // MARK: - Wallet currencies

  private func addWallet(_ month: Int, _ amount: Int, recurring: Bool) {
    db.runStatement(
      """
      INSERT INTO CurrencyBudgetAllocations (uuid, currency, month_date, category_key, allocated_amount, is_recurring, user_id)
      VALUES (?, 'USD', ?, ?, ?, ?, ?);
      """,
      [UUID().uuidString, AllocationRepeat.anchor(month), key, amount, recurring ? 1 : 0,
       UIDUserDefaultsManager.shared.currentUserUID])
  }

  private func wallet(_ month: Int) -> Int {
    let rows = db.queryRows("SELECT * FROM CurrencyBudgetAllocations WHERE is_deleted = 0 ORDER BY id;", []).map {
      WalletAllocationPlan.Row(
        id: $0["id"] as? Int, month: $0["month_date"] as! Int, isRecurring: $0["is_recurring"] as? Int == 1,
        amount: $0["allocated_amount"] as! Int)
    }
    return WalletAllocationPlan(rows: rows, next: { Date.fromMonthAnchor($0).monthAnchor(offsetByMonths: 1) })
      .amount(in: AllocationRepeat.anchor(month))
  }

  func testAWalletSeriesEndsWhereTheRepeatStartsAndGoesOnAfterItsEnd() throws {
    addWallet(202611, 70, recurring: true)
    let effect = engine(.wallet("USD")).effect(
      category: key, pattern: months(2, until: 20270531), start: 20270101, spending: [202704: 45])
    XCTAssertEqual(effect.replaced.count, 3)
    XCTAssertEqual(effect.erased, [AllocationRepeat.anchor(202702)])
    try engine(.wallet("USD")).create(
      category: key, each: 100, pattern: months(2, until: 20270531), start: 20270101, overwrite: true,
      spending: [202704: 45])
    XCTAssertEqual([202611, 202612, 202701, 202702, 202703, 202704, 202705, 202706, 202712].map(wallet),
                   [70, 70, 100, 0, 100, 45, 100, 70, 70])
  }

  func testAWalletRepeatIsEditedAndDeleted() throws {
    let usd = engine(.wallet("USD"))
    try usd.create(category: key, each: 100, pattern: months(2), start: 20270101, overwrite: true, spending: [:])
    let march = try XCTUnwrap(usd.row(category: key, month: AllocationRepeat.anchor(202703)))
    try usd.change(id: march.id, to: months(3), start: 20270301, newEach: 20, spending: [:])
    XCTAssertEqual([202701, 202703, 202704, 202705, 202706].map(wallet), [100, 20, 0, 0, 20])
    try usd.delete(id: march.id, option: .all)
    XCTAssertEqual([202701, 202703, 202706].map(wallet), [0, 0, 0])
  }
}
