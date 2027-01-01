//
//  PlanSplitTests.swift
//  FinovaTests
//
//  The form that splits a total between the accounts: sliders, typed amounts, presets and saving.
//  The preset cases are the ones every app checks (all-wallets/sample.json "presets").
//

import XCTest

@testable import Finova

final class PlanSplitTests: XCTestCase {
  private func part(
    _ key: String, _ amount: Int = 0, currency: String = "BRL", rate: Int? = nil, accounts: [String]? = nil
  ) -> PlanSplit.Part {
    PlanSplit.Part(
      key: key, name: key, currency: currency, rate: rate, accounts: accounts ?? [key], spent: 0, stored: amount,
      amount: amount)
  }
  private func split(_ total: Int, _ parts: [PlanSplit.Part]) -> PlanSplit {
    PlanSplit(mainCurrency: "BRL", storedTotal: total, parts: parts)
  }
  private func three(_ total: Int = 200_000, _ a: Int = 0, _ b: Int = 0, _ c: Int = 0) -> PlanSplit {
    split(total, [part("main", a), part("n", b), part("b", c)])
  }

  // MARK: Sliders

  func testWhatOneTakesLowersTheMaximumOfTheOthers() {
    var s = three()
    XCTAssertEqual([0, 1, 2].map(s.maximum), [200_000, 200_000, 200_000])
    s.slide(0, to: 120_300)
    XCTAssertEqual(s.parts[0].amount, 120_000, "round steps of 10.00")
    s.slide(1, to: 50_000)
    XCTAssertEqual([0, 1, 2].map(s.maximum), [150_000, 80_000, 30_000])
    XCTAssertEqual(s.notInAWallet, 30_000)
    s.slide(2, to: 200_000)
    XCTAssertEqual(s.parts[2].amount, 30_000)
    XCTAssertEqual(s.notInAWallet, 0)
  }

  func testTheEndOfASliderIsExactlyWhatWasLeft() {
    var s = three(200_055)
    s.slide(0, to: 200_000)
    XCTAssertEqual(s.parts[0].amount, 200_055)
  }

  func testATypedAmountThatDoesNotFitOffersABiggerTotal() {
    var s = three(200_000, 120_000, 50_000, 30_000)
    XCTAssertEqual(s.type(1, amount: 90_000), 240_000)
    XCTAssertEqual(s.parts[1].amount, 50_000)
    s.setTotal(240_000)
    XCTAssertNil(s.type(1, amount: 90_000))
    XCTAssertEqual(s.sum, 240_000)
    s.setTotal(100_000)
    XCTAssertEqual(s.total, 240_000, "never under the parts")
  }

  func testWithoutATotalThePartsAddUp() {
    var s = three(0, 10_000)
    XCTAssertFalse(s.hasSliders)
    XCTAssertNil(s.type(1, amount: 25_050))
    XCTAssertEqual(s.total, 35_050)
    XCTAssertEqual(s.changes.map(\.key), ["n"])
  }

  func testAnotherCurrencyNeverPassesTheMaximum() {
    var s = split(100_000, [part("main"), part("w", currency: "USD", rate: 5_430_000)])
    s.slide(1, to: 100_000)
    XCTAssertLessThanOrEqual(s.sum, 100_000)
    XCTAssertEqual(s.parts[1].amount, 18_416)
    XCTAssertEqual(s.sum, 99_999)
  }

  // MARK: Presets

  func testPresetsGiveTheWholeTotal() {
    let s = three(0)
    XCTAssertEqual(s.amounts(for: .none, total: 100_000), [0, 0, 0])
    XCTAssertEqual(s.amounts(for: .one("n"), total: 100_000), [0, 100_000, 0])
    XCTAssertEqual(s.amounts(for: .equal, total: 100_000), [33_334, 33_333, 33_333])
    XCTAssertEqual(s.amounts(for: .equal, total: 100_001), [33_334, 33_334, 33_333])
    XCTAssertEqual(s.amounts(for: .percent(["main": 50, "n": 30, "b": 20]), total: 100_001), [50_001, 30_000, 20_000])
    XCTAssertEqual(s.amounts(for: .percent(["main": 50, "n": 30]), total: 100_000), [50_000, 30_000, 0])
    XCTAssertEqual(s.amounts(for: .percent(["gone": 40, "n": 60]), total: 100_000), [0, 60_000, 0])
  }

