//
//  AllWalletsTests.swift
//  FinovaTests
//
//  "All wallets" on the dashboard, with the made-up month every app checks itself against: four
//  accounts (Main, two in the main currency, one in dollars), a transfer from Main, a transfer
//  straight between two wallets, a card purchase paid next month, and two wallet budgets.
//

import XCTest

@testable import Finova

final class AllWalletsTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!
  private var uid: String!
  private var nubank: Wallet!
  private var bradesco: Wallet!
  private var wise: Wallet!

  private func day(_ day: Int, hour: Int = 12, month: Int = 1, year: Int = 2027) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }
  private func endOfDay(_ d: Int) -> Date { day(d + 1, hour: 0).addingTimeInterval(-1) }
  private var january: Int { day(15).monthAnchor }

  override func setUpWithError() throws {
    uid = "all_\(UUID().uuidString)"
    UIDUserDefaultsManager.shared.currentUserUID = uid
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaAll-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    suiteName = "all-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(
      db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { [unowned self] in self.day(15) })

    nubank = try wallets.createWallet(name: "Nubank", currency: "BRL", openingBalanceMinor: 50_000)
    bradesco = try wallets.createWallet(name: "Bradesco", currency: "BRL", openingBalanceMinor: 0)
    wise = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    try addMain("Salary", 800_000, .income, 5, "salary")
    try wallets.transfer(from: .main, to: .wallet(nubank.uuid), sentMinor: 200_000, receivedMinor: 200_000, date: day(6))
    try addMain("Market", 60_000, .expense, 8, "groceries")
    try addMain("Dinner", 30_000, .expense, 9, "restaurants")
    try addMain("Rent", 150_000, .expense, 20, "housing")
    try spend(nubank, "Market", 45_000, 10, "groceries")
    try wallets.transfer(
      from: .wallet(nubank.uuid), to: .wallet(bradesco.uuid), sentMinor: 70_000, receivedMinor: 70_000, date: day(12))
    try spend(bradesco, "Fuel", 20_000, 13, "transportation")
    try spend(wise, "Market", 2_000, 11, "groceries")
    try wallets.setBudget(currency: "BRL", month: january, amount: 100_000)
    try wallets.setBudget(currency: "USD", month: january, amount: 10_000)
    try wallets.createAllocation(currency: "BRL", month: january, categoryKey: "groceries", amount: 50_000, isRecurring: false)
    try wallets.createAllocation(currency: "BRL", month: january, categoryKey: "transportation", amount: 30_000, isRecurring: false)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix)) }
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  private func addMain(_ title: String, _ amount: Int, _ type: TransactionType, _ d: Int, _ category: String) throws {
    try TransactionRepository(db: db).insertTransaction(TransactionModel(
      title: title, category: category, amount: amount, type: type == .income ? "income" : "expense",
      dateTimestamp: Int(day(d).timeIntervalSince1970), budgetMonthDate: january))
    TransactionRepository.invalidateCache()
  }

  private func spend(
    _ wallet: Wallet, _ title: String, _ amount: Int, _ d: Int, _ category: String,
    month: Int = 1, year: Int = 2027
  ) throws {
    try wallets.addEntry(
      walletUuid: wallet.uuid, kind: .expense, amountMinor: amount, date: day(d, month: month, year: year), title: title, category: category)
  }

  private func all(usd: Int? = 5_400_000) -> AllWallets {
    AllWallets(service: wallets, todayRate: { $0 == "USD" ? usd : nil }, closeRate: { _, _ in nil }, now: day(15))
  }

  /// The main account's January, as its own card shows it: the limit of 4,000 and a plan for groceries.
  private var main: AllWallets.MainMonth {
    func category(_ key: String) -> TransactionCategory { TransactionCategory.stored(key)! }
    return AllWallets.MainMonth(
      used: 240_000, limit: 400_000,
      allocations: [BudgetAllocation(monthDate: january, category: category("groceries"), allocatedAmount: 80_000, usedAmount: 60_000)],
      spending: [
        UnallocatedCategorySpending(category: category("housing"), spentAmount: 150_000, monthDate: january),
        UnallocatedCategorySpending(category: category("restaurants"), spentAmount: 30_000, monthDate: january),
      ],
      commitments: BalanceCommitments.Month(
        outstandingCard: 30_000, reservedPlan: 20_000, planByMonth: [(january, 20_000)], cardBySettlement: [(nil, 30_000)]))
  }

  private var mainRows: [Transaction] { TransactionRepository(db: db).fetchAllTransactions() }

  // MARK: - Balance

  func testBalanceAddsEveryAccountAtTodaysRate() {
    let balances = all().balances()
    XCTAssertEqual(balances.total(main: 100_000, asOf: day(1, hour: 0).addingTimeInterval(-1)).minor, 204_000)
    // Dinner went on a card: the main account holds 6,400 on the 15th.
    let middle = balances.total(main: 640_000, asOf: endOfDay(15))
    XCTAssertEqual(middle, AllWallets.Total(minor: 868_200, isConverted: true, missing: []))
    XCTAssertEqual(balances.total(main: 490_000, asOf: endOfDay(31)).minor, 718_200)
  }

  /// The card reads the balances once. They must be what each wallet's own card shows, on every day.
  func testDailyBalancesAreEachWalletsOwn() {
    let balances = all().balances()
    for d in 1...31 {
      let expected = [nubank, bradesco].reduce(0) { $0 + wallets.balance(walletUuid: $1!.uuid, asOf: endOfDay(d)) }
        + wallets.balance(walletUuid: wise.uuid, asOf: endOfDay(d)) * 54 / 10
      XCTAssertEqual(balances.total(main: 0, asOf: endOfDay(d)).minor, expected, "day \(d)")
    }
  }

  func testACurrencyWithNoRateIsLeftOutAndNamed() {
    let noRate = all(usd: nil)
    XCTAssertEqual(
      noRate.balances().total(main: 640_000, asOf: endOfDay(15)),
      AllWallets.Total(minor: 825_000, isConverted: false, missing: ["USD"]))
    let month = noRate.month(january, main: main)
    XCTAssertEqual(month.used.minor, 305_000)
    XCTAssertEqual(month.limit?.minor, 500_000)
    XCTAssertEqual(month.missing, ["USD"])
    XCTAssertFalse(month.isConverted)
  }

  // MARK: - Budget

  func testBudgetLimitAndAllocationsAddUp() {
    let month = all().month(january, main: main)
    XCTAssertEqual(month.used.minor, 315_800)
    XCTAssertEqual(month.limit?.minor, 554_000)
    XCTAssertTrue(month.isConverted)
    let lines = Dictionary(uniqueKeysWithValues: month.lines.map { ($0.category.key, [$0.allocated, $0.used]) })
    XCTAssertEqual(lines, [
      "groceries": [130_000, 115_800], "transportation": [30_000, 20_000],
      "housing": [0, 150_000], "restaurants": [0, 30_000],
    ])
    XCTAssertEqual(month.lines.reduce(0) { $0 + $1.used }, month.used.minor)
    XCTAssertEqual(
      month.lines.first { $0.category.key == "groceries" }?.parts,
      [.init(key: "BRL", allocated: 80_000, used: 60_000), .init(key: "BRL+wallets", allocated: 50_000, used: 45_000),
       .init(key: "USD", allocated: 0, used: 2_000)])
  }

  /// Main still holds 200 for groceries; the wallets 50 for groceries and 100 for transportation.
  func testThePlanStillHeldBackComesFromEveryBudget() {
    let held = all().month(january, main: main).commitments
    XCTAssertEqual(held?.reservedPlan, 20_000 + 5_000 + 10_000)
    XCTAssertEqual(held?.planByMonth.reduce(0) { $0 + $1.amount }, held?.reservedPlan)
    XCTAssertEqual(held?.outstandingCard, 30_000)
  }

  func testAPastMonthUsesItsClosingRate() {
    let later = AllWallets(
      service: wallets, todayRate: { _ in 6_000_000 }, closeRate: { _, _ in 5_400_000 }, now: day(10, month: 3))
    let month = later.month(january, main: main)
    XCTAssertEqual(month.used.minor, 315_800)
    XCTAssertNil(month.commitments)
  }

  func testWithoutAnyBudgetThereIsNoLimit() throws {
    try wallets.deleteBudget(currency: "BRL", month: january)
    try wallets.deleteBudget(currency: "USD", month: january)
    XCTAssertNil(all().month(january, main: AllWallets.MainMonth()).limit)
  }

  // MARK: - Rows

  func testATransferIsOneRowAndNeitherIncomeNorExpense() {
    let view = all()
    wallets.setMainAccountName("Itaú")
    let rows = view.rows(month: january, mainRows: mainRows)
    XCTAssertEqual(rows.count, 9)
    let transfers = rows.compactMap { row -> String? in if case .transfer(let t) = row { return view.title(of: t) } else { return nil } }
    XCTAssertEqual(transfers.count, 2)
    XCTAssertEqual(rows.map(\.date), rows.map(\.date).sorted(by: >))
    XCTAssertEqual(view.total(of: view.filter(rows, type: .income)).minor, 800_000)
    XCTAssertEqual(view.total(of: view.filter(rows, type: .expense)).minor, -315_800)
    XCTAssertEqual(view.total(of: rows).minor, 800_000 - 315_800)
  }

  /// A search in "All wallets": every month and every account that counts.
  func testASearchFindsEveryMonthAndAccount() throws {
    try spend(nubank, "Market", 1_000, 3, "groceries", month: 3, year: 2025)
    try spend(wise, "Market", 1_000, 4, "groceries", month: 6)
    wallets.setMainAccountName("Itaú")
    let view = all()
    let index = view.searchIndex(mainRows: mainRows)
    let found = index.search("MARKET", now: day(15))
    XCTAssertEqual(found.next.map(\.date), [Int(day(4, month: 6).timeIntervalSince1970)])
    XCTAssertEqual(found.done.count, 4)
    XCTAssertEqual(view.total(of: found.done).minor, -115_800 - 1_000)
    XCTAssertTrue(view.total(of: found.done).isConverted)
    // A transfer between two accounts is one row, found by the title it shows, and adds nothing.
    let titles = view.rows(month: nil, mainRows: mainRows).compactMap { row -> String? in
      if case .transfer(let t) = row { return view.title(of: t) } else { return nil }
    }
    XCTAssertEqual(titles.count, 2)
    let transfers = index.search(titles[0].uppercased(), now: day(15))
    XCTAssertFalse(transfers.rows.isEmpty)
    XCTAssertEqual(view.total(of: transfers.rows).minor, 0)
    XCTAssertEqual(index.search("market", now: day(15)) { AllWallets.isKept($0, type: .income) }.rows.count, 0)
  }

  /// In one of the person's own views, a search looks only in its accounts, in every month.
  func testASearchInAViewFindsOnlyItsAccounts() throws {
    try spend(nubank, "Old rent", 1_000, 3, "groceries", month: 3, year: 2025)
    try spend(wise, "Old rent", 1_000, 4, "groceries", month: 3, year: 2025)
    try spend(wise, "Old rent", 1_000, 4, "groceries", month: 6)
    func found(_ accounts: Set<String>, _ text: String) -> SearchResult<AllWallets.Row> {
      let view = AllWallets(
        service: wallets, todayRate: { _ in 5_400_000 }, closeRate: { _, _ in nil }, now: day(15),
        view: WalletView(uuid: "v", name: "Banks", accounts: accounts))
      return view.searchIndex(mainRows: mainRows).search(text, now: day(15))
    }
    XCTAssertEqual(found([nubank.uuid, bradesco.uuid], "old rent").rows.count, 1)
    XCTAssertEqual(found([WalletService.mainAccountId, wise.uuid], "old rent").rows.count, 2)
    XCTAssertEqual(found([nubank.uuid], "salary").rows.count, 0)
    XCTAssertEqual(found([WalletService.mainAccountId], "salary").rows.count, 1)
  }

  func testArchivedWalletsLeaveTheListAndTheBalanceButTransfersWithThemStay() throws {
    try wallets.setArchived(uuid: bradesco.uuid, true)
    let rows = all().rows(month: january, mainRows: mainRows)
    XCTAssertEqual(rows.count, 8)
    XCTAssertEqual(all().balances().total(main: 0, asOf: endOfDay(15)).minor, 135_000 + 43_200)
    XCTAssertEqual(all().month(january, main: main).used.minor, 315_800)
  }

  /// A salary sent in part to a wallet is one row with the whole amount.
  func testASplitIncomeIsOneRow() throws {
    let salary = try XCTUnwrap(mainRows.first { $0.title == "Salary" }?.id)
    try wallets.transfer(
      from: .main, to: .wallet(nubank.uuid), sentMinor: 100_000, receivedMinor: 100_000, date: day(5),
      splitOf: SplitLink(incomeId: salary, sourceMinor: 100_000, title: "From Salary"))
    TransactionRepository.invalidateCache()
    XCTAssertEqual(all().rows(month: january, mainRows: mainRows).count, 9)
  }

  // MARK: - Wallet to wallet

  func testAWalletTransferHasNoMainSide() throws {
    let out = try XCTUnwrap(wallets.entries(walletUuid: nubank.uuid).first { $0.kind == .transferOut })
    let arrived = try XCTUnwrap(wallets.entries(walletUuid: bradesco.uuid).first { $0.kind == .transferIn })
    XCTAssertEqual(out.transferUuid, arrived.transferUuid)
    XCTAssertNil(wallets.mainLeg(transferUuid: try XCTUnwrap(out.transferUuid)))
    XCTAssertEqual(wallets.otherSide(of: out), .wallet(bradesco.uuid))
    XCTAssertEqual(wallets.otherSide(of: arrived), .wallet(nubank.uuid))
    XCTAssertEqual([out.counterCurrency, arrived.counterCurrency], ["BRL", "BRL"])
    XCTAssertEqual(wallets.balance(walletUuid: nubank.uuid, asOf: endOfDay(15)), 135_000)
    XCTAssertEqual(wallets.balance(walletUuid: bradesco.uuid, asOf: endOfDay(15)), 50_000)
    // Neither new money nor money gone for the budget the two wallets share.
    XCTAssertEqual(wallets.availableByMonth(currency: "BRL")[january], 200_000)
    XCTAssertEqual(wallets.usedTotal(currency: "BRL", month: january), 65_000)
  }

  func testDeletingOrChangingOneSideDoesBoth() throws {
    let out = try XCTUnwrap(wallets.entries(walletUuid: nubank.uuid).first { $0.kind == .transferOut })
    let changed = try wallets.replaceTransfer(
      transferUuid: try XCTUnwrap(out.transferUuid), from: .wallet(nubank.uuid), to: .wallet(wise.uuid),
      sentMinor: 54_000, receivedMinor: 10_000, date: day(12), marketRateMicros: nil, costs: nil, breakdown: nil)
    XCTAssertEqual(wallets.balance(walletUuid: bradesco.uuid), -20_000)
    XCTAssertEqual(wallets.balance(walletUuid: wise.uuid), 18_000)
    XCTAssertEqual(wallets.entries(walletUuid: wise.uuid).first { $0.transferUuid == changed }?.rateMicros, 5_400_000)
    try wallets.deleteEntry(uuid: try XCTUnwrap(wallets.entries(walletUuid: wise.uuid).first { $0.transferUuid == changed }).uuid)
    XCTAssertTrue(wallets.entries(walletUuid: nubank.uuid).allSatisfy { $0.transferUuid != changed })
    XCTAssertEqual(wallets.balance(walletUuid: nubank.uuid), 205_000)
  }

  func testAWalletCannotSendToItself() {
    XCTAssertThrowsError(try wallets.transfer(
      from: .wallet(nubank.uuid), to: .wallet(nubank.uuid), sentMinor: 1, receivedMinor: 1, date: day(12)))
  }

  func testTheSuggestedAmountGoesThroughTheMainCurrency() {
    let rates = ["USD": 5_400_000, "JPY": 36_000]
    func cross(_ minor: Int, _ from: String, _ to: String) -> Int? {
      wallets.crossAmount(minor, from: from, to: to, todayRate: { rates[$0] })
    }
    XCTAssertEqual(cross(54_000, "BRL", "BRL"), 54_000)
    XCTAssertEqual(cross(54_000, "BRL", "USD"), 10_000)
    XCTAssertEqual(cross(10_000, "USD", "BRL"), 54_000)
    XCTAssertEqual(cross(10_000, "USD", "JPY"), 15_000, "yen have no cents")
    XCTAssertNil(cross(10_000, "USD", "EUR"))
  }

  // MARK: - The main account's name

  func testTheMainAccountsNameIsASyncedSetting() {
    XCTAssertNil(wallets.customMainAccountName)
    wallets.setMainAccountName("  Itaú  ")
    XCTAssertEqual(wallets.mainAccountName, "Itaú")
    let row = db.queryRows("SELECT * FROM SyncSettings WHERE uuid = ?;", [SyncedSettings.uuid("mainAccountName")]).first
    XCTAssertEqual(row?["value"] as? String, "Itaú")
    XCTAssertFalse(db.queryRows(
      "SELECT clock FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ? AND dirty = 1;",
      [SyncedSettings.uuid("mainAccountName")]).isEmpty)
    wallets.setMainAccountName(String(repeating: "a", count: 60))
    XCTAssertEqual(wallets.mainAccountName.count, 40)
    wallets.setMainAccountName("")
    XCTAssertNil(wallets.customMainAccountName)
    XCTAssertEqual(
      db.queryRows("SELECT is_deleted FROM SyncSettings WHERE uuid = ?;", [SyncedSettings.uuid("mainAccountName")])
        .first?["is_deleted"] as? Int, 0)
  }
}
