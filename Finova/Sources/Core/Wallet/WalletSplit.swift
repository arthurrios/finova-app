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

/// The income a split belongs to: its currency and its rate (main per 1 unit), implied from the two
/// amounts the row stores (the locked rate or the amount received of 1.7.0).
struct SplitIncome: Equatable {
  var currency: String
  /// The income in its own currency (what the user typed).
  var sourceMinor: Int
  /// Main currency per 1 unit × 1,000,000. Nil for an income in the main currency.
  var rateMicros: Int?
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
    guard let row = db.queryRows(
      "SELECT title, amount, date, fx_currency, fx_amount FROM Transactions WHERE id = ?;", [transactionId]).first,
          let amount = row["amount"] as? Int, let date = row["date"] as? Int else { return nil }
    let title = row["title"] as? String ?? ""
    if let currency = row["fx_currency"] as? String, let fx = row["fx_amount"] as? Int, currency != mainCurrency {
      let rate = FxMath.impliedRateMicros(
        typedAmount: amount, fxAmount: fx, fxDigits: CurrencyUtils.fractionDigits(for: currency),
        baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
      return (SplitIncome(currency: currency, sourceMinor: fx, rateMicros: rate), title, date)
    }
    return (SplitIncome(currency: mainCurrency, sourceMinor: amount, rateMicros: nil), title, date)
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

  /// Writes the parts of an income: new parts become transfers; saved parts are kept, replaced (when
  /// changed or when the income moved to another day) or deleted (when removed). Each part is a
  /// normal transfer on the income's day, titled "Do <título>" on the wallet side.
  func saveSplit(incomeId: Int, parts: [IncomeSplitPart], previousDate: Int? = nil, force: Bool = false) throws {
    guard let info = splitIncome(transactionId: incomeId) else { throw WalletError.notFound }
    let date = Date(timeIntervalSince1970: TimeInterval(info.date))
    let saved = splitParts(incomeId: incomeId)
    let keep = Set(parts.compactMap(\.transferUuid))
    for old in saved where !keep.contains(old.transferUuid ?? "") {
      if let uuid = old.transferUuid { try deleteTransfer(transferUuid: uuid) }
    }
    let moved = previousDate != nil && previousDate != info.date
    for part in parts {
      if let uuid = part.transferUuid, let before = saved.first(where: { $0.transferUuid == uuid }),
         before == part, !moved, !force { continue }
      // A move re-reads the rate of the new day for a converted part.
      var part = part
      if moved, let wallet = wallet(uuid: part.walletUuid), wallet.currency != info.income.currency {
        part.rateMicros = nil
      }
      guard let q = quote(part, income: info.income), q.mainMinor > 0, q.receivedMinor > 0 else {
        throw WalletError.invalidAmount
      }
      if let uuid = part.transferUuid { try deleteTransfer(transferUuid: uuid) }
      let transferUuid = try transfer(
        from: .main, to: .wallet(part.walletUuid), sentMinor: q.mainMinor, receivedMinor: q.receivedMinor,
        date: date, marketRateMicros: q.breakdown?.marketRateMicros,
        costs: q.breakdown == nil ? nil : WalletCosts(fixedFeeMinor: part.feeMinor, fixedFeeCurrency: wallet(uuid: part.walletUuid)?.currency),
        breakdown: q.breakdown)
      _ = db.runStatement(
        "UPDATE WalletEntries SET split_of_tx_id = ?, split_source_minor = ?, title = ? WHERE transfer_uuid = ?;",
        [incomeId, part.sourceMinor, "wallet.split.fromTitle".localized(info.title), transferUuid])
    }
    notifyChanged(mainLedger: true)
  }

  /// The income's rate changed (locked on its day, or edited): every part is written again at the
  /// income's new rate, so the main legs always add up to what the income really brought.
  func resyncSplits(incomeIds: [Int]) {
    for id in incomeIds {
      let parts = splitParts(incomeId: id)
      guard !parts.isEmpty else { continue }
      do { try saveSplit(incomeId: id, parts: parts, force: true) } catch { logError("Split resync failed: \(error)") }
    }
  }

  /// Deleting a split income: `deleteParts` removes every part (both legs); otherwise the parts stay
  /// as plain transfers, no longer linked.
  func releaseSplit(incomeId: Int, deleteParts: Bool) throws {
    let entries = splitEntries(incomeId: incomeId)
    guard !entries.isEmpty else { return }
    if deleteParts {
      for e in entries { if let uuid = e.transferUuid { try deleteTransfer(transferUuid: uuid) } }
    } else {
      _ = db.runStatement(
        "UPDATE WalletEntries SET split_of_tx_id = NULL WHERE split_of_tx_id = ?;", [incomeId])
    }
    notifyChanged(mainLedger: true)
  }

  /// The income id of the transfer whose main leg is `transactionId`, if that transfer is a part.
  func splitParentId(ofLegTransactionId transactionId: Int) -> Int? {
    transferEntry(forTransactionId: transactionId)?.splitOfTransactionId
  }
}
