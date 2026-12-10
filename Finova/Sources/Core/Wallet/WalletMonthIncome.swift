//
//  WalletMonthIncome.swift
//  Finova
//
//  "Income this month" on the Wallets page: every account's outside income for one month, each in
//  its own currency, and one total in the main currency. Transfers between the user's own accounts
//  are never income, and fees or IOF are not taken off.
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

  /// The summary for `month` (a month anchor).
  ///
  /// - `mainIncomeMinor`: the main account's counted income that month, already in the main
  ///   currency (a foreign-currency salary counts its reais), with wallet transfer legs left out.
  /// - `wallets`: the wallets to show, in order. A wallet with no income still gets a row.
  /// - `entries`: wallet entries; only counted income of the month and of a listed wallet is read.
  /// - `todayRates`: main currency per 1 unit × 1,000,000, by currency.
  /// - `now`: epoch seconds. An entry dated after it has not arrived yet.
  ///
  /// An entry that arrived and kept its value in the main currency on the day received uses that
  /// value. Any other entry uses today's rate and makes its row an estimate.
  static func summary(
    month: Int, mainCurrency: String, mainIncomeMinor: Int, wallets: [Wallet], entries: [WalletEntry],
    todayRates: [String: Int], now: Int
  ) -> WalletMonthIncome {
    var rows = [Row(
      walletUuid: nil, name: nil, currency: mainCurrency, ownMinor: mainIncomeMinor,
      mainMinor: mainIncomeMinor, isEstimate: false)]
    let byWallet = Dictionary(grouping: entries.filter { isCountedIncome($0) && $0.monthAnchor == month }) {
      $0.walletUuid
    }
    var missing = Set<String>()
    for wallet in wallets {
      let incomes = byWallet[wallet.uuid] ?? []
      let own = incomes.reduce(0) { $0 + $1.amountMinor }
      var main: Int? = 0
      var estimate = false
      for e in incomes {
        if e.date <= now, e.counterCurrency == mainCurrency, let kept = e.counterAmountMinor {
          main = main.map { $0 + kept }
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
}

extension WalletService {
  /// The main account's counted income in `month`: the rows "follows income" reads, without the
  /// main legs of wallet transfers (money from a wallet is not new income).
  func mainIncome(month: Int) -> Int {
    let legs = db.walletTransferLegIds()
    return BudgetFollowsIncomeService.shared.countedIncome()
      .filter { $0.budgetMonthDate == month && !legs.contains($0.id ?? 0) }
      .reduce(0) { $0 + $1.amount }
  }

  /// The card's summary for `month`, read from the database and the cached rates. Active wallets
  /// always show; an archived one only when it had income that month.
  func monthIncome(month: Int, now: Date = Date()) -> WalletMonthIncome {
    let all = wallets(includeArchived: true)
    let entries = all.flatMap { self.entries(walletUuid: $0.uuid) }
    let withIncome = Set(entries.filter { WalletMonthIncome.isCountedIncome($0) && $0.monthAnchor == month }
      .map(\.walletUuid))
    let shown = all.filter { !$0.isArchived || withIncome.contains($0.uuid) }
    var rates: [String: Int] = [:]
    for currency in Set(shown.map(\.currency)) {
      if let quote = ForeignCurrencyService.shared.cachedLatest(for: currency) { rates[currency] = quote.rateMicros }
    }
    return WalletMonthIncome.summary(
      month: month, mainCurrency: mainCurrency, mainIncomeMinor: mainIncome(month: month), wallets: shown,
      entries: entries, todayRates: rates, now: Int(now.timeIntervalSince1970))
  }
}
