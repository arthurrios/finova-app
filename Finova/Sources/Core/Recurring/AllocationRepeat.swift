//
//  AllocationRepeat.swift
//  Finova
//
//  Allocations that repeat like a transaction does: every N weeks or months, until a date.
//  Makes, tops up, edits, changes and deletes the rows that carry a `RepeatRule`.
//
//  An allocation stays ONE row per month and category. By months it is for the whole month, so there is
//  no day to choose: the rule always says day 1. By weeks the typed amount is per time, and a month's row
//  holds amount x how many times the repeat falls in that month. A month with none has no row.
//  The rule is on every row (`repeat_rule`, synced as text). Its lane is the repeat's amount per time:
//  one month edited by itself must not set the amount of the months made later. The rows have no parent
//  and `is_recurring = 0`: a version that does not know the rule sees plain one-month allocations and
//  adds nothing. Every month, one day, no end needs no rule: it stays the series Nituva always had.
//

import Foundation

/// A new allocation with its repeat, before it is saved.
struct AllocationDraft: Equatable {
  let title: String
  let category: TransactionCategory
  /// For the whole month, or per time when the repeat is by weeks.
  let amount: Int
  let pattern: RepeatPattern
  /// Where the repeat starts. Earlier days do not count.
  let start: DayNumber

  /// The month the form opens on.
  var month: Int { AllocationRepeat.anchor(start / 100) }

  /// From a repeating transaction that starts on `date`. Past months get no allocation: it starts on
  /// the first day of the repeat in this month or later, so "every 2 months" keeps its months.
  static func from(
    title: String, category: TransactionCategory, amount: Int, pattern: RepeatPattern, date: Date, now: Date = Date()
  ) -> AllocationDraft? {
    let rule = RepeatRule(group: "draft", pattern: pattern, from: RepeatCalendar.number(date))
    guard let first = AllocationRepeat.start(of: rule, onOrAfterMonth: max(date.monthAnchor, now.monthAnchor))
    else { return nil }
    guard pattern.unit == .month else {
      return AllocationDraft(title: title, category: category, amount: amount, pattern: pattern, start: first)
    }
    // Every day of the month together, in the months the transaction really falls in.
    var monthly = pattern.forAllocation
    if let until = pattern.until, let last = rule.occurrences(from: first / 100 * 100 + 1, through: until).last {
      monthly.until = last.day
      monthly = monthly.forAllocation
    }
    return AllocationDraft(
      title: title, category: category, amount: amount * max(1, pattern.days.count), pattern: monthly,
      start: first / 100 * 100 + 1)
  }

  /// From installments, the first on `date`: every month until the last one. The first installment is
  /// the largest (it takes the cents left over), and its amount is used for all.
  static func installments(
    title: String, category: TransactionCategory, total: Int, count: Int, date: Date, now: Date = Date()
  ) -> AllocationDraft? {
    guard count > 0 else { return nil }
    return from(
      title: title, category: category, amount: total / count + total % count,
      pattern: .monthly(on: date, through: date.monthAnchor(offsetByMonths: count - 1)), date: date, now: now)
  }

  /// From a transaction that already repeats, seen in the month `month` (anchor): `amounts` and `day` are
  /// its rows of that month. By months they are added up; by weeks they share one per-time amount that
  /// still covers them all. Nil when the repeat has no day in the month (a row moved there by itself).
  static func existing(
    title: String, category: TransactionCategory, amounts: [Int], pattern: RepeatPattern, day: DayNumber, month: Int
  ) -> AllocationDraft? {
    guard !amounts.isEmpty else { return nil }
    let first = pattern.unit == .month ? AllocationRepeat.firstDay(ofMonth: month) : day
    guard let date = RepeatCalendar.date(first) else { return nil }
    let total = amounts.reduce(0, +)
    let amount = pattern.unit == .month ? total : (total + amounts.count - 1) / amounts.count
    guard let draft = from(
      title: title, category: category, amount: amount, pattern: pattern, date: date, now: Date.fromMonthAnchor(month)),
      draft.month == month
    else { return nil }
    return AllocationDraft(
      title: title, category: category, amount: amount, pattern: draft.pattern, start: draft.start)
  }
}

/// A repeating transaction whose category has no allocation in a month, ready to become one.
struct MissingAllocation: Equatable {
  let draft: AllocationDraft
  /// What the transaction takes from that month.
  let spent: Int
}

extension RepeatPattern {
  /// Every month on the date's day, through the month `last` (anchor).
  static func monthly(on date: Date, through last: Int) -> RepeatPattern {
    RepeatPattern(days: [.day(RepeatCalendar.parts(of: date).day)], until: endOfMonth(last))
  }

