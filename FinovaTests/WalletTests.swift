//
//  WalletTests.swift
//  FinovaTests
//
//  The USD wallet (docs/usd-wallet-plan.md §8): the additive migration, the one wallet balance,
//  transfers as two atomic legs, transfer legs never counted as spending, one budget per currency,
//  and "budget follows income" per currency with Q4 = (b) (net money moved, minus carried).
//

import XCTest

@testable import Finova

final class WalletTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var txRepo: TransactionRepository!
  private var defaults: UserDefaults!
  private var suiteName: String!

  private var current: Int { Date().monthAnchor }
  private func month(_ offset: Int) -> Int { BudgetsViewModel.monthAnchor(current, plusMonths: offset) }
  private func day(_ offset: Int, _ d: Int = 10) -> Date {
    Date.fromMonthAnchor(month(offset)).addingTimeInterval(TimeInterval((d - 1) * 86_400 + 3_600))
  }

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "wallet_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("FinovaWallet-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    txRepo = TransactionRepository(db: db)
    suiteName = "wallet-\(UUID().uuidString)"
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

  private func mainBalance(_ database: DBHelper) -> Int {
    database.fetchSingleInt("""
      SELECT COALESCE(SUM(CASE type WHEN 'income' THEN amount ELSE -amount END), 0) FROM Transactions
       WHERE (is_deleted IS NULL OR is_deleted = 0);
      """) ?? -1
  }

  private func addMain(_ amount: Int, type: String, on date: Date, category: TransactionCategory = .salary) throws {
    try txRepo.insertTransaction(TransactionModel(
      title: UUID().uuidString, category: category.key, amount: amount, type: type,
      dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    TransactionRepository.invalidateCache()
  }

  // MARK: - Migration (golden DB)

  /// An existing database without any wallet schema opens, gets the new tables and column, and
  /// keeps every row and the main balance exactly as before.
  func testMigrationIsAdditiveAndKeepsTheMainBalance() throws {
    try addMain(1_000_000, type: "income", on: day(0, 5))
    try addMain(250_075, type: "expense", on: day(0, 8), category: .market)
    try addMain(9_900, type: "expense", on: day(1, 2), category: .subscriptions)
    let rowsBefore = db.fetchSingleInt("SELECT COUNT(*) FROM Transactions;")
    let balanceBefore = mainBalance(db)

    // Turn this file back into a pre-wallet database.
    for sql in [
      "DROP INDEX IF EXISTS idx_tx_wallet_transfer;",
      "ALTER TABLE Transactions DROP COLUMN wallet_transfer_uuid;",
      "DROP TABLE Wallets;", "DROP TABLE WalletEntries;",
      "DROP TABLE CurrencyBudgets;", "DROP TABLE CurrencyBudgetAllocations;",
    ] { XCTAssertTrue(db.runStatement(sql, []), sql) }
    XCTAssertEqual(db.fetchSingleInt(
      "SELECT COUNT(*) FROM pragma_table_info('Transactions') WHERE name = 'wallet_transfer_uuid';"), 0)

    // Open it again: the migration runs.
    let reopened = DBHelper(path: dbPath)
    for table in ["Wallets", "WalletEntries", "CurrencyBudgets", "CurrencyBudgetAllocations"] {
      XCTAssertEqual(reopened.fetchSingleInt(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?;", textBinding: table), 1, table)
      XCTAssertEqual(reopened.fetchSingleInt("SELECT COUNT(*) FROM \(table);"), 0, "\(table) starts empty")
    }
    XCTAssertEqual(reopened.fetchSingleInt("SELECT COUNT(*) FROM Transactions;"), rowsBefore)
    XCTAssertEqual(reopened.fetchSingleInt(
      "SELECT COUNT(*) FROM Transactions WHERE wallet_transfer_uuid IS NOT NULL;"), 0)
    XCTAssertEqual(mainBalance(reopened), balanceBefore)

    // And again: idempotent.
    let third = DBHelper(path: dbPath)
    XCTAssertEqual(mainBalance(third), balanceBefore)
    XCTAssertTrue(WalletService(db: third, mainCurrency: { "BRL" }, defaults: defaults).wallets().isEmpty)
  }

  // MARK: - Wallets and the one balance

  func testAWalletInTheMainCurrencyIsRefused() {
    XCTAssertThrowsError(try wallets.createWallet(name: "Reais", currency: "brl", openingBalanceMinor: 0)) {
      XCTAssertEqual($0 as? WalletError, .sameCurrencyAsMain)
    }
  }

  func testBalanceCountsOpeningEachKindAndSkipsDeletedAndLaterEntries() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 10_000)
    try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: 100_000, date: day(0, 5),
                         title: "Salary", category: TransactionCategory.salary.key)
    let lunch = try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 1_500, date: day(0, 6),
                                     title: "Lunch", category: TransactionCategory.meals.key)
    try wallets.addEntry(walletUuid: w.uuid, kind: .adjustment, amountMinor: -250, date: day(0, 7),
                         title: nil, category: nil)
    try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 4_240, date: day(1, 3),
                         title: "AWS", category: TransactionCategory.subscriptions.key)

    XCTAssertEqual(wallets.balance(walletUuid: w.uuid, asOf: day(0, 20)), 10_000 + 100_000 - 1_500 - 250)
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 10_000 + 100_000 - 1_500 - 250 - 4_240)

    try wallets.deleteEntry(uuid: lunch.uuid)
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 10_000 + 100_000 - 250 - 4_240)
  }

  func testBalancesByCurrencySumWalletsOfOneCurrency() throws {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 100_000)
    _ = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 24_000)
    _ = try wallets.createWallet(name: "Euro", currency: "EUR", openingBalanceMinor: 5_000)
    let rows = wallets.balancesByCurrency()
    XCTAssertEqual(rows.map(\.currency), ["USD", "EUR"])
    XCTAssertEqual(rows.first?.totalMinor, 124_000)
    XCTAssertEqual(rows.first?.wallets.count, 2)
    try wallets.setArchived(uuid: a.uuid, true)
    XCTAssertEqual(wallets.balancesByCurrency().first?.totalMinor, 24_000)
  }

  // MARK: - Transfers

  func testTransferWritesBothLegsWithTheImpliedRate() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    try addMain(1_000_000, type: "income", on: day(0, 1))
    let before = mainBalance(db)

    let id = try wallets.transfer(from: .main, to: .wallet(w.uuid), sentMinor: 560_000, receivedMinor: 100_000, date: day(0, 6))

    XCTAssertEqual(mainBalance(db), before - 560_000, "the reais really left the main balance")
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 100_000)
    let entry = try XCTUnwrap(wallets.entries(walletUuid: w.uuid).first)
    XCTAssertEqual(entry.kind, .transferIn)
    XCTAssertEqual(entry.transferUuid, id)
    XCTAssertEqual(entry.rateMicros, 5_600_000, "R$ 5.600,00 for US$ 1.000,00 = 5,6000")
    XCTAssertEqual(entry.counterAmountMinor, 560_000)
    XCTAssertEqual(db.walletTransferLegIds().count, 1)

    // Back: US$ 500 → R$ 2.800.
    try wallets.transfer(from: .wallet(w.uuid), to: .main, sentMinor: 50_000, receivedMinor: 280_000, date: day(0, 9))
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 50_000)
    XCTAssertEqual(mainBalance(db), before - 560_000 + 280_000)
  }

  func testDeletingEitherLegDeletesTheWholeTransfer() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let before = mainBalance(db)
    try wallets.transfer(from: .main, to: .wallet(w.uuid), sentMinor: 560_000, receivedMinor: 100_000, date: day(0, 6))
    let entry = try XCTUnwrap(wallets.entries(walletUuid: w.uuid).first)

    try wallets.deleteEntry(uuid: entry.uuid)

    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 0)
    XCTAssertEqual(mainBalance(db), before)
    XCTAssertTrue(db.walletTransferLegIds().isEmpty)
  }

  func testAFailedTransferWritesNeitherLeg() throws {
    let before = mainBalance(db)
    XCTAssertThrowsError(try wallets.transfer(
      from: .main, to: .wallet("no-such-wallet"), sentMinor: 1, receivedMinor: 1, date: day(0)))
    XCTAssertThrowsError(try wallets.transfer(
      from: .main, to: .main, sentMinor: 1, receivedMinor: 1, date: day(0)))
    XCTAssertEqual(mainBalance(db), before)
    XCTAssertEqual(db.fetchSingleInt("SELECT COUNT(*) FROM WalletEntries;"), 0)
  }

  /// A transfer leg is never spending: it is in the ids every "used" reader removes.
  func testTransferLegsAreNotSpending() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    try addMain(30_000, type: "expense", on: day(0, 3), category: .market)
    try wallets.transfer(from: .main, to: .wallet(w.uuid), sentMinor: 560_000, receivedMinor: 100_000, date: day(0, 6))
    TransactionRepository.invalidateCache()

    let used = txRepo.fetchAllTransactions()
      .excludingStatementPayments(txRepo.statementPaymentDebitIds())
      .filter { $0.type == .expense && $0.budgetMonthDate == month(0) }
      .reduce(0) { $0 + $1.amount }
    XCTAssertEqual(used, 30_000)
  }

  // MARK: - One budget per currency

  func testWalletExpensesFeedOnlyTheirCurrencyBudget() throws {
    let a = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 100_000)
    let b = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 100_000)
    try wallets.setBudget(currency: "USD", month: month(0), amount: 40_000)
    try wallets.setAllocation(currency: "USD", month: month(0), categoryKey: TransactionCategory.travel.key, amount: 25_000)
    try wallets.addEntry(walletUuid: a.uuid, kind: .expense, amountMinor: 5_000, date: day(0, 4),
                         title: "Hotel", category: TransactionCategory.travel.key)
    try wallets.addEntry(walletUuid: b.uuid, kind: .expense, amountMinor: 20_500, date: day(0, 5),
                         title: "Hotel 2", category: TransactionCategory.travel.key)

    XCTAssertEqual(wallets.usedTotal(currency: "USD", month: month(0)), 25_500, "two USD wallets share one budget")
    XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month(0)), 40_000)
    XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month(2)), 40_000, "a set amount carries on")
    let travel = wallets.categoryLines(currency: "USD", month: month(1)).first
    XCTAssertEqual(travel?.allocated, 25_000, "a recurring allocation applies to later months")
    XCTAssertEqual(travel?.used, 0)
    // The main budget sees nothing.
    XCTAssertTrue(txRepo.fetchAllTransactions().isEmpty)
  }

  // MARK: - Follows income per currency, Q4 = (b)

  func testNetAvailableCarriesANegativeMonth() {
    // Jan 10.000 in; Feb 5.600 out; Mar 10.000 in.
    let out = WalletService.netAvailable(
      inflow: [1: 1_000_000, 3: 1_000_000], outflow: [2: 560_000])
    XCTAssertEqual(out[1], 1_000_000)
    XCTAssertEqual(out[2], 0, "shown as 0, never negative")
    XCTAssertEqual(out[3], 440_000, "the minus is taken back the next month")
    XCTAssertEqual(WalletService.netAvailable(inflow: [1: 5], outflow: [:]), [1: 5], "no wallets: no change")
  }

  func testUSDFollowsIncomeIsNetOfTransfersOut() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: 100_000, date: day(0, 5),
                         title: "Salary", category: TransactionCategory.salary.key)
    try wallets.transfer(from: .wallet(w.uuid), to: .main, sentMinor: 50_000, receivedMinor: 280_000, date: day(0, 6))
    wallets.setFollowSettings(.init(isEnabled: true, percent: 80, startMonth: month(0)), currency: "USD")

    XCTAssertEqual(wallets.availableByMonth(currency: "USD")[month(0)], 50_000)
    XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month(0)), 40_000, "80% of US$ 500")
  }

  /// The main budget follows its own income + reais received from wallets − reais sent to them.
  func testMainFollowsIncomeCountsReaisMovedBetweenWallets() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    try addMain(1_000_000, type: "income", on: day(0, 1))
    try wallets.transfer(from: .main, to: .wallet(w.uuid), sentMinor: 560_000, receivedMinor: 100_000, date: day(0, 6))
    try wallets.transfer(from: .wallet(w.uuid), to: .main, sentMinor: 10_000, receivedMinor: 56_500, date: day(0, 9))
    TransactionRepository.invalidateCache()

    let service = BudgetFollowsIncomeService(
      defaults: defaults, budgetRepo: BudgetRepository(db: db), transactionRepo: txRepo, db: db,
      userKey: { "test" })
    var settings = BudgetFollowsIncomeService.Settings()
    settings.isEnabled = true
    settings.percent = 100
    settings.startMonth = month(0)
    let targets = BudgetFollowsIncomeService.targets(
      income: service.countedIncome(), settings: settings, existing: [:], currentMonth: month(0),
      outflowsByMonth: service.walletTransfersOutByMonth())

    XCTAssertEqual(targets[month(0)], 1_000_000 - 560_000 + 56_500)
  }
}
