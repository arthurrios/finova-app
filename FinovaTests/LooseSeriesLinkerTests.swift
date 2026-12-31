//
//  LooseSeriesLinkerTests.swift
//  FinovaTests
//
//  Months that lost their series can be linked again, and the sync repair no longer breaks them up.
//  No row may be deleted, change its amount or change its date on the way.
//

import XCTest

@testable import Finova

final class LooseSeriesLinkerTests: XCTestCase {
  private var dbPath: URL!
  private var db: DBHelper!
  private var repo: TransactionRepository!
  private var linker: LooseSeriesLinker!
  private var user = ""

  override func setUp() {
    super.setUp()
    user = "test_loose_\(UUID().uuidString)"
    UIDUserDefaultsManager.shared.currentUserUID = user
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("loose-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    repo = TransactionRepository(db: db)
    linker = LooseSeriesLinker(repo: repo, db: db)
    TransactionRepository.invalidateCache()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: dbPath)
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  // MARK: - Helpers

  @discardableResult
  private func add(
    _ title: String = "Phone", month: Int, day: Int = 10, amount: Int = 5_000,
    category: String = "utilities", parent: Int? = nil, recurring: Bool? = nil
  ) throws -> Int {
    let anchor = Date().monthAnchor(offsetByMonths: month)
    let date = Calendar.current.date(byAdding: .day, value: day - 1, to: Date.fromMonthAnchor(anchor))!
    let id = try repo.insertTransactionAndGetId(
      TransactionModel(
        title: title, category: category, amount: amount, type: "expense",
        dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: anchor,
        isRecurring: recurring, parentTransactionId: parent, seriesPeriod: anchor))
    TransactionRepository.invalidateCache()
    return id
  }

  private func rows() -> [Transaction] {
    TransactionRepository.invalidateCache()
    return repo.fetchAllTransactions()
  }

  /// What the user sees of each row, so a test can say "nothing else changed".
  private func faces() -> Set<String> {
    Set(rows().map { "\($0.id ?? 0)|\($0.title)|\($0.amount)|\($0.dateTimestamp)|\($0.budgetMonthDate)" })
  }

  private func parentUuid(_ id: Int) -> String? {
    db.queryRows("SELECT parent_transaction_uuid AS u FROM Transactions WHERE id = ?;", [id]).first?["u"] as? String
  }

  private func uuid(_ id: Int) -> String? {
    db.queryRows("SELECT uuid AS u FROM Transactions WHERE id = ?;", [id]).first?["u"] as? String
  }

  // MARK: - Plan

  func testThePlanTakesTheOpenedMonthAndLaterOnesOnly() throws {
    try add(month: -2)
    let head = try add(month: 1)
    let later = try [2, 3, 4].map { try add(month: $0, amount: 5_000 + $0) }
    try add("Rent", month: 2)
    try add(month: 2, category: "housing")

    let plan = try XCTUnwrap(linker.plan(from: head))
    XCTAssertEqual(plan.memberIds, later)
    XCTAssertEqual(plan.overlap, .none)
  }

  func testASecondCopyInAMonthNeverJoins() throws {
    let head = try add(month: 1)
    try add(month: 2, day: 20)
    let sameDay = try add(month: 2)
    let plan = try XCTUnwrap(linker.plan(from: head))
    XCTAssertEqual(plan.memberIds, [sameDay])
    XCTAssertEqual(plan.extraCopies, 1)
  }

  func testPastRowsWithOneNameAreNotOffered() throws {
    let first = try add("Taxi", month: -4)
    try add("Taxi", month: -3)
    try add("Taxi", month: -2)
    XCTAssertNil(linker.plan(from: first))
  }

  func testARowOfALiveSeriesIsNotOfferedOrTaken() throws {
    let live = try add(month: 1, recurring: true)
    let child = try add(month: 2, parent: live)
    XCTAssertNil(linker.plan(from: live))
    XCTAssertNil(linker.plan(from: child))
  }

  // MARK: - Link

  func testLinkingOnlyKeepsEveryRowAndGivesTheSeriesChoices() throws {
    let head = try add(month: 1)
    let others = try [2, 3, 5].map { try add(month: $0) }
    let before = faces()

    try linker.link(try XCTUnwrap(linker.plan(from: head)), repeats: false)

    XCTAssertEqual(faces(), before, "Linking may not add, remove or change a row")
    let after = rows()
    XCTAssertTrue(after.allSatisfy { $0.parentTransactionId == head && $0.mode == .recurring })
    XCTAssertFalse(after.contains { $0.isRecurring == true }, "Only linked: it must not repeat")
    for id in others + [head] { XCTAssertEqual(parentUuid(id), uuid(head), "The link must travel to other devices") }
    XCTAssertEqual(RecurringTransactionManager(transactionRepo: repo, db: db).materializeSeries(parentId: head), 0)
    XCTAssertTrue(RecurringDuplicateCleanup.findDuplicates(db: db).isEmpty)
  }

  func testRepeatingAgainMarksTheHead() throws {
    let head = try add(month: 1)
    try add(month: 2)
    let plan = try XCTUnwrap(linker.plan(from: head))
    XCTAssertEqual(plan.monthsToAdd, SeriesMonths.horizonMonths - 1)
    try linker.link(plan, repeats: true)
    XCTAssertEqual(rows().first { $0.id == head }?.isRecurring, true)
  }

  func testOldCopiesNextToANewSeriesCanBeDeletedTogether() throws {
    let live = try add(month: 0, recurring: true)
    try repo.updateParentTransactionId(transactionId: live, parentId: live)
    let kept = try [1, 2, 3].map { try add(month: $0, parent: live) } + [live]
    let head = try add(month: 1)
    try add(month: 2)
    try add(month: 3)

    let plan = try XCTUnwrap(linker.plan(from: head))
    XCTAssertEqual(plan.overlap, .sameDay)
    XCTAssertThrowsError(try linker.link(plan, repeats: true), "Repeating would show every month twice")
    try linker.link(plan, repeats: false)
    try repo.deleteTransactionWithOption(id: head, option: .futureOnly)

    XCTAssertEqual(Set(rows().compactMap(\.id)), Set(kept), "Only the old copies go")
  }

  // MARK: - Old copies next to a new repeat

  private func repeating(_ title: String = "Phone", months: ClosedRange<Int>, day: Int = 10, amount: Int = 5_000) throws -> [Int] {
    let head = try add(title, month: months.lowerBound, day: day, amount: amount, recurring: true)
    try repo.updateParentTransactionId(transactionId: head, parentId: head)
    return [head] + (try months.dropFirst().map { try add(title, month: $0, day: day, amount: amount, parent: head) })
  }

  func testOldCopiesAreOfferedFromEveryMonthOfTheNewRepeat() throws {
    let past = try add(month: -2)
    let kept = try repeating(months: 1...4)
    let old = try [1, 2, 3].map { try add(month: $0, day: 11) }
    let later = try add(month: 6)
    let other = try add("Water", month: 2)

    XCTAssertEqual(linker.oldCopies(besides: kept[0])?.ids, old)
    let plan = try XCTUnwrap(linker.oldCopies(besides: kept[3]))
    XCTAssertEqual(plan.ids, old)
    XCTAssertTrue(plan.otherAmounts.isEmpty)
    try linker.deleteOldCopies(plan)
    XCTAssertEqual(Set(rows().compactMap(\.id)), Set(kept + [past, later, other]))
    XCTAssertNil(linker.oldCopies(besides: kept[0]))
  }

  func testTheCleanUpCanStartFromAnOldCopy() throws {
    let past = try add(month: -1)
    let old = try [1, 2, 3].map { try add(month: $0) }
    XCTAssertNil(linker.oldCopies(from: old[0]), "No repeat yet: these can be linked")
    let kept = try repeating(months: 1...4)
    for opened in [past] + old { XCTAssertEqual(linker.oldCopies(from: opened)?.ids, old) }
    try linker.deleteOldCopies(try XCTUnwrap(linker.oldCopies(from: old[2])))
    XCTAssertEqual(Set(rows().compactMap(\.id)), Set(kept + [past]))
  }

  /// Another real one a day away: linking stays the offer, as two of one name can both be real.
  func testACopyOnAnotherDayIsStillLinked() throws {
    let old = try [1, 2, 3].map { try add(month: $0, day: 12) }
    _ = try repeating(months: 1...4)
    XCTAssertNil(linker.oldCopies(from: old[0]))
    XCTAssertEqual(linker.plan(from: old[0])?.overlap, .otherDay)
  }

  func testCopiesOnAnotherDayOrOfARealRepeatStay() throws {
    let kept = try repeating("Salary", months: 1...3, day: 15)
    try add("Salary", month: 1, day: 27)
    _ = try repeating("Salary", months: 1...3, day: 14)
    XCTAssertNil(linker.oldCopies(besides: kept[0]))
  }

  func testOneCopyAMonthGoesAndOtherAmountsAreCounted() throws {
    let kept = try repeating(months: 1...2)
    let near = try add(month: 1, amount: 7_000)
    let same = try add(month: 1)
    let changed = try add(month: 2, amount: 6_000)
    let plan = try XCTUnwrap(linker.oldCopies(besides: kept[0]))
    XCTAssertEqual(plan.ids, [same, changed])
    XCTAssertEqual(plan.otherAmounts, [.init(copyId: changed, rowId: kept[1])])
    XCTAssertEqual(plan.extraCopies, 1)
    try linker.deleteOldCopies(plan, keepOldAmounts: true)
    let left = Dictionary(uniqueKeysWithValues: rows().map { ($0.id ?? 0, $0.amount) })
    XCTAssertEqual(left, [kept[0]: 5_000, kept[1]: 6_000, near: 7_000], "The month takes the old amount")
    XCTAssertEqual(rows().first { $0.id == kept[1] }?.parentTransactionId, kept[0])
  }

  /// The old months were linked first ("Only link"): a stopped series, some of it in the past.
  func testAStoppedOldSeriesLosesOnlyItsCopiesAndStaysLinked() throws {
    let head = try add(month: 1)
    let rest = try [2, 3].map { try add(month: $0) } + [try add(month: 8), try add(month: 9)]
    try linker.link(try XCTUnwrap(linker.plan(from: head)), repeats: false)
    let kept = try repeating(months: 1...3)
    let plan = try XCTUnwrap(linker.oldCopies(besides: kept[0]))
    XCTAssertEqual(plan.ids, [head] + rest.prefix(2))
    try linker.deleteOldCopies(plan)
    let left = rows().filter { rest.suffix(2).contains($0.id ?? 0) }
    XCTAssertEqual(left.count, 2)
    XCTAssertTrue(left.allSatisfy { $0.parentTransactionId == rest[2] })
  }

  func testAChangedPlanDeletesNothing() throws {
    let kept = try repeating(months: 1...3)
    _ = try [1, 2].map { try add(month: $0) }
    let plan = try XCTUnwrap(linker.oldCopies(besides: kept[0]))
    try add(month: 3)
    let before = faces()
    XCTAssertThrowsError(try linker.deleteOldCopies(plan))
    XCTAssertEqual(faces(), before)
  }

  /// A salary paid twice a month: the 15th lost its first row, the 27th still repeats.
  func testASecondSeriesOnAnotherDayMayRepeatAndKeepsItsOwnMonths() throws {
    let live = try add("Salary", month: 1, day: 27, recurring: true)
    try repo.updateParentTransactionId(transactionId: live, parentId: live)
    let liveRows = try [2, 3].map { try add("Salary", month: $0, day: 27, parent: live) } + [live]
    let lost = try [1, 2, 3].map { try add("Salary", month: $0, day: 15 - $0 % 2, parent: 90_100) }
    let old = try add("Salary", month: 2, day: 26)

    let plan = try XCTUnwrap(linker.plan(from: lost[0]))
    XCTAssertEqual(plan.memberIds, Array(lost.dropFirst()))
    XCTAssertEqual(plan.overlap, .otherDay)
    XCTAssertNil(linker.plan(from: old), "It must not borrow the months of the 15th")
    try linker.link(plan, repeats: true)
    XCTAssertTrue(rows().filter { liveRows.contains($0.id!) }.allSatisfy { $0.parentTransactionId == live })
  }

  func testAChangedLedgerRefusesAnOldPlan() throws {
    let head = try add(month: 1)
    try add(month: 2)
    let plan = try XCTUnwrap(linker.plan(from: head))
    try add(month: 3)
    XCTAssertThrowsError(try linker.link(plan, repeats: false))
    XCTAssertTrue(rows().allSatisfy { $0.parentTransactionId == nil })
  }

  // MARK: - A stopped series stays whole and stopped

  func testDeletingOnlyTheHeadOfAStoppedSeriesKeepsItLinkedAndStopped() throws {
    let head = try add(month: 1)
    let others = try [2, 3].map { try add(month: $0) }
    try linker.link(try XCTUnwrap(linker.plan(from: head)), repeats: false)
    try repo.deleteTransactionWithOption(id: head, option: .currentSelection)
    let after = rows()
    XCTAssertEqual(Set(after.compactMap(\.id)), Set(others))
    XCTAssertTrue(after.allSatisfy { $0.parentTransactionId == others[0] && $0.isRecurring != true })
  }

  func testEditingAStoppedSeriesReachesEveryMonthAndDoesNotStartIt() throws {
    let head = try add(month: 1)
    try add(month: 2)
    try add(month: 3)
    try linker.link(try XCTUnwrap(linker.plan(from: head)), repeats: false)
    let row = try XCTUnwrap(rows().first { $0.id == head })
    try RecurringTransactionManager(transactionRepo: repo, db: db).editRecurringTransactionsFromDate(
      parentTransactionId: head, selectedTransactionDate: row.date, editOption: .futureOnly,
      newData: TransactionModel(
        title: "Phone", category: "utilities", amount: 7_700, type: "expense",
        dateTimestamp: row.dateTimestamp, budgetMonthDate: row.budgetMonthDate))
    XCTAssertEqual(rows().map(\.amount), [7_700, 7_700, 7_700])
    XCTAssertFalse(rows().contains { $0.isRecurring == true })
  }

  // MARK: - The sync repair (the cause)

  func testTheRepairKeepsMonthsWithADeadParentTogether() throws {
    let ids = try [1, 2, 3].map { try add(month: $0, parent: 90_000 + $0) }
    let lone = try add("Gym", month: 1, parent: 90_009)
    // As old rows are: only the local number says they had a parent.
    db.runStatement("UPDATE Transactions SET parent_transaction_uuid = NULL;", [])
    let before = faces()

    db.repairDanglingSeriesLinks(userId: user)

    XCTAssertEqual(faces(), before)
    let after = rows()
    XCTAssertTrue(after.filter { ids.contains($0.id!) }.allSatisfy { $0.parentTransactionId == ids[0] && $0.isRecurring != true })
    XCTAssertNil(after.first { $0.id == lone }?.parentTransactionId)
    XCTAssertEqual(parentUuid(ids[2]), uuid(ids[0]))
    let again = db.repairDanglingSeriesLinks(userId: user)
    XCTAssertEqual(again.heads + again.adopted + again.detached, 0, "A second run finds nothing")
  }
}
