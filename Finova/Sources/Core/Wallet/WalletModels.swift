//
//  WalletModels.swift
//  Finova
//
//  A wallet is a separate balance in another currency (docs/usd-wallet-plan.md). Its money lives in
//  its own tables, never in `Transactions`, so no reader of the main balance can see it by mistake.
//

import Foundation

struct Wallet: Equatable {
  let uuid: String
  var name: String
  /// ISO 4217. Any currency, the main (app) one included (2.0).
  let currency: String
  /// What the user already held when the wallet was created, in the wallet's minor units.
  var openingBalanceMinor: Int
  var openingDate: Int
  var sortOrder: Int
  var isArchived: Bool
  /// This account's conversion costs (defaults for its transfers; each transfer can override).
  var costs: WalletCosts = .none
}

enum WalletEntryKind: String, CaseIterable {
  case transferIn = "transfer_in"
  case transferOut = "transfer_out"
  case income
  case expense
  /// A signed correction ("I actually have US$ 12,30 more"). Not income, not spending.
  case adjustment

  /// +1 money in, −1 money out. An adjustment carries its own sign in the amount.
  var sign: Int {
    switch self {
    case .transferIn, .income, .adjustment: return 1
    case .transferOut, .expense: return -1
    }
  }
}

struct WalletEntry: Equatable {
  let uuid: String
  let walletUuid: String
  let kind: WalletEntryKind
  /// Positive, in the wallet's currency (an `adjustment` may be negative).
  let amountMinor: Int
  let date: Int
  var title: String?
  var category: String?
  /// Set on both legs of a transfer.
  var transferUuid: String?
  /// Main currency per 1 wallet unit × 1,000,000. Transfers: implied from the two amounts. Income:
  /// the rate on the day received (history and the ≈ total only; no budget reads it).
  var rateMicros: Int?
  /// The other leg's money (transfers) or the value in the main currency on the day received
  /// (income), frozen at save.
  var counterCurrency: String?
  var counterAmountMinor: Int?
  /// Transfers only: the market rate on the day and the costs used for this one transfer (copied
  /// from the wallet or overridden), plus the fee and IOF in the main currency. Display only: the
  /// real rate stays `rateMicros`, implied from the two typed amounts.
  /// An income: set only when the user typed its final value ("Enter final value"). `rateMicros` is
  /// then the rate that value implies, and this keeps the rate the app had used.
  var marketRateMicros: Int?
  var costs: WalletCosts?
  var feeMainMinor: Int?
  var iofMainMinor: Int?
  /// A part of a split income: the income's `Transactions.id` and the part in the income's
  /// currency (what the user typed). Nil on every other entry.
  var splitOfTransactionId: Int? = nil
  var splitSourceMinor: Int? = nil
  /// Repeat or installments (docs/wallet-series-plan.md §2). Nil on a one-off entry.
  var series: WalletSeriesInfo? = nil
  /// The rule that moved `date` off a weekend, and the date the user picked. Nil = exact date.
  var businessDayRule: BusinessDayRule? = nil
  var unadjustedDate: Int? = nil
  /// Paid by a card in the wallet's currency (Q1 = 4A). Nil = paid from the wallet itself.
  var creditCardUuid: String? = nil
  var statementUuid: String? = nil
  /// Set on a row of one of the wallet's cards (`WalletCardRow`): it is no row of WalletEntries.
  var card: CardEntry? = nil

  /// The value in the main currency was typed by the user, so no rate replaces it.
  var hasFinalValue: Bool { kind == .income && transferUuid == nil && marketRateMicros != nil && counterAmountMinor != nil }

  var signedAmount: Int { kind == .adjustment ? amountMinor : kind.sign * amountMinor }
  /// The month the entry counts in: a series row counts in the month it was scheduled for (a
  /// business-day shift can move its date into the next month), any other row in its date's month.
  /// A card purchase counts in its budget month, like in the main account.
  var monthAnchor: Int { card.map(\.budgetMonth) ?? series?.period ?? Date(timeIntervalSince1970: TimeInterval(date)).monthAnchor }
}

enum WalletSeriesKind: String {
  case recurring
  case installments
}

/// Where one entry sits in a repeat or installment series.
struct WalletSeriesInfo: Equatable {
  /// The uuid of the series' first entry.
  let uuid: String
  let kind: WalletSeriesKind
  /// The month this row was scheduled for: its identity inside the series.
  let period: Int
  var installmentNumber: Int? = nil
  var totalInstallments: Int? = nil
  /// Installments: the full purchase amount.
  var originalAmountMinor: Int? = nil
  /// Repeat only: the last month the series runs to, set when "this and next months" or "all" is
  /// deleted. Nil = runs on (topped up to the horizon).
  var endPeriod: Int? = nil
}

/// One side of a transfer: the main balance or a wallet.
enum WalletTransferSide: Equatable {
  case main
  case wallet(String)
}

// MARK: - Costs of one account (spread, fee, IOF, fixed fee)

/// What one wallet's provider charges on a conversion. Units match the 1.7.0 FX fields exactly:
/// `spreadMicros` is app currency per 1 wallet unit × 1,000,000 (R$ 0,05 → 50_000, like
/// `fx_spread_micros`); `feeBps` and `iofBps` are basis points (0,38% → 38, like `fx_fee_bps`).
/// `fixedFeeMinor` is in `fixedFeeCurrency` (the wallet's currency or the main one).
struct WalletCosts: Equatable {
  var spreadMicros: Int = 0
  var feeBps: Int = 0
  /// Empty (nil) until the user sets it. No legal rate is assumed.
  var iofBps: Int?
  var fixedFeeMinor: Int = 0
  var fixedFeeCurrency: String?

