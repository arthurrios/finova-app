//
//  RepeatSeries.swift
//  Finova
//
//  Makes, tops up, edits, changes and deletes the rows of a repeat that carries a `RepeatRule`.
//  Runs on `RecurringTransactionManager.operationQueue`, like every other series write.
//

import Foundation

/// The new repeat for a transaction that already repeats.
struct RepeatChange: Equatable {
  var pattern: RepeatPattern
  /// First rows of other series that become part of this one (a salary kept as two series).
  var joining: Set<Int> = []
}

/// Another series that looks like the same money on another day.
struct JoinableSeries: Equatable {
  let headId: Int
  let day: Int
  let count: Int
}

final class RepeatSeries {
  private let repo: TransactionRepository
  private let db: DBHelper
  private let manager: RecurringTransactionManager
  private let now: Date

  init(repo: TransactionRepository, db: DBHelper, manager: RecurringTransactionManager? = nil, now: Date = Date()) {
    self.repo = repo
    self.db = db
    self.manager = manager ?? RecurringTransactionManager(transactionRepo: repo, db: db)
    self.now = now
  }

  // MARK: - Read

  /// The rule of every row that has one, deleted rows too.
  private func ruleRows() -> [(id: Int, rule: RepeatRule, deleted: Bool, day: DayNumber, slot: Int)] {
    db.queryRows(
      """
      SELECT id, repeat_rule, COALESCE(is_deleted, 0) AS gone, COALESCE(unadjusted_date, date) AS day,
             COALESCE(series_period, budget_month_date) AS slot
        FROM Transactions WHERE repeat_rule IS NOT NULL;
      """, []
    ).compactMap { row in
      guard let id = row["id"] as? Int, let rule = RepeatRule(text: row["repeat_rule"] as? String),
        let day = row["day"] as? Int
      else { return nil }
      return (
        id, rule, (row["gone"] as? Int ?? 0) != 0,
        RepeatCalendar.number(Date(timeIntervalSince1970: TimeInterval(day))), row["slot"] as? Int ?? 0
      )
    }
  }

  static func rule(of id: Int, db: DBHelper = .shared) -> RepeatRule? {
    let row = db.queryRows("SELECT repeat_rule FROM Transactions WHERE id = ?;", [id]).first
    return RepeatRule(text: row?["repeat_rule"] as? String)
  }

  /// The rule to show for a row: its own, or "every month on its first row's day" for a plain series.
  static func shownPattern(of tx: Transaction, in all: [Transaction], db: DBHelper = .shared) -> RepeatPattern {
    if let id = tx.id, let rule = rule(of: id, db: db) { return rule.pattern }
    let head = tx.parentTransactionId ?? tx.id
    let days = all.filter { ($0.parentTransactionId ?? $0.id) == head }
      .map { RepeatCalendar.number($0.unadjustedDate) % 100 }
    return RepeatPattern(days: [.day(days.max() ?? RepeatCalendar.number(tx.unadjustedDate) % 100)])
  }

  private func day(_ tx: Transaction) -> DayNumber { RepeatCalendar.number(tx.unadjustedDate) }

  private func lastDay(from start: DayNumber) -> DayNumber {
    let startMonth = (RepeatCalendar.date(start) ?? now).monthAnchor
    let horizon = Date.fromMonthAnchor(SeriesMonths.horizonAnchor(start: startMonth, asOf: now))
    let parts = RepeatCalendar.parts(of: horizon)
    return parts.year * 10_000 + parts.month * 100 + HolidayCalendar.daysInMonth(parts.month, year: parts.year)
  }

  /// Live rows of one repeat, in order.
  private func members(of group: String, in all: [Transaction]) -> [(tx: Transaction, rule: RepeatRule)] {
    let rules = Dictionary(
      ruleRows().filter { $0.rule.group == group && !$0.deleted }.map { ($0.id, $0.rule) }, uniquingKeysWith: { a, _ in a })
    return all.compactMap { tx in tx.id.flatMap { rules[$0] }.map { (tx, $0) } }
      .sorted { ($0.tx.unadjustedDate, $0.rule.lane) < ($1.tx.unadjustedDate, $1.rule.lane) }
  }

  // MARK: - Create

