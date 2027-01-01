//
//  AllMonthsSearchTests.swift
//  FinovaTests
//
//  A search in every month. The rows and the results are the same made-up ones the web app and
//  Android check themselves against.
//

import XCTest

@testable import Finova

final class AllMonthsSearchTests: XCTestCase {
  private func time(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Int {
    Int(Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!.timeIntervalSince1970)
  }
  private var now: Date { Date(timeIntervalSince1970: TimeInterval(time(2027, 1, 10, hour: 9))) }

  private func row(
    _ id: Int, _ title: String, _ date: Int, parent: Int? = nil, card: Int? = nil, statement: Bool? = nil
  ) -> Transaction {
    Transaction(data: UITransactionData(
      id: id, title: title, amount: 1_000, dateTimestamp: date, budgetMonthDate: date,
      isRecurring: nil, hasInstallments: nil, parentTransactionId: parent, installmentNumber: nil,
      totalInstallments: nil, originalAmount: nil, creditCardId: card, isCreditCardStatement: statement,
      category: .groceries, type: .expense))
  }

  /// Rent repeats every month (its first row has no parent); the two cars are one-time rows.
  private var rows: [Transaction] {
    [
      row(1, "Café São João", time(2025, 3, 2)),
      row(2, "Rent", time(2026, 12, 5)), row(3, "Rent", time(2027, 1, 10, hour: 23), parent: 2),
      row(4, "Rent", time(2027, 2, 5), parent: 2), row(5, "Rent", time(2027, 3, 5), parent: 2),
      row(7, "Rent a car", time(2027, 2, 9)), row(8, "Rent a car", time(2027, 4, 9)),
      row(-1, "Visa Statement", time(2027, 1, 20), card: 9, statement: true),
      row(-2, "Visa Statement", time(2027, 2, 20), card: 9, statement: true),
      row(-3, "Visa Gold Statement", time(2027, 2, 1), card: 10, statement: true),
    ]
  }

  private func find(_ text: String, where keeps: (Transaction) -> Bool = { _ in true }) -> [[Int]] {
    let found = SearchIndex(rows).search(text, now: now, where: keeps)
    return [found.next.compactMap(\.id), found.done.compactMap(\.id)]
  }

  func testWhatIsNextComesFirstThenWhatIsDoneNewestFirst() {
    // The next rent only, both cars, then every rent until the end of today.
    XCTAssertEqual(find(" rent"), [[4, 7, 8], [3, 2]])
  }

  func testEachCardHasItsNextStatement() {
    XCTAssertEqual(find("visa"), [[-1, -3], []])
  }

  func testCapitalsAndAccentsDoNotMatter() {
    XCTAssertEqual(find("cafe SAO"), [[], [1]])
  }

  func testOnlyTheTitleCounts() {
    XCTAssertEqual(find("groceries"), [[], []])
  }

  func testNoTextFindsNothing() {
    XCTAssertEqual(find("  "), [[], []])
  }

  func testFiltersComeBeforeTheNextOneIsPicked() {
    XCTAssertEqual(find("rent", where: { $0.id != 4 }), [[7, 5, 8], [3, 2]])
  }

  func testAPartWithoutRowsHasNoHeading() {
    XCTAssertEqual(SearchIndex(rows).search("cafe", now: now).parts.map(\.heading), ["search.part.done".localized])
    XCTAssertEqual(SearchIndex(rows).search("rent", now: now).parts.count, 2)
  }

  // MARK: - The month page

  @MainActor
  func testThePageSearchesEveryMonthAndGoesBackToItsOwn() {
    let today = Int(Date().timeIntervalSince1970), year = 365 * 86_400
    let all = [
      row(1, "Gym", today - year), row(2, "Gym", today), row(3, "Gym", today + year, parent: 1),
      row(4, "Gym", today + 2 * year, parent: 1), row(5, "Bread", today),
    ]
    let cell = MonthCarouselCell(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    cell.allMonthsSource = { all }
    cell.updateTransactions([all[1], all[4]])
    var filters = TransactionFilters()
    // A day that is not today: it counts for the month, not for the search.
    let day = Calendar.current.component(.day, from: Date()) == 1 ? 2 : 1
    (filters.startDay, filters.endDay) = (day, day)
    cell.applyFilters(filters)
    XCTAssertEqual(cell.getDisplayedTransactions().compactMap(\.id), [])

    cell.openSearch(animated: false, focuses: false)
    cell.searchInput.text = "gym"
    cell.searchInput.textField.sendActions(for: .editingChanged)
    XCTAssertEqual(cell.listParts.map { $0.rows.compactMap(\.id) }, [[3], [2, 1]])
    XCTAssertEqual(cell.monthCard.collapsedSummary.caption, "search.total".localized)
    XCTAssertEqual(cell.monthCard.collapsedSummary.value, -2_000)

    cell.applyFilters(TransactionFilters())
    cell.closeSearch(animated: false)
    XCTAssertNil(cell.searchResult)
    XCTAssertEqual(cell.getDisplayedTransactions().compactMap(\.id), [2, 5])
  }

  @MainActor
  func testAKeptSearchComesBack() throws {
    let all = (1...40).map { row($0, "Gym", Int(Date().timeIntervalSince1970) - $0 * 86_400 * 31) }
    let cell = MonthCarouselCell(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    cell.allMonthsSource = { all }
    cell.updateTransactions([])
    cell.openSearch(animated: false, focuses: false)
    cell.searchInput.text = "gym"
    cell.searchInput.textField.sendActions(for: .editingChanged)
    let kept = try XCTUnwrap(cell.keptSearch)

    cell.prepareForReuse()
    XCTAssertNil(cell.keptSearch)
    cell.allMonthsSource = { all }
    cell.updateTransactions([])
    cell.restore(kept)
    XCTAssertEqual(cell.getDisplayedTransactions().count, 40)
    XCTAssertFalse(cell.transactionTableView.isHidden)
  }
}
