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
  /// ISO 4217, never the main (app) currency.
  let currency: String
  /// What the user already held when the wallet was created, in the wallet's minor units.
  var openingBalanceMinor: Int
  var openingDate: Int
  var sortOrder: Int
  var isArchived: Bool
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

  var signedAmount: Int { kind == .adjustment ? amountMinor : kind.sign * amountMinor }
  var monthAnchor: Int { Date(timeIntervalSince1970: TimeInterval(date)).monthAnchor }
}

/// One side of a transfer: the main balance or a wallet.
enum WalletTransferSide: Equatable {
  case main
  case wallet(String)
}