  /// Writes every row of a new repeat, from its first day through the horizon or its end. Returns the
  /// ids, or throws when the pattern has no day at all.
  @discardableResult
  func create(_ model: TransactionModel, pattern: RepeatPattern) throws -> [Int] {
    let first = RepeatCalendar.number(
      Date(timeIntervalSince1970: TimeInterval(model.data.unadjustedDateTimestamp ?? model.data.dateTimestamp)))
    let rule = RepeatRule(group: UUID().uuidString, pattern: pattern, from: first)
    let template = Transaction(data: try UITransactionData(from: model.data))
    let days = rule.occurrences(from: first, through: lastDay(from: first))
    guard !days.isEmpty else { throw TransactionError.repeatHasNoDates }

    var heads: [String: Int] = [:]
    var ids: [Int] = []
    try db.inTransaction {
      for day in days {
        let id = try insert(
          template, on: day, rule: rule, parentId: heads[day.lane], scope: nil, baseRule: template.businessDayRule)
        heads[day.lane] = heads[day.lane] ?? id
        ids.append(id)
      }
    }
    remind(ids)
    return ids
  }

  /// Adds the months that came inside the horizon since the last run. Only ever after the last row
  /// of a day, so a row the user removed or moved is never made again.
  @discardableResult
  func topUp() -> Int {
    let rows = ruleRows()
    guard !rows.isEmpty else { return 0 }
    let live = Dictionary(
      repo.fetchAllTransactions().compactMap { tx in tx.id.map { ($0, tx) } }, uniquingKeysWith: { a, _ in a })
    let scopes = repo.fetchSharedGroupIds()
    var made: [Int] = []

    for (_, group) in Dictionary(grouping: rows, by: { $0.rule.group }) {
      let alive = group.filter { !$0.deleted && live[$0.id] != nil }.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
      guard let newest = alive.last else { continue }
      let rule = newest.rule
      let lanes = rule.pattern.unit == .month ? rule.pattern.days.map(\.token) : [""]
      for lane in lanes {
        let own = lane.isEmpty ? group : group.filter { $0.rule.lane == lane }
        // A deleted last row: an older version of the app ended this day of the repeat.
        guard let last = own.max(by: { ($0.day, $0.id) < ($1.day, $1.id) }), !last.deleted else { continue }
        for next in rule.occurrences(from: last.day, through: lastDay(from: RepeatCalendar.number(now)))
        where next.day > last.day && (lane.isEmpty || (next.lane == lane && slot(of: next) > last.slot)) {
          let sameLane = alive.last { $0.rule.lane == next.lane && $0.rule.pattern.unit == rule.pattern.unit }
          guard let template = live[lane.isEmpty ? newest.id : (sameLane ?? newest).id] else { continue }
          let parent = sameLane.flatMap { live[$0.id]?.parentTransactionId }
          do {
            let id = try insert(
              template, on: next, rule: rule, parentId: parent, scope: scopes[newest.id],
              baseRule: next.isLastWorkday ? .exact : template.businessDayRule)
            made.append(id)
          } catch {
            logError("[Repeat] Could not add \(next.day): \(error)")
          }
        }
      }
    }
    if !made.isEmpty { WalletService.shared.copySplitToNewMonths(ids: made) }
    remind(made)
    return made.count
  }

  private func slot(of day: RepeatRule.Occurrence) -> Int { (RepeatCalendar.date(day.day) ?? now).monthAnchor }

  // MARK: - Edit

  /// Saves an edit, and the new repeat when there is one. Values first, then days.
  ///
  /// `newData` holds what the form shows for the opened row. On other days of the repeat only the
  /// values the user really changed are written, so each day keeps its own amount.
  func edit(id: Int, newData: TransactionModel, option: RecurringEditOption, change: RepeatChange?) throws {
    guard let target = repo.fetchAllTransactions().first(where: { $0.id == id }) else {
      throw TransactionError.transactionNotFound
    }
    var change = change
    let picked = RepeatCalendar.number(
      Date(timeIntervalSince1970: TimeInterval(newData.data.unadjustedDateTimestamp ?? newData.data.dateTimestamp)))
    let moved = picked != day(target)
    let rule = Self.rule(of: id, db: db)

    // A new date on "from here on" is a new day for the repeat.
    if change == nil, moved, option != .currentSelection, let rule {
      var pattern = rule.pattern
      if pattern.unit == .month, let old = RepeatDay(token: rule.lane) {
        pattern.days = Array(Set(pattern.days.filter { $0 != old } + [.day(picked % 100)])).sorted()
      }
      change = RepeatChange(pattern: pattern)
    }

    try writeValues(target: target, rule: rule, newData: newData, option: option)
    if let change {
      try applyChange(change, targetId: id, picked: picked, moved: moved, newData: newData)
    }
  }