  fileprivate static func endOfMonth(_ anchor: Int) -> DayNumber {
    RepeatCalendar.dayBefore(
      DeterministicIdentity.monthKey(Date.fromMonthAnchor(anchor).monthAnchor(offsetByMonths: 1)) * 100 + 1)
  }

  /// An allocation by months is for whole months: it has no days to choose and always says day 1, and it
  /// ends with a whole month.
  var forAllocation: RepeatPattern {
    guard unit == .month else { return self }
    var copy = self
    copy.days = [.day(1)]
    copy.until = until.map { Self.endOfMonth(AllocationRepeat.anchor($0 / 100)) }
    return copy
  }

  /// The repeat allocations always had.
  var isPlainMonthlyAllocation: Bool { unit == .month && every == 1 && until == nil }
}

extension RepeatPattern {
  fileprivate func occursOnOrAfter(_ start: DayNumber) -> Bool {
    !RepeatRule(group: "any", pattern: self, from: start, each: 1).occurrences(from: start, through: start + 40_000).isEmpty
  }
}

extension RepeatRule {
  /// An allocation's repeat. The lane, free here because a month has one row, holds the amount per time.
  fileprivate init(group: String, pattern: RepeatPattern, from: DayNumber, each: Int) {
    self.init(
      group: group, pattern: pattern.forAllocation, from: pattern.unit == .month ? from / 100 * 100 + 1 : from,
      lane: String(each))
  }

  /// The first version let a month have several days, each with the amount: together they are the month's.
  fileprivate var each: Int? {
    Int(lane).flatMap { $0 > 0 ? $0 * (pattern.unit == .month ? max(1, pattern.days.count) : 1) : nil }
  }

  fileprivate func with(each: Int) -> RepeatRule {
    RepeatRule(group: group, pattern: pattern, from: from, each: each)
  }

  /// The same repeat, over before the month `key` (yyyymm).
  fileprivate func ended(beforeMonth key: Int) -> RepeatRule {
    var copy = self
    let end = RepeatCalendar.dayBefore(key * 100 + 1)
    copy.pattern.until = min(pattern.until ?? end, end)
    return copy
  }
}

final class AllocationRepeat {
  enum Ledger: Equatable {
    case main
    /// A wallet currency's budget.
    case wallet(String)

    var table: String { self == .main ? "BudgetAllocations" : "CurrencyBudgetAllocations" }
  }

  struct Row: Equatable {
    let id: Int
    /// The month anchor, as stored.
    let month: Int
    let category: String
    var amount: Int
    let isRecurring: Bool
    let parent: Int?
    let deleted: Bool
    var rule: RepeatRule?

    /// yyyymm
    var key: Int { DeterministicIdentity.monthKey(month) }

    /// What one time costs in this month.
    var each: Int {
      guard let rule else { return amount }
      let times = AllocationRepeat.times(rule, in: key)
      return times > 1 ? Int((Double(amount) / Double(times)).rounded()) : amount
    }
  }

  private let ledger: Ledger
  private let db: DBHelper
  private let scope: LedgerScope
  private let now: Date
  private let space: ActiveSpace

  init(
    _ ledger: Ledger = .main, db: DBHelper = .shared, scope: LedgerScope = .active, now: Date = Date(),
    space: ActiveSpace = .shared
  ) {
    self.ledger = ledger
    self.db = db
    self.scope = scope
    self.now = now
    self.space = space
  }

  // MARK: - Months

  /// How many times a month (yyyymm) gets the amount. By months: once, whatever its days.
  static func times(_ rule: RepeatRule, in key: Int) -> Int { months(rule, from: key, through: key)[key] ?? 0 }

  /// The months from `first` through `last` (yyyymm) that have at least one time, with the count.
  static func months(_ rule: RepeatRule, from first: Int, through last: Int) -> [Int: Int] {
    Dictionary(grouping: rule.occurrences(from: first * 100 + 1, through: last * 100 + 31), by: { $0.day / 100 })
      .mapValues { rule.pattern.unit == .month ? 1 : $0.count }
  }

  static func anchor(_ key: Int) -> Int { (RepeatCalendar.date(key * 100 + 1) ?? Date()).monthAnchor }

  static func firstDay(ofMonth anchor: Int) -> DayNumber { DeterministicIdentity.monthKey(anchor) * 100 + 1 }

