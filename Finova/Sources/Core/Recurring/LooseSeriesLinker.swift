//
//  LooseSeriesLinker.swift
//  Finova
//
//  Puts months that lost their series back into one, when the user asks for it.
//

import Foundation

/// Which rows would join, worked out from a list of rows only. Writes nothing.
///
/// A loose month has no live parent, no repeat flag and no installment number: the app shows it as a
/// single transaction, so an edit or delete reaches that row alone. Until 2026-12-30
/// `DBHelper.repairDanglingSeriesLinks` turned old repeat months into such rows. Nothing on the row
/// says it was a repeat, so this never runs by itself: the user opens one row and confirms.
struct LooseSeriesPlan: Equatable {
  /// The row the user opened. It becomes the first row of the series.
  let headId: Int
  /// The later months, in order. At most one per month.
  let memberIds: [Int]
  let firstMonth: Int
  let lastMonth: Int
  /// Matching rows left alone, because their month is already taken in this plan.
  let extraCopies: Int
  /// Months the series would gain if it repeats again.
  let monthsToAdd: Int
  /// Another series with the same name already holds some of these months.
  let overlap: Overlap

  enum Overlap: Equatable {
    case none
    /// On another day of the month. It can be right (a salary paid twice a month) or an old copy, so
    /// the user is told and picks.
    case otherDay
    /// On the same day: repeating this one too would show the transaction twice. Only linking.
    case sameDay
  }

  /// Rows in the series, the opened one included.
  var count: Int { memberIds.count + 1 }

  /// - Parameters:
  ///   - all: the live rows of ONE space (personal, or one family group).
  ///   - blocked: rows that must stay as they are (wallet transfers, statement payments).
  ///   - mayEdit: false for a row this member may not change. Asked only for rows that match.
  static func make(
    from headId: Int, in all: [Transaction], blocked: Set<Int>, asOf now: Date = Date(), mayEdit: (Int) -> Bool = { _ in true }
  ) -> LooseSeriesPlan? {
    let liveIds = Set(all.compactMap(\.id))
    let headsWithChildren = Set(all.compactMap { tx in
      tx.parentTransactionId.flatMap { $0 != tx.id ? $0 : nil }
    })

    func isLoose(_ tx: Transaction) -> Bool {
      guard let id = tx.id, !blocked.contains(id), !headsWithChildren.contains(id),
        tx.isRecurring != true, tx.hasInstallments != true, tx.installmentNumber == nil,
        tx.totalInstallments == nil, tx.isCreditCardStatement != true
      else { return false }
      return tx.parentTransactionId.map { !liveIds.contains($0) } ?? true
    }

    guard let head = all.first(where: { $0.id == headId }), isLoose(head), mayEdit(headId) else { return nil }

    func sameItem(_ tx: Transaction) -> Bool {
      name(tx) == name(head) && tx.category.key == head.category.key
        && tx.type.key == head.type.key
    }

    // The amount and the day may differ: prices change, and old rows carry a day that a weekend moved.
    let headDay = SeriesDay.anchorDay(of: head)
    let byId = Dictionary(all.compactMap { tx in tx.id.map { ($0, tx) } }, uniquingKeysWith: { a, _ in a })

    // A row that still points at a missing first row belongs with the rows that point there too, or
    // with rows on its own day. Without this, a second salary on another day of the month lent its
    // months to the first one.
    func belongs(_ tx: Transaction) -> Bool {
      guard let dead = tx.parentTransactionId else { return true }
      return dead == head.parentTransactionId || SeriesDay.anchorDay(of: tx) == headDay
    }

    let matches = all
      .filter {
        $0.id != headId && isLoose($0) && sameItem($0) && belongs($0)
          && $0.creditCardId == head.creditCardId
          && $0.foreign?.currency == head.foreign?.currency && $0.seriesPeriod >= head.seriesPeriod
          && ($0.id.map(mayEdit) ?? false)
      }
      .sorted { a, b in
        if a.seriesPeriod != b.seriesPeriod { return a.seriesPeriod < b.seriesPeriod }
        let aDay = SeriesDay.anchorDay(of: a) == headDay, bDay = SeriesDay.anchorDay(of: b) == headDay
        if aDay != bDay { return aDay }
        let aAmount = a.amount == head.amount, bAmount = b.amount == head.amount
        if aAmount != bAmount { return aAmount }
        return (a.id ?? 0) < (b.id ?? 0)
      }

    // One row per month, by slot AND by date. The clean-ups delete a second row of a series in one
    // month, so a second copy must never join.
    var slots: Set<Int> = [head.seriesPeriod]
    var dateMonths: Set<Int> = [head.date.monthAnchor]
    var members: [Transaction] = []
    for tx in matches where !slots.contains(tx.seriesPeriod) && !dateMonths.contains(tx.date.monthAnchor) {
      slots.insert(tx.seriesPeriod)
      dateMonths.insert(tx.date.monthAnchor)
      members.append(tx)
    }
    // Only a group that reaches into the future is a lost repeat. Past one-off rows that share a name
    // (rides, meals) are not.
    guard let last = members.last, last.seriesPeriod > now.monthAnchor else { return nil }

    let joined = Set(members.compactMap(\.id)).union([headId])
    let others = all.filter { sameItem($0) && $0.mode == .recurring && !joined.contains($0.id ?? headId) }
    // The day rule month generation uses: a row on the same day blocks that month, any other does not.
    let sameDayMonths = Set(
      others.filter { tx in
        SeriesDay.anchorDay(of: tx.parentTransactionId.flatMap { byId[$0] } ?? tx) == headDay
      }.map(\.seriesPeriod))
    let overlap: Overlap =
      !slots.isDisjoint(with: sameDayMonths) ? .sameDay
      : !slots.isDisjoint(with: Set(others.map(\.seriesPeriod))) ? .otherDay : .none
    let missing = SeriesMonths.seriesAnchors(start: head.seriesPeriod, asOf: now)
      .filter { !slots.contains($0) && !sameDayMonths.contains($0) }

    return LooseSeriesPlan(
      headId: headId,
      memberIds: members.compactMap(\.id),
      firstMonth: head.seriesPeriod,
      lastMonth: last.seriesPeriod,
      extraCopies: matches.count - members.count,
      monthsToAdd: missing.count,
      overlap: overlap)
  }