  private func writeValues(
    target: Transaction, rule: RepeatRule?, newData: TransactionModel, option: RecurringEditOption
  ) throws {
    let all = repo.fetchAllTransactions()
    let head = target.parentTransactionId ?? target.id
    let rows: [(tx: Transaction, lane: String)] =
      rule.map { rule in members(of: rule.group, in: all).map { ($0.tx, $0.rule.lane) } }
      ?? all.filter { $0.id == head || $0.parentTransactionId == head }.map { ($0, "") }
    let lane = rule?.lane ?? ""
    let from = day(target)

    var written: [Int] = []
    try db.inTransaction {
      for row in rows {
        let isTarget = row.tx.id == target.id
        let sameDay = row.lane == lane || rule?.pattern.unit == .week
        switch option {
        case .currentSelection: guard isTarget else { continue }
        case .futureThisDay: guard sameDay, day(row.tx) >= from else { continue }
        case .futureOnly: guard day(row.tx) >= from else { continue }
        case .all: break
        }
        try write(newData, over: row.tx, comparedTo: sameDay ? nil : target, lane: row.lane)
        if let id = row.tx.id { written.append(id) }
      }
    }
    remind(written)
  }

  /// `comparedTo` nil writes every value; otherwise only those that differ from that row.
  private func write(_ new: TransactionModel, over tx: Transaction, comparedTo base: Transaction?, lane: String) throws {
    guard let id = tx.id else { return }
    let data = new.data
    let all = base == nil
    let amountChanged = base.map { Self.amountDiffers($0, amount: data.amount, foreign: data.foreign) } ?? true
    let businessRule: BusinessDayRule
    if lane == RepeatDay.lastWorkday.token {
      businessRule = .previousBusinessDay
    } else {
      businessRule = all || base?.businessDayRule != data.businessDayRule ? data.businessDayRule : tx.businessDayRule
    }
    let card = all || base?.creditCardId != data.creditCardId ? data.creditCardId : tx.creditCardId
    let adjusted = BusinessDayAdjuster.adjust(tx.unadjustedDate, rule: businessRule, calendar: RepeatCalendar.calendar)
    try update(
      tx, title: all || base?.title != data.title ? data.title : tx.title,
      category: all || base?.category.key != data.category ? data.category : tx.category.key,
      type: all || base?.type.key != data.type ? data.type : tx.type.key,
      amount: amountChanged ? data.amount : tx.amount, card: card,
      unadjusted: tx.unadjustedDate, adjusted: businessRule == tx.businessDayRule ? tx.date : adjusted,
      businessRule: businessRule)
    if amountChanged { manager.applyForeignEdit(instanceId: id, before: tx, newData: new) }
  }

  /// Did the user type another amount? Money in another currency is compared in that currency: its
  /// value in the app currency moves with the rate, with no edit at all.
  static func amountDiffers(_ old: Transaction, amount: Int, foreign: ForeignAmount?) -> Bool {
    guard let a = old.foreign, let b = foreign, a.currency == b.currency else {
      return old.amount != amount || (old.foreign == nil) != (foreign == nil)
    }
    return a.amount != b.amount || a.feeBps != b.feeBps || a.spreadMicros != b.spreadMicros
  }

