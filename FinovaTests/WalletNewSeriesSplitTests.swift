//
//  WalletNewSeriesSplitTests.swift
//  FinovaTests
//
//  "Dividir entre carteiras" when a repeating or installment income is CREATED (Arthur
//  2026-12-18): the add sheet saves the series, then `applySplitToNewSeries` gives every month its
//  parts. Months the rolling top-up adds later copy the parts of the month before them.
//

import XCTest

@testable import Finova

final class WalletNewSeriesSplitTests: XCTestCase {
  private var transactionRepo: TransactionRepository!
  private var addViewModel: AddTransactionModalViewModel!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "new_series_split_\(UUID().uuidString)"
    transactionRepo = TransactionRepository()
    addViewModel = AddTransactionModalViewModel(transactionRepo: transactionRepo)
    transactionRepo.clearAllTransactionsForTesting()
    suiteName = "new-series-split-\(UUID().uuidString)"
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

  private func startDate() -> String {
    DateFormatter.fullDateFormatter.string(from: Calendar.current.date(byAdding: .month, value: -1, to: Date())!)
  }

  /// A new US$ 5.000 repeating salary with a US$ 1.000 part: the sheet saves the series, then
  /// every generated month gets the part.
  private func newSplitSalary() throws -> (wallet: Wallet, parts: [IncomeSplitPart]) {
    let wallet = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let before = wallets.lastTransactionId()
    let foreign = ForeignAmount(currency: "USD", amount: 500_000, rateMicros: 5_600_000, lockedAt: 1)
    let result = addViewModel.addTransaction(
      title: "Salary", amount: 2_800_000, dateString: startDate(),
      categoryKey: TransactionCategory.salary.key, typeRaw: "income", isRecurring: true, foreign: foreign)
    guard case .success = result else { throw XCTSkip("series not created: \(result)") }
    let parts = [IncomeSplitPart(walletUuid: wallet.uuid, sourceMinor: 100_000)]
    try wallets.applySplitToNewSeries(title: "Salary", installments: false, createdAfter: before, parts: parts)
    return (wallet, parts)
  }

  func testANewRepeatingIncomeGetsItsPartsInEveryMonth() throws {
    let (wallet, _) = try newSplitSalary()
    let months = incomeRows("Salary")
    XCTAssertGreaterThan(months.count, 3)
    let split = wallets.splitIncomeIds()
    XCTAssertEqual(split, Set(months.compactMap(\.id)), "every month has its part")
    for id in split { XCTAssertEqual(wallets.splitEntries(incomeId: id).count, 1) }
    XCTAssertEqual(wallets.balance(walletUuid: wallet.uuid), 100_000 * months.count, "the wallet holds one part a month")
  }

  func testDeletingThisAndFutureTakesThoseMonthsParts() throws {
    let (wallet, _) = try newSplitSalary()
    let months = incomeRows("Salary").sorted { $0.dateTimestamp < $1.dateTimestamp }
    let third = try XCTUnwrap(months.dropFirst(2).first?.id)
    try transactionRepo.deleteTransactionWithOption(id: third, option: .futureOnly)

    let remaining = Set(incomeRows("Salary").compactMap(\.id))
    let split = wallets.splitIncomeIds()
    XCTAssertEqual(split, remaining, "the kept months keep their parts, the deleted ones lost them")
    XCTAssertEqual(remaining.count, 2)
    XCTAssertEqual(wallets.balance(walletUuid: wallet.uuid), 100_000 * remaining.count, "the balance matches")
    XCTAssertEqual(DBHelper.shared.fetchSingleInt("""
      SELECT COUNT(*) FROM WalletEntries e JOIN Transactions i ON i.id = e.split_of_tx_id
       WHERE e.is_deleted = 0 AND i.is_deleted = 1;
      """), 0, "no part is left for a deleted month")
  }

  /// A month the top-up makes later copies the parts of the month before it.
  func testAMonthMadeLaterCopiesThePartsOfTheMonthBefore() throws {
    let (wallet, _) = try newSplitSalary()
    let months = incomeRows("Salary").sorted { $0.dateTimestamp < $1.dateTimestamp }
    let last = try XCTUnwrap(months.last?.id)
    // Make the last month look new: no parts yet.
    try wallets.releaseSplit(incomeId: last, deleteParts: true)
    XCTAssertTrue(wallets.splitEntries(incomeId: last).isEmpty)

    XCTAssertEqual(wallets.copySplitToNewMonths(ids: [last]), [last])
    XCTAssertEqual(wallets.splitParts(incomeId: last).map(\.sourceMinor), [100_000])
    XCTAssertEqual(wallets.balance(walletUuid: wallet.uuid), 100_000 * months.count)

    // A month that already has parts is left alone.
    XCTAssertEqual(wallets.copySplitToNewMonths(ids: [last]), [])
    XCTAssertEqual(wallets.splitEntries(incomeId: last).count, 1)
  }

  func testASeriesWithoutPartsStaysWithoutParts() throws {
    _ = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let result = addViewModel.addTransaction(
      title: "Rent", amount: 300_000, dateString: startDate(),
      categoryKey: TransactionCategory.salary.key, typeRaw: "income", isRecurring: true)
    guard case .success = result else { return XCTFail("series not created: \(result)") }
    let ids = incomeRows("Rent").compactMap(\.id)
    XCTAssertEqual(wallets.copySplitToNewMonths(ids: ids), [])
    XCTAssertTrue(wallets.splitIncomeIds().isEmpty)
  }

  /// R$ 1.000 in 4 installments, R$ 50 of each to a USD wallet: all 4 installments get the part.
  func testANewInstallmentIncomeGetsItsPartsInEveryInstallment() throws {
    let wallet = try wallets.createWallet(name: "Higlobe", currency: "USD", openingBalanceMinor: 0)
    let before = wallets.lastTransactionId()
    let data = InstallmentTransactionData(
      title: "Freelance", totalAmount: 100_000, date: startDate(),
      category: TransactionCategory.salary.key, transactionType: "income", installments: 4)
    guard case .success = addViewModel.addTransactionWithInstallments(data) else {
      return XCTFail("installments not created")
    }
    let parts = [IncomeSplitPart(walletUuid: wallet.uuid, sourceMinor: 5_000, rateMicros: 5_000_000)]
    try wallets.applySplitToNewSeries(title: "Freelance", installments: true, createdAfter: before, parts: parts)

    let installments = incomeRows("Freelance")
    XCTAssertEqual(installments.count, 4)
    XCTAssertEqual(wallets.splitIncomeIds(), Set(installments.compactMap(\.id)), "every installment has its part")
    XCTAssertEqual(wallets.balance(walletUuid: wallet.uuid), 1_000 * 4, "R$ 50 at 5,00 is US$ 10 a month")
  }

  func testTheSplitAmountOfOneMonth() {
    XCTAssertEqual(AddTransactionModalView.splitPerMonth(total: 100_000, installments: nil), 100_000)
    XCTAssertEqual(AddTransactionModalView.splitPerMonth(total: 100_000, installments: 1), 100_000)
    XCTAssertEqual(AddTransactionModalView.splitPerMonth(total: 100_001, installments: 4), 25_000)
  }
}
