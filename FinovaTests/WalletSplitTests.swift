//
//  WalletSplitTests.swift
//  FinovaTests
//
//  Split an income across wallets: each part is an ordinary main → wallet transfer at the income's
//  rate, the income counts once, the legs stay out of spending and count as money out for
//  "follows income", a failed save writes nothing, and the parts follow the income's rate.
//

import XCTest

@testable import Finova

final class WalletSplitTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var txRepo: TransactionRepository!
  private var defaults: UserDefaults!
  private var suiteName: String!

  private var current: Int { Date().monthAnchor }
  private func day(_ d: Int) -> Date {
    Date.fromMonthAnchor(current).addingTimeInterval(TimeInterval((d - 1) * 86_400 + 43_200))
  }

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "split_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("FinovaSplit-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    txRepo = TransactionRepository(db: db)
    suiteName = "split-\(UUID().uuidString)"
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

  private func mainBalance() -> Int {
    db.fetchSingleInt("""
      SELECT COALESCE(SUM(CASE type WHEN 'income' THEN amount ELSE -amount END), 0) FROM Transactions
       WHERE (is_deleted IS NULL OR is_deleted = 0);
      """) ?? -1
  }

  /// A US$ 5.000 salary received in the main account at R$ 5,60 (R$ 28.000).
  private func addUSDSalary(on date: Date) throws -> Int {
    try txRepo.insertTransaction(TransactionModel(
      title: "Salary", category: TransactionCategory.salary.key, amount: 2_800_000, type: "income",
      dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    let id = try XCTUnwrap(db.fetchSingleInt("SELECT MAX(id) FROM Transactions;"))
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET fx_currency = 'USD', fx_amount = 500000 WHERE id = ?;", [id]))
    TransactionRepository.invalidateCache()
    return id
  }

  private func legSum() -> Int {
    db.fetchSingleInt("""
      SELECT COALESCE(SUM(amount), 0) FROM Transactions
       WHERE wallet_transfer_uuid IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
      """) ?? -1
  }

  /// Locks the US$ 5.000 salary at R$ 5,60 (as the lock pass does on payday).
  private func lockSalary(_ id: Int) -> ForeignAmount {
    let fx = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1, entryRateMicros: 5_600_000)
    XCTAssertTrue(db.updateForeign(transactionId: id, foreign: fx, amount: 2_800_000))
    TransactionRepository.invalidateCache()
    return fx
  }

  private func fxAmount(_ id: Int) -> Int? {
    db.fetchSingleInt("SELECT fx_amount FROM Transactions WHERE id = ?;", intBindings: [id])
  }

  // MARK: Leftover split parts (Arthur 2026-12-17)

  /// Arthur's July: "To BTG Internacional" rows stayed after their split income was gone. Only
  /// those go, and only when seen twice 10 minutes apart. A plain transfer, a plain expense named
  /// like a part, and a live split all stay.
  func testLeftoverSplitPartsGoOnlyOnASecondPassAndNothingTheUserMadeGoes() throws {
    WalletService.orphanRepairDeletes = true
    defer { WalletService.orphanRepairDeletes = false }
    var clock = Date()
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { clock })
    let btg = try wallets.createWallet(name: "BTG Internacional", currency: "USD", openingBalanceMinor: 0)
    let gone = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: gone, parts: [IncomeSplitPart(walletUuid: btg.uuid, sourceMinor: 50_000)])
    let kept = try addUSDSalary(on: day(3))
    try wallets.saveSplit(incomeId: kept, parts: [IncomeSplitPart(walletUuid: btg.uuid, sourceMinor: 50_000)])
    _ = try wallets.transfer(from: .main, to: .wallet(btg.uuid), sentMinor: 10_000, receivedMinor: 1_800, date: day(4))
    try txRepo.insertTransaction(TransactionModel(
      title: "To BTG Internacional", category: TransactionCategory.travel.key, amount: 280_293, type: "expense",
      dateTimestamp: Int(day(5).timeIntervalSince1970), budgetMonthDate: day(5).monthAnchor))
    let rowsBefore = db.fetchSingleInt("SELECT COUNT(*) FROM Transactions WHERE (is_deleted IS NULL OR is_deleted = 0);") ?? 0

    // The income goes on another phone; this phone gets the income's delete without its parts.
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [gone]))
    let orphans = wallets.orphanSplitLegs()
    XCTAssertEqual(orphans.count, 1, "only the dead income's part")

    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [], "first pass only marks it")
    clock = clock.addingTimeInterval(TimeInterval(WalletService.orphanConfirmSeconds - 5))
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [], "still too soon")
    clock = clock.addingTimeInterval(10)
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), orphans.map(\.id))

    XCTAssertTrue(wallets.orphanSplitLegs().isEmpty)
    XCTAssertEqual(db.fetchSingleInt("SELECT COUNT(*) FROM Transactions WHERE (is_deleted IS NULL OR is_deleted = 0);"),
                   rowsBefore - 2, "the income (deleted above) and its leftover leg; nothing else")
    XCTAssertEqual(db.fetchSingleInt("""
      SELECT COUNT(*) FROM WalletEntries WHERE is_deleted = 0 AND split_of_tx_id = ?;
      """, intBindings: [gone]), 0, "the part's wallet side goes too")
    XCTAssertFalse(wallets.splitEntries(incomeId: kept).isEmpty, "a live split stays")
  }

  /// The wallet side of a part was deleted and its main leg stayed: the leg goes. Another member's
  /// group row is left to that member's phones.
  func testALegWithoutItsWalletSideGoesUnlessItIsAnotherMembersRow() throws {
    WalletService.orphanRepairDeletes = true
    defer { WalletService.orphanRepairDeletes = false }
    var clock = Date()
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { clock })
    let btg = try wallets.createWallet(name: "BTG Internacional", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: btg.uuid, sourceMinor: 50_000)])
    XCTAssertTrue(db.runStatement("UPDATE WalletEntries SET is_deleted = 1 WHERE split_of_tx_id = ?;", [income]))
    let leg = try XCTUnwrap(wallets.orphanSplitLegs().first)

    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: [leg.id]), [])
    clock = clock.addingTimeInterval(TimeInterval(WalletService.orphanConfirmSeconds + 1))
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: [leg.id]), [], "not this phone's row")
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [], "a skipped leg was never marked")
    clock = clock.addingTimeInterval(TimeInterval(WalletService.orphanConfirmSeconds + 1))
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [leg.id])
  }

  /// Log-only (the default until Arthur approves deletes): a due leftover is found and kept.
  func testLogOnlyModeFindsALeftoverAndDeletesNothing() throws {
    XCTAssertFalse(WalletService.orphanRepairDeletes, "deletes are off by default")
    var clock = Date()
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults, now: { clock })
    let btg = try wallets.createWallet(name: "BTG Internacional", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: btg.uuid, sourceMinor: 50_000)])
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET is_deleted = 1 WHERE id = ?;", [income]))
    XCTAssertEqual(wallets.orphanSplitLegs().count, 1)
    let before = legSum()
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [])
    clock = clock.addingTimeInterval(TimeInterval(WalletService.orphanConfirmSeconds + 1))
    XCTAssertEqual(wallets.repairOrphanSplitLegs(skipping: []), [], "log-only: nothing removed")
    XCTAssertEqual(legSum(), before)
    XCTAssertEqual(wallets.orphanSplitLegs().count, 1, "still there for a later approved pass")
  }

  /// Arthur's bug (TestFlight 58): US$ 2.000 of the salary went to a USD wallet, US$ 3.000 stayed
  /// and the bank paid R$ 16.350,00 for them. The amount received is for that share only: the
  /// US$ 5.000 and the wallet's US$ 2.000 stay, and the main account keeps exactly R$ 16.350,00.
  func testAmountReceivedOnASplitIncomeIsOnlyForTheShareThatStayed() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    let fx = lockSalary(income)
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    XCTAssertEqual(mainBalance(), 1_680_000)  // US$ 3.000 × 5,60

    let parts = wallets.splitParts(incomeId: income).map(\.sourceMinor)
    XCTAssertEqual(parts, [200_000])
    let result = try XCTUnwrap(FxEditPlanner.received(
      old: fx, typedAmount: 1_635_000, appCurrency: "BRL", splitPartsMinor: parts))
    XCTAssertEqual(result.foreign?.amount, 500_000, "the whole US$ amount never changes")
    XCTAssertEqual(result.foreign?.rateMicros, 5_450_000, "R$ 16.350 / US$ 3.000")
    XCTAssertEqual(result.foreign?.isReceivedAmount, true)
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: result.foreign, amount: result.amount))
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: [income])

    XCTAssertEqual(fxAmount(income), 500_000)
    XCTAssertEqual(mainBalance(), 1_635_000, "the main account keeps exactly what the bank paid")
    let entries = wallets.splitEntries(incomeId: income)
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries.first?.amountMinor, 200_000, "the wallet still has its US$ 2.000")
    XCTAssertEqual(wallets.splitParts(incomeId: income).map(\.sourceMinor), [200_000])
  }

  /// An odd amount still leaves the typed value to the cent in the main account.
  func testAmountReceivedOnASplitIncomeIsExactToTheCent() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    let fx = lockSalary(income)
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 123_457)])
    let result = try XCTUnwrap(FxEditPlanner.received(
      old: fx, typedAmount: 2_012_345, appCurrency: "BRL", splitPartsMinor: [123_457]))
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: result.foreign, amount: result.amount))
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: [income])
    XCTAssertEqual(mainBalance(), 2_012_345)
    XCTAssertEqual(wallets.splitEntries(incomeId: income).first?.amountMinor, 123_457)
  }

  /// Two wallets (USD and EUR): the typed amount is for what stayed, and both parts keep their money.
  func testAmountReceivedWithTwoWalletsIsOnlyForTheShareThatStayed() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let eur = try wallets.createWallet(name: "Wise", currency: "EUR", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    let fx = lockSalary(income)
    try wallets.saveSplit(incomeId: income, parts: [
      IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 150_000),
      IncomeSplitPart(walletUuid: eur.uuid, sourceMinor: 100_000, rateMicros: 6_000_000),
    ])
    let parts = wallets.splitParts(incomeId: income).map(\.sourceMinor)
    XCTAssertEqual(parts.sorted(), [100_000, 150_000])
    let result = try XCTUnwrap(FxEditPlanner.received(
      old: fx, typedAmount: 1_362_500, appCurrency: "BRL", splitPartsMinor: parts))  // US$ 2.500 at 5,45
    XCTAssertEqual(result.foreign?.amount, 500_000)
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: result.foreign, amount: result.amount))
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: [income])

    XCTAssertEqual(mainBalance(), 1_362_500)
    XCTAssertEqual(wallets.splitParts(incomeId: income).map(\.sourceMinor).sorted(), [100_000, 150_000])
    XCTAssertEqual(wallets.splitEntries(incomeId: income).first { $0.walletUuid == usd.uuid }?.amountMinor, 150_000)
    // The EUR part is converted from its main leg, so its euros follow the share's rate a little.
    XCTAssertNotNil(wallets.splitEntries(incomeId: income).first { $0.walletUuid == eur.uuid })
  }

  /// A part edited AFTER the amount received: the main account keeps the bank's rate for what stays.
  func testSplitEditAfterAmountReceivedKeepsTheBanksRate() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    let fx = lockSalary(income)
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    let result = try XCTUnwrap(FxEditPlanner.received(
      old: fx, typedAmount: 1_635_000, appCurrency: "BRL", splitPartsMinor: [200_000]))
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: result.foreign, amount: result.amount))
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: [income])

    var part = try XCTUnwrap(wallets.splitParts(incomeId: income).first)
    part.sourceMinor = 100_000
    try wallets.saveSplit(incomeId: income, parts: [part])
    // US$ 4.000 stay, at the bank's R$ 5,45: R$ 21.800 (within a cent of rounding).
    XCTAssertEqual(Double(mainBalance()), 2_180_000, accuracy: 1)
    XCTAssertEqual(fxAmount(income), 500_000)
  }

  /// Arthur's real row (TestFlight 58): US$ 12.647,96, US$ 10.300 to BTG Internacional (USD), and
  /// R$ 13.393,54 typed for the US$ 2.347,96 that stayed. The old build stored the R$ as the whole
  /// row and US$ 1 = R$ 1,0589. The repair reads it again as the share's amount received.
  func testRepairOfAReceivedAmountSavedOnTheWholeSplitIncome() throws {
    let btg = try wallets.createWallet(name: "BTG Internacional", currency: "USD", openingBalanceMinor: 0)
    try txRepo.insertTransaction(TransactionModel(
      title: "Salary", category: TransactionCategory.salary.key, amount: 1_339_354, type: "income",
      dateTimestamp: Int(day(2).timeIntervalSince1970), budgetMonthDate: day(2).monthAnchor))
    let income = try XCTUnwrap(db.fetchSingleInt("SELECT MAX(id) FROM Transactions;"))
    let wholeRate = try XCTUnwrap(FxMath.impliedRateMicros(
      typedAmount: 1_339_354, fxAmount: 1_264_796, fxDigits: 2, baseDigits: 2))
    XCTAssertEqual(wholeRate, 1_058_949, "the wrong US$ 1 = R$ 1,0589")
    let bad = ForeignAmount(currency: "USD", amount: 1_264_796, rateMicros: wholeRate, lockedAt: 1,
                            entryRateMicros: 5_760_000, isReceivedAmount: true)
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: bad, amount: 1_339_354))
    TransactionRepository.invalidateCache()
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: btg.uuid, sourceMinor: 1_030_000)])
    XCTAssertEqual(mainBalance(), 248_637, "the bug: R$ 2.486,37 in the list")

    let parts = wallets.splitParts(incomeId: income).map(\.sourceMinor)
    let fixed = try XCTUnwrap(FxEditPlanner.repairReceivedOnSplit(
      foreign: bad, amount: 1_339_354, splitPartsMinor: parts, appCurrency: "BRL"))
    XCTAssertEqual(fixed.foreign?.amount, 1_264_796)
    let rate = try XCTUnwrap(fixed.foreign?.rateMicros)
    XCTAssertEqual(Double(rate) / 1_000_000, 5.7044, accuracy: 0.0001, "R$ 13.393,54 / US$ 2.347,96")
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: fixed.foreign, amount: fixed.amount))
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: [income])

    XCTAssertEqual(mainBalance(), 1_339_354, "the list shows R$ 13.393,54")
    XCTAssertEqual(wallets.splitEntries(incomeId: income).first?.amountMinor, 1_030_000, "BTG keeps US$ 10.300")
    XCTAssertEqual(fxAmount(income), 1_264_796)
    // Running it again changes nothing.
    XCTAssertNil(FxEditPlanner.repairReceivedOnSplit(
      foreign: try XCTUnwrap(fixed.foreign), amount: fixed.amount, splitPartsMinor: parts, appCurrency: "BRL"))
    // An amount received typed for the whole income (rate near the entry rate) is left alone.
    let whole = ForeignAmount(currency: "USD", amount: 1_264_796, rateMicros: 5_700_000, lockedAt: 1,
                              entryRateMicros: 5_760_000, isReceivedAmount: true)
    XCTAssertNil(FxEditPlanner.repairReceivedOnSplit(
      foreign: whole, amount: 7_209_337, splitPartsMinor: parts, appCurrency: "BRL"))
    // A row with no split is never touched.
    XCTAssertNil(FxEditPlanner.repairReceivedOnSplit(
      foreign: bad, amount: 1_339_354, splitPartsMinor: [], appCurrency: "BRL"))
  }

  /// The repair writes a group row only where this phone may edit it (owner or maker): a member's
  /// phone would be refused by the others, and the owner's phones would put the old value back.
  func testRepairRunsOnAGroupRowOnlyWhereThisPhoneMayEditIt() throws {
    let income = try addUSDSalary(on: day(2))
    XCTAssertTrue(ForeignCurrencyService.mayRepair(transactionId: income, db: db, requireRight: { _, _ in
      XCTFail("a personal row needs no right")
    }), "a personal row is always repaired")

    XCTAssertTrue(db.runStatement(
      "UPDATE Transactions SET shared_group_id = 'G1', created_by_uid = 'arthur' WHERE id = ?;", [income]))
    var asked: (GroupAction, String?)?
    XCTAssertTrue(ForeignCurrencyService.mayRepair(transactionId: income, db: db, requireRight: { action, group in
      asked = (action, group)
    }))
    XCTAssertEqual(asked?.0, .edit(.transactions, createdBy: "arthur"))
    XCTAssertEqual(asked?.1, "G1")
    XCTAssertFalse(ForeignCurrencyService.mayRepair(transactionId: income, db: db, requireRight: { action, group in
      throw GroupWriteDenied(action: action, denial: .noPermission, groupId: group ?? "")
    }), "a member who may not edit the row leaves it alone")
  }

  /// No split: the whole income is the share, so the typed amount is the whole row (as before).
  func testAmountReceivedWithoutASplitIsTheWholeIncome() throws {
    let income = try addUSDSalary(on: day(2))
    let fx = lockSalary(income)
    let result = try XCTUnwrap(FxEditPlanner.received(old: fx, typedAmount: 2_725_000, appCurrency: "BRL"))
    XCTAssertEqual(result.amount, 2_725_000)
    XCTAssertEqual(result.foreign?.amount, 500_000)
    XCTAssertEqual(result.foreign?.rateMicros, 5_450_000)
    let all = try XCTUnwrap(FxEditPlanner.received(
      old: fx, typedAmount: 2_725_000, appCurrency: "BRL", splitPartsMinor: [500_000]))
    XCTAssertEqual(all.amount, 2_725_000, "everything went to wallets: the value is for the whole income")
    XCTAssertNil(FxEditPlanner.received(
      old: fx, typedAmount: 2_725_000, appCurrency: "BRL", splitPartsMinor: [600_000]), "parts larger than the income")
  }

  // MARK: Final value typed at any time (Arthur 2026-12-31)

  private let live = ForeignAmount(currency: "USD", amount: 500_000, entryRateMicros: 5_600_000)

  func testAFinalValueTypedBeforePaydayLocksTheRow() throws {
    let result = try XCTUnwrap(FxEditPlanner.received(old: live, typedAmount: 2_725_000, appCurrency: "BRL", now: 77))
    let typed = try XCTUnwrap(result.foreign)
    XCTAssertEqual(result.amount, 2_725_000)
    XCTAssertEqual(typed.lockedAt, 77)
    XCTAssertTrue(typed.isReceivedAmount)
    let quote = FxQuote(base: "USD", quote: "BRL", date: "2026-12-31", rateMicros: 6_000_000)
    for payday in [1, 4_000_000_000] {
      XCTAssertNil(FxRowPlanner.plan(
        row: .init(id: 1, dateTimestamp: payday, amount: 2_725_000, foreign: typed), appCurrency: "BRL",
        today: "2026-12-31", latest: quote, historical: quote, now: 99), "no pass moves or locks it again")
    }
  }

  func testEditsKeepTheFinalValueToTheCent() throws {
    let old = ForeignAmount(currency: "USD", amount: 333_333, entryRateMicros: 5_600_000)
    let typed = try XCTUnwrap(FxEditPlanner.received(old: old, typedAmount: 1_812_347, appCurrency: "BRL"))
    let moved = FxEditPlanner.apply(
      old: typed.foreign, oldDate: Int(day(2).timeIntervalSince1970), newDate: Int(day(9).timeIntervalSince1970),
      currency: "USD", typedAmount: 333_333, appCurrency: "BRL", liveRateMicros: 6_000_000, liveRateDate: nil,
      oldAmount: typed.amount)
    XCTAssertEqual(moved?.amount, 1_812_347)
    XCTAssertEqual(moved?.foreign, typed.foreign, "another day keeps the typed value and its lock")
  }

  func testUseTheExchangeRateTakesTheFinalValueBack() throws {
    let typed = try XCTUnwrap(FxEditPlanner.received(old: live, typedAmount: 2_725_000, appCurrency: "BRL")?.foreign)
    let back = try XCTUnwrap(FxEditPlanner.followRateAgain(old: typed, appCurrency: "BRL", liveRateMicros: 6_000_000))
    XCTAssertEqual(back.amount, 3_000_000)
    XCTAssertEqual(back.foreign?.isLocked, false)
    XCTAssertEqual(back.foreign?.isReceivedAmount, false)
    XCTAssertNil(FxEditPlanner.followRateAgain(old: live, appCurrency: "BRL", liveRateMicros: 6_000_000))
  }

  func testAnAmountMovedByAnotherDeviceGoesBackToTheTypedValue() throws {
    let typed = try XCTUnwrap(FxEditPlanner.received(old: live, typedAmount: 2_725_000, appCurrency: "BRL")?.foreign)
    XCTAssertEqual(
      FxEditPlanner.repairMovedReceived(foreign: typed, amount: 3_000_000, appCurrency: "BRL")?.amount, 2_725_000)
    XCTAssertNil(FxEditPlanner.repairMovedReceived(foreign: typed, amount: 2_725_000, appCurrency: "BRL"))
    // A tiny rate (IDR) loses digits: that is no reason to touch the row.
    let idr = ForeignAmount(currency: "IDR", amount: 1_000_000_000, entryRateMicros: 330)
    let low = try XCTUnwrap(FxEditPlanner.received(old: idr, typedAmount: 333_333, appCurrency: "BRL"))
    XCTAssertNil(FxEditPlanner.repairMovedReceived(
      foreign: try XCTUnwrap(low.foreign), amount: low.amount, appCurrency: "BRL"))
  }

  func testAFinalValueOnASplitIncomeBeforePayday() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    let result = try XCTUnwrap(FxEditPlanner.received(
      old: live, typedAmount: 1_600_000, appCurrency: "BRL", splitPartsMinor: [200_000]))
    XCTAssertTrue(db.updateForeign(transactionId: income, foreign: result.foreign, amount: result.amount))
    wallets.resyncSplits(incomeIds: [income])
    XCTAssertEqual(result.amount - legSum(), 1_600_000, "the share that stayed is worth what was typed")
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 200_000)
  }

  func testAFinalValueOnAWalletIncome() throws {
    let eur = try wallets.createWallet(name: "Wise", currency: "EUR", openingBalanceMinor: 0)
    let e = try wallets.addEntry(
      walletUuid: eur.uuid, kind: .income, amountMinor: 100_000, date: day(9), title: "Pay", category: nil,
      rateMicros: 6_000_000, counterAmountMinor: 600_000)
    XCTAssertFalse(e.hasFinalValue)
    try wallets.setFinalValue(uuid: e.uuid, mainMinor: 580_000)
    var now = try XCTUnwrap(wallets.entry(uuid: e.uuid))
    XCTAssertTrue(now.hasFinalValue)
    XCTAssertEqual(now.counterAmountMinor, 580_000)
    XCTAssertEqual(now.amountMinor, 100_000, "the wallet balance does not move")
    try wallets.updateEntry(uuid: e.uuid, amountMinor: 100_000, date: day(12), title: "Pay 2", category: nil)
    XCTAssertEqual(wallets.entry(uuid: e.uuid)?.counterAmountMinor, 580_000, "a new day or name keeps it")
    try wallets.updateEntry(uuid: e.uuid, amountMinor: 200_000, date: day(12), title: "Pay 2", category: nil)
    XCTAssertEqual(wallets.entry(uuid: e.uuid)?.counterAmountMinor, 1_160_000, "a new amount keeps its rate")
    try wallets.setFinalValue(uuid: e.uuid, mainMinor: nil)
    now = try XCTUnwrap(wallets.entry(uuid: e.uuid))
    XCTAssertFalse(now.hasFinalValue)
    XCTAssertEqual(now.counterAmountMinor, 1_200_000)
  }

  func testSameCurrencyPartMovesAtTheIncomeRateWithNoCosts() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))

    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 200_000, "US$ 2.000 arrive whole")
    XCTAssertEqual(legSum(), 1_120_000, "US$ 2.000 × 5,60 leave the main balance")
    XCTAssertEqual(mainBalance(), 2_800_000 - 1_120_000, "the main account keeps the rest")
    XCTAssertEqual(db.fetchSingleInt("SELECT amount FROM Transactions WHERE id = ?;", intBinding: income), 2_800_000,
                   "the income itself stays whole: it counts once")
    let entry = try XCTUnwrap(wallets.splitEntries(incomeId: income).first)
    XCTAssertEqual(entry.splitOfTransactionId, income)
    XCTAssertNil(entry.costs, "no fee, IOF or spread when nothing is converted")
    XCTAssertEqual(wallets.splitParts(incomeId: income).first?.sourceMinor, 200_000)
    XCTAssertEqual(wallets.splitIncomeIds(), [income])
  }

  func testConvertedPartUsesItsRateAndFee() throws {
    let eur = try wallets.createWallet(name: "Wise", currency: "EUR", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    let part = IncomeSplitPart(walletUuid: eur.uuid, sourceMinor: 50_000, rateMicros: 6_000_000, feeMinor: 100)

    try wallets.saveSplit(incomeId: income, parts: [part])

    let expected = WalletCostMath.quote(
      sentMinor: 280_000, mainToWallet: true, marketRateMicros: 6_000_000,
      costs: WalletCosts(fixedFeeMinor: 100, fixedFeeCurrency: "EUR"), walletCurrency: "EUR", mainCurrency: "BRL")
    XCTAssertEqual(legSum(), 280_000, "US$ 500 × 5,60")
    XCTAssertEqual(wallets.balance(walletUuid: eur.uuid), expected.netReceivedMinor)
    XCTAssertEqual(wallets.splitParts(incomeId: income).first?.sourceMinor, 50_000, "the part is kept in US$")
  }

  /// A converted part (like the BTG one) when the income's rate moves: its transfer is updated where
  /// it is, and every amount matches a fresh quote at the new rate.
  func testRepricedConvertedPartKeepsItsTransfer() throws {
    let eur = try wallets.createWallet(name: "Wise", currency: "EUR", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [
      IncomeSplitPart(walletUuid: eur.uuid, sourceMinor: 50_000, rateMicros: 6_000_000, feeMinor: 100)])
    let before = wallets.splitParts(incomeId: income).map(\.transferUuid)

    XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 2750000 WHERE id = ?;", [income]))  // 5,50
    wallets.resyncSplits(incomeIds: [income])

    let expected = WalletCostMath.quote(
      sentMinor: 275_000, mainToWallet: true, marketRateMicros: 6_000_000,
      costs: WalletCosts(fixedFeeMinor: 100, fixedFeeCurrency: "EUR"), walletCurrency: "EUR", mainCurrency: "BRL")
    XCTAssertEqual(wallets.splitParts(incomeId: income).map(\.transferUuid), before, "same transfer")
    XCTAssertEqual(db.queryRows("SELECT 1 AS k FROM WalletEntries WHERE is_deleted = 1;", []).count, 0)
    XCTAssertEqual(db.queryRows("SELECT 1 AS k FROM Transactions WHERE is_deleted = 1;", []).count, 0)
    XCTAssertEqual(legSum(), 275_000, "US$ 500 × 5,50")
    let entry = try XCTUnwrap(wallets.splitEntries(incomeId: income).first)
    XCTAssertEqual(entry.amountMinor, expected.netReceivedMinor)
    XCTAssertEqual(entry.counterAmountMinor, 275_000)
    XCTAssertEqual(entry.feeMainMinor, expected.feeMainMinor)
    XCTAssertEqual(entry.iofMainMinor, expected.iofMainMinor)
    XCTAssertEqual(entry.marketRateMicros, 6_000_000)
    XCTAssertEqual(entry.rateMicros, FxMath.impliedRateMicros(
      typedAmount: 275_000, fxAmount: expected.netReceivedMinor, fxDigits: 2, baseDigits: 2))
    XCTAssertEqual(wallets.balance(walletUuid: eur.uuid), expected.netReceivedMinor)
  }

  /// The legs of a split never count as spending, and they count as money out for "follows income".
  func testSplitLegsAreNotSpendingAndAreOutflowForFollowsIncome() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try txRepo.insertTransaction(TransactionModel(
      title: "Market", category: TransactionCategory.market.key, amount: 30_000, type: "expense",
      dateTimestamp: Int(day(3).timeIntervalSince1970), budgetMonthDate: current))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    TransactionRepository.invalidateCache()

    let used = txRepo.fetchAllTransactions()
      .excludingStatementPayments(txRepo.statementPaymentDebitIds())
      .filter { $0.type == .expense && $0.budgetMonthDate == current }
      .reduce(0) { $0 + $1.amount }
    XCTAssertEqual(used, 30_000, "only the market expense is spending")

    let follows = BudgetFollowsIncomeService(
      defaults: defaults, budgetRepo: BudgetRepository(db: db), transactionRepo: txRepo, db: db,
      userKey: { "test" })
    XCTAssertEqual(follows.walletTransfersOutByMonth()[current], 1_120_000)
  }

  /// One part that cannot be priced stops the whole save before anything is written.
  func testAFailedPartWritesNothing() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))

    XCTAssertThrowsError(try wallets.saveSplit(incomeId: income, parts: [
      IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000),
      IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 0),
    ]))
    XCTAssertEqual(db.fetchSingleInt("SELECT COUNT(*) FROM WalletEntries;"), 0)
    XCTAssertEqual(legSum(), 0)
  }

  /// Saving the same parts again keeps the same transfers (nothing is rewritten).
  func testUnchangedSaveKeepsTheTransfers() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    let before = wallets.splitParts(incomeId: income)

    try wallets.saveSplit(incomeId: income, parts: before)

    XCTAssertEqual(wallets.splitParts(incomeId: income).map(\.transferUuid), before.map(\.transferUuid))
  }

  /// The income's rate locks at a new value: the part's main leg follows it; the wallet side stays.
  func testResyncFollowsTheIncomeRate() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    let before = wallets.splitParts(incomeId: income).map(\.transferUuid)
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 2750000 WHERE id = ?;", [income]))  // 5,50
    wallets.resyncSplits(incomeIds: [income])

    XCTAssertEqual(legSum(), 1_100_000, "US$ 2.000 × 5,50")
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 200_000)
    XCTAssertEqual(wallets.splitEntries(incomeId: income).count, 1, "the old part was replaced, not duplicated")
    // Updated where it is: two devices that both reprice edit the same rows, so sync keeps one.
    XCTAssertEqual(wallets.splitParts(incomeId: income).map(\.transferUuid), before, "same transfer")
    XCTAssertEqual(db.queryRows("SELECT 1 AS k FROM WalletEntries WHERE is_deleted = 1;", []).count, 0,
                   "no deleted copy left behind")
    let entry = try XCTUnwrap(wallets.splitEntries(incomeId: income).first)
    XCTAssertEqual(entry.counterAmountMinor, 1_100_000, "the wallet side knows the new main amount")
  }

  /// The income moves to another day: its parts move with it.
  func testMovedIncomeMovesItsParts() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])
    let oldDate = Int(day(2).timeIntervalSince1970)
    let newDate = Int(day(5).timeIntervalSince1970)
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET date = ? WHERE id = ?;", [newDate, income]))

    try wallets.saveSplit(incomeId: income, parts: wallets.splitParts(incomeId: income), previousDate: oldDate)

    let entry = try XCTUnwrap(wallets.splitEntries(incomeId: income).first)
    XCTAssertEqual(entry.date, newDate)
    XCTAssertEqual(wallets.splitEntries(incomeId: income).count, 1)
  }

  func testRemovingAPartDeletesItsTransfer() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    try wallets.saveSplit(incomeId: income, parts: [])

    XCTAssertEqual(legSum(), 0)
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 0)
  }

  func testDeletingTheIncomeWithItsParts() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    try wallets.releaseSplit(incomeId: income, deleteParts: true)

    XCTAssertEqual(legSum(), 0)
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 0)
  }

  func testDeletingOnlyTheIncomeKeepsThePartsAsTransfers() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    try wallets.releaseSplit(incomeId: income, deleteParts: false)

    XCTAssertEqual(legSum(), 1_120_000, "the transfer stays")
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 200_000)
    XCTAssertTrue(wallets.splitEntries(incomeId: income).isEmpty, "no longer linked")
  }

  /// A recurring salary split for "this and future": the edited month and every later month get
  /// the same parts; earlier months and the series placeholder get none.
  func testSeriesSplitCopiesThePartsToLaterMonths() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let parent = try addUSDSalary(on: day(2))
    let march = try addUSDSalary(on: day(3))
    let april = try addUSDSalary(on: day(4))
    let may = try addUSDSalary(on: day(5))
    for (row, period) in [(march, 3), (april, 4), (may, 5)] {
      XCTAssertTrue(db.runStatement(
        "UPDATE Transactions SET parent_transaction_id = ?, series_period = ? WHERE id = ?;", [parent, period, row]))
    }

    try wallets.applySplitToSeries(
      editedIncomeId: april, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 100_000)], futureOnly: true)

    XCTAssertTrue(wallets.splitEntries(incomeId: march).isEmpty, "an earlier month is not touched")
    XCTAssertEqual(wallets.splitEntries(incomeId: april).count, 1)
    XCTAssertEqual(wallets.splitEntries(incomeId: may).count, 1)
    XCTAssertTrue(wallets.splitEntries(incomeId: parent).isEmpty, "the series placeholder never gets parts")
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 200_000, "US$ 1.000 in April and in May")

    try wallets.applySplitToSeries(
      editedIncomeId: april, parts: wallets.splitParts(incomeId: april), futureOnly: false)
    XCTAssertEqual(wallets.splitEntries(incomeId: march).count, 1, "all months now")
    XCTAssertEqual(wallets.splitEntries(incomeId: may).count, 1, "May was replaced, not doubled")
  }

  private func makeSeries() throws -> (parent: Int, months: [Int]) {
    let parent = try addUSDSalary(on: day(2))
    var months: [Int] = []
    for period in 3...5 {
      let row = try addUSDSalary(on: day(period))
      XCTAssertTrue(db.runStatement(
        "UPDATE Transactions SET parent_transaction_id = ?, series_period = ? WHERE id = ?;", [parent, period, row]))
      months.append(row)
    }
    return (parent, months)
  }

  /// Saving the series with no parts takes the split out of every month in scope.
  func testSeriesSplitWithNoPartsRemovesItEverywhere() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let series = try makeSeries()
    try wallets.applySplitToSeries(
      editedIncomeId: series.months[0], parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 100_000)], futureOnly: false)
    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 300_000)

    try wallets.applySplitToSeries(editedIncomeId: series.months[0], parts: [], futureOnly: false)

    XCTAssertEqual(wallets.balance(walletUuid: usd.uuid), 0)
    XCTAssertEqual(legSum(), 0)
  }

  /// One month whose income is smaller than the parts stops the whole series: nothing is written.
  func testSeriesSplitLargerThanOneMonthWritesNothing() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let series = try makeSeries()
    XCTAssertTrue(db.runStatement("UPDATE Transactions SET fx_amount = 50000 WHERE id = ?;", [series.months[2]]))  // US$ 500

    XCTAssertThrowsError(try wallets.applySplitToSeries(
      editedIncomeId: series.months[0], parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 100_000)], futureOnly: false))

    XCTAssertEqual(db.fetchSingleInt("SELECT COUNT(*) FROM WalletEntries;"), 0)
    XCTAssertEqual(legSum(), 0)
  }

  /// The main list shows a split income at the part that stayed, in reais and in its currency, so
  /// sums of listed rows agree with the balance. The stored row stays whole.
  func testMainListShowsOnlyThePartThatStayed() throws {
    let usd = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let income = try addUSDSalary(on: day(2))
    try wallets.saveSplit(incomeId: income, parts: [IncomeSplitPart(walletUuid: usd.uuid, sourceMinor: 200_000)])

    let totals = wallets.splitTotals()
    XCTAssertEqual(totals[income]?.mainMinor, 1_120_000)
    XCTAssertEqual(totals[income]?.sourceMinor, 200_000)

    TransactionRepository.invalidateCache()
    let stored = try XCTUnwrap(txRepo.fetchAllTransactions().first { $0.id == income })
      .withForeign(ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1))
    XCTAssertEqual(stored.foreign?.amount, 500_000, "fixture: the stored income is US$ 5.000")
    let listed = stored.keepingSplitRest(mainMinor: 1_120_000, sourceMinor: 200_000)
    XCTAssertEqual(listed.amount, 1_680_000, "R$ 28.000 − R$ 11.200")
    XCTAssertEqual(listed.foreign?.amount, 300_000, "US$ 5.000 − US$ 2.000")
    XCTAssertEqual(listed.amount, mainBalance(), "the listed income equals what the main account kept")
    XCTAssertEqual(stored.amount, 2_800_000, "the stored row is not changed")
  }

  /// The migration adds the two split columns to an existing wallet database.
  func testMigrationAddsTheSplitColumns() {
    let columns = db.queryRows("PRAGMA table_info(WalletEntries);", []).compactMap { $0["name"] as? String }
    XCTAssertTrue(columns.contains("split_of_tx_id"))
    XCTAssertTrue(columns.contains("split_source_minor"))
  }
}