  private func update(
    _ tx: Transaction, title: String, category: String, type: String, amount: Int, card: Int?,
    unadjusted: Date, adjusted: Date, businessRule: BusinessDayRule
  ) throws {
    guard let id = tx.id else { return }
    let slot = RepeatCalendar.number(unadjusted) == day(tx) ? tx.seriesPeriod : unadjusted.monthAnchor
    let isHead = tx.parentTransactionId == nil || tx.parentTransactionId == id
    // Not `updateTransactionDirectly`: that cancels a reminder per row, a call that blocks, and a
    // series has over a hundred rows. `remind` does it once for all.
    try GroupWriteGate.checkRows(.transactions, ids: [id], delete: false)
    TransactionRepository.invalidateCache()
    try db.updateTransaction(
      TransactionModel(
        id: id, title: title, category: category, amount: amount, type: type,
        dateTimestamp: Int(adjusted.timeIntervalSince1970), budgetMonthDate: slot,
        isRecurring: isHead ? tx.isRecurring : false, parentTransactionId: tx.parentTransactionId,
        originalAmount: tx.originalAmount, creditCardId: card,
        statementId: card == tx.creditCardId ? tx.statementId : nil,
        isCreditCardStatement: card == nil ? nil : false, businessDayRule: businessRule,
        unadjustedDateTimestamp: Int(unadjusted.timeIntervalSince1970), seriesPeriod: slot))
    guard card != tx.creditCardId || (card != nil && RepeatCalendar.number(unadjusted) != day(tx)) else { return }
    if card == nil { try repo.clearCreditCardFields(transactionId: id) }
    if let card { manager.assignToCurrentStatement(transactionId: id, creditCardId: card, date: unadjusted) }
    if let old = tx.statementId { manager.recalculateStatement(old) }
  }

  // MARK: - Change the repeat