  /// The first day the repeat falls on in the month `anchor` or later. Keeps "every 2 months" and
  /// "every 2 weeks" in step with the transaction they come from.
  static func start(of rule: RepeatRule, onOrAfterMonth anchor: Int) -> DayNumber? {
    let first = firstDay(ofMonth: anchor)
    return rule.occurrences(from: first, through: first + 40_000).first
      .map { $0.isLastWorkday ? RepeatCalendar.lastWorkday($0.day) : $0.day }
  }

  /// Where a changed repeat starts when it is opened in a month: the first day of the month, or a weekly
  /// repeat's first day in it.
  static func start(editing rule: RepeatRule, inMonth anchor: Int) -> DayNumber? {
    rule.pattern.unit == .month ? firstDay(ofMonth: anchor) : start(of: rule, onOrAfterMonth: anchor)
  }

  private var nowKey: Int { DeterministicIdentity.monthKey(now.monthAnchor) }

  private func lastKey(from start: DayNumber) -> Int {
    DeterministicIdentity.monthKey(SeriesMonths.horizonAnchor(start: Self.anchor(start / 100), asOf: now))
  }

  // MARK: - Read

  /// Every row of the space in this ledger, deleted rows too.
  private func rows(category: String? = nil) -> [Row] {
    var conditions: [String] = []
    var bindings: [Any?] = []
    if scope.localUid != nil || scope.groupId != nil {
      let space = scope.sqlFilter()
      conditions.append("(" + space.sql + ")")
      bindings += space.bindings.map { $0 as Any? }
    }
    if case .wallet(let currency) = ledger {
      conditions.append("currency = ?")
      bindings.append(currency)
    }
    if let category {
      conditions.append("category_key = ?")
      bindings.append(category)
    }
    let filter = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
    return db.queryRows("SELECT * FROM \(ledger.table)" + filter + " ORDER BY month_date, id;", bindings)
      .compactMap(Self.row)
  }

  private static func row(_ values: [String: Any]) -> Row? {
    guard let id = values["id"] as? Int, let month = values["month_date"] as? Int,
      let category = values["category_key"] as? String
    else { return nil }
    return Row(
      id: id, month: month, category: category, amount: values["allocated_amount"] as? Int ?? 0,
      isRecurring: (values["is_recurring"] as? Int ?? 0) != 0, parent: values["parent_allocation_id"] as? Int,
      deleted: (values["is_deleted"] as? Int ?? 0) != 0, rule: RepeatRule(text: values["repeat_rule"] as? String))
  }

  func row(id: Int) -> Row? {
    db.queryRows("SELECT * FROM \(ledger.table) WHERE id = ?;", [id]).first.flatMap(Self.row)
  }

  /// The row with a repeat that gives this month its allocation. Nil: none, or an older kind of row.
  func row(category: String, month: Int) -> Row? {
    let key = DeterministicIdentity.monthKey(month)
    return rows(category: category).last { !$0.deleted && !($0.isRecurring && ledger != .main) && $0.key == key }
      .flatMap { $0.rule == nil ? nil : $0 }
  }

  /// Month anchors of a repeat's live rows, in order.
  func months(ofGroup group: String, category: String) -> [Int] {
    rows(category: category).filter { !$0.deleted && $0.rule?.group == group }.map(\.month)
  }

  /// Live rows of the repeat a row belongs to, in month order.
  func members(of row: Row) -> [Row] {
    guard let group = row.rule?.group else { return [row] }
    return rows(category: row.category).filter { !$0.deleted && $0.rule?.group == group }
  }

  private func walletPlan(_ live: [Row]) -> WalletAllocationPlan {
    WalletAllocationPlan(
      rows: live.map { .init(id: $0.id, month: $0.month, isRecurring: $0.isRecurring, amount: $0.amount) },
      next: { Date.fromMonthAnchor($0).monthAnchor(offsetByMonths: 1) })
  }

  /// What each month (yyyymm) has allocated now. Months without an allocation are left out.
  private func amounts(_ live: [Row], through last: Int) -> [Int: Int] {
    guard ledger != .main else { return Dictionary(live.map { ($0.key, $0.amount) }, uniquingKeysWith: { $1 }) }
    // A wallet's repeating row covers every month until the next one.
    guard let first = live.map(\.month).min() else { return [:] }
    let plan = walletPlan(live)
    return SeriesMonths.anchors(from: first, through: Self.anchor(last)).reduce(into: [:]) { result, month in
      let amount = plan.amount(in: month)
      if amount > 0 { result[DeterministicIdentity.monthKey(month)] = amount }
    }
  }

  // MARK: - What a new repeat changes

