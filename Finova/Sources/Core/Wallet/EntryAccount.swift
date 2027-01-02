//
//  EntryAccount.swift
//  Finova
//
//  The wallet of a new income or expense, and the wallet a card says (all-wallets/rules.md, sections 8
//  and 4). The form opens with one already filled in; the card of a purchase decides it.
//

import Foundation

/// The main account or an open wallet, as a form offers it.
struct AccountOption: Equatable {
  /// A wallet's uuid, or `WalletService.mainAccountId`.
  let id: String
  let name: String
  let currency: String
}

extension WalletService {
  /// Where a new entry can go: the main account first, then the open wallets in the switcher's order.
  /// With one option there is nothing to ask.
  var entryAccounts: [AccountOption] {
    [AccountOption(id: Self.mainAccountId, name: mainAccountName, currency: mainCurrency)]
      + wallets().map { AccountOption(id: $0.uuid, name: $0.name, currency: $0.currency) }
  }

  /// What the form starts with. `shown` is what the dashboard has open: nil (the main account), a wallet,
  /// `AllWallets.accountId` or a person's own view. With several accounts open, the one used last.
  func startingAccount(shown: String?) -> String {
    guard let shown else { return Self.mainAccountId }
    let all = entryAccounts.map(\.id)
    if all.contains(shown) { return shown }
    var open = all
    if let view = view(id: shown) {
      let out = accountsLeftOut(of: view)
      open = all.filter { !out.contains($0) }
    }
    if let last = defaults.string(forKey: lastAccountKey), open.contains(last) { return last }
    return open.first ?? Self.mainAccountId
  }

  /// A new income or expense was saved there. Kept on this phone, for the space on screen.
  func rememberEntryAccount(_ id: String) { defaults.set(id, forKey: lastAccountKey) }

  private var lastAccountKey: String { "lastEntryAccount.\(user ?? "local").\(groupId ?? "personal")" }

  // MARK: - Cards

  /// The accounts a card can belong to: the main one and the open wallets in the main currency.
  var cardAccountOptions: [AccountOption] { entryAccounts.filter { $0.currency == mainCurrency } }

  /// The name of the account a card's next purchases go to. Nil when there is only one it could be.
  func accountName(ofCard id: Int) -> String? { cardAccountName(account(ofCard: id)) }

  /// The name of the account a statement belongs to: a card that moved left its old statements behind.
  func accountName(ofCard id: Int, closing: Date) -> String? {
    cardAccountName(account(ofCard: id, closing: closing))
  }

  /// "Nubank Visa ****1234 · Nubank". Just the card when there is only one account.
  func label(of card: CreditCard, closing: Date? = nil) -> String {
    let name = "\(card.name) ****\(card.lastFourDigits)"
    guard let id = card.id, !card.isDeleted,
          let account = closing.map({ accountName(ofCard: id, closing: $0) }) ?? accountName(ofCard: id) else { return name }
    return name + " · " + account
  }

  private func cardAccountName(_ account: String) -> String? {
    let options = cardAccountOptions
    guard options.count > 1 else { return nil }
    return options.first { $0.id == account }?.name ?? wallet(uuid: account)?.name
  }
}

extension CurrencyUtils {
  /// The same number in another currency, never converted: R$ 50.00 is US$ 50.00 and ¥ 50.
  static func sameNumber(_ minor: Int, from old: String, to new: String) -> Int {
    let step = fractionDigits(for: new) - fractionDigits(for: old)
    let scale = (0..<abs(step)).reduce(1) { value, _ in value * 10 }
    return step >= 0 ? minor * scale : minor / scale
  }
}