  func testPresetsWithADollarWalletAndASharedBudget() {
    let usd = split(0, [part("main"), part("w", currency: "USD", rate: 5_400_000)])
    XCTAssertEqual(usd.amounts(for: .equal, total: 100_000), [50_001, 9_259])
    let noRate = split(0, [part("main"), part("w", currency: "USD")])
    XCTAssertEqual(noRate.amounts(for: .equal, total: 100_000), [50_000, 0])
    let shared = split(0, [part("main"), part("BRL+wallets", accounts: ["n", "b"])])
    XCTAssertEqual(shared.amounts(for: .equal, total: 90_000), [30_000, 60_000])
    XCTAssertEqual(shared.amounts(for: .one("b"), total: 90_000), [0, 90_000])
  }

  func testASplitMadeByHandDoesNotFollowThePreset() {
    XCTAssertTrue(three(100_000, 33_334, 33_333, 33_333).follows(.equal))
    XCTAssertTrue(three(100_000, 50_000, 50_000, 0).follows(.equal), "the third wallet came later")
    XCTAssertFalse(three(100_000, 60_000, 40_000, 0).follows(.equal))
    XCTAssertTrue(three(100_000).follows(.none))
    XCTAssertFalse(three(100_000, 10_000).follows(.none))
  }

  func testThePresetAsText() {
    for preset in [SplitPreset.none, .one("main"), .equal, .percent(["main": 60, "n": 40])] {
      XCTAssertEqual(SplitPreset(text: preset.text), preset)
    }
    XCTAssertEqual(SplitPreset.percent(["n": 40, "main": 60]).text, "percent:main=60,n=40")
    XCTAssertEqual(SplitPreset(text: "percent:main=80,n=40"), .none)
    XCTAssertEqual(SplitPreset(text: "later"), .none)
    XCTAssertEqual(three(300_000, 100_000, 100_000, 100_000).percents.values.reduce(0, +), 100)
    XCTAssertEqual(three(100_000, 60_000, 40_000).percents, ["main": 60, "n": 40])
  }

  // MARK: Saving

  private var db: DBHelper!
  private var path: URL!
  private var service: WalletService!
  private var suite: String!
  private let groceries = TransactionCategory.stored("groceries")!