  /// What a repeat does to the category's other allocations. Shown before it is saved. Month anchors.
  struct Effect: Equatable {
    /// Months that had an allocation and get the repeat's amount.
    var replaced: [Int] = []
    /// Months the repeat skips: their allocation goes.
    var erased: [Int] = []
    /// Skipped months with expenses of their own in the category: they get an allocation of that total.
    var ownExpenses: [Int] = []

    var isEmpty: Bool { replaced.isEmpty && erased.isEmpty && ownExpenses.isEmpty }
  }

  private struct Plan {
    struct Put { let key: Int; let amount: Int; let row: Row? }
    let rule: RepeatRule
    /// The months it replaces: this month or later, through the repeat's end.
    var range: ClosedRange<Int>
    var repeats: [Put] = []
    var singles: [Put] = []
    var erased: [Row] = []
    /// Wallet rows that hold for later months too, inside the range.
    var covering: [Row] = []
    var effect = Effect()
  }

  /// - Parameters:
  ///   - own: rows of the repeat being changed. They are not listed as replaced.
  ///   - ownKeys: the same, for a wallet series, whose months are not rows.
  ///   - holes: months the user deleted from it. They stay deleted.
  ///   - spending: the category's expenses by month (yyyymm).
  private func makePlan(
    category: String, rule: RepeatRule, first: Int, overwrite: Bool, live: [Row], own: [Row] = [],
    ownKeys: Set<Int> = [], holes: Set<Int> = [], spending: [Int: Int], each: (Row?) -> Int
  ) -> Plan {
    let last = lastKey(from: max(rule.from, first * 100 + 1))
    let cutoff = max(first, nowKey)
    let end = rule.pattern.until.map { $0 / 100 } ?? .max
    var result = Plan(rule: rule, range: cutoff...max(cutoff, end))
    let ownIds = Set(own.map(\.id))
    let before = amounts(live, through: last)
    // The repeat's own row first, then the newest one: that is the row the screens show.
    let byKey = Dictionary(grouping: live.filter { !coversLaterMonths($0) }, by: \.key)
      .mapValues { $0.sorted { (ownIds.contains($0.id) ? 1 : 0, $0.id) > (ownIds.contains($1.id) ? 1 : 0, $1.id) } }
    let months = Self.months(rule, from: max(first, rule.from / 100), through: last)
      .filter { !holes.contains($0.key) }

    for (key, times) in months.sorted(by: { $0.key < $1.key }) {
      let row = byKey[key]?.first
      let isTaken = before[key] != nil
      if isTaken, !overwrite || key < cutoff { continue }
      result.repeats.append(.init(key: key, amount: each(row) * times, row: row))
      result.erased += byKey[key]?.dropFirst() ?? []
      if isTaken, !ownKeys.contains(key), row.map({ !ownIds.contains($0.id) }) ?? true {
        result.effect.replaced.append(Self.anchor(key))
      }
    }
    guard overwrite else { return result }

    let skipped = Set(Self.keys(from: cutoff, through: min(last, end))).union(byKey.keys.filter { $0 >= cutoff })
      .subtracting(months.keys)
    for key in skipped.sorted() {
      let rows = byKey[key] ?? []
      // After the end only the repeat's own rows go.
      guard key <= end else {
        result.erased += rows.filter { ownIds.contains($0.id) }
        if rows.contains(where: { ownIds.contains($0.id) }) { result.effect.erased.append(Self.anchor(key)) }
        continue
      }
      if let total = spending[key], total > 0, !holes.contains(key) {
        result.singles.append(.init(key: key, amount: total, row: rows.first))
        result.erased += rows.dropFirst()
        if before[key] != total { result.effect.ownExpenses.append(Self.anchor(key)) }
      } else {
        result.erased += rows
        if before[key] != nil { result.effect.erased.append(Self.anchor(key)) }
      }
    }
    result.covering = live.filter { coversLaterMonths($0) && result.range.contains($0.key) }
    return result
  }

  /// Every month (yyyymm) from `first` through `last`.
  private static func keys(from first: Int, through last: Int) -> [Int] {
    guard first <= last else { return [] }
    return (first / 100...last / 100).flatMap { year in (1...12).map { year * 100 + $0 } }
      .filter { (first...last).contains($0) }
  }

