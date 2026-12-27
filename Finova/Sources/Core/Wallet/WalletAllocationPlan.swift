//
//  WalletAllocationPlan.swift
//  Finova
//
//  The month rules of a wallet currency's allocations for ONE category: what a create, edit or delete
//  changes, and only that (no database here). Android: `WalletAllocationPlan.kt`, the same rules.
//
//  Rows are not one per month, as on the main account. A row with `is_recurring = 1` holds from its
//  month on, until the next such row; amount 0 ends it. A row with `is_recurring = 0` is for its own
//  month only and wins over the repeating one there; amount 0 leaves that month without a plan.
//  A SERIES is a stretch of months a repeating plan covers, from its first month to the month before
//  the row that ends it. A new amount "from this month on" stays in the same series.
//

import Foundation

struct WalletAllocationPlan: Equatable {
  struct Row: Equatable {
    /// Nil = a new row.
    let id: Int?
    let month: Int
    let isRecurring: Bool
    var amount: Int
  }

  /// The series that covers a month. `end` is the first month it no longer covers (nil = no end).
  struct Series: Equatable {
    let start: Int
    let end: Int?

    func covers(_ month: Int) -> Bool { month >= start && end.map { month < $0 } ?? true }
  }

  private(set) var rows: [Row]
  /// The month after a month anchor.
  private let next: (Int) -> Int

  init(rows: [Row], next: @escaping (Int) -> Int) {
    self.rows = rows
    self.next = next
  }

  static func == (a: Self, b: Self) -> Bool { a.rows == b.rows }

  // MARK: - Reading

  /// The month's allocation, 0 when it has none.
  func amount(in month: Int) -> Int {
    winner(rows.filter { $0.month == month && !$0.isRecurring })?.amount ?? repeating(in: month)
  }

  /// What the repeating plan gives the month, whatever the month's own row says.
  func repeating(in month: Int) -> Int {
    let started = rows.filter { $0.isRecurring && $0.month <= month }
    guard let last = started.map(\.month).max() else { return 0 }
    return winner(started.filter { $0.month == last })?.amount ?? 0
  }

  /// The series that covers the month. Nil when only the month itself is planned, or nothing is.
  func series(at month: Int) -> Series? {
    guard repeating(in: month) > 0 else { return nil }
    let starts = Set(rows.filter(\.isRecurring).map(\.month)).sorted()
    var start = month
    for m in starts.reversed() where m <= month {
      if repeating(in: m) == 0 { break }
      start = m
    }
    let end = starts.first { $0 > month && repeating(in: $0) == 0 }
    return end == next(start) ? nil : Series(start: start, end: end)
  }

  /// The series' months with an allocation from `month` on, at most `limit` months ahead.
  func seriesMonths(from month: Int, limit: Int) -> [Int] {
    guard let series = series(at: month) else { return [] }
    return months(from: month, count: limit + 1).filter { series.covers($0) && amount(in: $0) > 0 }
  }

  /// Months after `month` that already have an allocation, which a new repeating one would meet.
  func conflicts(from month: Int, through end: Int?, limit: Int) -> [Int] {
    months(from: month, count: limit + 1).dropFirst()
      .filter { m in end.map { m <= $0 } ?? true && amount(in: m) > 0 }
  }

  // MARK: - Changing

  mutating func createOnce(_ amount: Int, in month: Int) {
    put(amount, in: month, isRecurring: false)
  }

  /// A repeating allocation from `month` through `end` (nil = always). A month that already has an
  /// allocation keeps it, unless `overwrite`.
  mutating func createRepeating(_ amount: Int, from month: Int, through end: Int?, overwrite: Bool) {
    let old = self
    func inRange(_ m: Int) -> Bool { m >= month && end.map { m <= $0 } ?? true }
    if overwrite {
      rows.removeAll { inRange($0.month) && !($0.month == month && $0.isRecurring) }
      put(amount, in: month, isRecurring: true)
    } else {
      // Fill the gaps only: a month left out of a running series, and the months after one ended.
      rows.removeAll { inRange($0.month) && !$0.isRecurring && old.amount(in: $0.month) == 0
        && old.repeating(in: $0.month) == 0 }
      let gaps = Set(rows.map(\.month)).union([month]).filter { inRange($0) && old.amount(in: $0) == 0 }
      for m in gaps {
        if old.repeating(in: m) > 0 {
          put(amount, in: m, isRecurring: false)
        } else if m == month || rows.contains(where: { $0.month == m && $0.isRecurring }) {
          put(amount, in: m, isRecurring: true)
        }
      }
    }
    if let end { restore(after: end, from: old) }
  }

  mutating func edit(_ amount: Int, at month: Int, option: AllocationEditOption) {
    guard let series = series(at: month) else {
      // A month of its own. One that sits on a repeating row (a one-month series) too.
      put(amount, in: month, isRecurring: false)
      return
    }
    let old = self
    switch option {
    case .currentOnly:
      put(amount, in: month, isRecurring: false)
    case .futureOnly:
      change(to: amount, from: month) { series.covers($0) }
    case .throughMonth(let last):
      change(to: amount, from: month) { series.covers($0) && $0 <= last }
      restore(after: last, from: old)
    case .all:
      change(to: amount, from: series.start) { series.covers($0) }
    }
  }

  mutating func delete(at month: Int, option: AllocationDeleteOption) {
    guard let series = series(at: month) else {
      if repeating(in: month) > 0 {
        rows.removeAll { $0.month == month }
      } else {
        rows.removeAll { $0.month == month && !$0.isRecurring }
      }
      return
    }
    switch option {
    case .currentOnly:
      put(0, in: month, isRecurring: false)
    case .futureOnly:
      // The months before stay, so the series needs a row that ends it here.
      let endsHere = series.start < month
      rows.removeAll { row in
        row.month >= month && series.covers(row.month) && !(endsHere && row.month == month && row.isRecurring)
      }
      if endsHere { put(0, in: month, isRecurring: true) }
    case .all:
      rows.removeAll { series.covers($0.month) }
    }
  }

  // MARK: - Helpers

  /// Two rows for one month and kind (older builds added a row for every change): the newest counts.
  private func winner(_ rows: [Row]) -> Row? { rows.max { ($0.id ?? .max) < ($1.id ?? .max) } }

  private func months(from month: Int, count: Int) -> [Int] {
    var out: [Int] = []
    var m = month
    for _ in 0..<count { out.append(m); m = next(m) }
    return out
  }

  /// Sets a month's row in place, so other devices get an edit and not a delete plus a new row.
  private mutating func put(_ amount: Int, in month: Int, isRecurring: Bool) {
    let slot = rows.indices.filter { rows[$0].month == month && rows[$0].isRecurring == isRecurring }
    for i in slot { rows[i].amount = amount }
    if slot.isEmpty { rows.append(Row(id: nil, month: month, isRecurring: isRecurring, amount: amount)) }
  }

  /// The new amount in every month of the range. A month deleted from the series stays deleted.
  private mutating func change(to amount: Int, from month: Int, where inRange: (Int) -> Bool) {
    for i in rows.indices where rows[i].month >= month && inRange(rows[i].month) && rows[i].amount > 0 {
      rows[i].amount = amount
    }
    put(amount, in: month, isRecurring: true)
  }

  /// A change that stops at `last`: the repeating plan of the months after it is what it was.
  private mutating func restore(after last: Int, from old: Self) {
    let after = next(last)
    guard !rows.contains(where: { $0.month == after && $0.isRecurring }),
          repeating(in: after) != old.repeating(in: after) else { return }
    put(old.repeating(in: after), in: after, isRecurring: true)
  }
}
