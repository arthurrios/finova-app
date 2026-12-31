//
//  WalletMonthIncome.swift
//  Finova
//
//  "Income this month" on the Wallets page: every account's outside income for one month, each in
//  its own currency, and one total in the main currency. Transfers between the user's own accounts
//  are never income, and fees or IOF are not taken off. A split income counts once: each part shows
//  in its wallet, and the main account keeps what is left.
//

import Foundation

struct WalletMonthIncome: Equatable {

  struct Row: Equatable {
    /// Nil for the main account.
    let walletUuid: String?
    /// Nil for the main account (the screen names it).
    let name: String?
    let currency: String
    /// The account's income in its own currency.
    let ownMinor: Int
    /// The same income in the main currency. Nil while a rate it needs is missing.
    let mainMinor: Int?
    /// True when part of `mainMinor` uses today's rate (income not received yet, or received with
    /// no rate kept). The screen shows "≈".
    let isEstimate: Bool

    var isMain: Bool { walletUuid == nil }
  }

  let month: Int
  let mainCurrency: String
  /// Main account first, then each wallet in the user's order.
  let rows: [Row]
  /// Every row that has a value in the main currency. A row with a missing rate is left out.
  let totalMainMinor: Int
  let isEstimate: Bool
  /// Currencies left out of the total because no rate is known (offline). Sorted.
  let missingRateCurrencies: [String]

  var isEmpty: Bool { rows.allSatisfy { $0.ownMinor == 0 } }

  /// One entry is income of the wallet's own: a plain income, never a transfer leg or a split part.
  static func isCountedIncome(_ e: WalletEntry) -> Bool {
    e.kind == .income && e.transferUuid == nil && e.splitOfTransactionId == nil
  }

  /// The wallet side of a split income's part (WalletSplit): a main → wallet transfer that carries
  /// the income's id.
  static func isSplitPart(_ e: WalletEntry) -> Bool {
    e.kind == .transferIn && e.splitOfTransactionId != nil
  }

  /// The summary for `month` (a month anchor).
  ///
  /// - `mainIncomeMinor`: the main account's counted income that month, already in the main
  ///   currency (a foreign-currency salary counts its reais), with wallet transfer legs left out.
  /// - `mainIncomeIds`: the ids of those incomes. A split part of one of them moves to its wallet's
  ///   row, at the main amount its transfer took out, and that amount leaves the main row.
  /// - `wallets`: the wallets to show, in order. A wallet with no income still gets a row.
  /// - `entries`: wallet entries; only counted income of the month and of a listed wallet is read.
  /// - `todayRates`: main currency per 1 unit × 1,000,000, by currency.
  /// - `now`: epoch seconds. An entry dated after it has not arrived yet.
  ///
  /// An entry that arrived and kept its value in the main currency on the day received uses that
  /// value, and so does an entry with a final value typed by the user, arrived or not. Any other entry uses today's rate and makes its row an estimate.
  static func summary(
    month: Int, mainCurrency: String, mainIncomeMinor: Int, mainIncomeIds: Set<Int> = [], wallets: [Wallet],
    entries: [WalletEntry], todayRates: [String: Int], now: Int
  ) -> WalletMonthIncome {
    // A part belongs to the month its income is counted in, whatever day the transfer has.
    let parts = entries.filter { isSplitPart($0) && mainIncomeIds.contains($0.splitOfTransactionId ?? -1) }
    let movedOut = parts.reduce(0) { $0 + (partMainMinor($1, mainCurrency: mainCurrency) ?? 0) }
    let mainLeft = mainIncomeMinor - movedOut
    var rows = [Row(
      walletUuid: nil, name: nil, currency: mainCurrency, ownMinor: mainLeft,
      mainMinor: mainLeft, isEstimate: false)]
    let byWallet = Dictionary(
      grouping: entries.filter { isCountedIncome($0) && $0.monthAnchor == month } + parts) { $0.walletUuid }
    var missing = Set<String>()
    for wallet in wallets {
      let incomes = byWallet[wallet.uuid] ?? []
      let own = incomes.reduce(0) { $0 + $1.amountMinor }
      var main: Int? = 0
      var estimate = false
      for e in incomes {
        if isSplitPart(e), let moved = partMainMinor(e, mainCurrency: mainCurrency) {
          main = main.map { $0 + moved }
          continue
        }
        if e.date <= now || e.hasFinalValue, e.counterCurrency == mainCurrency, let kept = e.counterAmountMinor {
          main = main.map { $0 + kept }
          continue
        }
        // A wallet in the main currency: the same money, exact (no rate, no estimate).
        if wallet.currency == mainCurrency {
          main = main.map { $0 + e.amountMinor }
          continue
        }
        guard let rate = todayRates[wallet.currency], rate > 0 else {
          main = nil
          break
        }
        estimate = true
        main = main.map {
          $0 + FxConversion.convert(
            fxAmount: e.amountMinor, currency: wallet.currency, rateMicros: rate, appCurrency: mainCurrency)
        }
      }
      if main == nil { missing.insert(wallet.currency) }
      rows.append(Row(
        walletUuid: wallet.uuid, name: wallet.name, currency: wallet.currency, ownMinor: own,
        mainMinor: main, isEstimate: estimate && main != nil))
    }
    return WalletMonthIncome(
      month: month, mainCurrency: mainCurrency, rows: rows,
      totalMainMinor: rows.compactMap(\.mainMinor).reduce(0, +),
      isEstimate: rows.contains(where: \.isEstimate),
      missingRateCurrencies: missing.sorted())
  }

  /// What a split part took out of the main account: its transfer's main leg, kept on the entry.
  private static func partMainMinor(_ e: WalletEntry, mainCurrency: String) -> Int? {
    e.counterCurrency == mainCurrency ? e.counterAmountMinor : nil
  }
}

extension WalletService {
  /// The main account's counted income in `month`: the rows "follows income" reads, without the
  /// main legs of wallet transfers (money from a wallet is not new income).
  func mainIncome(month: Int) -> (total: Int, ids: Set<Int>) {
    let legs = db.walletTransferLegIds()
    let rows = BudgetFollowsIncomeService.shared.countedIncome()
      .filter { $0.budgetMonthDate == month && !legs.contains($0.id ?? 0) }
    return (rows.reduce(0) { $0 + $1.amount }, Set(rows.compactMap(\.id)))
  }

  /// The card's summary for `month`, read from the database and the cached rates. Active wallets
  /// always show; an archived one only when it had income that month.
  func monthIncome(month: Int, now: Date = Date()) -> WalletMonthIncome {
    let all = wallets(includeArchived: true)
    let entries = all.flatMap { self.entries(walletUuid: $0.uuid) }
    let income = mainIncome(month: month)
    let withIncome = Set(entries.filter {
      (WalletMonthIncome.isCountedIncome($0) && $0.monthAnchor == month)
        || (WalletMonthIncome.isSplitPart($0) && income.ids.contains($0.splitOfTransactionId ?? -1))
    }.map(\.walletUuid))
    let shown = all.filter { !$0.isArchived || withIncome.contains($0.uuid) }
    var rates: [String: Int] = [:]
    for currency in Set(shown.map(\.currency)) {
      if let quote = ForeignCurrencyService.shared.cachedLatest(for: currency) { rates[currency] = quote.rateMicros }
    }
    return WalletMonthIncome.summary(
      month: month, mainCurrency: mainCurrency, mainIncomeMinor: income.total, mainIncomeIds: income.ids,
      wallets: shown,
      entries: entries, todayRates: rates, now: Int(now.timeIntervalSince1970))
  }
}
