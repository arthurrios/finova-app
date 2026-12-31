//
//  WalletSeries.swift
//  Finova
//
//  Repeat (monthly) and installments for a wallet's incomes and expenses
//  (docs/wallet-series-plan.md §3). Works like the main account: every month is a real row, made
//  36 months ahead and topped up later; one month's identity is `series_period`; dates come from
//  the picked date and the business-day rule (`OccurrenceDateCalculator`). A deleted month stays
//  as a row with `is_deleted = 1`, so the top-up never makes it again.
//

import Foundation

extension WalletService {
  /// What the add/edit sheet hands over for a new series.
  struct SeriesDraft {
    var walletUuid: String
    var kind: WalletEntryKind
    /// Repeat: each month's amount. Installments: the full purchase amount.
    var amountMinor: Int
    /// The date the user picked (before the business-day rule).
    var pickedDate: Date
    var rule: BusinessDayRule = .exact
    var title: String?
    var category: String?
    /// Income only: the main-currency value on the day received. Only the first month has a day
    /// that already came; later months get theirs when it comes.
    var rateMicros: Int? = nil
    var counterAmountMinor: Int? = nil
  }

  // MARK: - Create

  /// A monthly repeat: the picked month through the horizon. Returns every row written.
  @discardableResult
  func addRecurring(_ draft: SeriesDraft) throws -> [WalletEntry] {
    try validate(draft)
    try requireRight(.create(.transactions), groupId: owner("Wallets", uuid: draft.walletUuid).groupId)
    let seriesUuid = UUID().uuidString
    let start = draft.pickedDate.monthAnchor
    let rows = SeriesMonths.seriesAnchors(start: start, asOf: nowDate).map { anchor in
      seriesRow(
        draft, uuid: anchor == start
          ? seriesUuid : DeterministicIdentity.walletRecurringInstance(seriesUuid: seriesUuid, monthDate: anchor),
        info: WalletSeriesInfo(uuid: seriesUuid, kind: .recurring, period: anchor),
        amountMinor: draft.amountMinor, first: anchor == start)
    }
    try write(rows)
    return rows
  }

  /// `count` monthly installments of `draft.amountMinor` in total. The remainder of the division
  /// goes on the first one, as on the main account.
  @discardableResult
  func addInstallments(_ draft: SeriesDraft, count: Int) throws -> [WalletEntry] {
    try validate(draft)
    try requireRight(.create(.transactions), groupId: owner("Wallets", uuid: draft.walletUuid).groupId)
    guard count >= 2 else { throw WalletError.invalidAmount }
    let seriesUuid = UUID().uuidString
    let start = draft.pickedDate.monthAnchor
    let rows = (1...count).map { number in
      seriesRow(
        draft, uuid: number == 1
          ? seriesUuid : DeterministicIdentity.walletInstallment(seriesUuid: seriesUuid, installmentNumber: number),
        info: WalletSeriesInfo(
          uuid: seriesUuid, kind: .installments, period: Self.month(start, plus: number - 1),
          installmentNumber: number, totalInstallments: count, originalAmountMinor: draft.amountMinor),
        amountMinor: Self.installmentAmount(total: draft.amountMinor, count: count, number: number),
        first: number == 1)
    }
    try write(rows)
    return rows
  }

  // MARK: - Top-up

