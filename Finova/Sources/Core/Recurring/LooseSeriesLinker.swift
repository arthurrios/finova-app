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
  ///   - all: the personal live rows.
  ///   - blocked: rows that must stay as they are (wallet transfers, statement payments, group rows).
  static func make(
    from headId: Int, in all: [Transaction], blocked: Set<Int>, asOf now: Date = Date()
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

    guard let head = all.first(where: { $0.id == headId }), isLoose(head) else { return nil }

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

  private static func name(_ tx: Transaction) -> String {
    tx.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// Carries a `LooseSeriesPlan` out.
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
    let groupRows = Set(repo.fetchSharedGroupIds().filter { !$0.value.isEmpty }.keys)
    let blocked = groupRows.union(db.walletTransferLegIds()).union(db.statementPaymentDebitIds())
    // A row of a group never joins a personal series, so it is not looked at at all.
    let rows = repo.fetchAllTransactions().filter { $0.id.map { !groupRows.contains($0) } ?? false }
    return LooseSeriesPlan.make(from: headId, in: rows, blocked: blocked)
  }

  /// Links the rows. The plan is made again first, so rows that changed since the question was shown
  /// are never forced in: a different plan throws and changes nothing.
  func link(_ plan: LooseSeriesPlan, repeats: Bool) throws {
    TransactionRepository.invalidateCache()
    guard self.plan(from: plan.headId) == plan, !(repeats && plan.overlap == .sameDay) else {
      throw TransactionError.concurrentModificationError
    }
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
