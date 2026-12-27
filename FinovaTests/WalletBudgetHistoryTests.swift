//
//  WalletBudgetHistoryTests.swift
//  FinovaTests
//
//  The budget history of a wallet currency (docs/plans/all-wallets-budget-tab-2.0.md step 2): every
//  month equals the figures the wallet's budget card shows (`budgetAmount`, `usedTotal`,
//  `categoryLines`), follows-income months included; the forecast has the future-dated expense; and
//  a transfer is never spending.
//

import XCTest

@testable import Finova

final class WalletBudgetHistoryTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!
  private let scope = LedgerScope(groupId: nil, localUid: nil)

  private var current: Int { Date().monthAnchor }
  private func month(_ offset: Int) -> Int { BudgetsViewModel.monthAnchor(current, plusMonths: offset) }
  private func day(_ offset: Int, _ d: Int = 10) -> Date {
    Date.fromMonthAnchor(month(offset)).addingTimeInterval(TimeInterval((d - 1) * 86_400 + 3_600))
  }

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "walletHistory_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("FinovaWalletHistory-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    suiteName = "walletHistory-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
    }
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  /// Two USD wallets, a budget from two months ago, a travel allocation, expenses, a transfer out and
  /// a future-dated expense.
  @discardableResult
  private func fixture() throws -> (a: Wallet, b: Wallet) {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 200_000, date: day(-3, 1))
    let b = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 50_000, date: day(-3, 1))
    try wallets.setBudget(currency: "USD", month: month(-2), amount: 100_000)
    try wallets.createAllocation(currency: "USD", month: month(-2), categoryKey: TransactionCategory.travel.key, amount: 40_000, isRecurring: true)
    try wallets.addEntry(walletUuid: a.uuid, kind: .expense, amountMinor: 30_000, date: day(-1, 4),
                         title: "Hotel", category: TransactionCategory.travel.key)
    try wallets.addEntry(walletUuid: b.uuid, kind: .expense, amountMinor: 12_000, date: day(-1, 6),
                         title: "Dinner", category: TransactionCategory.meals.key)
    try wallets.addEntry(walletUuid: a.uuid, kind: .expense, amountMinor: 9_990, date: day(0, 2),
                         title: "Train", category: TransactionCategory.travel.key)
    // A transfer to the main account: never spending in the USD budget.
    try wallets.transfer(from: .wallet(a.uuid), to: .main, sentMinor: 50_000, receivedMinor: 270_000, date: day(0, 3))
    // A future-dated expense: shows in the forecast.
    try wallets.addEntry(walletUuid: b.uuid, kind: .expense, amountMinor: 7_500, date: day(2, 15),
                         title: "Flight", category: TransactionCategory.travel.key)
    return (a, b)
  }

  func testPastMonthsEqualTheWalletBudgetFigures() throws {
    try fixture()
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    let history = service.history(in: scope, includeWholeMonth: true, asOf: Date())

    XCTAssertEqual(history.monthAnchors.last, current)
    XCTAssertEqual(history.monthAnchors.count, BudgetHistory.minimumWindowMonths)
    for anchor in history.monthAnchors {
      let month = try XCTUnwrap(history.wholeMonth.month(anchor))
      XCTAssertEqual(month.planned, wallets.budgetAmount(currency: "USD", month: anchor) ?? 0, "plan of \(anchor)")
      XCTAssertEqual(month.spent, wallets.usedTotal(currency: "USD", month: anchor), "spent of \(anchor)")
    }
    XCTAssertEqual(history.wholeMonth.month(month(-1))?.spent, 42_000, "both USD wallets count")
    XCTAssertEqual(history.wholeMonth.month(month(0))?.spent, 9_990, "the transfer out is not spending")
    XCTAssertEqual(history.wholeMonth.month(month(-3))?.planned, 0, "before the first budget")

    let travel = try XCTUnwrap(history.series(for: .category(.travel)))
    XCTAssertEqual(travel.month(month(-1))?.planned, 40_000, "a recurring allocation carries on")
    XCTAssertEqual(travel.month(month(-1))?.spent, 30_000)
    XCTAssertEqual(history.outside?.month(month(-1))?.spent, 12_000, "meals had no allocation")
  }

  // MARK: - The card's projection

  func testAMonthAheadCarriesThePlansBeforeIt() throws {
    try fixture()  // travel: 40.000 a month, 9.990 spent this month, 7.500 dated in two months
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    let table = service.commitments(through: month(2))
    XCTAssertEqual(table[current]?.reservedPlan, 30_010)
    XCTAssertEqual(table[month(1)]?.reservedPlan, 70_010)
    XCTAssertEqual(table[month(2)]?.reservedPlan, 102_510)
    XCTAssertEqual(table[month(1)]?.planByMonth.map(\.month), [current, month(1)])
    XCTAssertEqual(table[current]?.outstandingCard, 0)
    XCTAssertNil(table[month(-1)], "a closed month keeps its own figures")

    // The history screen's months ahead read the same figures.
    let next = try XCTUnwrap(service.forecast(in: scope).months.first)
    let base = try XCTUnwrap(service.closingBalance(month: month(1)))
    XCTAssertEqual(next.projection?.projected, base - 70_010)
  }

  func testTheClosingBalanceIsEveryWalletOfTheCurrency() throws {
    let (a, b) = try fixture()
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    XCTAssertEqual(
      service.closingBalance(month: month(2)),
      wallets.balance(walletUuid: a.uuid) + wallets.balance(walletUuid: b.uuid))
    XCTAssertEqual(
      (service.closingBalance(month: month(1)) ?? 0) - (service.closingBalance(month: month(2)) ?? 0), 7_500,
      "a dated expense comes off in its own month")
    XCTAssertNil(WalletBudgetHistoryService(currency: "EUR", wallets: wallets).closingBalance(month: current))
  }

  func testClosedMonthsSayHowMuchOfThePlanWasUsed() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 500_000, date: day(-5, 1))
    let travel = TransactionCategory.travel.key
    try wallets.createAllocation(currency: "USD", month: month(-4), categoryKey: travel, amount: 10_000, isRecurring: true)
    for offset in -4...0 {
      try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: offset == 0 ? 99_000 : 8_000,
                           date: day(offset, 3), title: "Trip", category: travel)
    }
    let histories = WalletBudgetHistoryService(currency: "USD", wallets: wallets).spendHistories(before: current)
    XCTAssertEqual(histories[travel]?.verdict, .consistent(low: 0.8, high: 0.8, months: 4))
  }

  func testInvestmentsAreSplitFromWhatWasLeft() throws {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0, date: day(-3, 1))
    let investments = TransactionCategory.investments.key
    try wallets.addEntry(walletUuid: a.uuid, kind: .income, amountMinor: 100_000, date: day(-1, 3), title: "Pay",
                         category: TransactionCategory.salary.key)
    try wallets.addEntry(walletUuid: a.uuid, kind: .income, amountMinor: 20_000, date: day(-1, 4),
                         title: "Rescue", category: investments)
    try wallets.addEntry(walletUuid: a.uuid, kind: .expense, amountMinor: 50_000, date: day(-1, 5),
                         title: "ETF", category: investments)
    try wallets.setBudget(currency: "USD", month: month(-1), amount: 120_000)
    let history = WalletBudgetHistoryService(currency: "USD", wallets: wallets).history(in: scope)
    XCTAssertEqual(history.investments[month(-1)], .init(invested: 50_000, rescued: 20_000))
  }

  func testFollowsIncomeMonthUsesTheIncome() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0, date: day(-1, 1))
    try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: 100_000, date: day(-1, 5),
                         title: "Salary", category: TransactionCategory.salary.key)
    wallets.setFollowSettings(.init(isEnabled: true, percent: 80, startMonth: month(-1)), currency: "USD")

    let history = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
      .history(in: scope, includeWholeMonth: true, asOf: Date())
    XCTAssertEqual(history.wholeMonth.month(month(-1))?.planned, 80_000, "80% of US$ 1.000")
    XCTAssertEqual(history.wholeMonth.month(month(-1))?.planned, wallets.budgetAmount(currency: "USD", month: month(-1)))
  }

  func testForecastHasTheScheduledExpenseAndTheBalance() throws {
    let (a, b) = try fixture()
    let forecast = WalletBudgetHistoryService(currency: "USD", wallets: wallets).forecast(in: scope, asOf: Date())

    XCTAssertEqual(forecast.months.count, BudgetForecast.monthsAhead)
    XCTAssertEqual(forecast.months.first?.monthAnchor, month(1))
    let inTwo = try XCTUnwrap(forecast.month(month(2)))
    XCTAssertEqual(inTwo.budget, 100_000)
    let travel = try XCTUnwrap(inTwo.allocations.first { $0.category == .travel })
    XCTAssertEqual(travel.planned, 40_000)
    XCTAssertEqual(travel.scheduled, 7_500, "the future-dated flight")
    XCTAssertEqual(inTwo.statementsDue, 0, "wallets have no cards")

    let expected = wallets.balance(walletUuid: a.uuid, asOf: day(3, 1).addingTimeInterval(-86_400))
      + wallets.balance(walletUuid: b.uuid, asOf: day(3, 1).addingTimeInterval(-86_400))
    XCTAssertEqual(inTwo.projection?.base, expected, "every USD wallet at the month's end")
  }

  func testExpensesAreTheCurrencyExpenseEntriesOnly() throws {
    try fixture()
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    let rows = service.expenses(in: scope)
    XCTAssertEqual(rows.map(\.amount).sorted(), [7_500, 9_990, 12_000, 30_000], "no transfer leg")
    XCTAssertTrue(rows.allSatisfy { ($0.id ?? 0) < 0 }, "never a main transaction id")
    let hotel = try XCTUnwrap(rows.first { $0.title == "Hotel" })
    let uuid = try XCTUnwrap(service.entryUuid(for: hotel))
    XCTAssertEqual(wallets.entry(uuid: uuid)?.amountMinor, 30_000)
    XCTAssertEqual(hotel.category, .travel)
    XCTAssertEqual(hotel.budgetMonthDate, month(-1))
  }

  func testAnotherCurrencyIsNotMixedIn() throws {
    try fixture()
    let eur = try wallets.createWallet(name: "Revolut", currency: "EUR", openingBalanceMinor: 10_000)
    try wallets.addEntry(walletUuid: eur.uuid, kind: .expense, amountMinor: 1_000, date: day(0, 4),
                         title: "Café", category: TransactionCategory.meals.key)
    let history = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
      .history(in: scope, includeWholeMonth: true, asOf: Date())
    XCTAssertEqual(history.wholeMonth.month(month(0))?.spent, 9_990)
  }

  // MARK: - Step 3: the screen embedded, on a wallet currency

  func testViewModelLoadsTheWalletCurrency() throws {
    try fixture()
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    let viewModel = BudgetHistoryViewModel(
      ledgerScope: scope, service: service, defaults: defaults, currencyCode: "USD")
    viewModel.load()
    XCTAssertFalse(viewModel.isEmpty)
    XCTAssertEqual(viewModel.selectedMonth?.monthAnchor, current)
    XCTAssertEqual(viewModel.selectedMonth?.planned, 100_000)
    XCTAssertEqual(viewModel.selectedMonth?.spent, 9_990)
    XCTAssertFalse(viewModel.forecastMonths.isEmpty, "the flight is scheduled")
    XCTAssertEqual(viewModel.expenses.count, 4)
  }

  func testEmbeddedScreenHasNoHeaderAndOpensTheWalletEntry() throws {
    try fixture()
    let service = WalletBudgetHistoryService(currency: "USD", wallets: wallets)
    let viewModel = BudgetHistoryViewModel(
      ledgerScope: scope, service: service, defaults: defaults, currencyCode: "USD")
    var opened: String?
    let screen = BudgetHistoryViewController(
      viewModel: viewModel, subtitle: "", embedded: true,
      openTransaction: { transaction, _ in opened = service.entryUuid(for: transaction) })
    screen.loadViewIfNeeded()
    viewModel.load()

    XCTAssertTrue(screen.isEmbedded)
    XCTAssertEqual(screen.view.subviews.count, 1, "only the content, no header")
    let hotel = try XCTUnwrap(viewModel.expenses.first { $0.title == "Hotel" })
    viewModel.onOpenTransaction?(hotel)
    XCTAssertEqual(opened.flatMap { wallets.entry(uuid: $0) }?.title, "Hotel")
  }

  // MARK: - Step 4: which currencies "All" reads

  func testBudgetCurrenciesAreLiveWalletsPlusArchivedWithFigures() throws {
    _ = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 0)
    let eur = try wallets.createWallet(name: "Revolut", currency: "EUR", openingBalanceMinor: 0)
    try wallets.setBudget(currency: "EUR", month: month(-1), amount: 10_000)
    try wallets.setArchived(uuid: eur.uuid, true)
    let gbp = try wallets.createWallet(name: "Monzo", currency: "GBP", openingBalanceMinor: 0)
    try wallets.setArchived(uuid: gbp.uuid, true)

    XCTAssertEqual(wallets.budgetCurrencies(since: month(-12)), ["EUR", "USD"], "archived GBP has nothing")

    final class Empty: BudgetHistoryReading {
      func history(in scope: LedgerScope, includeWholeMonth: Bool, asOf reference: Date) -> BudgetHistory { .empty }
      func expenses(in scope: LedgerScope) -> [Transaction] { [] }
    }
    let loader = AllCurrenciesBudgetLoader(wallets: wallets, makeMainReader: { Empty() })
    XCTAssertEqual(loader.currencies(), ["BRL", "EUR", "USD"], "main first")
    XCTAssertTrue(loader.reader(for: "USD") is WalletBudgetHistoryService)
    XCTAssertTrue(loader.reader(for: "BRL") is Empty)
  }
}