  /// Writes a plan. `own` rows are handled by the caller; every other series that loses a month must
  /// not grow back, on any device.
  private func apply(_ plan: Plan, category: String, live: [Row], own: [Row], overwrite: Bool) throws {
    let touched = Set((plan.repeats + plan.singles).compactMap { $0.row?.id } + plan.erased.map(\.id))
    let ownIds = Set(own.map(\.id))
    let others = live.filter { !ownIds.contains($0.id) && !coversLaterMonths($0) }
    var ended: [(Row, RepeatRule)] = []
    var stopped: [Row] = []
    var detached: [Row] = []
    var holes: Set<Int> = []
    for (_, rows) in Dictionary(grouping: others.filter { $0.rule != nil }, by: { $0.rule?.group ?? "" })
    where rows.contains(where: { touched.contains($0.id) }) {
      let left = rows.filter { !touched.contains($0.id) }
      if left.contains(where: { $0.key > plan.range.upperBound }) {
        holes.formUnion(rows.map(\.id))
        continue
      }
      ended += left.compactMap { row in row.rule.map { (row, $0.ended(beforeMonth: plan.range.lowerBound)) } }
    }
    if ledger == .main {
      let old = others.filter { $0.rule == nil }
      for (head, rows) in Dictionary(grouping: old, by: { $0.parent ?? $0.id })
      where rows.contains(where: { touched.contains($0.id) }) {
        let left = rows.filter { !touched.contains($0.id) }
        stopped += left.filter { $0.id == head && $0.isRecurring }
        // Without their first row's series they are allocations of their own month.
        detached += left.filter { $0.key > plan.range.upperBound }
      }
    }
    let coverPlan = walletPlan(live)
    let startAnchor = Self.anchor(plan.range.lowerBound)
    let coversBefore = overwrite && live.contains { coversLaterMonths($0) && $0.key < plan.range.lowerBound }
      && coverPlan.repeating(in: startAnchor) > 0
    let endAnchor = overwrite && plan.rule.pattern.until != nil
      ? Date.fromMonthAnchor(Self.anchor(plan.range.upperBound)).monthAnchor(offsetByMonths: 1) : nil
    let resumes = endAnchor.map { after in
      ledger != .main && coverPlan.repeating(in: after) > 0
        && !live.contains { coversLaterMonths($0) && $0.month == after }
    } ?? false

    let edited = (plan.repeats + plan.singles).compactMap(\.row) + ended.map(\.0) + stopped + detached
    if (plan.repeats + plan.singles).contains(where: { $0.row == nil }) { try checkCreate() }
    try check(edited, delete: false)
    try check(plan.erased + plan.covering, delete: true)

    for row in plan.erased {
      if holes.contains(row.id) { try markDeleted(row) } else { try remove(row) }
    }
    for row in plan.covering { try markDeleted(row) }
    if coversBefore { try insertCovering(category: category, month: startAnchor, amount: 0) }
    if resumes, let endAnchor {
      try insertCovering(category: category, month: endAnchor, amount: coverPlan.repeating(in: endAnchor))
    }
    for (row, rule) in ended { try set(row, amount: row.amount, rule: rule) }
    for row in stopped {
      try run(
        "UPDATE BudgetAllocations SET is_recurring = 0, sync_status = 'pending', updated_at = ? WHERE id = ?;",
        [clock, row.id])
    }
    for row in detached { try set(row, amount: row.amount, rule: nil) }
    for put in plan.repeats {
      if let row = put.row {
        try set(row, amount: put.amount, rule: plan.rule)
      } else {
        try insert(category: category, key: put.key, amount: put.amount, rule: plan.rule)
      }
    }
    for put in plan.singles {
      if let row = put.row {
        try set(row, amount: put.amount, rule: nil)
      } else {
        try insert(category: category, key: put.key, amount: put.amount, rule: nil)
      }
    }
  }

  // MARK: - Create

  /// Writes a new repeat. From `month` on (this month at the earliest) it replaces the category's
  /// other allocations, months the repeat skips too. Without `overwrite` it only fills empty months.
  ///
  /// - Parameters:
  ///   - month: the anchor the repeat was set in. Nil: the month of `start`.
  ///   - ownMonths: months of the wallet series this repeat takes the place of.
  func create(
    category: String, each: Int, pattern: RepeatPattern, start: DayNumber, month: Int? = nil,
    overwrite: Bool, ownMonths: [Int] = [], spending: [Int: Int]
  ) throws {
    guard each > 0 else { throw BudgetAllocationError.invalidAmount }
    let live = rows(category: category).filter { !$0.deleted }
    let plan = makePlan(
      category: category, rule: RepeatRule(group: UUID().uuidString, pattern: pattern, from: start, each: each),
      first: month.map(DeterministicIdentity.monthKey) ?? start / 100, overwrite: overwrite, live: live,
      ownKeys: Set(ownMonths.map(DeterministicIdentity.monthKey)), spending: spending, each: { _ in each })
    guard !plan.repeats.isEmpty else {
      let any = pattern.occursOnOrAfter(start)
      throw any ? BudgetAllocationError.duplicateAllocation as Error : TransactionError.repeatHasNoDates
    }
    try write { try apply(plan, category: category, live: live, own: [], overwrite: overwrite) }
  }

