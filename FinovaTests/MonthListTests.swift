//
//  MonthListTests.swift
//  FinovaTests
//
//  Arthur's rule (2026-12-12): a card purchase shows once, on its purchase day, at full value. Same
//  cases as MonthListTest.kt on Android.
//

import XCTest

@testable import Finova

final class MonthListTests: XCTestCase {
  private let card = 7

  private func ts(_ y: Int, _ m: Int, _ d: Int) -> Int {
    var c = DateComponents()
    c.year = y; c.month = m; c.day = d; c.hour = 12
    return Int(Calendar.current.date(from: c)!.timeIntervalSince1970)
  }

  private func row(
    _ id: Int, _ title: String, _ amount: Int, _ date: Int,
    type: TransactionType = .expense, card: Int? = nil, parent: Int? = nil, number: Int? = nil,
    total: Int? = nil, original: Int? = nil, hasInstallments: Bool? = nil, statementRow: Bool? = nil
  ) -> Transaction {
    Transaction(data: UITransactionData(
      id: id, title: title, amount: amount, dateTimestamp: date, budgetMonthDate: date,
      isRecurring: nil, hasInstallments: hasInstallments, parentTransactionId: parent,
      installmentNumber: number, totalInstallments: total, originalAmount: original,
      creditCardId: card, isCreditCardStatement: statementRow, category: .groceries, type: type))
  }

  /// A 10x card purchase made 20 Oct 2026, installments on the bills' due days (the 5th).
  private func keylab() -> (parent: Transaction, kids: [Transaction]) {
    let parent = row(100, "KeyLab 61", 0, ts(2026, 10, 20), total: 10, original: 10_000, hasInstallments: true)
    let kids = (1...10).map { n -> Transaction in
      let month = 10 + n  // Nov 2026 onward
      let date = ts(2026 + (month - 1) / 12, (month - 1) % 12 + 1, 5)
      return row(100 + n, "KeyLab 61", 1_000, date, card: card, parent: 100, number: n, total: 10, original: 10_000)
    }
    return (parent, kids)
  }

  func testAnInstallmentPurchaseIsOneRowOnItsPurchaseDayWithTheFullValue() {
    let (parent, kids) = keylab()
    let listed = MonthList.listed(kids, installmentParents: [parent], paymentCreditIds: [])

    XCTAssertEqual(listed.count, 1)
    let only = listed[0]
    XCTAssertEqual(only.dateTimestamp, ts(2026, 10, 20))
    XCTAssertEqual(only.amount, 10_000)
    XCTAssertEqual(only.totalInstallments, 10)
    XCTAssertNil(only.installmentNumber)
    XCTAssertEqual(only.mode, .installments)
    XCTAssertTrue(MonthList.isWholePurchase(only))
    XCTAssertEqual(only.id, 101, "installment 1's id, so a tap opens and deletes the same series")
  }

  func testNoInstallmentOfThePurchaseIsListedInALaterMonth() {
    let (parent, kids) = keylab()
    let listed = MonthList.listed(kids, installmentParents: [parent], paymentCreditIds: [])
    let november = Date(timeIntervalSince1970: TimeInterval(ts(2026, 11, 1))).monthAnchor

    XCTAssertTrue(listed.allSatisfy { $0.date.monthAnchor < november })
  }

  func testAPaidEarlyFirstInstallmentDoesNotDimTheWholePurchase() {
    let (parent, kids) = keylab()
    let whole = MonthList.listed(kids, installmentParents: [parent], paymentCreditIds: [])[0]
    let settledIds: Set<Int> = [101]

    XCTAssertFalse(MonthList.showsSettledEarly(whole) { settledIds.contains($0) })
    XCTAssertTrue(MonthList.showsSettledEarly(kids[0]) { settledIds.contains($0) }, "a single installment still dims")
  }

  func testAnImportedSeriesWithNoParentStillShowsOnce() {
    let kids = Array(keylab().kids.dropFirst(6))  // installments 7…10, parent gone
    let listed = MonthList.listed(kids, installmentParents: [], paymentCreditIds: [])

    XCTAssertEqual(listed.count, 1)
    XCTAssertEqual(listed[0].dateTimestamp, ts(2027, 5, 5))
    XCTAssertEqual(listed[0].amount, 10_000)
  }

  func testDecemberListsPurchasesTheBillAndThePaymentButNotPaymentReceived() {
    let purchase = row(1, "Market", 25_000, ts(2026, 12, 9), card: card)
    let bill = row(-7001, "BTG", 40_000, ts(2026, 12, 5), card: card, total: 3, statementRow: true)
    let debit = row(2, "Statement payment", 278_192, ts(2026, 12, 5))
    let credit = row(3, "Payment received", 278_192, ts(2026, 12, 5), type: .income, card: card)
    let salary = row(4, "Salary", 900_000, ts(2026, 12, 1), type: .income)
    let (parent, kids) = keylab()

    let listed = MonthList.listed(
      [purchase, bill, debit, credit, salary] + kids, installmentParents: [parent], paymentCreditIds: [3])
    let december = listed.filter { $0.date.monthAnchor == Date(timeIntervalSince1970: TimeInterval(ts(2026, 12, 15))).monthAnchor }

    XCTAssertEqual(Set(december.compactMap(\.id)), [1, -7001, 2, 4])
  }

  func testInstallmentsWithoutACardStillShowEveryMonth() {
    let kids = (1...3).map { n in
      row(200 + n, "Course", 1_000, ts(2026, 11 + n - 1 > 12 ? 1 : 11 + n - 1, 3), parent: 200, number: n, total: 3)
    }
    let listed = MonthList.listed(kids, installmentParents: [], paymentCreditIds: [])

    XCTAssertEqual(listed.compactMap(\.id), [201, 202, 203])
  }
}