  static func name(_ tx: Transaction) -> String {
    tx.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// The old copies of a series that repeats: when old months lost their series, the user made the
/// repeat again, and now both show in the same months. Works out the rows only. Writes nothing.
struct OldCopiesPlan: Equatable {
  /// The row the user opened, in the series that stays.
  let openedId: Int
  /// The copies to delete, in order. At most one for each row of the series.
  let ids: [Int]
  let firstMonth: Int
  let lastMonth: Int
  /// Copies with another amount than the series has in that month, with the row of the series.
  let otherAmounts: [OtherAmount]
  /// More copies in the same months. They stay: two rows of one name in a month can both be real.
  let extraCopies: Int

  struct OtherAmount: Equatable {
    let copyId: Int
    let rowId: Int
  }

  /// A copy made by hand can be on a day a weekend moved, so it counts up to this many days away.
  static let dayReach = 3

  /// Only from today on: a past row is money that moved. `ruled`: rows with a repeat rule.
  static func make(
    for openedId: Int, in all: [Transaction], blocked: Set<Int>, ruled: Set<Int>, asOf now: Date = Date(),
    mayDelete: (Int) -> Bool = { _ in true }
  ) -> OldCopiesPlan? {
    let byId = Dictionary(all.compactMap { tx in tx.id.map { ($0, tx) } }, uniquingKeysWith: { a, _ in a })
    func headId(_ tx: Transaction) -> Int? { tx.parentTransactionId ?? tx.id }
    func repeats(_ tx: Transaction) -> Bool {
      if let id = tx.id, ruled.contains(id) { return true }
      return headId(tx).flatMap { byId[$0] }?.isRecurring == true
    }

    guard let opened = byId[openedId], opened.mode == .recurring, repeats(opened) else { return nil }
    let own = headId(opened)
    let today = Calendar.current.startOfDay(for: now)
    let series = all.filter { headId($0) == own && $0.unadjustedDate >= today }

    // Single rows, and rows of a series that no longer repeats.
    var copies = Dictionary(
      grouping: all.filter { tx in
        guard let id = tx.id, headId(tx) != own, !blocked.contains(id), !repeats(tx),
          tx.hasInstallments != true, tx.installmentNumber == nil, tx.totalInstallments == nil,
          tx.isCreditCardStatement != true
        else { return false }
        return LooseSeriesPlan.name(tx) == LooseSeriesPlan.name(opened)
          && tx.category.key == opened.category.key && tx.type.key == opened.type.key
          && tx.creditCardId == opened.creditCardId && tx.foreign?.currency == opened.foreign?.currency
          && tx.unadjustedDate >= today && mayDelete(id)
      }, by: \.seriesPeriod)

    var ids: [Int] = []
    var months: [Int] = []
    var otherAmounts: [OtherAmount] = []
    var extra = 0
    for row in series.sorted(by: { $0.unadjustedDate < $1.unadjustedDate }) {
      let day = SeriesDay.anchorDay(of: row)
      func distance(_ tx: Transaction) -> Int { abs(SeriesDay.anchorDay(of: tx) - day) }
      let near = (copies[row.seriesPeriod] ?? []).filter { distance($0) <= dayReach }.sorted { a, b in
        if (a.amount == row.amount) != (b.amount == row.amount) { return a.amount == row.amount }
        return (distance(a), a.id ?? 0) < (distance(b), b.id ?? 0)
      }
      guard let copy = near.first, let id = copy.id else { continue }
      copies[row.seriesPeriod]?.removeAll { $0.id == id }
      ids.append(id)
      months.append(row.seriesPeriod)
      if let rowId = row.id, RepeatSeries.amountDiffers(row, amount: copy.amount, foreign: copy.foreign) {
        otherAmounts.append(OtherAmount(copyId: id, rowId: rowId))
      }
      extra += near.count - 1
    }
    guard let first = months.min(), let last = months.max() else { return nil }
    return OldCopiesPlan(
      openedId: openedId, ids: ids, firstMonth: first, lastMonth: last, otherAmounts: otherAmounts, extraCopies: extra)
  }
}

/// Carries a `LooseSeriesPlan` or an `OldCopiesPlan` out.
///
/// Linking changes only the parent link (and the head's repeat flag). No amount, date or title
/// changes and no row is deleted. Rows are added only when the user picks "repeat again".
struct LooseSeriesLinker {
  let repo: TransactionRepository
  let db: DBHelper

  init(repo: TransactionRepository = TransactionRepository(), db: DBHelper = .shared) {
    self.repo = repo
    self.db = db
  }

  func plan(from headId: Int) -> LooseSeriesPlan? {
    LooseSeriesPlan.make(
      from: headId, in: rows(besides: headId), blocked: db.walletTransferLegIds().union(db.statementPaymentDebitIds()),
      mayEdit: { mayChange($0, delete: false) })
  }

  /// The old copies next to the series of the opened row, or nil when there are none.
  func oldCopies(besides openedId: Int) -> OldCopiesPlan? {
    // An income split across wallets keeps its parts: the user deletes that one by hand.
    let blocked = db.walletTransferLegIds().union(db.statementPaymentDebitIds())
      .union(WalletService(db: db).splitIncomeIds())
    let ruled = Set(db.queryRows(
      "SELECT id FROM Transactions WHERE repeat_rule IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);", []
    ).compactMap { $0["id"] as? Int })
    return OldCopiesPlan.make(
      for: openedId, in: rows(besides: openedId), blocked: blocked, ruled: ruled,
      mayDelete: { mayChange($0, delete: true) })
  }

  /// The same clean-up, opened from an old copy: the repeat made again already has these months, so
  /// linking them would keep every month twice. Nil when the copies can only be linked.
  func oldCopies(from copyId: Int) -> OldCopiesPlan? {
    let loose = plan(from: copyId)
    if let loose, loose.overlap != .sameDay { return nil }
    let all = rows(besides: copyId)
    guard let copy = all.first(where: { $0.id == copyId }) else { return nil }
    let lost = Set([copyId] + (loose?.memberIds ?? []))
    let same = all.filter {
      $0.mode == .recurring && LooseSeriesPlan.name($0) == LooseSeriesPlan.name(copy) && $0.category.key == copy.category.key
        && $0.type.key == copy.type.key
    }
    let series = Dictionary(grouping: same, by: { $0.parentTransactionId ?? $0.id ?? 0 })
    return series.keys.sorted().lazy.compactMap { key in series[key]?.first?.id.flatMap(self.oldCopies(besides:)) }
      .first { !lost.isDisjoint(with: $0.ids) }
  }

  /// The rows of the space the opened row is in: personal and each group are never mixed.
  private func rows(besides id: Int) -> [Transaction] {
    let space = repo.fetchSharedGroupIds().filter { !$0.value.isEmpty }
    return repo.fetchAllTransactions().filter { $0.id.map { space[$0] == space[id] } ?? false }
  }

  /// A member of a family group may change only the rows the group's switches allow.
  private func mayChange(_ id: Int, delete: Bool) -> Bool {
    GroupWriteGate.decideRow(.transactions, id: id, delete: delete).isAllowed
  }

  private static func row(_ row: Transaction, withAmountOf copy: Transaction) -> TransactionModel {
    TransactionModel(
      id: row.id, title: row.title, category: row.category.key, amount: copy.amount, type: row.type.key,
      dateTimestamp: Int(row.date.timeIntervalSince1970), budgetMonthDate: row.budgetMonthDate,
      isRecurring: row.isRecurring, parentTransactionId: row.parentTransactionId, creditCardId: row.creditCardId,
      businessDayRule: row.businessDayRule, unadjustedDateTimestamp: Int(row.unadjustedDate.timeIntervalSince1970),
      seriesPeriod: row.seriesPeriod, foreign: copy.foreign)
  }

  /// Deletes the copies. The plan is made again first: a different one throws and changes nothing.
  /// `keepOldAmounts`: a month whose copy has another amount takes that amount first.
  func deleteOldCopies(_ plan: OldCopiesPlan, keepOldAmounts: Bool = false) throws {
    TransactionRepository.invalidateCache()
    guard oldCopies(besides: plan.openedId) == plan else { throw TransactionError.concurrentModificationError }
    try GroupWriteGate.checkRows(.transactions, ids: plan.ids, delete: true)
    let doomed = Set(plan.ids)
    let all = repo.fetchAllTransactions()
    if keepOldAmounts {
      try GroupWriteGate.checkRows(.transactions, ids: plan.otherAmounts.map(\.rowId), delete: false)
      let series = RepeatSeries(repo: repo, db: db)
      for pair in plan.otherAmounts {
        guard let copy = all.first(where: { $0.id == pair.copyId }), let row = all.first(where: { $0.id == pair.rowId })
        else { throw TransactionError.transactionNotFound }
        try series.edit(id: pair.rowId, newData: Self.row(row, withAmountOf: copy), option: .currentSelection, change: nil)
      }
    }
    // A copy that is the first row of a stopped series hands it to the next row that stays.
    for id in plan.ids {
      let left = all.filter { $0.parentTransactionId == id && !($0.id.map(doomed.contains) ?? true) }
        .sorted { $0.seriesPeriod < $1.seriesPeriod }
      guard let heir = left.first?.id else { continue }
      for row in left.compactMap(\.id) { try db.updateTransactionParentId(transactionId: row, parentId: heir) }
    }
    try repo.deleteBatch(ids: plan.ids)
    logInfo("[SeriesLink] \(plan.ids.count) old copies deleted")
  }

  /// Links the rows. The plan is made again first, so rows that changed since the question was shown
  /// are never forced in: a different plan throws and changes nothing.
  func link(_ plan: LooseSeriesPlan, repeats: Bool) throws {
    TransactionRepository.invalidateCache()
    guard self.plan(from: plan.headId) == plan, !(repeats && plan.overlap == .sameDay) else {
      throw TransactionError.concurrentModificationError
    }
    try GroupWriteGate.checkRows(.transactions, ids: [plan.headId] + plan.memberIds, delete: false)
    try db.inTransaction {
      // The head points at itself, as every other head does. That is also what gives a head that
      // does not repeat the "this / future / all" choices.
      try db.updateTransactionParentId(transactionId: plan.headId, parentId: plan.headId)
      try db.updateIsRecurring(transactionId: plan.headId, isRecurring: repeats)
      for id in plan.memberIds {
        try db.updateTransactionParentId(transactionId: id, parentId: plan.headId)
      }
    }
    TransactionRepository.invalidateCache()
    logInfo("[SeriesLink] \(plan.count) loose rows linked, repeats=\(repeats)")
  }
}
