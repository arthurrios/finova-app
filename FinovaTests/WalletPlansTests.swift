//
//  WalletPlansTests.swift
//  FinovaTests
//
//  A total for all accounts, and a part for each wallet: the cases every app checks itself against
//  (all-wallets/sample.json "cases"). Same made-up month as `AllWalletsTests`.
//

import XCTest

@testable import Finova

final class WalletPlansTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!
  private var uid: String!
  private var nubank: Wallet!
  private var bradesco: Wallet!
  private var wise: Wallet!
  private let total = BudgetKey.total

  private func day(_ day: Int, hour: Int = 12, month: Int = 1) -> Date {
    Calendar.current.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
  }
  private var january: Int { day(15).monthAnchor }
  private var february: Int { day(15, month: 2).monthAnchor }

  override func setUpWithError() throws {
    uid = "plans_\(UUID().uuidString)"
    UIDUserDefaultsManager.shared.currentUserUID = uid
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaPlans-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    suiteName = "plans-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(
      db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { [unowned self] in self.day(15) })
    nubank = try wallets.createWallet(name: "Nubank", currency: "BRL", openingBalanceMinor: 50_000)
    bradesco = try wallets.createWallet(name: "Bradesco", currency: "BRL", openingBalanceMinor: 0)
    wise = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    try addMain("Salary", 800_000, "income", 5, "salary")
    try wallets.transfer(from: .main, to: .wallet(nubank.uuid), sentMinor: 200_000, receivedMinor: 200_000, date: day(6))
    try addMain("Market", 60_000, "expense", 8, "groceries")
    try addMain("Dinner", 30_000, "expense", 9, "restaurants")
    try addMain("Rent", 150_000, "expense", 20, "housing")
    try spend(nubank, 45_000, 10, "groceries")
    try wallets.transfer(
      from: .wallet(nubank.uuid), to: .wallet(bradesco.uuid), sentMinor: 70_000, receivedMinor: 70_000, date: day(12))
    try spend(bradesco, 20_000, 13, "transportation")
    try spend(wise, 2_000, 11, "groceries")
    try wallets.setBudget(currency: "USD", month: january, amount: 10_000)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix)) }
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  private func addMain(_ title: String, _ amount: Int, _ type: String, _ d: Int, _ category: String) throws {
    try TransactionRepository(db: db).insertTransaction(TransactionModel(
      title: title, category: category, amount: amount, type: type,
      dateTimestamp: Int(day(d).timeIntervalSince1970), budgetMonthDate: january))
    TransactionRepository.invalidateCache()
  }

  private func spend(_ wallet: Wallet, _ amount: Int, _ d: Int, _ category: String) throws {
    try wallets.addEntry(
      walletUuid: wallet.uuid, kind: .expense, amountMinor: amount, date: day(d), title: "x", category: category)
  }

  private func plan(_ key: String, limit: Int? = nil, _ categories: [String: Int] = [:]) throws {
    if let limit { try wallets.setBudget(currency: key, month: january, amount: limit) }
    for (category, amount) in categories {
      try wallets.createAllocation(currency: key, month: january, categoryKey: category, amount: amount, isRecurring: true)
    }
  }
  private func sharedBRL() throws { try plan("BRL", limit: 100_000, ["groceries": 50_000, "transportation": 30_000]) }
  private func ownPlans() throws {
    try plan(BudgetKey.wallet(nubank.uuid), limit: 60_000, ["groceries": 50_000])
    try plan(BudgetKey.wallet(bradesco.uuid), limit: 40_000, ["transportation": 30_000])
  }

  private func all() -> AllWallets {
    AllWallets(service: wallets, todayRate: { $0 == "USD" ? 5_400_000 : nil }, closeRate: { _, _ in nil }, now: day(15))
  }

  private func main(_ month: Int) -> AllWallets.MainMonth {
    func category(_ key: String) -> TransactionCategory { TransactionCategory.stored(key)! }
    guard month == january else { return AllWallets.MainMonth() }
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

  private func month() -> AllWallets.Month { all().month(january, main: main(january), mainMonth: main) }
  private func line(_ key: String, in month: AllWallets.Month) -> AllWallets.Line? {
    month.lines.first { $0.category.key == key }
  }
  private func balance(_ all: AllWallets) -> Int {
    all.balances().total(main: 640_000, asOf: day(15, hour: 23)).minor
  }
  private func rows(_ all: AllWallets) -> [AllWallets.Row] {
    all.rows(month: january, mainRows: TransactionRepository(db: db).fetchAllTransactions())
  }
  private func transferCount(_ rows: [AllWallets.Row]) -> Int {
    rows.filter { if case .transfer = $0 { return true } else { return false } }.count
  }

  // MARK: - The total

  func testTwoPeopleOnOnePhoneKeepTheirOwnTotals() throws {
    try wallets.setBudget(currency: total, month: january, amount: 300_000)
    let first = uid!
    UIDUserDefaultsManager.shared.currentUserUID = "other_\(first)"
    XCTAssertNil(wallets.budgetAmount(currency: total, month: january))
    try wallets.setBudget(currency: total, month: january, amount: 500_000)
    try wallets.setBudget(currency: total, month: january, amount: 450_000)
    XCTAssertEqual(wallets.budgetAmount(currency: total, month: january), 450_000)
    XCTAssertEqual(wallets.budgetRows(currency: total).count, 1)
    UIDUserDefaultsManager.shared.currentUserUID = first
    XCTAssertEqual(wallets.budgetAmount(currency: total, month: january), 300_000)
  }

  func testATotalAboveThePartsLeavesARest() throws {
    try sharedBRL()
    try plan(total, limit: 700_000, ["groceries": 200_000])
    let m = month()
    XCTAssertEqual(m.limit?.minor, 700_000)
    XCTAssertEqual(m.limitNotInAWallet, 146_000)
    let groceries = try XCTUnwrap(line("groceries", in: m))
    XCTAssertEqual([groceries.allocated, groceries.used, groceries.notInAWallet], [200_000, 115_800, 70_000])
    XCTAssertTrue(groceries.hasTotal)
    // What is left of the total (84,200) and of Transportation (10,000).
    XCTAssertEqual(m.commitments?.reservedPlan, 94_200)
  }

  func testPartsAboveTheTotalMakeItGrow() throws {
    try sharedBRL()
    try plan(total, limit: 500_000, ["groceries": 100_000])
    let m = month()
    XCTAssertEqual(m.limit?.minor, 554_000)
    XCTAssertEqual(m.limitNotInAWallet, 0)
    XCTAssertEqual(line("groceries", in: m)?.allocated, 130_000)
    XCTAssertEqual(line("groceries", in: m)?.notInAWallet, 0)
  }

  func testATotalAloneIsEnough() throws {
    try plan(total, ["education": 30_000])
    let education = try XCTUnwrap(line("education", in: month()))
    XCTAssertEqual([education.allocated, education.used, education.notInAWallet], [30_000, 0, 30_000])
    XCTAssertTrue(education.parts.isEmpty)
    XCTAssertEqual(wallets.planKey(for: nubank, month: january), BudgetKey.wallet(nubank.uuid))
    XCTAssertNil(wallets.budgetAmount(currency: BudgetKey.wallet(nubank.uuid), month: january))
  }

  func testATotalForLaterMonthsHoldsBackItsMonthsToo() throws {
    try plan(total, ["education": 30_000])
    let m = all().month(february, main: main(february), mainMonth: main)
    XCTAssertEqual(m.commitments?.planByMonth.filter { $0.month == january }.map(\.amount), [30_000])
    XCTAssertEqual(m.commitments?.planByMonth.filter { $0.month == february }.map(\.amount), [30_000])
  }

  // MARK: - Parts

  func testEveryWalletWithItsOwnPlan() throws {
    try ownPlans()
    let m = month()
    XCTAssertEqual(m.limit?.minor, 554_000)
    XCTAssertEqual(m.used.minor, 315_800)
    for (wallet, limit, used) in [(nubank!, 60_000, 45_000), (bradesco!, 40_000, 20_000)] {
      let key = wallets.planKey(for: wallet, month: january)
      XCTAssertEqual(key, BudgetKey.wallet(wallet.uuid))
      XCTAssertEqual(wallets.budgetAmount(currency: key, month: january), limit)
      XCTAssertEqual(wallets.usedTotal(currency: key, month: january), used)
    }
    XCTAssertEqual(wallets.planKeys(month: january), (["USD"] + [nubank, bradesco].map { BudgetKey.wallet($0!.uuid) }).sorted())
  }

  func testAWalletWithItsOwnPlanLeavesTheSharedOne() throws {
    try sharedBRL()
    XCTAssertEqual(wallets.planKey(for: nubank, month: january), "BRL")
    XCTAssertTrue(wallets.isShared("BRL", month: january))
    try plan(BudgetKey.wallet(nubank.uuid), limit: 60_000, ["groceries": 45_000])
    let m = month()
    XCTAssertEqual(m.limit?.minor, 614_000)
    XCTAssertEqual(m.used.minor, 315_800, "spending counts once")
    XCTAssertEqual(wallets.budgetAmount(currency: "BRL", month: january), 100_000)
    XCTAssertEqual(wallets.usedTotal(currency: "BRL", month: january), 20_000)
    XCTAssertEqual(line("groceries", in: m)?.allocated, 175_000)
    XCTAssertEqual(line("groceries", in: m)?.used, 115_800)
    XCTAssertEqual(wallets.planKey(for: bradesco, month: january), "BRL")
    XCTAssertFalse(wallets.isShared("BRL", month: january))
  }

  func testAPlanFromNextMonthLeavesThisMonthAlone() throws {
    try sharedBRL()
    try wallets.setBudget(currency: BudgetKey.wallet(nubank.uuid), month: february, amount: 60_000)
    XCTAssertEqual(wallets.planKey(for: nubank, month: january), "BRL")
    XCTAssertEqual(wallets.usedTotal(currency: "BRL", month: january), 65_000)
    XCTAssertEqual(wallets.planKey(for: nubank, month: february), BudgetKey.wallet(nubank.uuid))
  }

  func testDeletingAWalletDeletesItsPlanAndKeepsTheTotal() throws {
    try ownPlans()
    try plan(total, limit: 700_000)
    try wallets.deleteWallet(uuid: nubank.uuid)
    XCTAssertTrue(wallets.budgetRows(currency: BudgetKey.wallet(nubank.uuid)).isEmpty)
    XCTAssertEqual(wallets.budgetAmount(currency: total, month: january), 700_000)
  }

  func testRepeatsWorkForATotalAndAPart() throws {
    let pattern = RepeatPattern(every: 2, days: [.day(1)])
    for key in [total, BudgetKey.wallet(nubank.uuid)] {
      try wallets.createRepeating(
        currency: key, month: january, categoryKey: "groceries", amount: 10_000, pattern: pattern, start: 2027_01_01,
        overwrite: true)
      func amount(_ m: Int) -> Int {
        wallets.categoryLines(currency: key, month: day(15, month: m).monthAnchor).first { $0.categoryKey == "groceries" }?.allocated ?? 0
      }
      XCTAssertEqual([1, 3, 5].map(amount), [10_000, 10_000, 10_000])
      XCTAssertEqual(amount(4), 0)
    }
  }

  // MARK: - Accounts left out

  func testAWalletLeftOut() throws {
    try sharedBRL()
    wallets.setAccountsLeftOut([bradesco.uuid])
    let a = all(), m = month()
    XCTAssertEqual(balance(a), 818_200)
    XCTAssertEqual(m.used.minor, 295_800)
    XCTAssertEqual(m.limit?.minor, 554_000)
    XCTAssertEqual(line("transportation", in: m)?.allocated, 30_000)
    XCTAssertEqual(line("transportation", in: m)?.used, 0)
    XCTAssertEqual(rows(a).count, 8)
    XCTAssertEqual(transferCount(rows(a)), 2)
  }

  func testAWalletLeftOutTakesItsPartOutOfTheTotal() throws {
    try ownPlans()
    try plan(total, limit: 700_000, ["groceries": 200_000])
    wallets.setAccountsLeftOut([nubank.uuid])
    let a = all(), m = month()
    XCTAssertEqual(balance(a), 733_200)
    XCTAssertEqual(m.used.minor, 270_800)
    XCTAssertEqual(m.limit?.minor, 640_000)
    let groceries = try XCTUnwrap(line("groceries", in: m))
    XCTAssertEqual([groceries.allocated, groceries.used, groceries.notInAWallet], [150_000, 70_800, 70_000])
    XCTAssertEqual(rows(a).count, 8)
    XCTAssertEqual(transferCount(rows(a)), 2)
  }

  func testTheMainAccountLeftOut() throws {
    try sharedBRL()
    wallets.setAccountsLeftOut([WalletService.mainAccountId])
    let a = all(), m = month()
    XCTAssertEqual(balance(a), 228_200)
    XCTAssertEqual(m.used.minor, 75_800)
    XCTAssertEqual(m.limit?.minor, 154_000)
    XCTAssertEqual(rows(a).count, 5)
    XCTAssertEqual(transferCount(rows(a)), 2)
    XCTAssertEqual(m.commitments?.outstandingCard, 0)
  }

  func testTheChoiceIsSyncedAndNeverEmpty() throws {
    wallets.setAccountsLeftOut([nubank.uuid, bradesco.uuid])
    XCTAssertEqual(wallets.accountsLeftOut, [nubank.uuid, bradesco.uuid], "longer than a name's 40 characters")
    let id = SyncedSettings.uuid("allWalletsOut")
    XCTAssertFalse(db.queryRows(
      "SELECT clock FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ? AND dirty = 1;", [id]).isEmpty)
    wallets.setAccountsLeftOut([nubank.uuid, bradesco.uuid, wise.uuid, WalletService.mainAccountId])
    XCTAssertEqual(wallets.accountsLeftOut, [])
    wallets.setAccountsLeftOut([nubank.uuid])
    try wallets.deleteWallet(uuid: nubank.uuid)
    XCTAssertEqual(wallets.accountsLeftOut, [])
  }

  // MARK: - A person's own views (rules.md, 12)

  private func sums(_ view: WalletView) -> AllWallets {
    AllWallets(
      service: wallets, todayRate: { $0 == "USD" ? 5_400_000 : nil }, closeRate: { _, _ in nil }, now: day(15), view: view)
  }

  func testAViewAddsUpOnlyItsAccounts() throws {
    try ownPlans()
    let banks = try XCTUnwrap(wallets.createView(name: " Daily banks ", accounts: [WalletService.mainAccountId, nubank.uuid]))
    let reserve = try XCTUnwrap(wallets.createView(name: "Reserve", accounts: [bradesco.uuid, wise.uuid]))
    XCTAssertEqual(wallets.views.map(\.name), ["Daily banks", "Reserve"])

    // The two views split everybody between them, so they add up to "All wallets".
    XCTAssertEqual(balance(sums(banks)), 640_000 + 50_000 + 200_000 - 45_000 - 70_000)
    XCTAssertEqual(balance(sums(banks)) + balance(sums(reserve)), balance(all()))
    let first = sums(banks).month(january, main: main(january), mainMonth: main)
    let second = sums(reserve).month(january, main: main(january), mainMonth: main)
    XCTAssertEqual(first.used.minor + second.used.minor, month().used.minor)
    XCTAssertEqual(first.limit?.minor, 460_000)
    XCTAssertEqual(second.limit?.minor, 40_000 + 54_000)
    let groceries = try XCTUnwrap(line("groceries", in: first))
    XCTAssertEqual([groceries.allocated, groceries.used], [130_000, 105_000])

    // Nubank to Bradesco has one side in each: one row in both.
    XCTAssertEqual(transferCount(rows(sums(banks))), 2)
    XCTAssertEqual(transferCount(rows(sums(reserve))), 1)
  }

  func testAViewHasItsOwnTotal() throws {
    try ownPlans()
    try plan(total, limit: 900_000, ["groceries": 300_000])
    let whole = month().limit?.minor
    let view = try XCTUnwrap(wallets.createView(name: "Banks", accounts: [nubank.uuid, bradesco.uuid]))
    func limit() -> AllWallets.Month { sums(view).month(january, main: main(january), mainMonth: main) }
    XCTAssertEqual(limit().limit?.minor, 100_000, "the total of All wallets is not in it")
    try plan(view.id, limit: 150_000, ["groceries": 70_000])
    XCTAssertEqual(limit().limit?.minor, 150_000)
    XCTAssertEqual(limit().limitNotInAWallet, 50_000)
    let groceries = try XCTUnwrap(line("groceries", in: limit()))
    XCTAssertEqual([groceries.allocated, groceries.used, groceries.notInAWallet], [70_000, 45_000, 20_000])
    XCTAssertTrue(groceries.hasTotal)
    XCTAssertEqual(month().limit?.minor, whole)

    // Its form has only its accounts, and saves the total in the view's own plan.
    var split = wallets.planSplit(.limit, month: january, main: main(january), view: view, rate: { _ in nil })
    XCTAssertEqual(split.parts.map(\.name), ["Nubank", "Bradesco"])
    split.setTotal(200_000)
    XCTAssertEqual(split.changes.map(\.key), [view.id])

    try wallets.deleteView(view)
    XCTAssertEqual(wallets.views, [])
    XCTAssertNil(wallets.budgetAmount(currency: view.id, month: january).flatMap { $0 > 0 ? $0 : nil })
    XCTAssertEqual(wallets.wallets().count, 3)
    XCTAssertEqual(month().limit?.minor, whole)
  }

  func testAViewFollowsItsPersonAndForgetsWalletsThatAreGone() throws {
    XCTAssertNil(wallets.createView(name: "  ", accounts: [nubank.uuid]))
    XCTAssertNil(wallets.createView(name: "Empty", accounts: []))
    var view = try XCTUnwrap(wallets.createView(name: "Banks", accounts: [nubank.uuid, bradesco.uuid]))
    XCTAssertFalse(db.queryRows(
      "SELECT clock FROM SyncFieldState WHERE tbl = 'settings' AND uuid = ? AND dirty = 1;", [view.uuid]).isEmpty)

    // A new wallet counts in "All wallets" at once, and in no view.
    let inter = try wallets.createWallet(name: "Inter", currency: "BRL", openingBalanceMinor: 1_000)
    XCTAssertTrue(wallets.accountsLeftOut(of: view).contains(inter.uuid))
    view.name = "Bancos"
    view.accounts.insert(inter.uuid)
    wallets.saveView(view)
    XCTAssertEqual(wallets.views, [view])

    // Another phone gets the row with no `name`: the value alone says it is a view.
    XCTAssertTrue(db.runStatement("UPDATE SyncSettings SET name = NULL WHERE uuid = ?;", [view.uuid]))
    XCTAssertEqual(wallets.views, [view])

    let person = uid!
    UIDUserDefaultsManager.shared.currentUserUID = "other_\(person)"
    XCTAssertEqual(wallets.views, [])
    UIDUserDefaultsManager.shared.currentUserUID = person

    try wallets.deleteWallet(uuid: inter.uuid)
    try wallets.deleteWallet(uuid: bradesco.uuid)
    XCTAssertEqual(wallets.views.count, 1)
    try wallets.deleteWallet(uuid: nubank.uuid)
    XCTAssertEqual(wallets.views, [], "nothing left to show")
  }

  func testASplitIncomeWithoutAWalletLeftOut() throws {
    try addMain("Bonus", 100_000, "income", 14, "salary")
    let income = try XCTUnwrap(TransactionRepository(db: db).fetchAllTransactions().first { $0.title == "Bonus" })
    let transfer = try wallets.transfer(
      from: .main, to: .wallet(nubank.uuid), sentMinor: 30_000, receivedMinor: 30_000, date: day(14))
    XCTAssertTrue(db.runStatement(
      "UPDATE WalletEntries SET split_of_tx_id = ?, split_source_minor = 30000, title = 'Bonus' WHERE transfer_uuid = ?;",
      [income.id, transfer]))
    func bonus() -> [Int] {
      rows(all()).compactMap { row in
        switch row {
        case .main(let t) where t.title == "Bonus": return t.amount
        case .entry(let e, _) where e.title == "Bonus": return e.signedAmount
        default: return nil
        }
      }
    }
    XCTAssertEqual(bonus(), [100_000])
    wallets.setAccountsLeftOut([nubank.uuid])
    XCTAssertEqual(bonus(), [70_000])
    wallets.setAccountsLeftOut([WalletService.mainAccountId])
    XCTAssertEqual(bonus(), [30_000])
  }

  func testTheBudgetsTabOfAViewHasOnlyItsAccounts() throws {
    try ownPlans()
    final class Empty: BudgetHistoryReading {
      func history(in scope: LedgerScope, includeWholeMonth: Bool, asOf reference: Date) -> BudgetHistory { .empty }
      func expenses(in scope: LedgerScope) -> [Transaction] { [] }
    }
    func loader(_ view: WalletView?) -> AllCurrenciesBudgetLoader {
      AllCurrenciesBudgetLoader(wallets: wallets, makeMainReader: { Empty() }, reference: { self.day(15) }, view: view)
    }
    let banks = try XCTUnwrap(wallets.createView(name: "Banks", accounts: [nubank.uuid, bradesco.uuid]))
    let keys = loader(banks).currencies()
    XCTAssertFalse(keys.contains(wallets.mainCurrency), "Main is not in it")
    XCTAssertFalse(keys.contains("USD"))
    XCTAssertTrue(keys.contains(BudgetKey.wallet(nubank.uuid)))
    XCTAssertFalse(keys.contains(BudgetKey.mainWallets(wallets.mainCurrency)), "both have their own plan")
    XCTAssertTrue(loader(nil).currencies().contains("USD"))

    func used(_ view: WalletView?) -> Int {
      let loader = loader(view)
      return loader.currencies().filter { $0 != wallets.mainCurrency && $0 != "USD" }.reduce(0) { sum, key in
        sum + (loader.reader(for: key).history(in: LedgerScope(groupId: nil, localUid: nil), includeWholeMonth: true, asOf: day(15))
          .wholeMonth.month(january)?.spent ?? 0)
      }
    }
    let one = try XCTUnwrap(wallets.createView(name: "One", accounts: [nubank.uuid]))
    let other = try XCTUnwrap(wallets.createView(name: "Other", accounts: [bradesco.uuid]))
    XCTAssertGreaterThan(used(one), 0)
    XCTAssertEqual(used(one) + used(other), used(nil))
    XCTAssertEqual(used(banks), used(nil))

    try plan(total, limit: 900_000, [:])
    XCTAssertEqual(loader(banks).totals()[january], nil, "the total of All wallets is not the view's")
    try plan(banks.id, limit: 150_000, [:])
    XCTAssertEqual(loader(banks).totals()[january], 150_000)
    XCTAssertEqual(loader(nil).totals()[january], 900_000)
  }

  // MARK: - Copies

  func testAViewsTotalNeverComesAlongToAGroup() throws {
    let view = try XCTUnwrap(wallets.createView(name: "Banks", accounts: [nubank.uuid]))
    try plan(view.id, limit: 150_000, ["groceries": 70_000])
    for table in ["CurrencyBudgets", "CurrencyBudgetAllocations"] {
      let rows = db.queryRows("SELECT rowid AS r FROM \(table) WHERE currency = ?;", [view.id]).compactMap { $0["r"] as? Int }
      XCTAssertEqual(rows.count, 1)
      XCTAssertTrue(WalletService.relinkPlans(table, rows: rows, wallets: [:], db: db))
      XCTAssertTrue(db.queryRows("SELECT 1 AS x FROM \(table) WHERE currency = ? AND is_deleted = 0;", [view.id]).isEmpty)
    }
  }

  func testCopiedPlansFollowTheCopiedWallets() throws {
    try ownPlans()
    let rows = db.queryRows("SELECT rowid AS r FROM CurrencyBudgets WHERE currency LIKE 'wallet:%';", []).compactMap { $0["r"] as? Int }
    func row(_ w: Wallet) -> Int { db.queryRows("SELECT rowid AS r FROM Wallets WHERE uuid = ?;", [w.uuid])[0]["r"] as! Int }
    XCTAssertTrue(WalletService.relinkPlans("CurrencyBudgets", rows: rows, wallets: [row(nubank): row(wise)], db: db))
    XCTAssertEqual(wallets.budgetAmount(currency: BudgetKey.wallet(wise.uuid), month: january), 60_000)
    XCTAssertNil(wallets.budgetAmount(currency: BudgetKey.wallet(bradesco.uuid), month: january), "its wallet did not come along")
  }
}
