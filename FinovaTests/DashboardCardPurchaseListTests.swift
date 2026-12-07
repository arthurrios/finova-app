//
//  DashboardCardPurchaseListTests.swift
//  FinovaTests
//
//  The month list does not show credit card purchases: they live in their card's statement, and
//  the statement row stands for them. Only the Credit Card filter lists them.
//

import XCTest

@testable import Finova

final class DashboardCardPurchaseListTests: XCTestCase {
  private func row(_ id: Int, card: Int? = nil, statement: Bool? = nil) -> Transaction {
    Transaction(data: UITransactionData(
      id: id, title: "Row \(id)", amount: 1_000, dateTimestamp: 1_800_000_000, budgetMonthDate: 1_799_000_000,
      isRecurring: nil, hasInstallments: nil, parentTransactionId: nil, installmentNumber: nil,
      totalInstallments: nil, originalAmount: nil, creditCardId: card, isCreditCardStatement: statement,
      category: .groceries, type: .expense))
  }

  func testTheListHidesCardPurchasesButKeepsTheStatementRow() {
    let cell = MonthCarouselCell(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    cell.transactions = [row(1), row(2, card: 7), row(3, card: 7, statement: true)]

    XCTAssertEqual(cell.transactions.compactMap(\.id), [1, 3], "the purchase is not listed")
    XCTAssertEqual(cell.monthRows.compactMap(\.id), [1, 2, 3], "it is still there for the card filter")
    XCTAssertEqual(cell.getDisplayedTransactions().compactMap(\.id), [1, 3])
  }

  func testTheCreditCardFilterListsThePurchases() {
    let cell = MonthCarouselCell(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    cell.transactions = [row(1), row(2, card: 7), row(3, card: 7, statement: true)]
    var filters = TransactionFilters()
    filters.categories = [.creditCard]

    cell.applyFilters(filters)

    XCTAssertEqual(cell.getDisplayedTransactions().compactMap(\.id), [2])
  }
}