  private func open() throws -> [String] {
    UIDUserDefaultsManager.shared.currentUserUID = "split_\(UUID().uuidString)"
    path = FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID().uuidString).sqlite")
    db = DBHelper(path: path)
    suite = UUID().uuidString
    service = WalletService(
      db: db, mainCurrency: { "BRL" }, defaults: UserDefaults(suiteName: suite)!, now: { [unowned self] in self.date(1) })
    addTeardownBlock { [path, suite] in
      for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path!.path + end)) }
      UserDefaults().removePersistentDomain(forName: suite!)
      UIDUserDefaultsManager.shared.signOut()
    }
    return try ["Nubank", "Bradesco"].map {
      try service.createWallet(name: $0, currency: "BRL", openingBalanceMinor: 0).uuid
    }
  }
  private func date(_ month: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: 2027, month: month, day: 15, hour: 12))!
  }
  private func anchor(_ month: Int) -> Int { date(month).monthAnchor }
  private func amounts(_ key: String, _ months: ClosedRange<Int> = 1...5) -> [Int] {
    months.map { m in
      service.categoryLines(currency: key, month: anchor(m)).first { $0.categoryKey == "groceries" }?.allocated ?? 0
    }
  }
  private func form(_ month: Int = 1) -> PlanSplit {
    service.planSplit(.category(groceries), month: anchor(month), main: AllWallets.MainMonth(), rate: { _ in nil })
  }
  private func save(_ s: PlanSplit, _ month: Int = 1, _ reach: PlanReach, changed: Bool = false) throws {
    try service.save(s, .category(groceries), month: anchor(month), reach: reach, repeatChanged: changed)
  }

  func testATotalAndItsPartsAreSavedTogether() throws {
    let ids = try open(), nubank = BudgetKey.wallet(ids[0]), bradesco = BudgetKey.wallet(ids[1])
    var s = form()
    XCTAssertEqual(s.parts.map(\.key), ["BRL", nubank, bradesco])
    s.setTotal(200_000)
    try save(s, 1, .repeating(.everyMonth))
    XCTAssertEqual(amounts(BudgetKey.total), [200_000, 200_000, 200_000, 200_000, 200_000])
    XCTAssertEqual(amounts(nubank), [0, 0, 0, 0, 0])

    s = form()
    s.type(1, amount: 50_000)
    try save(s, 1, .repeating(.everyMonth))
    XCTAssertEqual(amounts(nubank), [50_000, 50_000, 50_000, 50_000, 50_000])

    // One month: the others stay.
    s = form(3)
    s.type(1, amount: 70_000)
    s.type(2, amount: 20_000)
    try save(s, 3, .onlyThisMonth)
    XCTAssertEqual(amounts(nubank), [50_000, 50_000, 70_000, 50_000, 50_000])
    XCTAssertEqual(amounts(bradesco), [0, 0, 20_000, 0, 0])

    // Another repeat is for the total and the parts, also those whose amount did not change.
    let twoMonths = RepeatPattern(every: 2, days: [.day(1)])
    s = form()
    try save(s, 1, .repeating(twoMonths), changed: true)
    XCTAssertEqual(amounts(BudgetKey.total), [200_000, 0, 200_000, 0, 200_000])
    XCTAssertEqual(amounts(nubank)[0...1], [50_000, 0])
    XCTAssertEqual(service.planReach(.category(groceries), month: anchor(1), split: form()), .repeating(twoMonths))

    // Without an amount it ends.
    s = form()
    s.setTotal(0)
    s.type(1, amount: 0)
    try save(s, 1, .repeating(twoMonths))
    XCTAssertEqual(amounts(BudgetKey.total), [0, 0, 0, 0, 0])
  }

  func testALimitForOneMonthPutsTheOldOneBack() throws {
    let key = BudgetKey.wallet(try open()[0])
    func limits() -> [Int] { (1...4).map { service.budgetAmount(currency: key, month: anchor($0)) ?? 0 } }
    func set(_ amount: Int, _ month: Int, _ reach: PlanReach) throws {
      var s = service.planSplit(.limit, month: anchor(month), main: AllWallets.MainMonth(), rate: { _ in nil })
      s.type(1, amount: amount)
      try service.save(s, .limit, month: anchor(month), reach: reach, repeatChanged: false)
    }
    try set(60_000, 1, .repeating(.everyMonth))
    try set(80_000, 2, .onlyThisMonth)
    XCTAssertEqual(limits(), [60_000, 80_000, 60_000, 60_000])
    try set(50_000, 1, .repeating(.everyMonth))
    XCTAssertEqual(limits(), [50_000, 50_000, 50_000, 50_000])
  }

  func testThePresetIsRememberedAndFindsWhatNobodySplitByHand() throws {
    let ids = try open()
    XCTAssertEqual(service.splitPreset, .none)
    service.setSplitPreset(.one(ids[0]))
    XCTAssertEqual(service.splitPreset, .one(ids[0]))
    try service.createAllocation(
      currency: BudgetKey.total, month: anchor(1), categoryKey: "groceries", amount: 90_000, isRecurring: true)
    func following(_ preset: SplitPreset) -> [PlanSplit.Subject] {
      service.totalsFollowing(preset, month: anchor(1), main: AllWallets.MainMonth(), rate: { _ in nil })
    }
    XCTAssertEqual(following(.none), [.category(groceries)])
    XCTAssertEqual(following(.equal), [])
    // Another amount later: a change from January on would write over it.
    try service.createAllocation(
      currency: BudgetKey.total, month: anchor(3), categoryKey: "groceries", amount: 70_000, isRecurring: false, overwrite: true)
    XCTAssertEqual(following(.none), [])
    try service.deleteWallet(uuid: ids[0])
    XCTAssertEqual(service.splitPreset, .none)
  }
}
