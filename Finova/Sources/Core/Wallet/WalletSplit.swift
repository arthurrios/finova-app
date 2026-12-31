//
//  WalletSplit.swift
//  Finova
//
//  Split an income across wallets. The income stays one row, counted once and in full. Each part is
//  an ordinary main → wallet transfer (a Transactions leg with `wallet_transfer_uuid` + a wallet
//  entry), so spending and "follows income" already treat it as a transfer. The wallet entry
//  carries the income's id (`split_of_tx_id`) and the part in the income's currency.
//

import Foundation

/// One part, as the form edits it. `sourceMinor` is in the income's currency.
struct IncomeSplitPart: Equatable {
  var walletUuid: String
  var sourceMinor: Int
  /// Main currency per 1 unit of the destination × 1,000,000. Nil when the destination has the
  /// income's currency (no conversion) or when it is not known yet.
  var rateMicros: Int?
  /// Optional fee in the destination currency.
  var feeMinor: Int = 0
  /// Set for a part already saved.
  var transferUuid: String? = nil
}

/// Written with a part's transfer, in the same DB transaction: the income it belongs to.
struct SplitLink: Equatable {
  var incomeId: Int
  var sourceMinor: Int
  var title: String
}

/// The income a split belongs to: its currency and its rate (main per 1 unit), implied from the two
/// amounts the row stores (the locked rate or the amount received of 1.7.0).
struct SplitIncome: Equatable {
  var currency: String
  /// The income in its own currency (what the user typed).
  var sourceMinor: Int
  /// Main currency per 1 unit × 1,000,000. Nil for an income in the main currency.
  var rateMicros: Int?
  /// The income's day (epoch). A part's rate is prefilled with that day's rate when cached.
  var date: Int? = nil
}

extension WalletService {
  /// What one part moves: the main leg (main currency) and what arrives in the wallet.
  func quote(_ part: IncomeSplitPart, income: SplitIncome) -> (mainMinor: Int, receivedMinor: Int, breakdown: WalletCostBreakdown?)? {
    guard part.sourceMinor > 0, let wallet = wallet(uuid: part.walletUuid) else { return nil }
    let main: Int
    if income.currency == mainCurrency {
      main = part.sourceMinor
    } else {
      guard let rate = income.rateMicros else { return nil }
      main = FxConversion.convert(
        fxAmount: part.sourceMinor, currency: income.currency, rateMicros: rate, appCurrency: mainCurrency)
    }
    // Same currency as the income: the money is never converted, so no fee, IOF or spread.
    if wallet.currency == income.currency { return (main, part.sourceMinor, nil) }
    guard let rate = part.rateMicros ?? ForeignCurrencyService.shared.cachedLatest(for: wallet.currency)?.rateMicros,
          rate > 0 else { return nil }
    let breakdown = WalletCostMath.quote(
      sentMinor: main, mainToWallet: true, marketRateMicros: rate,
      costs: WalletCosts(fixedFeeMinor: part.feeMinor, fixedFeeCurrency: wallet.currency),
      walletCurrency: wallet.currency, mainCurrency: mainCurrency)
    return (main, breakdown.netReceivedMinor, breakdown)
  }

  /// The income behind a Transactions row (its currency, typed amount and implied rate).
  func splitIncome(transactionId: Int) -> (income: SplitIncome, title: String, date: Int)? {
    splitIncomeRow(transactionId: transactionId).map { ($0.income, $0.title, $0.date) }
  }