  /// Moves the rows from the opened one on (never a day that already passed) to the new days.
  ///
  /// Rows are kept and moved where they can be, so amounts, notes to other devices and wallet parts
  /// stay on them. Extra rows are deleted, missing ones are made. Earlier rows keep the old days and
  /// stop there.
  private func applyChange(
    _ change: RepeatChange, targetId: Int, picked: DayNumber, moved: Bool, newData: TransactionModel
  ) throws {
    let all = repo.fetchAllTransactions()
    guard let target = all.first(where: { $0.id == targetId }) else { throw TransactionError.transactionNotFound }
    let oldRule = Self.rule(of: targetId, db: db)
    let head = target.parentTransactionId ?? targetId
    let own: [Transaction] = oldRule.map { rule in members(of: rule.group, in: all).map(\.tx) }
      ?? all.filter { $0.id == head || $0.parentTransactionId == head }
    let joined = joinedRows(change.joining, in: all)
    let ownIds = Set(own.compactMap(\.id))
    let old = own + joined.filter { $0.id.map { !ownIds.contains($0) } ?? false }

    let today = RepeatCalendar.number(now)
    // A weekly repeat starts from the picked date; a monthly one takes its days from the pattern.
    let start = moved && change.pattern.unit == .week ? picked : day(target)
    let rule = RepeatRule(group: oldRule?.group ?? UUID().uuidString, pattern: change.pattern, from: start)
    let cutoff = max(min(day(target), start), today)
    var pool = old.filter { day($0) >= cutoff }.sorted { day($0) < day($1) }
    let past = old.filter { day($0) < cutoff }

    // A month the user deleted stays deleted. A month after the last row is not one of those: the
    // repeat ended there, and now it may go on.
    let deletedSlots = repo.fetchDeletedChildAnchors()
    let newLanes = Set(rule.pattern.days.map(\.token))
    var gone: [(lane: String, slots: Set<Int>)] = []
    for (parent, rows) in Dictionary(grouping: old, by: { $0.parentTransactionId ?? $0.id ?? 0 }) {
      let live = Set(rows.map(\.seriesPeriod))
      let holes = (deletedSlots[parent] ?? []).filter { $0 < live.max() ?? 0 && !live.contains($0) }
      if !holes.isEmpty, let first = rows.first { gone.append((laneToken(first, in: rows), holes)) }
    }
    let days = rule.occurrences(from: cutoff, through: lastDay(from: start)).filter { next in
      !gone.contains { $0.slots.contains(slot(of: next)) && ($0.lane == next.lane || !newLanes.contains($0.lane)) }
    }

    // Which row goes to which day: first the same day, then the nearest one in the month.
    var match: [Int: Transaction] = [:]
    func take(_ index: Int, where fits: (Transaction) -> Bool) {
      guard match[index] == nil, let found = pool.firstIndex(where: fits) else { return }
      match[index] = pool.remove(at: found)
    }
    for (index, next) in days.enumerated() { take(index) { self.day($0) == next.day } }
    let pairs = days.enumerated().flatMap { index, next in
      pool.filter { $0.seriesPeriod == slot(of: next) }.map { (index, $0.id ?? 0, abs(self.day($0) - next.day)) }
    }.sorted { ($0.2, $0.0, $0.1) < ($1.2, $1.0, $1.1) }
    for (index, id, _) in pairs { take(index) { $0.id == id } }

    let poolIds = pool.compactMap(\.id)
    try GroupWriteGate.checkRows(.transactions, ids: match.values.compactMap(\.id), delete: false)
    try GroupWriteGate.checkRows(.transactions, ids: poolIds, delete: true)

    // The weekend rule of a row on a plain day. A last-workday row always holds "previous business
    // day"; when it moves to a plain day, it takes the rule the form shows.
    func plainRule(_ row: Transaction) -> BusinessDayRule {
      let lane = row.id.flatMap { Self.rule(of: $0, db: db)?.lane }
      return lane == RepeatDay.lastWorkday.token ? newData.data.businessDayRule : row.businessDayRule
    }

    // Values for days that have no row yet: a row now on the same day of the month, else the opened one.
    var templates: [String: Transaction] = [:]
    for (index, next) in days.enumerated() { templates[next.lane] = templates[next.lane] ?? match[index] }
    // Read before any rule is written.
    let plainRules = templates.mapValues(plainRule)
    let targetRule = plainRule(target)
    let scope = repo.fetchSharedGroupIds()[targetId]

    var heads: [String: Int] = [:]
    var made: [Int] = []
    try db.inTransaction {
      for (index, next) in days.enumerated() {
        let id: Int
        if let row = match[index], let rowId = row.id {
          id = rowId
          let businessRule: BusinessDayRule = next.isLastWorkday ? .previousBusinessDay : plainRule(row)
          if day(row) != next.day || row.businessDayRule != businessRule, let unadjusted = RepeatCalendar.date(next) {
            try update(
              row, title: row.title, category: row.category.key, type: row.type.key, amount: row.amount,
              card: row.creditCardId, unadjusted: unadjusted,
              adjusted: BusinessDayAdjuster.adjust(unadjusted, rule: businessRule, calendar: RepeatCalendar.calendar),
              businessRule: businessRule)
          }
          if row.isRecurring == true { stopOldSeries(id) }
          try repo.updateTransactionParentId(transactionId: id, parentId: heads[next.lane] ?? id)
          setRule(rule.onLane(next.lane), ids: [id])
        } else {
          let template = templates[next.lane] ?? target
          id = try insert(
            template, on: next, rule: rule, parentId: heads[next.lane], scope: scope, baseRule: plainRules[next.lane] ?? targetRule)
          made.append(id)
        }
        heads[next.lane] = heads[next.lane] ?? id
      }

      // The old days end before the new ones start. They stay part of this repeat.
      let last = RepeatCalendar.dayBefore(cutoff)
      for row in past {
        guard let id = row.id else { continue }
        if row.isRecurring == true { stopOldSeries(id) }
        var ended = Self.rule(of: id, db: db)
          ?? RepeatRule(
            group: rule.group, pattern: RepeatPattern(days: [.day(anchorDay(of: row, in: past))]), from: day(row),
            lane: laneToken(row, in: past))
        ended.group = rule.group
        ended.pattern.until = min(ended.pattern.until ?? last, last)
        setRule(ended, ids: [id])
      }
    }
    try remove(poolIds)
    if !made.isEmpty { WalletService.shared.copySplitToNewMonths(ids: made) }
    remind(match.values.compactMap(\.id) + made)
  }

  /// The day a row's series repeats on: the largest one, as short months clamp it.
  private func anchorDay(of row: Transaction, in rows: [Transaction]) -> Int {
    let head = row.parentTransactionId ?? row.id
    return rows.filter { ($0.parentTransactionId ?? $0.id) == head }.map { day($0) % 100 }.max() ?? day(row) % 100
  }