  /// Deletes the category's allocations from a month on and ends the series they were in, to make
  /// room for a plain monthly series.
  func clear(category: String, from month: Int) throws {
    let live = rows(category: category).filter { !$0.deleted }
    let key = DeterministicIdentity.monthKey(month)
    var plan = Plan(rule: RepeatRule(group: "none", pattern: RepeatPattern(), from: key * 100 + 1), range: key...Int.max)
    plan.erased = live.filter { !coversLaterMonths($0) && $0.key >= key }
    plan.covering = live.filter { coversLaterMonths($0) && $0.key >= key }
    try write { try apply(plan, category: category, live: live, own: [], overwrite: true) }
  }

  /// What `create` would do with `overwrite`.
  func effect(
    category: String, pattern: RepeatPattern, start: DayNumber, month: Int? = nil, ownMonths: [Int] = [],
    spending: [Int: Int]
  ) -> Effect {
    makePlan(
      category: category, rule: RepeatRule(group: "new", pattern: pattern, from: start, each: 1),
      first: month.map(DeterministicIdentity.monthKey) ?? start / 100, overwrite: true,
      live: rows(category: category).filter { !$0.deleted },
      ownKeys: Set(ownMonths.map(DeterministicIdentity.monthKey)), spending: spending, each: { _ in 1 }
    ).effect
  }

  /// Adds the months that came inside the horizon since the last run, only ever after the last row of
  /// a repeat: a month the user deleted is never made again.
  @discardableResult
  func topUp() -> Int {
    guard GroupWriteGate.mayGenerateRows(space: space) else { return 0 }
    let ruled = rows().filter { $0.rule != nil }
    var made = 0
    for group in Dictionary(grouping: ruled, by: { $0.rule?.group ?? "" }).values {
      guard let newest = group.last(where: { !$0.deleted }), let rule = newest.rule, let last = group.map(\.key).max()
      else { continue }
      let end = lastKey(from: nowKey * 100 + 1)
      guard last < end else { continue }
      let later = Self.months(rule, from: last, through: end).filter { $0.key > last }
      guard !later.isEmpty else { continue }
      let taken = amounts(rows(category: newest.category).filter { !$0.deleted }, through: end)
      let months = later.filter { taken[$0.key] == nil }
      let each = rule.each ?? newest.each
      guard !months.isEmpty else { continue }
      do {
        try write {
          for (key, times) in months.sorted(by: { $0.key < $1.key }) {
            try insert(category: newest.category, key: key, amount: each * times, rule: rule)
            made += 1
          }
        }
      } catch {
        logError("[Repeat] Could not add allocation months: \(error)")
      }
    }
    return made
  }

  // MARK: - Edit

  /// A new amount per time, for the months in the scope.
  func edit(id: Int, each: Int, option: AllocationEditOption) throws {
    guard each > 0 else { throw BudgetAllocationError.invalidAmount }
    guard let target = row(id: id), !target.deleted else { throw BudgetAllocationError.allocationNotFound }
    let changed = members(of: target).filter { row in
      switch option {
      case .currentOnly: return row.id == id
      case .futureOnly: return row.key >= target.key
      case .throughMonth(let last): return row.key >= target.key && row.key <= DeterministicIdentity.monthKey(last)
      case .all: return true
      }
    }
    // The months made later follow an edit of the whole repeat, or of this month on.
    let staysForLater: Bool
    switch option {
    case .currentOnly, .throughMonth: staysForLater = false
    case .futureOnly, .all: staysForLater = true
    }
    try check(changed, delete: false)
    try write {
      for row in changed {
        let times = max(1, row.rule.map { Self.times($0, in: row.key) } ?? 1)
        try set(row, amount: each * times, rule: staysForLater ? row.rule?.with(each: each) : row.rule)
      }
    }
  }