  /// The income behind a part, with its category (a part shows as that income in every wallet).
  func splitIncomeRow(transactionId: Int) -> (income: SplitIncome, title: String, date: Int, category: String?)? {
    guard let row = db.queryRows(
      "SELECT title, amount, date, category, fx_currency, fx_amount FROM Transactions WHERE id = ?;", [transactionId]).first,
          let amount = row["amount"] as? Int, let date = row["date"] as? Int else { return nil }
    let title = row["title"] as? String ?? ""
    if let currency = row["fx_currency"] as? String, let fx = row["fx_amount"] as? Int, currency != mainCurrency {
      let rate = FxMath.impliedRateMicros(
        typedAmount: amount, fxAmount: fx, fxDigits: CurrencyUtils.fractionDigits(for: currency),
        baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
      return (SplitIncome(currency: currency, sourceMinor: fx, rateMicros: rate, date: date), title, date, row["category"] as? String)
    }
    return (SplitIncome(currency: mainCurrency, sourceMinor: amount, rateMicros: nil, date: date), title, date, row["category"] as? String)
  }

  /// The saved parts of an income, oldest first.
  func splitEntries(incomeId: Int) -> [WalletEntry] {
    db.queryRows(
      "SELECT * FROM WalletEntries WHERE split_of_tx_id = ? AND is_deleted = 0 ORDER BY id;", [incomeId]
    ).compactMap(Self.entry(from:))
  }

  /// The saved parts as the form edits them.
  func splitParts(incomeId: Int) -> [IncomeSplitPart] {
    guard let income = splitIncome(transactionId: incomeId)?.income else { return [] }
    return splitEntries(incomeId: incomeId).map { e in
      IncomeSplitPart(
        walletUuid: e.walletUuid, sourceMinor: splitSource(of: e, income: income),
        rateMicros: e.marketRateMicros, feeMinor: e.costs?.fixedFeeMinor ?? 0, transferUuid: e.transferUuid)
    }
  }

  /// A part in the income's currency. Read from the legs when they carry it exactly (the income in
  /// the main currency, or a wallet in the income's currency), else the value saved with the part.
  func splitSource(of entry: WalletEntry, income: SplitIncome) -> Int {
    if income.currency == mainCurrency, let main = entry.counterAmountMinor { return main }
    if let wallet = wallet(uuid: entry.walletUuid), wallet.currency == income.currency { return entry.amountMinor }
    return entry.splitSourceMinor ?? 0
  }

  /// Ids of incomes that have at least one part (for the split icon in lists).
  func splitIncomeIds() -> Set<Int> {
    Set(db.queryRows(
      "SELECT DISTINCT split_of_tx_id FROM WalletEntries WHERE split_of_tx_id IS NOT NULL AND is_deleted = 0;", []
    ).compactMap { $0["split_of_tx_id"] as? Int })
  }

  /// Writes the parts of an income. Every part is quoted first, so a part that cannot be priced
  /// stops the save before anything changes. A part is written again only when it changed, when
  /// the income moved to another day, or when its legs no longer match the income's rate (the rate
  /// locked or the amount was edited). A rewritten part gets its new transfer before the old one is
  /// removed, and removed parts go last, so a failed write leaves an extra row, never a lost one.
  func saveSplit(incomeId: Int, parts: [IncomeSplitPart], previousDate: Int? = nil) throws {
    try batchingChanges {
      let old = try writeSplit(incomeId: incomeId, parts: parts, previousDate: previousDate)
      try deleteTransfers(transferUuids: old)
    }
  }

  /// Writes the new and changed parts of one income and returns the transfers to remove (the old
  /// copies of rewritten parts and the parts the user took out). The caller removes them, after
  /// every new transfer is written.
  private func writeSplit(incomeId: Int, parts: [IncomeSplitPart], previousDate: Int?) throws -> [String] {
    guard let info = splitIncome(transactionId: incomeId) else { throw WalletError.notFound }
    let date = Date(timeIntervalSince1970: TimeInterval(info.date))
    let moved = previousDate != nil && previousDate != info.date
    let savedParts = splitParts(incomeId: incomeId)
    let savedEntries = splitEntries(incomeId: incomeId)

    // 1. Price every part.
    var plan: [(part: IncomeSplitPart, mainMinor: Int, receivedMinor: Int, breakdown: WalletCostBreakdown?, rewrite: Bool)] = []
    for var part in parts {
      guard let wallet = wallet(uuid: part.walletUuid) else { throw WalletError.notFound }
      // A move to another day reads that day's closing rate when it is cached; otherwise the part
      // keeps its own rate (never today's rate for a past day).
      if moved, wallet.currency != info.income.currency, let rate = dayRate(wallet.currency, on: date) {
        part.rateMicros = rate
      }
      guard let q = quote(part, income: info.income), q.mainMinor > 0, q.receivedMinor > 0 else {
        throw WalletError.invalidAmount
      }
      var rewrite = true
      if let uuid = part.transferUuid, !moved,
         savedParts.contains(where: { $0.transferUuid == uuid && $0 == part }),
         let leg = mainLeg(transferUuid: uuid), leg.amount == q.mainMinor,
         savedEntries.first(where: { $0.transferUuid == uuid })?.amountMinor == q.receivedMinor {
        rewrite = false
      }
      plan.append((part, q.mainMinor, q.receivedMinor, q.breakdown, rewrite))
    }

    // 2. Write new and changed parts. Each is linked to the income in its own DB transaction.
    var doomed: [String] = []
    for item in plan where item.rewrite {
      let part = item.part
      // Same part, same day: only the income's rate moved (the USD reprice at launch). Its legs are
      // updated where they are. A new transfer here gave every reprice new rows, and two devices
      // that both repriced before syncing each sent their own copy: the part counted twice.
      if let uuid = part.transferUuid, !moved, savedParts.contains(where: { $0.transferUuid == uuid && $0 == part }),
         try repriceInPlace(transferUuid: uuid, mainMinor: item.mainMinor, receivedMinor: item.receivedMinor,
                            walletUuid: part.walletUuid, breakdown: item.breakdown) {
        continue
      }
      _ = try transfer(
        from: .main, to: .wallet(part.walletUuid), sentMinor: item.mainMinor, receivedMinor: item.receivedMinor,
        date: date, marketRateMicros: item.breakdown?.marketRateMicros,
        costs: item.breakdown == nil ? nil : WalletCosts(fixedFeeMinor: part.feeMinor, fixedFeeCurrency: wallet(uuid: part.walletUuid)?.currency),
        breakdown: item.breakdown,
        splitOf: SplitLink(incomeId: incomeId, sourceMinor: part.sourceMinor, title: info.title))
      if let old = part.transferUuid { doomed.append(old) }
    }

    // 3. The parts the user took out.
    let keep = Set(parts.compactMap(\.transferUuid))
    for old in savedParts where !keep.contains(old.transferUuid ?? "") {
      if let uuid = old.transferUuid { doomed.append(uuid) }
    }
    return doomed
  }

  /// Writes new amounts onto a part's existing legs (both in one DB transaction). False when the
  /// legs are not there, so the caller writes a new transfer as before.
  private func repriceInPlace(transferUuid: String, mainMinor: Int, receivedMinor: Int, walletUuid: String,
                              breakdown: WalletCostBreakdown?) throws -> Bool {
    guard mainLeg(transferUuid: transferUuid) != nil,
          !db.queryRows("SELECT 1 AS k FROM WalletEntries WHERE transfer_uuid = ? AND is_deleted = 0 LIMIT 1;",
                        [transferUuid]).isEmpty,
          let wallet = wallet(uuid: walletUuid) else { return false }
    let rate = FxMath.impliedRateMicros(
      typedAmount: mainMinor, fxAmount: receivedMinor,
      fxDigits: CurrencyUtils.fractionDigits(for: wallet.currency),
      baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
    try db.inTransaction {
      guard db.runStatement("""
        UPDATE Transactions SET amount = ?
         WHERE wallet_transfer_uuid = ? AND (is_deleted IS NULL OR is_deleted = 0) AND amount IS NOT ?;
        """, [mainMinor, transferUuid, mainMinor]),
            db.runStatement("""
        UPDATE WalletEntries SET amount_minor = ?, counter_amount_minor = ?, rate_micros = ?,
               market_rate_micros = COALESCE(?, market_rate_micros), fee_main_minor = ?, iof_main_minor = ?,
               updated_at = ?, sync_status = 'pending'
         WHERE transfer_uuid = ? AND is_deleted = 0;
        """, [receivedMinor, mainMinor, rate, breakdown?.marketRateMicros, breakdown?.feeMainMinor,
              breakdown?.iofMainMinor, nowEpochValue, transferUuid])
      else { throw WalletError.writeFailed }
    }
    TransactionRepository.invalidateCache()
    notifyChanged(mainLedger: true)
    return true
  }

  /// Removes several transfers (both legs) with one ledger delete: one notification cancel, one
  /// ledger read and one change notice for the lot.
  func deleteTransfers(transferUuids: [String]) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      guard !transferUuids.isEmpty else { return }
      let marks = Array(repeating: "?", count: transferUuids.count).joined(separator: ",")
      let ids = db.queryRows(
        "SELECT id FROM Transactions WHERE wallet_transfer_uuid IN (\(marks)) AND (is_deleted IS NULL OR is_deleted = 0);",
        transferUuids).compactMap { $0["id"] as? Int }
      if !ids.isEmpty { try TransactionRepository(db: db).deleteBatch(ids: ids) }
      guard db.runStatement("""
        UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending'
         WHERE transfer_uuid IN (\(marks)) AND is_deleted = 0;
        """, [nowEpochValue] + transferUuids) else { throw WalletError.writeFailed }
      notifyChanged(mainLedger: true)
    }
  }

