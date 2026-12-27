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

  /// A database from the first wallet build (no cost columns) keeps its wallets, entries and
  /// balances; the new cost columns start at 0 / empty. Opening twice changes nothing.
  func testCostColumnsMigrateAWalletDatabaseWithoutLosingData() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 20_000)
    try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 2_500, date: day(0), title: "Hotel",
                         category: nil)
    try addMain(1_000_000, type: "income", on: day(0, 2))
    try wallets.transfer(from: .main, to: .wallet(w.uuid), sentMinor: 560_000, receivedMinor: 100_000, date: day(0))
    let mainBefore = mainBalance(db)
    let walletBefore = wallets.balance(walletUuid: w.uuid)

    dropSyncClockTriggers()
    for column in ["cost_spread_micros", "cost_fee_bps", "cost_iof_bps", "cost_fixed_fee_minor",
                   "cost_fixed_fee_currency"] {
      XCTAssertTrue(db.runStatement("ALTER TABLE Wallets DROP COLUMN \(column);", []), column)
    }
    for column in ["market_rate_micros", "cost_spread_micros", "cost_fee_bps", "cost_iof_bps",
                   "cost_fixed_fee_minor", "cost_fixed_fee_currency", "fee_main_minor", "iof_main_minor"] {
      XCTAssertTrue(db.runStatement("ALTER TABLE WalletEntries DROP COLUMN \(column);", []), column)
    }

    for _ in 0..<2 {
      let reopened = DBHelper(path: dbPath)
      let service = WalletService(db: reopened, mainCurrency: { "BRL" }, defaults: defaults)
      XCTAssertEqual(service.wallets().count, 1)
      XCTAssertEqual(service.balance(walletUuid: w.uuid), walletBefore)
      XCTAssertEqual(service.entries(walletUuid: w.uuid).count, 2)
      XCTAssertEqual(mainBalance(reopened), mainBefore)
      let costs = try XCTUnwrap(service.wallet(uuid: w.uuid)?.costs)
      XCTAssertEqual(costs.spreadMicros, 0)
      XCTAssertEqual(costs.feeBps, 0)
      XCTAssertNil(costs.iofBps)
      XCTAssertEqual(costs.fixedFeeMinor, 0)
    }
  }

  /// A database from before wallet series (no series, rule or card columns) keeps every wallet,
  /// entry and balance; the new fields read as nil, so every old entry stays a one-off on its exact
  /// date, paid from the wallet. Opening twice changes nothing.
  func testSeriesColumnsMigrateWithoutChangingOldEntries() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 20_000)
    try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 2_500, date: day(0), title: "Hotel",
                         category: nil)
    try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: 90_000, date: day(0, 5), title: "Fee",
                         category: nil)
    let walletBefore = wallets.balance(walletUuid: w.uuid)
    let entriesBefore = wallets.entries(walletUuid: w.uuid)

    sqlite3ExecDropping(["series_uuid", "series_kind", "series_period", "installment_number", "total_installments",
                         "original_amount_minor", "business_day_rule", "unadjusted_date", "credit_card_uuid",
                         "statement_uuid"])

    for _ in 0..<2 {
      let reopened = DBHelper(path: dbPath)
      let service = WalletService(db: reopened, mainCurrency: { "BRL" }, defaults: defaults)
      XCTAssertEqual(service.balance(walletUuid: w.uuid), walletBefore)
      let after = service.entries(walletUuid: w.uuid)
      XCTAssertEqual(after, entriesBefore)
      for e in after {
        XCTAssertNil(e.series)
        XCTAssertNil(e.businessDayRule)
        XCTAssertNil(e.unadjustedDate)
        XCTAssertNil(e.creditCardUuid)
        XCTAssertNil(e.statementUuid)
      }
    }
  }

  /// The new columns read back into the entry; a row missing its series kind reads as a one-off.
  func testSeriesFieldsReadBack() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let e = try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 3_000, date: day(0),
                                 title: "Gym", category: nil)
    XCTAssertTrue(db.runStatement("""
      UPDATE WalletEntries SET series_uuid = 'S1', series_kind = 'installments', series_period = ?,
             installment_number = 2, total_installments = 10, original_amount_minor = 30000,
             business_day_rule = 'nextBusinessDay', unadjusted_date = 123, credit_card_uuid = 'C1',
             statement_uuid = 'ST1' WHERE uuid = ?;
      """, [month(0), e.uuid]))
    let read = try XCTUnwrap(wallets.entry(uuid: e.uuid))
    XCTAssertEqual(read.series, WalletSeriesInfo(
      uuid: "S1", kind: .installments, period: month(0), installmentNumber: 2, totalInstallments: 10,
      originalAmountMinor: 30_000))
    XCTAssertEqual(read.businessDayRule, .nextBusinessDay)
    XCTAssertEqual(read.unadjustedDate, 123)
    XCTAssertEqual(read.creditCardUuid, "C1")
    XCTAssertEqual(read.statementUuid, "ST1")

    XCTAssertTrue(db.runStatement("UPDATE WalletEntries SET series_kind = NULL WHERE uuid = ?;", [e.uuid]))
    XCTAssertNil(wallets.entry(uuid: e.uuid)?.series)
  }

  /// A database from before sync step 3a has no clock triggers, and SQLite refuses to drop a column
  /// a trigger uses. Opening the file again rebuilds the triggers.
  private func dropSyncClockTriggers() {
    for table in SyncFieldClocks.tables {
      for name in SyncFieldClocks.triggerNames(for: table) {
        XCTAssertTrue(db.runStatement("DROP TRIGGER IF EXISTS \(name);", []), name)
      }
    }
  }

  private func sqlite3ExecDropping(_ columns: [String]) {
    dropSyncClockTriggers()
    for column in columns {
      XCTAssertTrue(db.runStatement("DROP INDEX IF EXISTS idx_wallet_entries_series;", []))
      XCTAssertTrue(db.runStatement("DROP INDEX IF EXISTS idx_wallet_entries_statement;", []))
      XCTAssertTrue(db.runStatement("ALTER TABLE WalletEntries DROP COLUMN \(column);", []), column)
    }
  }

  /// R$ 5.600,00 at market 5,6000 with spread R$ 0,05, fee 1%, IOF 1,1% and a US$ 2,00 fixed fee:
  /// fee R$ 56,00, IOF R$ 61,60, R$ 5.482,40 converts at 5,6500 = US$ 970,34, minus US$ 2,00.
  func testCostsQuoteBuyingDollars() {
    let q = WalletCostMath.quote(
      sentMinor: 560_000, mainToWallet: true, marketRateMicros: 5_600_000,
      costs: WalletCosts(spreadMicros: 50_000, feeBps: 100, iofBps: 110, fixedFeeMinor: 200, fixedFeeCurrency: "USD"),
      walletCurrency: "USD", mainCurrency: "BRL")
    XCTAssertEqual(q.providerRateMicros, 5_650_000)
    XCTAssertEqual(q.feeMainMinor, 5_600)
    XCTAssertEqual(q.iofMainMinor, 6_160)
    XCTAssertEqual(q.netReceivedMinor, 97_034 - 200)
  }

  /// US$ 1.000,00 sold at 5,6000 − 0,05 = R$ 5.550,00; fee 0,5% (27,75) and a R$ 10,00 fixed fee.
  func testCostsQuoteSellingDollars() {
    let q = WalletCostMath.quote(
      sentMinor: 100_000, mainToWallet: false, marketRateMicros: 5_600_000,
      costs: WalletCosts(spreadMicros: 50_000, feeBps: 50, iofBps: nil, fixedFeeMinor: 1_000, fixedFeeCurrency: "BRL"),
      walletCurrency: "USD", mainCurrency: "BRL")
    XCTAssertEqual(q.feeMainMinor, 2_775)
    XCTAssertEqual(q.iofMainMinor, 0)
    XCTAssertEqual(q.netReceivedMinor, 555_000 - 2_775 - 1_000)
  }

  // MARK: - Display formatters

  func testRateShowsFourDecimalsInTheGivenLocale() {
    XCTAssertEqual(WalletText.rate(5_939_817, locale: Locale(identifier: "pt_BR")), "5,9398")
    XCTAssertEqual(WalletText.rate(5_600_000, locale: Locale(identifier: "pt_BR")), "5,6000")
    XCTAssertEqual(WalletText.rate(5_939_817, locale: Locale(identifier: "en_US")), "5.9398")
  }

  func testPerUnitNeverDropsPartOfACent() {
    let br = Locale(identifier: "pt_BR")
    func clean(_ s: String) -> String { s.replacingOccurrences(of: "\u{00A0}", with: " ") }
    XCTAssertEqual(clean(WalletText.perUnit(50_000, "BRL", locale: br)), "R$ 0,05")
    XCTAssertEqual(clean(WalletText.perUnit(55_000, "BRL", locale: br)), "R$ 0,055")
    XCTAssertEqual(clean(WalletText.perUnit(59_999, "BRL", locale: br)), "R$ 0,059999")
    // JPY has no decimals: a whole yen shows plain, a fraction keeps its digits.
    XCTAssertEqual(clean(WalletText.perUnit(3_000_000, "JPY", locale: br)), "JP¥ 3")
    XCTAssertEqual(clean(WalletText.perUnit(3_500_000, "JPY", locale: br)), "JP¥ 3,5")
  }

  // MARK: - Currency-aware formatters (wallet dashboard rows)

  func testLocalizedStringWithoutACodeStillUsesTheAppCurrency() {
    let br = Locale(identifier: "pt_BR")
    let app = AppConfig.currencyCode
    XCTAssertEqual(
      CurrencyUtils.localizedString(amountMinor: 123_456, locale: br),
      CurrencyUtils.localizedString(amountMinor: 123_456, locale: br, currencyCode: app))
  }

  func testLocalizedStringFormatsAWalletCurrencyInThePhoneLocale() {
    let text = CurrencyUtils.localizedString(
      amountMinor: 123_456, locale: Locale(identifier: "pt_BR"), currencyCode: "USD")
    XCTAssertEqual(text.replacingOccurrences(of: "\u{00A0}", with: " "), "US$ 1.234,56")
  }

  func testMaskedAttributedStringUsesTheGivenCurrencyAndStillMasks() {
    let shown = 4_290.maskedCurrencyAttributedString(hidden: false, currencyCode: "USD").string
    XCTAssertTrue(shown.contains("$"), shown)  // "US$" in pt_BR, "$" in en_US.
    XCTAssertFalse(shown.contains("R$"), shown)
    XCTAssertEqual(4_290.maskedCurrencyAttributedString(hidden: true, currencyCode: "USD").string, ValueMask.placeholder)
    // No code: exactly the old behaviour.
    XCTAssertEqual(
      4_290.maskedCurrencyAttributedString(hidden: false).string,
      4_290.currencyAttributedString().string)
  }

  // MARK: - Wallets and the one balance

  // MARK: - Wallets in any currency (2.0, Arthur 2026-12-14)

  func testWalletsInTheMainCurrencyAndTwoOfOneCurrencyAreAllowed() throws {
    let nubank = try wallets.createWallet(name: "Nubank", currency: "brl", openingBalanceMinor: 10_000)
    let caixa = try wallets.createWallet(name: "Caixa", currency: "BRL", openingBalanceMinor: 20_000)
    try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 0)
    try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)

    XCTAssertEqual(nubank.currency, "BRL")
    XCTAssertEqual(nubank.costs, WalletCosts(spreadMicros: 0, feeBps: 0, iofBps: nil, fixedFeeMinor: 0, fixedFeeCurrency: "BRL"),
                   "a wallet in the main currency converts nothing: no spread, fee % or IOF")
    XCTAssertEqual(wallets.wallets().count, 4)
    let groups = wallets.balancesByCurrency()
    XCTAssertEqual(groups.map(\.currency), ["BRL", "USD"])
    XCTAssertEqual(groups.first?.totalMinor, 30_000, "R$ wallets add up together")
    XCTAssertEqual(groups.first?.wallets.map(\.uuid), [nubank.uuid, caixa.uuid])
  }

  func testSameCurrencyTransferIsOneToOneWithNoConversionCosts() throws {
    let w = try wallets.createWallet(name: "Nubank", currency: "BRL", openingBalanceMinor: 0)
    try addMain(1_000_000, type: "income", on: day(0, 1))
    let before = mainBalance(db)
    // Costs typed by mistake (spread, fee, IOF) never apply to the same currency.
    let typed = WalletCosts(spreadMicros: 50_000, feeBps: 100, iofBps: 38, fixedFeeMinor: 0, fixedFeeCurrency: "BRL")

    try wallets.transfer(
      from: .main, to: .wallet(w.uuid), sentMinor: 300_000, receivedMinor: 300_000, date: day(0, 6),
      marketRateMicros: 5_000_000, costs: typed)

    XCTAssertEqual(mainBalance(db), before - 300_000, "the reais left the main balance")
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 300_000, "and sit apart in the wallet")
    let entry = try XCTUnwrap(wallets.entries(walletUuid: w.uuid).first)
    XCTAssertEqual(entry.rateMicros, FxMath.microsPerUnit, "1 = 1")
    XCTAssertEqual(entry.marketRateMicros, FxMath.microsPerUnit)
    XCTAssertEqual(entry.costs?.spreadMicros, 0)
    XCTAssertEqual(entry.costs?.feeBps, 0)
    XCTAssertNil(entry.costs?.iofBps)
    XCTAssertNil(entry.feeMainMinor)
    XCTAssertNil(entry.iofMainMinor)

    // Back to the main balance.
    try wallets.transfer(from: .wallet(w.uuid), to: .main, sentMinor: 100_000, receivedMinor: 100_000, date: day(0, 9))
    XCTAssertEqual(wallets.balance(walletUuid: w.uuid), 200_000)
    XCTAssertEqual(mainBalance(db), before - 200_000)
  }

  func testSameCurrencyQuoteTakesOnlyTheFixedFee() {
    let costs = WalletCosts(spreadMicros: 50_000, feeBps: 100, iofBps: 38, fixedFeeMinor: 850, fixedFeeCurrency: "BRL")
    for mainToWallet in [true, false] {
      let q = WalletCostMath.quote(
        sentMinor: 100_000, mainToWallet: mainToWallet, marketRateMicros: 5_400_000, costs: costs,
        walletCurrency: "BRL", mainCurrency: "BRL")
      XCTAssertEqual(q.marketRateMicros, FxMath.microsPerUnit)
      XCTAssertEqual(q.providerRateMicros, FxMath.microsPerUnit)
      XCTAssertEqual(q.feeMainMinor, 0)
      XCTAssertEqual(q.iofMainMinor, 0)
      XCTAssertEqual(q.netReceivedMinor, 100_000 - 850, "only the fixed fee (a TED fee) comes off")
    }
  }

  func testMainCurrencyWalletsHaveTheirOwnBudget() throws {
    let w = try wallets.createWallet(name: "Viagem", currency: "BRL", openingBalanceMinor: 500_000)
    try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 0)
    try wallets.addEntry(walletUuid: w.uuid, kind: .expense, amountMinor: 12_000, date: day(0, 4),
                         title: "Hotel", category: TransactionCategory.miscellaneous.key)
    try wallets.setBudget(currency: "BRL", month: month(0), amount: 100_000)

    XCTAssertEqual(wallets.budgetCurrencies(since: month(-5)), [BudgetKey.mainWallets("BRL"), "USD"],
                   "the R$ wallets get their own row, apart from the main budget")
    XCTAssertEqual(wallets.budgetAmount(currency: "BRL", month: month(0)), 100_000)
    XCTAssertEqual(wallets.usedTotal(currency: "BRL", month: month(0)), 12_000)
    XCTAssertEqual(db.fetchSingleInt("SELECT COUNT(*) FROM Budgets;"), 0, "the main budget is not touched")
    XCTAssertEqual(mainBalance(db), 0, "spending in an R$ wallet stays out of the main balance")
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
    try wallets.createAllocation(currency: "USD", month: month(0), categoryKey: TransactionCategory.travel.key, amount: 25_000, isRecurring: true)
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

  /// A wallet month saved with "Use income" keeps following it with the switch off.
  func testALinkedWalletMonthFollowsLaterIncomeWithTheSwitchOff() throws {
    let w = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    func income(_ minor: Int) throws {
      try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: minor, date: day(0, 5),
                           title: "Salary", category: TransactionCategory.salary.key)
    }
    let store = WalletBudgetsStore(currency: "USD", service: wallets)
    let viewModel = BudgetsViewModel(budgetRepo: store, followIncome: store)
    try income(100_000)
    try store.insert(budget: BudgetModel(monthDate: month(0), amount: 100_000))
    viewModel.settle(months: [month(0)], pickedMonth: month(0), usesIncome: true)
    try income(25_000)
    XCTAssertFalse(store.settings.isEnabled)
    XCTAssertEqual(wallets.budgetAmount(currency: "USD", month: month(0)), 125_000)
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