  /// Changes the repeat from the opened month on, never in a month before this one. `newEach` nil: each
  /// month keeps its own amount per time.
  ///
  /// Rows stay where the new repeat still has their month, extra rows go and missing ones are made, as
  /// in `create`. Earlier rows keep the old repeat, which then ends. A series of the older kind gets a
  /// rule on all its rows, so "all" still means all.
  func change(id: Int, to pattern: RepeatPattern, start: DayNumber, newEach: Int?, spending: [Int: Int]) throws {
    guard newEach.map({ $0 > 0 }) ?? true else { throw BudgetAllocationError.invalidAmount }
    let change = try planChange(id: id, to: pattern, start: start, newEach: newEach, spending: spending)
    guard !change.plan.repeats.isEmpty else { throw TransactionError.repeatHasNoDates }
    let cutoff = change.plan.range.lowerBound
    let past = change.own.filter { $0.key < cutoff }
    try check(past, delete: false)
    try write {
      try apply(change.plan, category: change.target.category, live: change.live, own: change.own, overwrite: true)
      let monthly = RepeatRule(
        group: change.plan.rule.group, pattern: RepeatPattern(days: [.day(1)]),
        from: (change.own.map(\.key).min() ?? cutoff) * 100 + 1, each: change.target.each
      ).ended(beforeMonth: cutoff)
      for row in past {
        try set(row, amount: row.amount, rule: row.rule?.ended(beforeMonth: cutoff) ?? monthly)
      }
      // The deleted months of an older series join the group too, so the next change skips them as well.
      for row in change.holes where row.rule == nil {
        try run("UPDATE \(ledger.table) SET repeat_rule = ? WHERE id = ?;", [monthly.text, row.id])
      }
    }
  }

  /// What `change` would do to other allocations, and which of its own months go.
  func effect(changing id: Int, to pattern: RepeatPattern, start: DayNumber, spending: [Int: Int]) -> Effect {
    (try? planChange(id: id, to: pattern, start: start, newEach: nil, spending: spending))?.plan.effect ?? Effect()
  }

  private func planChange(
    id: Int, to pattern: RepeatPattern, start: DayNumber, newEach: Int?, spending: [Int: Int]
  ) throws -> (plan: Plan, target: Row, live: [Row], own: [Row], holes: [Row]) {
    guard let target = row(id: id), !target.deleted else { throw BudgetAllocationError.allocationNotFound }
    let all = rows(category: target.category)
    let head = target.parent ?? target.id
    func belongs(_ row: Row) -> Bool {
      if let group = target.rule?.group { return row.rule?.group == group }
      return row.id == target.id || (row.rule == nil && (row.id == head || row.parent == head))
    }
    let live = all.filter { !$0.deleted }
    let own = live.filter(belongs)
    let ownIds = Set(own.map(\.id))
    // A month the user deleted stays deleted. One after the last row is not one of those: the repeat
    // ended there, and now it may go on.
    let lastLive = own.map(\.key).max() ?? 0
    let holes = all.filter { $0.deleted && belongs($0) && $0.key < lastLive }
    let each = newEach ?? target.rule?.each ?? target.each
    let plan = makePlan(
      category: target.category,
      rule: RepeatRule(
        group: target.rule?.group ?? UUID().uuidString, pattern: pattern, from: start, each: each),
      first: max(target.key, nowKey), overwrite: true, live: live, own: own,
      holes: Set(holes.map(\.key)).subtracting(live.map(\.key)), spending: spending,
      each: { row in newEach ?? row.flatMap { ownIds.contains($0.id) ? $0.each : nil } ?? each })
    return (plan, target, live, own, holes)
  }

  // MARK: - Delete

  /// One month: the row keeps its rule, so the month does not come back. Later months or all: the
  /// repeat ends before the first deleted one.
  func delete(id: Int, option: AllocationDeleteOption) throws {
    guard let target = row(id: id), !target.deleted else { throw BudgetAllocationError.allocationNotFound }
    let own = members(of: target)
    let doomed: [Row]
    switch option {
    case .currentOnly: doomed = [target]
    case .futureOnly: doomed = own.filter { $0.key >= target.key }
    case .all: doomed = own
    }
    try check(doomed, delete: true)
    let left = option == .futureOnly ? own.filter { $0.key < target.key } : []
    try check(left, delete: false)
    try write {
      for row in doomed {
        if option == .currentOnly { try markDeleted(row) } else { try remove(row) }
      }
      for row in left { try set(row, amount: row.amount, rule: row.rule?.ended(beforeMonth: target.key)) }
    }
  }

  // MARK: - Write

  /// A wallet row that holds from its month on. A month's own row wins over it, so it is never replaced.
  private func coversLaterMonths(_ row: Row) -> Bool { ledger != .main && row.isRecurring }

  private var clock: Int { Int(Date().timeIntervalSince1970) }