  /// Makes the repeat months a series is missing, up to its horizon (or its end, when it was
  /// stopped). Each new month copies the latest month at or before it, so an edit to "this and
  /// next months" carries forward. A month that has any row, deleted or not, is never made again.
  /// Returns how many rows were written.
  @discardableResult
  func topUpSeries() -> Int {
    // Not on half a ledger: during sync's first download a series may be missing months that are
    // still on their way (LegacySyncState.isFirstDownloadRunning).
    guard !LegacySyncState.isFirstDownloadRunning else { return 0 }
    // A group's months are made only once the group is downloaded.
    if let groupId, (try? requireRight(.generateRows, groupId: groupId)) == nil { return 0 }
    for row in db.queryRows(
      "SELECT DISTINCT currency FROM CurrencyBudgetAllocations WHERE repeat_rule IS NOT NULL AND is_deleted = 0 AND \(inSpace.sql);",
      inSpace.args) {
      if let currency = row["currency"] as? String { allocationRepeat(currency).topUp() }
    }
    let raw = db.queryRows(
      "SELECT * FROM WalletEntries WHERE series_kind = 'recurring' AND \(inSpace.sql);", inSpace.args)
    var groups: [String: [[String: Any]]] = [:]
    for r in raw { if let s = r["series_uuid"] as? String { groups[s, default: []].append(r) } }

    var made: [WalletEntry] = []
    for (seriesUuid, rows) in groups {
      let live = rows.filter { ($0["is_deleted"] as? Int ?? 0) == 0 }
        .compactMap(Self.entry(from:)).sorted { ($0.series?.period ?? 0) < ($1.series?.period ?? 0) }
      guard let firstLive = live.first else { continue }
      let taken = Set(rows.compactMap { $0["series_period"] as? Int })
      let start = rows.compactMap { $0["series_period"] as? Int }.min() ?? firstLive.monthAnchor
      let end = rows.compactMap { $0["series_end_period"] as? Int }.min()
      for anchor in SeriesMonths.seriesAnchors(start: start, endMonth: end, asOf: nowDate) where !taken.contains(anchor) {
        let template = live.last { ($0.series?.period ?? 0) <= anchor } ?? firstLive
        made.append(copy(template, seriesUuid: seriesUuid, to: anchor))
      }
    }
    guard !made.isEmpty else { return 0 }
    do { try write(made) } catch { logError("Wallet series top-up failed: \(error)"); return 0 }
    return made.count
  }

  // MARK: - Edit

  /// Changes a series, with the main account's scopes. Repeat: this month (its own date, the
  /// month keeps its place), this and next months, or all (the picked day of month and rule
  /// applied to each month). Installments: always all of them, as on the main sheet:
  /// `amountMinor` is the new total, `pickedDate` the date of installment 1, and `installmentCount`
  /// (when given) the new number of installments.
  func editSeries(
    entryUuid: String, scope: RecurringEditOption, amountMinor: Int, pickedDate: Date, rule: BusinessDayRule,
    title: String?, category: String?, kind: WalletEntryKind, installmentCount: Int? = nil
  ) throws {
    guard let edited = entry(uuid: entryUuid), let info = edited.series else { throw WalletError.notFound }
    try requireEntryRight(entryUuid, delete: false)
    guard amountMinor > 0 else { throw WalletError.invalidAmount }
    guard kind == .income || kind == .expense else { throw WalletError.invalidSides }
    let live = seriesEntries(seriesUuid: info.uuid)

    var updates: [(uuid: String, amount: Int, date: Date, unadjusted: Date, period: Int)] = []
    var added: [WalletEntry] = []
    var removed: [String] = []
    var revived: [String] = []
    switch info.kind {
    case .recurring:
      for row in live {
        guard let period = row.series?.period else { continue }
        switch scope {
        case .currentSelection where row.uuid == edited.uuid:
          let p = OccurrenceDateCalculator.pair(for: pickedDate, rule: rule, calendar: Self.calendar)
          updates.append((row.uuid, amountMinor, p.adjusted, p.unadjusted, period))
        case .futureOnly where period >= info.period, .all:
          let p = Self.pair(pickedDate, month: period, rule: rule)
          updates.append((row.uuid, amountMinor, p.adjusted, p.unadjusted, period))
        default:
          continue
        }
      }
    case .installments:
      let count = installmentCount ?? info.totalInstallments ?? live.count
      guard count >= 2 else { throw WalletError.invalidAmount }
      let start = pickedDate.monthAnchor
      // Every row of the series, deleted ones too: a number that comes back reuses its own row.
      let all = db.queryRows("SELECT * FROM WalletEntries WHERE series_uuid = ?;", [info.uuid])
      var rowByNumber: [Int: (uuid: String, deleted: Bool)] = [:]
      for r in all {
        guard let n = r["installment_number"] as? Int, let u = r["uuid"] as? String else { continue }
        rowByNumber[n] = (u, (r["is_deleted"] as? Int ?? 0) == 1)
      }
      for number in 1...count {
        let period = Self.month(start, plus: number - 1)
        let p = Self.pair(pickedDate, month: period, rule: rule)
        let amount = Self.installmentAmount(total: amountMinor, count: count, number: number)
        if let row = rowByNumber[number] {
          if row.deleted { revived.append(row.uuid) }
          updates.append((row.uuid, amount, p.adjusted, p.unadjusted, period))
        } else {
          added.append(WalletEntry(
            uuid: DeterministicIdentity.walletInstallment(seriesUuid: info.uuid, installmentNumber: number),
            walletUuid: edited.walletUuid, kind: kind, amountMinor: amount, date: Int(p.adjusted.timeIntervalSince1970),
            title: title, category: category, transferUuid: nil,
            series: WalletSeriesInfo(
              uuid: info.uuid, kind: .installments, period: period, installmentNumber: number,
              totalInstallments: count, originalAmountMinor: amountMinor),
            businessDayRule: rule, unadjustedDate: Int(p.unadjusted.timeIntervalSince1970),
            creditCardUuid: edited.creditCardUuid))
        }
      }
      removed = rowByNumber.filter { $0.key > count && !$0.value.deleted }.map(\.value.uuid)
    }
    let newTotal = info.kind == .installments ? (installmentCount ?? info.totalInstallments) : nil

    try batchingChanges {
      try db.inTransaction {
        for u in updates {
          guard db.runStatement("""
            UPDATE WalletEntries SET \(WalletService.scaleFinalValueSQL),
                   amount_minor = ?, date = ?, unadjusted_date = ?, series_period = ?,
                   business_day_rule = ?, title = ?, category = ?, kind = ?,
                   original_amount_minor = CASE WHEN series_kind = 'installments' THEN ? ELSE original_amount_minor END,
                   total_installments = COALESCE(?, total_installments),
                   updated_at = ?, sync_status = 'pending'
             WHERE uuid = ?;
            """, [u.amount, u.amount, u.amount, Int(u.date.timeIntervalSince1970), Int(u.unadjusted.timeIntervalSince1970), u.period,
                  rule.rawValue, title, category, kind.rawValue, amountMinor, newTotal, nowEpochValue, u.uuid])
          else { throw WalletError.writeFailed }
        }
        for uuid in revived {
          guard db.runStatement("UPDATE WalletEntries SET is_deleted = 0 WHERE uuid = ?;", [uuid])
          else { throw WalletError.writeFailed }
        }
        for uuid in removed {
          guard db.runStatement(
            "UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
            [nowEpochValue, uuid]) else { throw WalletError.writeFailed }
        }
        for row in added { guard insert(row) else { throw WalletError.writeFailed } }
      }
      notifyChanged()
    }
  }