  /// A recurring income split for "this and future" (`futureOnly`) or "all": the edited month keeps
  /// `parts` as they are; every other month of the series that exists (generation runs 36 months
  /// ahead) gets the same parts, in the income's currency. A converted part uses that month's
  /// closing rate when cached, else the edited month's rate (re-priced when that month locks). The
  /// series parent is a placeholder outside the ledger, so it never gets parts.
  func applySplitToSeries(
    editedIncomeId: Int, parts: [IncomeSplitPart], futureOnly: Bool, onlyThisDay: Bool = false, previousDate: Int? = nil
  ) throws {
    guard let row = db.queryRows("""
      SELECT parent_transaction_id AS parent, COALESCE(series_period, budget_month_date) AS period,
             COALESCE(unadjusted_date, date) AS day
        FROM Transactions WHERE id = ?;
      """, [editedIncomeId]).first else { throw WalletError.notFound }
    // A repeat with several days (`RepeatRule`): every day of it, unless the user picked one.
    let group = onlyThisDay ? nil : RepeatSeries.rule(of: editedIncomeId, db: db)?.group
    let editedDay = row["day"] as? Int ?? 0
    let parent = row["parent"] as? Int ?? editedIncomeId
    let period = row["period"] as? Int ?? 0
    let months = db.queryRows("""
      SELECT id, date, COALESCE(series_period, budget_month_date) AS period, COALESCE(unadjusted_date, date) AS day
        FROM Transactions
       WHERE (parent_transaction_id = ? OR repeat_rule LIKE ?) AND type = 'income'
         AND (is_deleted IS NULL OR is_deleted = 0);
      """, [parent, group.map { "1|\($0)|%" }])

    // 1. Plan and check every month before writing any: a month whose income is smaller than the
    //    parts, or a part that cannot be priced, stops the whole series save (nothing written).
    var plan: [(id: Int, parts: [IncomeSplitPart])] = [(editedIncomeId, parts)]
    for month in months {
      guard let id = month["id"] as? Int, id != editedIncomeId else { continue }
      if futureOnly, (month["period"] as? Int ?? 0) < period { continue }
      if futureOnly, group != nil, (month["day"] as? Int ?? 0) < editedDay { continue }
      let day = Date(timeIntervalSince1970: TimeInterval(month["date"] as? Int ?? 0))
      let template = parts.map { part -> IncomeSplitPart in
        var copy = part
        copy.transferUuid = nil
        if let wallet = wallet(uuid: part.walletUuid), let rate = dayRate(wallet.currency, on: day) {
          copy.rateMicros = rate
        }
        return copy
      }
      plan.append((id, template))
    }
    for item in plan {
      guard let info = splitIncome(transactionId: item.id) else { throw WalletError.notFound }
      guard item.parts.reduce(0, { $0 + $1.sourceMinor }) <= info.income.sourceMinor else { throw WalletError.invalidAmount }
      for part in item.parts {
        guard let q = quote(part, income: info.income), q.mainMinor > 0, q.receivedMinor > 0 else {
          throw WalletError.invalidAmount
        }
      }
    }

    // 2. Write every month, then remove the old transfers in one delete, with one change notice.
    try batchingChanges {
      var doomed: [String] = []
      for item in plan {
        doomed += try writeSplit(
          incomeId: item.id, parts: item.parts, previousDate: item.id == editedIncomeId ? previousDate : nil)
      }
      try deleteTransfers(transferUuids: doomed)
    }
  }