  private func write(_ work: () throws -> Void) throws {
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) { try db.inTransaction(work) }
    // Posted once per change, on the main queue: the screens that listen redraw with UIKit.
    let name: Notification.Name = ledger == .main ? .allocationDataChanged : .walletDataChanged
    DispatchQueue.main.async { NotificationCenter.default.post(name: name, object: nil) }
  }

  private func run(_ sql: String, _ bindings: [Any?]) throws {
    guard db.runStatement(sql, bindings) else { throw TransactionError.databaseError }
  }

  /// The row leaves any older series: a parent link would let that series fill and delete it.
  private func set(_ row: Row, amount: Int, rule: RepeatRule?) throws {
    let parent = ledger == .main ? "parent_allocation_id = NULL, parent_allocation_uuid = NULL, " : ""
    try run(
      "UPDATE \(ledger.table) SET allocated_amount = ?, repeat_rule = ?, is_recurring = 0, " + parent
        + "sync_status = 'pending', updated_at = ? WHERE id = ?;", [amount, rule?.text, clock, row.id])
  }

  /// Deletes a row the repeat no longer has. It leaves the repeat first: a deleted row that still has
  /// the rule means "the user removed this one month".
  private func remove(_ row: Row) throws {
    try set(row, amount: row.amount, rule: nil)
    try markDeleted(row)
  }

  private func markDeleted(_ row: Row) throws {
    try run(
      """
      UPDATE \(ledger.table) SET is_deleted = 1, updated_at = ?,
             sync_status = CASE WHEN ck_record_id IS NULL THEN 'pending' ELSE 'pendingDelete' END
       WHERE id = ?;
      """, [clock, row.id])
  }

  private func insert(category: String, key: Int, amount: Int, rule: RepeatRule?) throws {
    let month = Self.anchor(key)
    // The same row on every device, so two phones that top up at once make one row.
    let uuid = rule.map { DeterministicIdentity.allocationRepeat(group: $0.group, month: key) } ?? UUID().uuidString
    switch ledger {
    case .main:
      let id = db.insertBudgetAllocation(
        BudgetAllocationModel(
          monthDate: month, categoryKey: category, allocatedAmount: amount, sharedGroupId: scope.groupId))
      guard id > 0 else { throw TransactionError.databaseError }
      guard let rule else { return }
      db.assignDeterministicUuid(table: ledger.table, localId: id, uuid: uuid)
      try run("UPDATE BudgetAllocations SET repeat_rule = ? WHERE id = ?;", [rule.text, id])
    case .wallet(let currency):
      // The month's own empty row (a month deleted from a series) would compete with the new one.
      for row in rows(category: category) where !row.deleted && !row.isRecurring && row.key == key { try markDeleted(row) }
      try run(
        """
        UPDATE CurrencyBudgetAllocations
           SET allocated_amount = ?, repeat_rule = ?, is_recurring = 0, is_deleted = 0, sync_status = 'pending', updated_at = ?
         WHERE uuid = ? AND is_deleted = 1 AND month_date = ? AND currency = ? AND category_key = ?;
        """, [amount, rule?.text, clock, uuid, month, currency, category])
      if db.lastChangeCount > 0 { return }
      try run(
        """
        INSERT INTO CurrencyBudgetAllocations
          (uuid, currency, month_date, category_key, allocated_amount, is_recurring, repeat_rule, user_id, created_at,
           updated_at, shared_group_id, created_by_uid)
        VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?);
        """,
        [db.uuidIsHeld(uuid, in: ledger.table) ? UUID().uuidString : uuid, currency, month, category, amount, rule?.text,
         scope.localUid, clock, clock, scope.groupId, scope.localUid])
    }
  }

  /// A wallet row that holds from its month on. Amount 0 ends the one before it.
  private func insertCovering(category: String, month: Int, amount: Int) throws {
    guard case .wallet(let currency) = ledger else { return }
    try run(
      """
      INSERT INTO CurrencyBudgetAllocations
        (uuid, currency, month_date, category_key, allocated_amount, is_recurring, user_id, created_at, updated_at,
         shared_group_id, created_by_uid)
      VALUES (?, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?);
      """,
      [UUID().uuidString, currency, month, category, amount, scope.localUid, clock, clock, scope.groupId, scope.localUid])
  }

  // MARK: - Rights in a group

  private func checkCreate() throws { try GroupWriteGate.checkCreate(.budgets, space: space) }

  /// Every right before the first write: a refused row must not leave half of a change behind.
  private func check(_ rows: [Row], delete: Bool) throws {
    try GroupWriteGate.checkRows(ledger == .main ? .allocations : .walletAllocations, ids: rows.map(\.id), delete: delete,
      space: space)
  }
}