  // MARK: - Delete

  /// Deletes with the main account's scopes. Repeat: this month (kept as a deleted row, so it is
  /// never made again), this and next months (and the series stops there), or all. Installments:
  /// this one, this and the next ones, or all.
  func deleteSeries(entryUuid: String, scope: RecurringCleanupOption) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      guard let edited = entry(uuid: entryUuid), let info = edited.series else { throw WalletError.notFound }
      try requireEntryRight(entryUuid, delete: true)
      let doomed: [String]
      switch scope {
      case .currentSelection:
        doomed = [edited.uuid]
      case .futureOnly, .futureThisDay:
        doomed = seriesEntries(seriesUuid: info.uuid).filter { row in
          info.kind == .recurring
            ? (row.series?.period ?? 0) >= info.period
            : (row.series?.installmentNumber ?? 0) >= (info.installmentNumber ?? 0)
        }.map(\.uuid)
      case .all:
        doomed = seriesEntries(seriesUuid: info.uuid).map(\.uuid)
      }
      let stopAt: Int? = info.kind == .recurring && scope != .currentSelection
        ? Self.month(scope == .all ? (seriesStart(info.uuid) ?? info.period) : info.period, plus: -1) : nil

      try batchingChanges {
        try db.inTransaction {
          for uuid in doomed {
            guard db.runStatement(
              "UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
              [nowEpochValue, uuid]) else { throw WalletError.writeFailed }
          }
          if let stopAt {
            guard db.runStatement("""
              UPDATE WalletEntries SET series_end_period = ?, updated_at = ?, sync_status = 'pending'
               WHERE series_uuid = ?;
              """, [stopAt, nowEpochValue, info.uuid]) else { throw WalletError.writeFailed }
          }
        }
        notifyChanged()
      }
    }
  }

  // MARK: - Reading

  /// The live rows of one series, in month order.
  func seriesEntries(seriesUuid: String) -> [WalletEntry] {
    db.queryRows("""
      SELECT * FROM WalletEntries WHERE series_uuid = ? AND is_deleted = 0 ORDER BY series_period, installment_number;
      """, [seriesUuid]).compactMap(Self.entry(from:))
  }

  private func seriesStart(_ seriesUuid: String) -> Int? {
    db.queryRows("SELECT MIN(series_period) AS p FROM WalletEntries WHERE series_uuid = ?;", [seriesUuid])
      .first?["p"] as? Int
  }

  // MARK: - Helpers

  static var calendar: Calendar { Calendar.current }

  static func month(_ anchor: Int, plus months: Int) -> Int {
    Date.fromMonthAnchor(anchor).monthAnchor(offsetByMonths: months)
  }

  static func installmentAmount(total: Int, count: Int, number: Int) -> Int {
    let each = total / count
    return number == 1 ? total - each * (count - 1) : each
  }

  /// The picked day of month in `anchor`'s month (31 falls back to the month's last day), and the
  /// date the rule moves it to.
  static func pair(_ picked: Date, month anchor: Int, rule: BusinessDayRule) -> (unadjusted: Date, adjusted: Date) {
    let parts = calendar.dateComponents([.year, .month], from: Date.fromMonthAnchor(anchor))
    return OccurrenceDateCalculator.occurrencePair(
      from: picked, targetMonth: parts.month ?? 1, targetYear: parts.year ?? 2000, rule: rule, calendar: calendar)
  }

  private func validate(_ draft: SeriesDraft) throws {
    guard draft.kind == .income || draft.kind == .expense else { throw WalletError.invalidSides }
    guard draft.amountMinor > 0 else { throw WalletError.invalidAmount }
    guard wallet(uuid: draft.walletUuid) != nil else { throw WalletError.notFound }
  }

  private func seriesRow(
    _ d: SeriesDraft, uuid: String, info: WalletSeriesInfo, amountMinor: Int, first: Bool
  ) -> WalletEntry {
    let p = Self.pair(d.pickedDate, month: info.period, rule: d.rule)
    return WalletEntry(
      uuid: uuid, walletUuid: d.walletUuid, kind: d.kind, amountMinor: amountMinor,
      date: Int(p.adjusted.timeIntervalSince1970), title: d.title, category: d.category, transferUuid: nil,
      rateMicros: first ? d.rateMicros : nil,
      counterCurrency: first && d.counterAmountMinor != nil ? mainCurrency : nil,
      counterAmountMinor: first ? d.counterAmountMinor : nil,
      series: info, businessDayRule: d.rule, unadjustedDate: Int(p.unadjusted.timeIntervalSince1970))
  }

  private func copy(_ t: WalletEntry, seriesUuid: String, to anchor: Int) -> WalletEntry {
    let rule = t.businessDayRule ?? .exact
    let origin = Date(timeIntervalSince1970: TimeInterval(t.unadjustedDate ?? t.date))
    let p = Self.pair(origin, month: anchor, rule: rule)
    var info = t.series ?? WalletSeriesInfo(uuid: seriesUuid, kind: .recurring, period: anchor)
    info = WalletSeriesInfo(uuid: info.uuid, kind: .recurring, period: anchor, endPeriod: info.endPeriod)
    return WalletEntry(
      uuid: DeterministicIdentity.walletRecurringInstance(seriesUuid: seriesUuid, monthDate: anchor),
      walletUuid: t.walletUuid, kind: t.kind, amountMinor: t.amountMinor,
      date: Int(p.adjusted.timeIntervalSince1970), title: t.title, category: t.category, transferUuid: nil,
      series: info, businessDayRule: rule, unadjustedDate: Int(p.unadjusted.timeIntervalSince1970),
      creditCardUuid: t.creditCardUuid)
  }

  /// All rows or none, with one change notice.
  private func write(_ rows: [WalletEntry]) throws {
    try batchingChanges {
      try db.inTransaction {
        for row in rows { guard insert(row) else { throw WalletError.writeFailed } }
      }
      notifyChanged()
    }
  }
}