  static let none = WalletCosts()

  /// The same costs without spread, fee % and IOF (a transfer in one currency converts nothing).
  var withoutConversionCosts: WalletCosts {
    WalletCosts(spreadMicros: 0, feeBps: 0, iofBps: nil, fixedFeeMinor: fixedFeeMinor, fixedFeeCurrency: fixedFeeCurrency)
  }

  /// The 1.7.0 defaults saved for this currency (provider difference + fee). IOF stays empty.
  /// A wallet in the main currency converts nothing: no spread, fee % or IOF (a fixed fee, like a
  /// TED fee, can still be typed).
  static func defaults(for currency: String, mainCurrency: String = AppConfig.currencyCode) -> WalletCosts {
    if currency.uppercased() == mainCurrency.uppercased() {
      return WalletCosts(spreadMicros: 0, feeBps: 0, iofBps: nil, fixedFeeMinor: 0, fixedFeeCurrency: currency)
    }
    return WalletCosts(
      spreadMicros: AddTransactionModalView.savedProviderDiffMicros(for: currency),
      feeBps: AddTransactionModalView.savedProviderFeeBps(for: currency),
      iofBps: nil, fixedFeeMinor: 0, fixedFeeCurrency: currency)
  }
}

/// The result of applying `WalletCosts` to one conversion. Fee and IOF are in the main currency
/// (they are charged on the reais side); the fixed fee is in its own currency.
struct WalletCostBreakdown: Equatable {
  let marketRateMicros: Int
  /// The rate the provider really uses: market + spread when buying, market − spread when selling.
  let providerRateMicros: Int
  let feeMainMinor: Int
  let iofMainMinor: Int
  let fixedFeeMinor: Int
  let fixedFeeCurrency: String?
  /// What arrives on the receiving side, in its currency.
  let netReceivedMinor: Int
}

enum WalletCostMath {
  /// Main → wallet (buying): fee, IOF and a main-currency fixed fee come off the reais first, the rest
  /// converts at market + spread, and a wallet-currency fixed fee comes off the result.
  /// Wallet → main (selling): a wallet-currency fixed fee comes off first, the rest converts at
  /// market − spread, then fee, IOF and a main-currency fixed fee come off the reais.
  static func quote(
    sentMinor: Int, mainToWallet: Bool, marketRateMicros: Int, costs: WalletCosts,
    walletCurrency: String, mainCurrency: String
  ) -> WalletCostBreakdown {
    // Same currency on both sides: 1 = 1, and only a fixed fee can apply.
    let same = walletCurrency.uppercased() == mainCurrency.uppercased()
    let marketRateMicros = same ? FxMath.microsPerUnit : marketRateMicros
    let costs = same ? costs.withoutConversionCosts : costs
    let mainDigits = CurrencyUtils.fractionDigits(for: mainCurrency)
    let walletDigits = CurrencyUtils.fractionDigits(for: walletCurrency)
    let fixedCurrency = costs.fixedFeeCurrency ?? walletCurrency
    let fixedInMain = fixedCurrency == mainCurrency ? costs.fixedFeeMinor : 0
    let fixedInWallet = fixedCurrency == mainCurrency ? 0 : costs.fixedFeeMinor
    let spread = max(0, costs.spreadMicros)
    func bps(_ amount: Int, _ rate: Int?) -> Int {
      FxMath.roundHalfEven(Decimal(amount) * Decimal(max(0, rate ?? 0)) / 10_000)
    }
    if mainToWallet {
      let providerRate = marketRateMicros + spread
      let fee = bps(sentMinor, costs.feeBps)
      let iof = bps(sentMinor, costs.iofBps)
      let converting = max(0, sentMinor - fee - iof - fixedInMain)
      var value = Decimal(converting) * Decimal(FxMath.microsPerUnit) / Decimal(max(providerRate, 1))
      value *= pow(10, walletDigits)
      value /= pow(10, mainDigits)
      let net = max(0, FxMath.roundHalfEven(value) - fixedInWallet)
      return WalletCostBreakdown(
        marketRateMicros: marketRateMicros, providerRateMicros: providerRate, feeMainMinor: fee,
        iofMainMinor: iof, fixedFeeMinor: costs.fixedFeeMinor, fixedFeeCurrency: fixedCurrency,
        netReceivedMinor: net)
    }
    let providerRate = FxMath.effectiveRateMicros(rateMicros: marketRateMicros, spreadMicros: spread)
    let converting = max(0, sentMinor - fixedInWallet)
    let gross = FxMath.convert(
      fxAmount: converting, rateMicros: providerRate, fxDigits: walletDigits, baseDigits: mainDigits)
    let fee = bps(gross, costs.feeBps)
    let iof = bps(gross, costs.iofBps)
    return WalletCostBreakdown(
      marketRateMicros: marketRateMicros, providerRateMicros: providerRate, feeMainMinor: fee,
      iofMainMinor: iof, fixedFeeMinor: costs.fixedFeeMinor, fixedFeeCurrency: fixedCurrency,
      netReceivedMinor: max(0, gross - fee - iof - fixedInMain))
  }
}