  private func laneToken(_ row: Transaction, in rows: [Transaction]) -> String {
    if let id = row.id, let rule = Self.rule(of: id, db: db) { return rule.lane }
    return String(anchorDay(of: row, in: rows))
  }

  private func stopOldSeries(_ id: Int) {
    db.runStatement(
      "UPDATE Transactions SET is_recurring = 0, sync_status = 'pending', updated_at = ? WHERE id = ?;",
      [Int(Date().timeIntervalSince1970), id])
    TransactionRepository.invalidateCache()
  }

  /// Deletes rows the repeat no longer has. They leave it first: a deleted row that is still in a
  /// series means "the user removed this one month", and it would never come back.
  private func remove(_ ids: [Int]) throws {
    guard !ids.isEmpty else { return }
    try GroupWriteGate.checkRows(.transactions, ids: ids, delete: true)
    for id in ids {
      db.runStatement(
        "UPDATE Transactions SET parent_transaction_id = id, repeat_rule = NULL, sync_status = 'pending' WHERE id = ?;", [id])
    }
    TransactionRepository.invalidateCache()
    try repo.deleteBatch(ids: ids)
  }

  /// Every row of the series that `heads` start, with the other days of their repeat.
  private func joinedRows(_ heads: Set<Int>, in all: [Transaction]) -> [Transaction] {
    guard !heads.isEmpty else { return [] }
    let groups = Set(heads.compactMap { Self.rule(of: $0, db: db)?.group })
    let ids = Set(groups.flatMap { members(of: $0, in: all).compactMap(\.tx.id) })
    return all.filter { tx in
      guard let id = tx.id else { return false }
      return ids.contains(id) || heads.contains(id) || tx.parentTransactionId.map(heads.contains) ?? false
    }
  }