  // MARK: Split on a new series (Arthur 2026-12-18)

  /// The newest transaction id now. The add sheet reads it before it creates a series, so it can
  /// find the series' first month after.
  func lastTransactionId() -> Int {
    db.fetchSingleInt("SELECT MAX(id) FROM Transactions;") ?? 0
  }

  /// The first month of a series just created: the oldest income with this title made after
  /// `createdAfter`. Installments skip their hidden parent row (it has another title anyway).
  func newSeriesFirstMonth(title: String, installments: Bool, createdAfter: Int) -> Int? {
    db.queryRows("""
      SELECT id FROM Transactions
       WHERE id > ? AND type = 'income' AND title = ? AND (is_deleted IS NULL OR is_deleted = 0)
         \(installments ? "AND parent_transaction_id IS NOT NULL AND parent_transaction_id != id" : "")
       ORDER BY id LIMIT 1;
      """, [createdAfter, title]).first?["id"] as? Int
  }

  /// A new repeating or installment income split across wallets: every month of the series gets
  /// the parts. Nothing is written if one month cannot take them.
  func applySplitToNewSeries(title: String, installments: Bool, createdAfter: Int, parts: [IncomeSplitPart]) throws {
    guard !parts.isEmpty else { return }
    guard let first = newSeriesFirstMonth(title: title, installments: installments, createdAfter: createdAfter) else {
      throw WalletError.notFound
    }
    // A new row may join an older series with the same title: then only this month and the later
    // ones get the parts, never the months before it.
    try applySplitToSeries(editedIncomeId: first, parts: parts, futureOnly: !installments)
  }

