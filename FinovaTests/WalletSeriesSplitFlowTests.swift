//
//  WalletSeriesSplitFlowTests.swift
//  FinovaTests
//
//  The real flow for a recurring income split into two wallets: the series is made by the add form's
//  view model (so it has every generated month), edited for "all" by the recurring manager, then
//  split with `applySplitToSeries` and re-synced, as the edit form does after a series save.
//

import XCTest

@testable import Finova

final class WalletSeriesSplitFlowTests: XCTestCase {
  private var transactionRepo: TransactionRepository!
  private var addViewModel: AddTransactionModalViewModel!
  private var recurringManager: RecurringTransactionManager!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "series_split_\(UUID().uuidString)"
    transactionRepo = TransactionRepository()
    addViewModel = AddTransactionModalViewModel(transactionRepo: transactionRepo)
    recurringManager = RecurringTransactionManager(transactionRepo: transactionRepo)
    transactionRepo.clearAllTransactionsForTesting()
    suiteName = "series-split-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(db: DBHelper.shared, mainCurrency: { "BRL" }, defaults: defaults)
  }

  override func tearDown() {
    _ = DBHelper.shared.runStatement("DELETE FROM WalletEntries;", [])
    _ = DBHelper.shared.runStatement("DELETE FROM Wallets;", [])
    transactionRepo.clearAllTransactionsForTesting()
    defaults.removePersistentDomain(forName: suiteName)
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  private func incomeRows(_ title: String) -> [Transaction] {
    TransactionRepository.invalidateCache()
    return transactionRepo.fetchAllTransactions().filter { $0.title == title && $0.type == .income }
  }

  /// A US$ 5.000 recurring salary, split US$ 1.000 + US$ 500 into two USD wallets for every month.
  func testRecurringIncomeSplitIntoTwoWalletsForAllMonths() throws {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let b = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 0)
    let start = Calendar.current.date(byAdding: .month, value: -1, to: Date())!
    let foreign = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1)
    let result = addViewModel.addTransaction(
      title: "Salary", amount: 2_800_000, dateString: DateFormatter.fullDateFormatter.string(from: start),
      categoryKey: TransactionCategory.salary.key, typeRaw: "income", isRecurring: true, foreign: foreign)
    guard case .success = result else { return XCTFail("series not created: \(result)") }
    let months = incomeRows("Salary").filter { $0.foreign != nil }
    XCTAssertGreaterThan(months.count, 3)
    let edited = try XCTUnwrap(months.sorted { $0.dateTimestamp < $1.dateTimestamp }.dropFirst().first)
    let editedId = try XCTUnwrap(edited.id)

    let parts = [
      IncomeSplitPart(walletUuid: a.uuid, sourceMinor: 100_000),
      IncomeSplitPart(walletUuid: b.uuid, sourceMinor: 50_000),
    ]
    // Every change notice makes the dashboard and the budget services re-read the whole ledger on
    // the main thread. One notice per written row froze the app until it was killed mid-series.
    var ledgerNotices = 0
    var walletNotices = 0
    let o1 = NotificationCenter.default.addObserver(forName: .transactionDataChanged, object: nil, queue: nil) { _ in
      ledgerNotices += 1
    }
    let o2 = NotificationCenter.default.addObserver(forName: .walletDataChanged, object: nil, queue: nil) { _ in
      walletNotices += 1
    }
    defer { NotificationCenter.default.removeObserver(o1); NotificationCenter.default.removeObserver(o2) }

    try wallets.applySplitToSeries(editedIncomeId: editedId, parts: parts, futureOnly: false)
    XCTAssertEqual(ledgerNotices, 1, "one ledger notice for the whole series")
    XCTAssertEqual(walletNotices, 1, "one wallet notice for the whole series")

    ledgerNotices = 0
    walletNotices = 0
    wallets.resyncSplits(incomeIds: Array(wallets.splitIncomeIds()))
    XCTAssertEqual(ledgerNotices + walletNotices, 0, "a resync that changes nothing says nothing")

    // Saving again with a different amount rewrites every month: still one batch of notices.
    let bigger = [
      IncomeSplitPart(walletUuid: a.uuid, sourceMinor: 120_000),
      IncomeSplitPart(walletUuid: b.uuid, sourceMinor: 50_000),
    ]
    ledgerNotices = 0
    try wallets.applySplitToSeries(
      editedIncomeId: editedId, parts: wallets.splitParts(incomeId: editedId).enumerated().map { i, p in
        var q = p; q.sourceMinor = bigger[i].sourceMinor; return q
      }, futureOnly: false)
    XCTAssertLessThanOrEqual(ledgerNotices, 2, "the rewrite and its one batch delete")

    let split = wallets.splitIncomeIds()
    XCTAssertTrue(split.contains(editedId))
    for id in split {
      XCTAssertEqual(wallets.splitEntries(incomeId: id).count, 2, "two parts in month \(id)")
      XCTAssertTrue(wallets.splitEntries(incomeId: id).allSatisfy { $0.title == "Salary" }, "linked with the title")
    }
    let unlinked = DBHelper.shared.fetchSingleInt(
      "SELECT COUNT(*) FROM WalletEntries WHERE is_deleted = 0 AND split_of_tx_id IS NULL;")
    XCTAssertEqual(unlinked, 0, "no part is left without its income")
    XCTAssertEqual(wallets.balance(walletUuid: a.uuid), 120_000 * split.count)
    XCTAssertEqual(wallets.balance(walletUuid: b.uuid), 50_000 * split.count)
  }

  /// Deleting months of a split series takes their parts with them: "this and future" only the
  /// parts of those months, "all" every part. A part left behind kept draining the main balance.
  func testDeletingSplitMonthsDeletesTheirParts() throws {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let start = Calendar.current.date(byAdding: .month, value: -1, to: Date())!
    let foreign = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1)
    let result = addViewModel.addTransaction(
      title: "Salary", amount: 2_800_000, dateString: DateFormatter.fullDateFormatter.string(from: start),
      categoryKey: TransactionCategory.salary.key, typeRaw: "income", isRecurring: true, foreign: foreign)
    guard case .success = result else { return XCTFail("series not created: \(result)") }
    let months = incomeRows("Salary").filter { $0.foreign != nil }.sorted { $0.dateTimestamp < $1.dateTimestamp }
    let first = try XCTUnwrap(months.first?.id)
    try wallets.applySplitToSeries(
      editedIncomeId: first, parts: [IncomeSplitPart(walletUuid: a.uuid, sourceMinor: 100_000)], futureOnly: false)
    let splitBefore = wallets.splitIncomeIds()
    XCTAssertGreaterThan(splitBefore.count, 3)

    // "This and future" from the third month.
    let third = try XCTUnwrap(months.dropFirst(2).first?.id)
    try transactionRepo.deleteTransactionWithOption(id: third, option: .futureOnly)
    let remaining = Set(incomeRows("Salary").compactMap(\.id))
    let splitAfter = wallets.splitIncomeIds()
    XCTAssertEqual(splitAfter, splitBefore.intersection(remaining), "only the deleted months lost their parts")
    XCTAssertFalse(splitAfter.isEmpty, "earlier months keep their parts")
    XCTAssertEqual(wallets.balance(walletUuid: a.uuid), 100_000 * splitAfter.count)
    XCTAssertEqual(orphanLegs(), 0)

    // "All".
    try transactionRepo.deleteTransactionWithOption(id: first, option: .all)
    XCTAssertTrue(wallets.splitIncomeIds().isEmpty)
    XCTAssertEqual(wallets.balance(walletUuid: a.uuid), 0)
    XCTAssertEqual(DBHelper.shared.fetchSingleInt("""
      SELECT COUNT(*) FROM Transactions WHERE wallet_transfer_uuid IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
      """), 0, "no leg is left in the main balance")
  }

  private func orphanLegs() -> Int {
    DBHelper.shared.fetchSingleInt("""
      SELECT COUNT(*) FROM WalletEntries e JOIN Transactions i ON i.id = e.split_of_tx_id
       WHERE e.is_deleted = 0 AND i.is_deleted = 1;
      """) ?? -1
  }

  /// A repeat on two days: "future" reaches both days, "only this day" reaches one.
  func testASplitOnARepeatWithTwoDays() throws {
    let wallet = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 0)
    let start = RepeatCalendar.date(RepeatCalendar.number(Date()) / 100 * 100 + 15)!
    let series = RepeatSeries(repo: transactionRepo, db: .shared, manager: recurringManager)
    try series.create(
      TransactionModel(
        title: "Two days", category: "salary", amount: 2_800_000, type: "income",
        dateTimestamp: Int(start.timeIntervalSince1970), budgetMonthDate: start.monthAnchor, isRecurring: true,
        unadjustedDateTimestamp: Int(start.timeIntervalSince1970), seriesPeriod: start.monthAnchor,
        foreign: ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1)),
      pattern: RepeatPattern(days: [.day(15), .day(28)]))
    let rows = incomeRows("Two days").sorted { $0.dateTimestamp < $1.dateTimestamp }
    let edited = try XCTUnwrap(rows.dropFirst(2).first)
    let part = [IncomeSplitPart(walletUuid: wallet.uuid, sourceMinor: 100_000)]

    try wallets.applySplitToSeries(editedIncomeId: edited.id!, parts: part, futureOnly: true, onlyThisDay: true)
    let sameDay = rows.dropFirst(2).filter { RepeatCalendar.parts(of: $0.unadjustedDate).day == 15 }
    XCTAssertEqual(wallets.splitIncomeIds(), Set(sameDay.compactMap(\.id)))

    try wallets.applySplitToSeries(editedIncomeId: edited.id!, parts: part, futureOnly: true)
    XCTAssertEqual(wallets.splitIncomeIds(), Set(rows.dropFirst(2).compactMap(\.id)))
  }

  func testTheAddFormMakesARuledRepeatOnlyWhenItIsNotPlainMonthly() throws {
    let twoDays = RepeatPattern(days: [.day(15), .lastWorkday])
    let date = RepeatCalendar.date(20270115)!
    func add(_ title: String, _ pattern: RepeatPattern?) {
      let done = expectation(description: title)
      addViewModel.addRecurringTransactionAsync(
        title: title, amount: 1_000, dateString: DateFormatter.fullDateFormatter.string(from: date),
        categoryKey: "salary", typeRaw: "income", pattern: pattern
      ) { result in
        if case .failure(let error) = result { XCTFail("\(error)") }
        done.fulfill()
      }
      wait(for: [done], timeout: 20)
    }
    add("Plain", RepeatPattern(days: [.day(15)]))
    add("Two", twoDays)
    XCTAssertTrue(incomeRows("Plain").allSatisfy { RepeatSeries.rule(of: $0.id!) == nil })
    XCTAssertFalse(incomeRows("Two").isEmpty)
    XCTAssertTrue(incomeRows("Two").allSatisfy { RepeatSeries.rule(of: $0.id!)?.pattern == twoDays })
  }
}
