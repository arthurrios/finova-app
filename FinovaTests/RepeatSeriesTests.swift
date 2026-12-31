//
//  RepeatSeriesTests.swift
//  FinovaTests
//
//  Repeats with several days, another interval or an end. The salary case (one part in the middle of
//  the month, one at the end) is the main example.
//

import XCTest

@testable import Finova

final class RepeatSeriesTests: XCTestCase {
  private var dbPath: URL!
  private var db: DBHelper!
  private var repo: TransactionRepository!
  /// 20 January 2027, noon.
  private let now = RepeatCalendar.date(20270120)!
  private var series: RepeatSeries!

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "test_repeat_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("repeat-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    repo = TransactionRepository(db: db)
    series = RepeatSeries(repo: repo, db: db, now: now)
    TransactionRepository.invalidateCache()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: dbPath)
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  // MARK: - Helpers

  private func model(_ day: Int, amount: Int = 1_000, title: String = "Salary", type: String = "income",
                     rule: BusinessDayRule = .exact, foreign: ForeignAmount? = nil) -> TransactionModel {
    let date = RepeatCalendar.date(day)!
    let adjusted = BusinessDayAdjuster.adjust(date, rule: rule, calendar: RepeatCalendar.calendar)
    return TransactionModel(
      title: title, category: type == "income" ? "salary" : "utilities", amount: amount, type: type,
      dateTimestamp: Int(adjusted.timeIntervalSince1970), budgetMonthDate: date.monthAnchor, isRecurring: true,
      businessDayRule: rule, unadjustedDateTimestamp: Int(date.timeIntervalSince1970), seriesPeriod: date.monthAnchor,
      foreign: foreign)
  }

  private func rows(_ title: String = "Salary") -> [Transaction] {
    TransactionRepository.invalidateCache()
    return repo.fetchAllTransactions().filter { $0.title == title }.sorted { $0.unadjustedDate < $1.unadjustedDate }
  }

  private func day(_ tx: Transaction) -> Int { RepeatCalendar.number(tx.unadjustedDate) }

  private func days(_ title: String = "Salary", through last: Int) -> [Int] { rows(title).map(day).filter { $0 <= last } }

  private func row(_ day: Int, _ title: String = "Salary") throws -> Transaction {
    try XCTUnwrap(rows(title).first { self.day($0) == day }, "\(day)")
  }

  private func amounts(_ days: Int...) throws -> [Int] { try days.map { try row($0).amount } }

  /// A plain monthly series, as every version of the app made it.
  @discardableResult
  private func plainSeries(from first: Int, months: Int, amount: Int = 1_000) throws -> Int {
    var head = 0
    for index in 0..<months {
      let start = RepeatCalendar.date(first)!
      let month = Calendar.current.date(byAdding: .month, value: index, to: start)!
      let one = model(RepeatCalendar.number(month), amount: amount).data
      let id = try repo.insertTransactionAndGetId(
        TransactionModel(
          title: one.title, category: one.category, amount: amount, type: one.type, dateTimestamp: one.dateTimestamp,
          budgetMonthDate: one.budgetMonthDate, isRecurring: index == 0, parentTransactionId: index == 0 ? nil : head,
          unadjustedDateTimestamp: one.unadjustedDateTimestamp, seriesPeriod: one.seriesPeriod))
      if index == 0 { head = id; try repo.updateParentTransactionId(transactionId: id, parentId: id) }
    }
    return head
  }

  /// The rule every clean-up in the app relies on.
  private func assertOneRowPerSeriesAndMonth(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(RecurringDuplicateCleanup.findDuplicates(db: db).isEmpty, file: file, line: line)
    XCTAssertEqual(db.repairSeriesAccountingMonths(), 0, file: file, line: line)
  }

  private func edit(_ day: Int, amount: Int, _ option: RecurringEditOption, to newDay: Int? = nil,
                    change: RepeatChange? = nil) throws {
    let id = try XCTUnwrap(row(day).id)
    try series.edit(id: id, newData: model(newDay ?? day, amount: amount), option: option, change: change)
  }

  private let twoDays = RepeatPattern(days: [.day(15), .lastWorkday])

  // MARK: - Create

  func testASalaryWithTwoDaysAMonth() throws {
    try series.create(model(20270115), pattern: twoDays)
    XCTAssertEqual(days(through: 20270331), [20270115, 20270131, 20270215, 20270228, 20270315, 20270331])
    // The end-of-month part lands on a Friday: 31 January 2027 is a Sunday.
    XCTAssertEqual(try RepeatCalendar.number(row(20270131).date), 20270129)
    XCTAssertTrue(rows().allSatisfy { $0.isRecurring != true && $0.mode == .recurring })
    XCTAssertEqual(Set(rows().compactMap(\.parentTransactionId)).count, 2)
    assertOneRowPerSeriesAndMonth()
  }

  func testTheCleaningLadyEveryTwoMonths() throws {
    try series.create(model(20270210, title: "Cleaning", type: "expense"), pattern: RepeatPattern(every: 2, days: [.day(10)]))
    XCTAssertEqual(days("Cleaning", through: 20270831), [20270210, 20270410, 20270610, 20270810])
    assertOneRowPerSeriesAndMonth()
  }

  func testEveryTwoWeeksUntilADay() throws {
    try series.create(model(20270108), pattern: RepeatPattern(unit: .week, every: 2, until: 20270305))
    XCTAssertEqual(days(through: 20991231), [20270108, 20270122, 20270205, 20270219, 20270305])
    assertOneRowPerSeriesAndMonth()
    XCTAssertEqual(RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20300101)!).topUp(), 0)
  }

  func testTwoDaysThatLandOnOneDateBothStay() throws {
    try series.create(model(20270130), pattern: RepeatPattern(days: [.day(30), .day(31)]))
    let february = rows().filter { day($0) == 20270228 }
    XCTAssertEqual(february.count, 2)
    XCTAssertEqual(Set(february.map(\.dateTimestamp)).count, 2)
  }

  // MARK: - Top-up

  func testLaterMonthsAreAddedAndNothingTwice() throws {
    try series.create(model(20270115), pattern: twoDays)
    let before = rows().count
    XCTAssertEqual(series.topUp(), 0)
    let later = RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20270320)!)
    XCTAssertEqual(later.topUp(), 4)
    XCTAssertEqual(later.topUp(), 0)
    XCTAssertEqual(rows().count, before + 4)
    assertOneRowPerSeriesAndMonth()
  }

  func testARemovedMonthIsNotMadeAgain() throws {
    try series.create(model(20270115), pattern: twoDays)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270315).id), option: .currentSelection)
    RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20270620)!).topUp()
    XCTAssertEqual(days(through: 20270430), [20270115, 20270131, 20270215, 20270228, 20270331, 20270415, 20270430])
  }

  // MARK: - Edit values

  func testEditOnlyThisDayKeepsTheOtherDay() throws {
    try series.create(model(20270115), pattern: twoDays)
    try edit(20270215, amount: 2_000, .futureThisDay)
    XCTAssertEqual(try amounts(20270115, 20270215, 20270315, 20270131, 20270228, 20270331), [1_000, 2_000, 2_000, 1_000, 1_000, 1_000])
  }

  func testEditFromHereOnReachesEveryDay() throws {
    try series.create(model(20270115), pattern: twoDays)
    try edit(20270228, amount: 2_000, .futureOnly)
    XCTAssertEqual(try amounts(20270131, 20270215, 20270228, 20270315, 20270331), [1_000, 1_000, 2_000, 2_000, 2_000])
  }

  func testEditAllReachesThePastToo() throws {
    try series.create(model(20270115), pattern: twoDays)
    try edit(20270228, amount: 2_000, .all)
    XCTAssertTrue(rows().allSatisfy { $0.amount == 2_000 })
  }

  func testANewNameDoesNotCopyTheAmountToTheOtherDay() throws {
    try series.create(model(20270115), pattern: twoDays)
    try edit(20270228, amount: 3_000, .futureThisDay)
    let id = try XCTUnwrap(row(20270228).id)
    try series.edit(id: id, newData: model(20270228, amount: 3_000, title: "Pay"), option: .all, change: nil)
    XCTAssertTrue(rows().isEmpty)
    XCTAssertEqual(try row(20270315, "Pay").amount, 1_000)
    XCTAssertEqual(try row(20270331, "Pay").amount, 3_000)
  }

  func testMovingOneDayMovesOnlyThatDay() throws {
    try series.create(model(20270115), pattern: twoDays)
    try edit(20270215, amount: 1_000, .futureOnly, to: 20270220)
    XCTAssertEqual(days(through: 20270331), [20270115, 20270131, 20270220, 20270228, 20270320, 20270331])
    assertOneRowPerSeriesAndMonth()
  }

  // MARK: - Change the repeat

  func testAPlainSeriesGetsTwoDays() throws {
    try plainSeries(from: 20261115, months: 38)
    let kept = try XCTUnwrap(row(20270215).id)
    try edit(20270215, amount: 1_000, .futureOnly, change: RepeatChange(pattern: twoDays))
    XCTAssertEqual(
      days(through: 20270331), [20261115, 20261215, 20270115, 20270215, 20270228, 20270315, 20270331])
    XCTAssertEqual(try row(20270215).id, kept, "a row that fits is kept")
    XCTAssertTrue(rows().allSatisfy { $0.isRecurring != true })
    assertOneRowPerSeriesAndMonth()
  }

  func testAChangeNeverMovesADayThatPassed() throws {
    try plainSeries(from: 20261110, months: 38)
    try edit(20261110, amount: 1_000, .futureOnly, change: RepeatChange(pattern: RepeatPattern(days: [.day(25)])))
    XCTAssertEqual(days(through: 20270331), [20261110, 20261210, 20270110, 20270125, 20270225, 20270325])
    assertOneRowPerSeriesAndMonth()
  }

  func testThereAndBackAgain() throws {
    try series.create(model(20270210), pattern: RepeatPattern(days: [.day(10)], until: 20280101))
    try edit(20270210, amount: 1_000, .futureOnly, change: RepeatChange(pattern: RepeatPattern(every: 2, days: [.day(10)])))
    XCTAssertEqual(days(through: 20270630), [20270210, 20270410, 20270610])
    try edit(20270210, amount: 1_000, .futureOnly, change: RepeatChange(pattern: RepeatPattern(days: [.day(10)])))
    XCTAssertEqual(days(through: 20270630), [20270210, 20270310, 20270410, 20270510, 20270610])
    assertOneRowPerSeriesAndMonth()
    XCTAssertEqual(series.topUp(), 0)
  }

  func testAMonthTheUserRemovedStaysRemovedAfterAChange() throws {
    try plainSeries(from: 20270115, months: 37)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270315).id), option: .currentSelection)
    try edit(20270215, amount: 1_000, .futureOnly, change: RepeatChange(pattern: twoDays))
    XCTAssertEqual(days(through: 20270430), [20270115, 20270215, 20270228, 20270331, 20270415, 20270430])
  }

  func testAllStillMeansAllAfterAChange() throws {
    try plainSeries(from: 20261115, months: 38)
    try edit(20270215, amount: 1_000, .futureOnly, change: RepeatChange(pattern: twoDays))
    try edit(20270315, amount: 5_000, .all)
    XCTAssertEqual(Set(rows().map(\.amount)), [5_000])
  }

  func testAnEndDateRemovesTheMonthsAfterIt() throws {
    try plainSeries(from: 20270115, months: 37)
    try edit(20270215, amount: 1_000, .futureOnly, change: RepeatChange(pattern: RepeatPattern(days: [.day(15)], until: 20270430)))
    XCTAssertEqual(days(through: 20991231), [20270115, 20270215, 20270315, 20270415])
    XCTAssertEqual(RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20280101)!).topUp(), 0)
  }

  // MARK: - Join

  func testTwoSalarySeriesBecomeOne() throws {
    let middle = try plainSeries(from: 20261115, months: 38, amount: 1_000)
    let end = try plainSeries(from: 20261127, months: 38, amount: 1_500)
    let opened = try XCTUnwrap(row(20270215).id)
    XCTAssertEqual(series.joinable(with: opened).map(\.headId), [end])
    XCTAssertEqual(series.joinable(with: opened).map(\.day), [27])

    let ids = Set(rows().compactMap(\.id))
    try edit(20270215, amount: 1_000, .futureOnly, change: RepeatChange(pattern: twoDays, joining: [end]))

    // Every later row is one that was there: nothing was deleted and made again.
    XCTAssertTrue(ids.isSubset(of: rows().compactMap(\.id)))
    XCTAssertEqual(
      days(through: 20270331),
      [20261115, 20261127, 20261215, 20261227, 20270115, 20270127, 20270215, 20270228, 20270315, 20270331])
    XCTAssertEqual(try amounts(20270215, 20270228, 20270315, 20270331), [1_000, 1_500, 1_000, 1_500])
    XCTAssertTrue(series.joinable(with: opened).isEmpty)
    XCTAssertEqual(try XCTUnwrap(row(20261115).id), middle)
    assertOneRowPerSeriesAndMonth()

    // One edit now reaches both parts, past ones too.
    try edit(20270215, amount: 2_000, .all)
    XCTAssertEqual(Set(rows().map(\.amount)), [2_000])
  }

  /// A person with years of data waits for this with the form open.
  func testAChangeIsQuickWithThousandsOfRows() throws {
    try db.inTransaction {
      for index in 0..<3_000 { _ = try repo.insertTransactionAndGetId(model(20240101 + index % 28, title: "Other \(index)")) }
    }
    try plainSeries(from: 20261115, months: 38)
    let start = Date()
    try edit(20270215, amount: 2_000, .futureOnly, change: RepeatChange(pattern: twoDays))
    let taken = Date().timeIntervalSince(start)
    print("[RepeatPerf] \(taken)")
    XCTAssertLessThan(taken, 10)
  }

  // MARK: - Delete

  func testDeleteOnlyThisDay() throws {
    try series.create(model(20270115), pattern: twoDays)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270228).id), option: .futureThisDay)
    XCTAssertEqual(days(through: 20270430), [20270115, 20270131, 20270215, 20270315, 20270415])
    XCTAssertGreaterThan(RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20270320)!).topUp(), 0)
    XCTAssertEqual(days(through: 20270430), [20270115, 20270131, 20270215, 20270315, 20270415])
    // The day can come back.
    try edit(20270315, amount: 1_000, .futureOnly, change: RepeatChange(pattern: twoDays))
    XCTAssertEqual(days(through: 20270430), [20270115, 20270131, 20270215, 20270315, 20270331, 20270415, 20270430])
  }

  func testDeleteFromHereOnEndsTheRepeat() throws {
    try series.create(model(20270115), pattern: twoDays)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270215).id), option: .futureOnly)
    XCTAssertEqual(days(through: 20991231), [20270115, 20270131])
    XCTAssertEqual(RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20280101)!).topUp(), 0)
  }

  func testDeleteAll() throws {
    try series.create(model(20270115), pattern: twoDays)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270215).id), option: .all)
    XCTAssertTrue(rows().isEmpty)
    XCTAssertEqual(series.topUp(), 0)
  }

  func testDeletingTheFirstRowKeepsTheRest() throws {
    try series.create(model(20270115), pattern: twoDays)
    try repo.deleteTransactionWithOption(id: XCTUnwrap(row(20270115).id), option: .currentSelection)
    XCTAssertEqual(days(through: 20270228), [20270131, 20270215, 20270228])
    XCTAssertTrue(rows().allSatisfy { $0.isRecurring != true })
    XCTAssertGreaterThan(RepeatSeries(repo: repo, db: db, now: RepeatCalendar.date(20270320)!).topUp(), 0)
    assertOneRowPerSeriesAndMonth()
  }

  // MARK: - Foreign money, cards, the add form

  /// The rate of each month differs, so the app-currency amounts do too. A new name must not copy
  /// one month's rate over the others, and a new amount in dollars must reach the days asked for.
  func testADollarSalaryKeepsItsRates() throws {
    func dollars(_ amount: Int, _ rate: Int) -> ForeignAmount {
      ForeignAmount(currency: "USD", amount: amount, rateMicros: rate, lockedAt: 1)
    }
    try series.create(model(20270215, amount: 2_800_000, foreign: dollars(500_000, 5_600_000)), pattern: twoDays)
    XCTAssertTrue(rows().allSatisfy { $0.foreign?.amount == 500_000 })
    let id = try XCTUnwrap(row(20270315).id)
    try series.edit(
      id: id, newData: model(20270315, amount: 3_360_000, foreign: dollars(600_000, 5_600_000)),
      option: .futureThisDay, change: nil)
    XCTAssertEqual(try [20270215, 20270228, 20270315, 20270331, 20270415].map { try row($0).foreign?.amount },
                   [500_000, 500_000, 600_000, 500_000, 600_000])
    // Another rate, the same dollars: the other day keeps its own dollars.
    try series.edit(
      id: id, newData: model(20270315, amount: 3_000_000, foreign: dollars(600_000, 5_000_000)),
      option: .futureOnly, change: RepeatChange(pattern: RepeatPattern(days: [.day(15), .lastWorkday])))
    XCTAssertEqual(try row(20270331).foreign?.amount, 500_000)
    XCTAssertEqual(try row(20270415).foreign?.amount, 600_000)
  }

  /// The form's date after the menu: the first picked day on or after the date that was there.
  func testTheStartMovesToTheFirstPickedDay() throws {
    func first(_ days: [RepeatDay], from day: Int) -> Int? {
      RepeatPattern(days: days).firstDate(from: RepeatCalendar.date(day)!).map(RepeatCalendar.number)
    }
    XCTAssertEqual(first([.day(15), .day(27)], from: 20270120), 20270127)
    XCTAssertEqual(first([.day(15)], from: 20270115), 20270115)
    XCTAssertEqual(first([.day(10)], from: 20270120), 20270210)
    XCTAssertEqual(first([.day(31)], from: 20270201), 20270228)
    XCTAssertEqual(first([.lastWorkday], from: 20270105), 20270129)
  }

  /// The options screen on real cells: joining adds the other day, and the look in light and dark.
  @MainActor
  func testTheOptionsScreenJoinsASeries() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      var answer: (RepeatPattern, Set<Int>, BusinessDayRule?)?
      let screen = RepeatOptionsViewController(
        pattern: RepeatPattern(days: [.day(15)]), date: RepeatCalendar.date(20270115)!,
        joinable: [JoinableSeries(headId: 7, day: 27, count: 24)], workdayRule: .exact
      ) { answer = ($0, $1, $2) }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 1_400))
      window.overrideUserInterfaceStyle = style
      window.rootViewController = screen
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
      func find(_ id: String, in view: UIView) -> UIView? {
        view.accessibilityIdentifier == id ? view : view.subviews.lazy.compactMap { find(id, in: $0) }.first
      }
      let toggle = try XCTUnwrap(find("repeat.join", in: screen.view) as? UISwitch)
      toggle.isOn = true
      toggle.sendActions(for: .valueChanged)
      let next = try XCTUnwrap(BusinessDayRule.allCases.firstIndex(of: .nextBusinessDay))
      screen.tableView(screen.tableView, didSelectRowAt: IndexPath(row: next, section: 2))
      RunLoop.main.run(until: Date().addingTimeInterval(0.4))
      let image = UIGraphicsImageRenderer(bounds: window.bounds).image { window.layer.render(in: $0.cgContext) }
      if let dir = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] {
        try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("repeat-\(style.rawValue).png"))
      }
      let done = try XCTUnwrap(screen.navigationItem.rightBarButtonItem?.primaryAction)
      UIButton(primaryAction: done).sendActions(for: .primaryActionTriggered)
      XCTAssertEqual(answer?.0.days, [.day(15), .day(27)])
      XCTAssertEqual(answer?.1, [7])
      XCTAssertEqual(answer?.2, .nextBusinessDay)
    }
  }
}