  /// Months the rolling top-up adds to a repeating income copy the parts of the month before them
  /// in the same series. A month that already has parts, or whose previous month has none, is
  /// left alone. Returns the ids that got parts.
  @discardableResult
  func copySplitToNewMonths(ids: [Int]) -> [Int] {
    guard !ids.isEmpty else { return [] }
    // Most people split nothing: one cheap read, and the top-up costs nothing more.
    guard db.fetchSingleInt(
      "SELECT 1 FROM WalletEntries WHERE split_of_tx_id IS NOT NULL AND is_deleted = 0 LIMIT 1;") != nil
    else { return [] }
    var months: [(id: Int, parent: Int, period: Int, date: Int)] = []
    for id in ids {
      guard let row = db.queryRows("""
        SELECT parent_transaction_id AS parent, COALESCE(series_period, budget_month_date) AS period, date
          FROM Transactions
         WHERE id = ? AND type = 'income' AND parent_transaction_id IS NOT NULL
           AND (is_deleted IS NULL OR is_deleted = 0);
        """, [id]).first, let parent = row["parent"] as? Int else { continue }
      months.append((id, parent, row["period"] as? Int ?? 0, row["date"] as? Int ?? 0))
    }
    months.sort { $0.period < $1.period }
    var done: [Int] = []
    batchingChanges {
      for month in months where splitEntries(incomeId: month.id).isEmpty {
        guard let previous = db.queryRows("""
          SELECT id FROM Transactions
           WHERE parent_transaction_id = ? AND id != ? AND type = 'income'
             AND (is_deleted IS NULL OR is_deleted = 0)
             AND COALESCE(series_period, budget_month_date) < ?
           ORDER BY COALESCE(series_period, budget_month_date) DESC LIMIT 1;
          """, [month.parent, month.id, month.period]).first?["id"] as? Int else { continue }
        let parts = splitParts(incomeId: previous)
        guard !parts.isEmpty else { continue }
        let day = Date(timeIntervalSince1970: TimeInterval(month.date))
        let copy = parts.map { part -> IncomeSplitPart in
          var part = part
          part.transferUuid = nil
          if let wallet = wallet(uuid: part.walletUuid), let rate = dayRate(wallet.currency, on: day) {
            part.rateMicros = rate
          }
          return part
        }
        do {
          try saveSplit(incomeId: month.id, parts: copy)
          done.append(month.id)
        } catch {
          logError("Split not copied to new month \(month.id): \(error)")
        }
      }
    }
    return done
  }