  /// Other series that look like the same thing on another day: same name, category, type, card and
  /// currency, with rows still to come. The user is asked before they join.
  func joinable(with id: Int) -> [JoinableSeries] {
    let all = repo.fetchAllTransactions()
    guard let target = all.first(where: { $0.id == id }) else { return [] }
    let today = RepeatCalendar.number(now)
    let group = Self.rule(of: id, db: db)?.group
    let own = target.parentTransactionId ?? id
    let scopes = repo.fetchSharedGroupIds()
    let twins = all.filter { tx in
      guard let txId = tx.id, let parent = tx.parentTransactionId, parent != own, tx.mode == .recurring else { return false }
      return scopes[txId] == scopes[id] && tx.title.lowercased() == target.title.lowercased()
        && tx.category == target.category && tx.type == target.type && tx.creditCardId == target.creditCardId
        && tx.foreign?.currency == target.foreign?.currency && day(tx) >= max(today, day(target))
    }
    return Dictionary(grouping: twins, by: { $0.parentTransactionId ?? 0 }).compactMap { head, rows in
      if let group, Self.rule(of: head, db: db)?.group == group { return nil }
      let common = Dictionary(grouping: rows, by: { day($0) % 100 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }
      return JoinableSeries(headId: head, day: common?.key ?? 1, count: rows.count)
    }.sorted { $0.headId < $1.headId }
  }

  // MARK: - Delete

  func delete(id: Int, option: RecurringCleanupOption) throws {
    let all = repo.fetchAllTransactions()
    guard let target = all.first(where: { $0.id == id }), let rule = Self.rule(of: id, db: db) else {
      throw TransactionError.transactionNotFound
    }
    let rows = members(of: rule.group, in: all)
    let from = day(target)
    let onlyThisDay = option == .futureThisDay && rule.pattern.unit == .month
    let doomed = rows.filter { row in
      option == .all || (day(row.tx) >= from && (!onlyThisDay || row.rule.lane == rule.lane))
    }
    let doomedIds = Set(doomed.compactMap(\.tx.id))
    let left = rows.filter { $0.tx.id.map { !doomedIds.contains($0) } ?? false }
    try remove(doomed.compactMap(\.tx.id))
    if onlyThisDay {
      // The other days go on without this one.
      for row in left {
        guard let rowId = row.tx.id, row.rule.pattern.until.map({ $0 >= from }) ?? true else { continue }
        var next = row.rule
        next.pattern.days.removeAll { $0.token == rule.lane }
        if next.pattern.days.isEmpty {
          next = row.rule
          next.pattern.until = min(next.pattern.until ?? Int.max, RepeatCalendar.dayBefore(from))
        }
        setRule(next, ids: [rowId])
      }
    } else {
      try end(left.map(\.tx), before: from)
    }
  }

  /// Rows that stay keep their rule, with the last day before `day`.
  private func end(_ rows: [Transaction], before day: DayNumber) throws {
    let last = RepeatCalendar.dayBefore(day)
    for row in rows {
      guard let id = row.id, var rule = Self.rule(of: id, db: db), rule.pattern.until.map({ $0 > last }) ?? true
      else { continue }
      rule.pattern.until = last
      setRule(rule, ids: [id])
    }
  }

  // MARK: - Write

  private func setRule(_ rule: RepeatRule, ids: [Int]) {
    for id in ids {
      db.runStatement(
        "UPDATE Transactions SET repeat_rule = ?, sync_status = 'pending', updated_at = ? WHERE id = ?;",
        [rule.text, Int(Date().timeIntervalSince1970), id])
    }
  }

  private func insert(
    _ template: Transaction, on next: RepeatRule.Occurrence, rule: RepeatRule, parentId: Int?, scope: String?,
    baseRule: BusinessDayRule
  ) throws -> Int {
    guard let unadjusted = RepeatCalendar.date(next) else { throw TransactionError.invalidDateFormat }
    let businessRule: BusinessDayRule = next.isLastWorkday ? .previousBusinessDay : baseRule
    let adjusted = BusinessDayAdjuster.adjust(unadjusted, rule: businessRule, calendar: RepeatCalendar.calendar)
    // Income in another currency: the newest rate, never the lock of the row it copies.
    let foreign = template.foreign?.unlockedCopy()
    let amount = foreign.flatMap { fx in
      ForeignCurrencyService.shared.cachedLatest(for: fx.currency).map {
        FxConversion.convert(
          fxAmount: fx.amount, currency: fx.currency, rateMicros: $0.rateMicros,
          appCurrency: ForeignCurrencyService.shared.appCurrency, feeBps: fx.feeBps, spreadMicros: fx.spreadMicros)
      }
    } ?? template.amount
    let slot = unadjusted.monthAnchor
    let id = try repo.insertTransactionAndGetId(
      TransactionModel(
        title: template.title, category: template.category.key, amount: amount, type: template.type.key,
        dateTimestamp: Int(adjusted.timeIntervalSince1970), budgetMonthDate: slot, isRecurring: false,
        parentTransactionId: parentId, creditCardId: template.creditCardId, businessDayRule: businessRule,
        unadjustedDateTimestamp: Int(unadjusted.timeIntervalSince1970), seriesPeriod: slot, foreign: foreign))
    // The same row on every device, so two phones that top up at once make one row.
    db.assignDeterministicUuid(
      table: "Transactions", localId: id,
      uuid: DeterministicIdentity.repeatInstance(group: rule.group, lane: next.lane, day: next.day))
    if parentId == nil { try repo.updateParentTransactionId(transactionId: id, parentId: id) }
    setRule(rule.onLane(next.lane), ids: [id])
    if let scope { repo.updateSharedGroupId(transactionId: id, groupId: scope) }
    if let card = template.creditCardId {
      manager.assignToCurrentStatement(transactionId: id, creditCardId: card, date: unadjusted)
    }
    return id
  }

  private static let reminderQueue = DispatchQueue(label: "recurring.repeat.reminders", qos: .utility)

  /// Every row has its own reminder, made only for the next 30 days. One cancel call for all of
  /// them, and away from the save: that call waits for the system and took seconds when measured.
  private func remind(_ ids: [Int]) {
    guard !ids.isEmpty else { return }
    let wanted = Set(ids)
    let limit = now.addingTimeInterval(31 * 86_400)
    let near = repo.fetchAllTransactions().filter { tx in
      tx.creditCardId == nil && tx.date >= now && tx.date <= limit && tx.id.map(wanted.contains) ?? false
    }
    Self.reminderQueue.async {
      TransactionNotificationManager.shared.cancelNotifications(for: ids)
      for tx in near { TransactionNotificationManager.shared.scheduleNotification(for: tx) }
    }
  }
}
