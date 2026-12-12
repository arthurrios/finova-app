//
//  DashboardCardPurchaseListTests.swift
//  FinovaTests
//
//  The month list shows a card purchase on its own day (`MonthList`, Arthur's rule 2026-12-12), and
//  the bill row stands for the card on its due day. The Credit Card filter lists the purchases only.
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

  func testTheListShowsCardPurchasesAndTheStatementRow() {
    let cell = MonthCarouselCell(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    cell.transactions = [row(1), row(2, card: 7), row(3, card: 7, statement: true)]

    XCTAssertEqual(cell.getDisplayedTransactions().compactMap(\.id), [1, 2, 3])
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