  /// The closing rate of `date` for `currency`, when it is cached (main per 1 unit × 1,000,000).
  func dayRate(_ currency: String, on date: Date) -> Int? {
    db.cachedFxRate(base: currency, quote: mainCurrency, requested: "close:" + FxDay.string(from: date))?.quote.rateMicros
  }

  /// The income's rate changed (locked on its day, or edited): parts whose legs no longer match the
  /// new rate are written again, so the main legs always add up to what the income really brought.
  func resyncSplits(incomeIds: [Int]) {
    batchingChanges {
      for id in incomeIds {
        let parts = splitParts(incomeId: id)
        guard !parts.isEmpty else { continue }
        do { try saveSplit(incomeId: id, parts: parts) } catch { logError("Split resync failed: \(error)") }
      }
    }
  }

  /// Deleting a split income: `deleteParts` removes every part (both legs); otherwise the parts stay
  /// as plain transfers, no longer linked.
  func releaseSplit(incomeId: Int, deleteParts: Bool) throws {
    let entries = splitEntries(incomeId: incomeId)
    guard !entries.isEmpty else { return }
    if deleteParts {
      try deleteTransfers(transferUuids: entries.compactMap(\.transferUuid))
    } else {
      _ = db.runStatement(
        "UPDATE WalletEntries SET split_of_tx_id = NULL WHERE split_of_tx_id = ?;", [incomeId])
    }
    notifyChanged(mainLedger: true)
  }

  /// Main-ledger legs of split parts. The income shows once, whole, with its split icon; these legs
  /// stay in the balance but out of the list (a split is not a transfer to the user).
  func splitLegTransactionIds() -> Set<Int> {
    Set(db.queryRows("""
      SELECT t.id AS id FROM Transactions t JOIN WalletEntries e ON e.transfer_uuid = t.wallet_transfer_uuid
       WHERE e.split_of_tx_id IS NOT NULL AND e.is_deleted = 0 AND (t.is_deleted IS NULL OR t.is_deleted = 0);
      """, []).compactMap { $0["id"] as? Int })
  }

  /// What each split income sent to wallets: the sum of its main legs (main currency) and of its
  /// parts in the income's currency, by income id. The main list shows the income minus these, so
  /// the main account counts only the part that stayed.
  func splitTotals() -> [Int: (mainMinor: Int, sourceMinor: Int)] {
    db.queryRows("""
      SELECT e.split_of_tx_id AS income, COALESCE(SUM(t.amount), 0) AS main,
             COALESCE(SUM(e.split_source_minor), 0) AS source
        FROM WalletEntries e JOIN Transactions t ON t.wallet_transfer_uuid = e.transfer_uuid
       WHERE e.split_of_tx_id IS NOT NULL AND e.is_deleted = 0 AND (t.is_deleted IS NULL OR t.is_deleted = 0)
       GROUP BY e.split_of_tx_id;
      """, []).reduce(into: [:]) { acc, row in
      guard let id = row["income"] as? Int else { return }
      acc[id] = (row["main"] as? Int ?? 0, row["source"] as? Int ?? 0)
    }
  }

  /// The income id of the transfer whose main leg is `transactionId`, if that transfer is a part.
  func splitParentId(ofLegTransactionId transactionId: Int) -> Int? {
    transferEntry(forTransactionId: transactionId)?.splitOfTransactionId
  }

  // MARK: Leftover split parts (Arthur 2026-12-17)

  /// How long a leg must stay orphaned, between two passes, before it is removed. A sync that is
  /// still on its way (the leg here, its wallet entry in a later page) never meets it twice.
  static let orphanConfirmSeconds = 600

