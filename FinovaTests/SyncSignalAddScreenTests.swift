//
//  SyncSignalAddScreenTests.swift
//  FinovaTests
//
//  Every add-screen path signals a local edit by itself (SyncController starts the sync from that
//  signal, `DBHelper.onLocalEdit`). Coordinator 2026-12-16.
//

import XCTest
@testable import Finova

final class SyncSignalAddScreenTests: XCTestCase {
  private var repository: TransactionRepository!
  private var viewModel: AddTransactionModalViewModel!
  private var uid = ""
  private var signals = 0
  private var keep: ((DBHelper) -> Void)?

  override func setUp() {
    super.setUp()
    uid = "test_signal_\(UUID().uuidString)"
    UIDUserDefaultsManager.shared.currentUserUID = uid
    repository = TransactionRepository()
    viewModel = AddTransactionModalViewModel(transactionRepo: repository)
    repository.clearAllTransactionsForTesting()
    keep = DBHelper.onLocalEdit
    DBHelper.onLocalEdit = { [unowned self] helper in if helper === DBHelper.shared { signals += 1 } }
  }

  override func tearDown() {
    DBHelper.onLocalEdit = keep
    repository.clearAllTransactionsForTesting()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  private var today: String { DateFormatter.fullDateFormatter.string(from: Date()) }

  private func expectSignal(_ name: String, _ result: Result<Void, Error>, line: UInt = #line) {
    guard case .success = result else { return XCTFail("\(name): \(result)", line: line) }
    XCTAssertGreaterThan(signals, 0, "\(name) starts a sync", line: line)
    signals = 0
  }

  private func makeCard() throws -> Int {
    try XCTUnwrap(
      CreditCardRepository().insertCard(
        CreditCard(
          name: "SignalCard", lastFourDigits: "4242", cardBrand: .visa, closingDay: 28, dueDay: 5,
          creditLimit: 5_000_000, cardColor: .blue, userId: uid, isDeleted: false, isDefault: true,
          createdAt: Date(), updatedAt: Date())))
  }

  func testEveryAddScreenPathSignalsALocalEdit() throws {
    expectSignal("one time", viewModel.addTransaction(
      title: "Pharmacy", amount: 5_000, dateString: today, categoryKey: "meals", typeRaw: "expense"))

    expectSignal("repeating", viewModel.addTransaction(
      title: "Gym", amount: 9_000, dateString: today, categoryKey: "meals", typeRaw: "expense",
      isRecurring: true))

    expectSignal("installments", viewModel.addTransactionWithInstallments(
      InstallmentTransactionData(
        title: "Headphones", totalAmount: 60_000, date: today, category: "meals",
        transactionType: "expense", installments: 3)))

    let card = try makeCard()
    signals = 0
    expectSignal("card purchase", viewModel.addTransaction(
      title: "Dinner", amount: 7_000, dateString: today, categoryKey: "meals", typeRaw: "expense",
      creditCardId: card))

    expectSignal("card installments", viewModel.addTransactionWithInstallments(
      InstallmentTransactionData(
        title: "Sofa", totalAmount: 90_000, date: today, category: "meals",
        transactionType: "expense", installments: 3, creditCardId: card)))
  }
}
