//
//  AllMonthsSearch.swift
//  Finova
//
//  A search looks in every month, not only the one on screen (Arthur, 2027-01-01). The same rules
//  on iPhone, Android and web: "Coming up" has what is after today, the soonest first, with only the
//  next one of each repeat; "Until today" has everything else, the newest first.
//

import Foundation

/// What a search found, in the order it is listed.
struct SearchResult<Row> {
  /// After today, the soonest first. A series has only its next one.
  var next: [Row] = []
  /// Today and before, the newest first.
  var done: [Row] = []

  var rows: [Row] { next + done }

  /// The parts that have rows, with their headings.
  var parts: [(heading: String, rows: [Row])] {
    [("search.part.next", next), ("search.part.done", done)].filter { !$0.1.isEmpty }.map { ($0.0.localized, $0.1) }
  }
}

/// The rows of every month with their titles ready to compare. Made once per list, not per letter.
struct SearchIndex<Row> {
  private struct Entry {
    let row: Row
    let title: String
    let date: Int
    let series: String
  }

  /// Newest first.
  private let entries: [Entry]

  /// - Parameters:
  ///   - rows: every month's rows. Rows of one moment stay in the order given.
  ///   - title: the row's title as its list shows it.
  ///   - date: seconds since 1970.
  ///   - series: the same text for every row of one repeat, installment plan or card's statements.
  init(_ rows: [Row], title: (Row) -> String, date: (Row) -> Int, series: (Row) -> String) {
    entries = rows
      .map { Entry(row: $0, title: title($0).normalizedForSearch(), date: date($0), series: series($0)) }
      .enumerated()
      .sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }
      .map(\.element)
  }

  /// - Parameter keeps: the filters that are on.
  func search(_ text: String, now: Date = Date(), where keeps: (Row) -> Bool = { _ in true }) -> SearchResult<Row> {
    let text = text.searchText.normalizedForSearch()
    guard !text.isEmpty else { return SearchResult() }
    let calendar = Calendar.current
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
    let limit = Int(tomorrow.timeIntervalSince1970)
    let found = entries.filter { $0.title.contains(text) && keeps($0.row) }
    var seen = Set<String>()
    return SearchResult(
      next: found.reversed().filter { $0.date >= limit && seen.insert($0.series).inserted }.map(\.row),
      done: found.filter { $0.date < limit }.map(\.row))
  }
}

extension String {
  /// What was typed in a search field, without the spaces around it. Empty: no search.
  var searchText: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension Transaction {
  /// The same for every row of one repeat or installment plan, and for every statement of one card.
  var searchSeries: String {
    if isCreditCardStatement == true, let creditCardId { return "card:\(creditCardId)" }
    if let series = parentTransactionId ?? id { return "row:\(series)" }
    return UUID().uuidString
  }
}

extension SearchIndex where Row == Transaction {
  init(_ rows: [Transaction]) {
    // The month lists' order: the newest first, and the last one added first inside one moment.
    self.init(
      rows.sorted { ($0.id ?? 0) > ($1.id ?? 0) }, title: { $0.title }, date: { $0.dateTimestamp },
      series: { $0.searchSeries })
  }
}

extension WalletEntry {
  var searchSeries: String { card?.transaction.searchSeries ?? "entry:" + (series?.uuid ?? uuid) }
}