  /// Off until Arthur approves deletes (2026-12-17): the pass only logs what it would remove.
  static var orphanRepairDeletes = false

  /// Main-ledger legs of split parts whose split is gone: the part's income is deleted or missing,
  /// or the part's wallet side was deleted while this leg stayed. Each still took money out of the
  /// main balance as "To <wallet>" (Arthur saw them months and years ahead and deleted them by hand).
  /// A row the user made is never one of them: a plain expense has no transfer, and a plain
  /// transfer has no split link on any of its wallet entries.
  func orphanSplitLegs() -> [(id: Int, uuid: String)] {
    db.queryRows("""
      SELECT t.id AS id, t.uuid AS uuid FROM Transactions t
       WHERE (t.is_deleted IS NULL OR t.is_deleted = 0) AND t.wallet_transfer_uuid IS NOT NULL
         AND (
           EXISTS (SELECT 1 FROM WalletEntries e
                    WHERE e.transfer_uuid = t.wallet_transfer_uuid AND e.is_deleted = 0
                      AND COALESCE(e.split_of_tx_uuid, '') != ''
                      AND NOT EXISTS (SELECT 1 FROM Transactions i
                                       WHERE i.uuid = e.split_of_tx_uuid AND (i.is_deleted IS NULL OR i.is_deleted = 0)))
           OR (NOT EXISTS (SELECT 1 FROM WalletEntries e WHERE e.transfer_uuid = t.wallet_transfer_uuid AND e.is_deleted = 0)
               AND EXISTS (SELECT 1 FROM WalletEntries e WHERE e.transfer_uuid = t.wallet_transfer_uuid
                                                         AND COALESCE(e.split_of_tx_uuid, '') != ''))
         );
      """, []).compactMap { row in
      guard let id = row["id"] as? Int, let uuid = row["uuid"] as? String else { return nil }
      return (id, uuid)
    }
  }

  /// Removes leftover split legs (both sides of each transfer). A leg goes only when it was seen
  /// orphaned on an earlier pass at least `orphanConfirmSeconds` ago, and only on a phone that moves
  /// that row (`skipping`: other members' group rows). Returns the ids removed.
  @discardableResult
  func repairOrphanSplitLegs(skipping others: Set<Int>) -> [Int] {
    let now = nowEpochValue
    let prefix = "split_orphan_seen:"
    let found = orphanSplitLegs().filter { !others.contains($0.id) }
    let foundKeys = Set(found.map { prefix + $0.uuid })
    // Legs that are fine again (their income or wallet side arrived) lose their mark.
    for row in db.queryRows("SELECT key FROM SyncState WHERE key LIKE ?;", [prefix + "%"]) {
      if let key = row["key"] as? String, !foundKeys.contains(key) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key])
      }
    }
    var due: [Int] = []
    for leg in found {
      let key = prefix + leg.uuid
      if let seen = db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String,
         let at = Int(seen) {
        if now - at >= Self.orphanConfirmSeconds { due.append(leg.id) }
      } else {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [key, String(now)])
      }
    }
    guard !due.isEmpty else { return [] }
    guard Self.orphanRepairDeletes else {
      let uuids = found.filter { due.contains($0.id) }.map(\.uuid)
      logWarning("[Split] \(due.count) leftover split part(s) found, not removed (log-only): \(uuids.prefix(50))")
      return []
    }
    let repo = TransactionRepository(db: db)
    var removed: [Int] = []
    if (try? repo.deleteBatch(ids: due)) != nil {
      removed = due
    } else {
      // A group refused one of them: the others still go.
      for id in due where (try? repo.deleteBatch(ids: [id])) != nil { removed.append(id) }
    }
    for leg in found where removed.contains(leg.id) {
      db.runStatement("DELETE FROM SyncState WHERE key = ?;", [prefix + leg.uuid])
    }
    if !removed.isEmpty {
      logInfo("[Split] Removed \(removed.count) leftover split part(s)")
      notifyChanged(mainLedger: true)
    }
    return removed
  }
}
