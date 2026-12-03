//
//  WalletService.swift
//  Finova
//
//  Every wallet read and write goes through here (docs/usd-wallet-plan.md §4). The wallet balance is
//  computed in ONE place, `balance(walletUuid:asOf:)`; the main balance code is not touched, because
//  the main-currency leg of a transfer is an ordinary `Transactions` row.
//

import Foundation

extension Notification.Name {
  /// Posted after any wallet, wallet entry or currency budget change.
  static let walletDataChanged = Notification.Name("walletDataChanged")
}

enum WalletError: Error, Equatable {
  case sameCurrencyAsMain
  case invalidAmount
  case invalidSides
  case notFound
  case writeFailed
}

final class WalletService {
  static let shared = WalletService()

  let db: DBHelper
  private let mainCurrencyProvider: () -> String
  private let userProvider: () -> String?
  let defaults: UserDefaults
  private let now: () -> Date

  init(
    db: DBHelper = .shared,
    mainCurrency: @escaping () -> String = { AppConfig.currencyCode },
    user: @escaping () -> String? = { UIDUserDefaultsManager.shared.currentUserUID },
    defaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init
  ) {
    self.db = db
    self.mainCurrencyProvider = mainCurrency
    self.userProvider = user
    self.defaults = defaults
    self.now = now
  }

  var mainCurrency: String { mainCurrencyProvider() }
  var user: String? { userProvider() }
  private var nowEpoch: Int { Int(now().timeIntervalSince1970) }
  var nowEpochValue: Int { nowEpoch }

  private func changed(mainLedger: Bool = false) {
    if mainLedger {
      TransactionRepository.invalidateCache()
      NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
    }
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  // MARK: - Wallets

  func wallets(includeArchived: Bool = false) -> [Wallet] {
    db.queryRows("""
      SELECT * FROM Wallets
       WHERE is_deleted = 0 AND user_id IS ? \(includeArchived ? "" : "AND is_archived = 0")
       ORDER BY sort_order, created_at, id;
      """, [user]).compactMap(Self.wallet(from:))
  }

  func wallet(uuid: String) -> Wallet? {
    db.queryRows("SELECT * FROM Wallets WHERE uuid = ? AND is_deleted = 0;", [uuid])
      .first.flatMap(Self.wallet(from:))
  }

  var hasWallets: Bool { !wallets().isEmpty }

  /// A wallet in the main currency is refused: R$ must never have two balances or two budgets.
  @discardableResult
  func createWallet(name: String, currency: String, openingBalanceMinor: Int, date: Date? = nil) throws -> Wallet {
    let code = currency.uppercased()
    guard code != mainCurrency.uppercased() else { throw WalletError.sameCurrencyAsMain }
    let wallet = Wallet(
      uuid: UUID().uuidString, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      currency: code, openingBalanceMinor: openingBalanceMinor,
      openingDate: Int((date ?? now()).timeIntervalSince1970),
      sortOrder: wallets(includeArchived: true).count, isArchived: false)
    let ok = db.runStatement("""
      INSERT INTO Wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order,
                           is_archived, user_id, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?);
      """, [wallet.uuid, wallet.name, wallet.currency, wallet.openingBalanceMinor, wallet.openingDate,
            wallet.sortOrder, user, nowEpoch, nowEpoch])
    guard ok else { throw WalletError.writeFailed }
    changed()
    return wallet
  }

  func updateWallet(uuid: String, name: String, openingBalanceMinor: Int) throws {
    let ok = db.runStatement("""
      UPDATE Wallets SET name = ?, opening_balance_minor = ?, updated_at = ?, sync_status = 'pending'
       WHERE uuid = ?;
      """, [name.trimmingCharacters(in: .whitespacesAndNewlines), openingBalanceMinor, nowEpoch, uuid])
    guard ok else { throw WalletError.writeFailed }
    changed()
  }

  func setArchived(uuid: String, _ archived: Bool) throws {
    guard db.runStatement(
      "UPDATE Wallets SET is_archived = ?, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
      [archived, nowEpoch, uuid]) else { throw WalletError.writeFailed }
    changed()
  }

  // MARK: - Balance (the one place)

  /// Opening balance + every non-deleted entry up to `asOf` (inclusive). One SQL SUM.
  func balance(walletUuid: String, asOf: Date? = nil) -> Int {
    guard let wallet = wallet(uuid: walletUuid) else { return 0 }
    let cutoff = Int((asOf ?? Date.distantFuture).timeIntervalSince1970)
    let sum = db.queryRows("""
      SELECT COALESCE(SUM(CASE kind
               WHEN 'transfer_in' THEN amount_minor WHEN 'income' THEN amount_minor
               WHEN 'adjustment' THEN amount_minor
               ELSE -amount_minor END), 0) AS total
        FROM WalletEntries WHERE wallet_uuid = ? AND is_deleted = 0 AND date <= ?;
      """, [walletUuid, cutoff]).first?["total"] as? Int ?? 0
    return wallet.openingBalanceMinor + sum
  }

  struct CurrencyBalance: Equatable {
    let currency: String
    let totalMinor: Int
    let wallets: [Wallet]
  }

  /// One row per wallet currency; wallets of one currency are summed (the Balances screen).
  func balancesByCurrency() -> [CurrencyBalance] {
    var order: [String] = []
    var groups: [String: [Wallet]] = [:]
    for w in wallets() {
      if groups[w.currency] == nil { order.append(w.currency) }
      groups[w.currency, default: []].append(w)
    }
    return order.map { code in
      let list = groups[code] ?? []
      return CurrencyBalance(
        currency: code, totalMinor: list.reduce(0) { $0 + balance(walletUuid: $1.uuid) }, wallets: list)
    }
  }

  /// Currencies that hold money in a wallet. Each has its own budget.
  var walletCurrencies: [String] { balancesByCurrency().map(\.currency) }

  // MARK: - Entries

  func entries(walletUuid: String) -> [WalletEntry] {
    db.queryRows("""
      SELECT * FROM WalletEntries WHERE wallet_uuid = ? AND is_deleted = 0 ORDER BY date DESC, id DESC;
      """, [walletUuid]).compactMap(Self.entry(from:))
  }

  /// Every live entry of the wallets of one currency.
  func entries(currency: String) -> [WalletEntry] {
    let uuids = wallets(includeArchived: true).filter { $0.currency == currency }.map(\.uuid)
    guard !uuids.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: uuids.count).joined(separator: ",")
    return db.queryRows("""
      SELECT * FROM WalletEntries WHERE wallet_uuid IN (\(marks)) AND is_deleted = 0 ORDER BY date;
      """, uuids).compactMap(Self.entry(from:))
  }

  /// An income or expense made directly in the wallet (plan Q1-A, Q2-A). Never touches the main
  /// balance. An income keeps its value in the main currency on the day received, for history only.
  @discardableResult
  func addEntry(
    walletUuid: String, kind: WalletEntryKind, amountMinor: Int, date: Date, title: String?,
    category: String?, rateMicros: Int? = nil, counterAmountMinor: Int? = nil
  ) throws -> WalletEntry {
    guard kind == .income || kind == .expense || kind == .adjustment else { throw WalletError.invalidSides }
    guard kind == .adjustment ? amountMinor != 0 : amountMinor > 0 else { throw WalletError.invalidAmount }
    guard wallet(uuid: walletUuid) != nil else { throw WalletError.notFound }
    let entry = WalletEntry(
      uuid: UUID().uuidString, walletUuid: walletUuid, kind: kind, amountMinor: amountMinor,
      date: Int(date.timeIntervalSince1970), title: title, category: category, transferUuid: nil,
      rateMicros: rateMicros, counterCurrency: counterAmountMinor == nil ? nil : mainCurrency,
      counterAmountMinor: counterAmountMinor)
    guard insert(entry) else { throw WalletError.writeFailed }
    changed()
    return entry
  }

  /// Deletes an entry; a transfer leg deletes the whole transfer (both sides).
  func deleteEntry(uuid: String) throws {
    guard let row = db.queryRows("SELECT * FROM WalletEntries WHERE uuid = ?;", [uuid]).first,
          let entry = Self.entry(from: row) else { throw WalletError.notFound }
    if let transfer = entry.transferUuid { return try deleteTransfer(transferUuid: transfer) }
    guard db.runStatement(
      "UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
      [nowEpoch, uuid]) else { throw WalletError.writeFailed }
    changed()
  }

  // MARK: - Transfers (two legs, one DB transaction)

  /// Main ↔ wallet. `sentMinor` is in the sending side's currency, `receivedMinor` in the receiving
  /// side's. Writes an ordinary `Transactions` row for the main side (so balances, forecasts and
  /// the negative-balance alert see the money move) and a wallet entry for the other, linked by
  /// `transfer_uuid`, with the real rate implied from the two amounts. All or nothing.
  @discardableResult
  func transfer(
    from: WalletTransferSide, to: WalletTransferSide, sentMinor: Int, receivedMinor: Int, date: Date
  ) throws -> String {
    guard sentMinor > 0, receivedMinor > 0 else { throw WalletError.invalidAmount }
    let walletUuid: String
    let mainToWallet: Bool
    switch (from, to) {
    case (.main, .wallet(let w)): walletUuid = w; mainToWallet = true
    case (.wallet(let w), .main): walletUuid = w; mainToWallet = false
    default: throw WalletError.invalidSides
    }
    guard let wallet = wallet(uuid: walletUuid) else { throw WalletError.notFound }

    let mainMinor = mainToWallet ? sentMinor : receivedMinor
    let walletMinor = mainToWallet ? receivedMinor : sentMinor
    let rate = FxMath.impliedRateMicros(
      typedAmount: mainMinor, fxAmount: walletMinor,
      fxDigits: CurrencyUtils.fractionDigits(for: wallet.currency),
      baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
    let transferUuid = UUID().uuidString
    let epoch = Int(date.timeIntervalSince1970)

    try db.inTransaction {
      let leg = TransactionModel(
        title: (mainToWallet ? "wallet.transfer.toTitle" : "wallet.transfer.fromTitle").localized(wallet.name),
        category: TransactionCategory.transfer.key, amount: mainMinor,
        type: mainToWallet ? "expense" : "income", dateTimestamp: epoch,
        budgetMonthDate: date.monthAnchor)
      let legId = try db.insertTransaction(leg)
      guard db.runStatement(
        "UPDATE Transactions SET wallet_transfer_uuid = ? WHERE id = ?;", [transferUuid, legId])
      else { throw WalletError.writeFailed }
      let entry = WalletEntry(
        uuid: UUID().uuidString, walletUuid: walletUuid,
        kind: mainToWallet ? .transferIn : .transferOut, amountMinor: walletMinor, date: epoch,
        title: nil, category: nil, transferUuid: transferUuid, rateMicros: rate,
        counterCurrency: mainCurrency, counterAmountMinor: mainMinor)
      guard insert(entry) else { throw WalletError.writeFailed }
    }
    changed(mainLedger: true)
    return transferUuid
  }

  /// Removes both legs. The main leg goes through the repository, which also removes the wallet
  /// leg and reconciles notifications. Not wrapped in `inTransaction`: `deleteBatch` must not run
  /// inside one (see its comment).
  func deleteTransfer(transferUuid: String) throws {
    let ids = db.queryRows(
      "SELECT id FROM Transactions WHERE wallet_transfer_uuid = ? AND (is_deleted IS NULL OR is_deleted = 0);",
      [transferUuid]).compactMap { $0["id"] as? Int }
    if !ids.isEmpty { try TransactionRepository(db: db).deleteBatch(ids: ids) }
    guard db.runStatement("""
      UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending'
       WHERE transfer_uuid = ? AND is_deleted = 0;
      """, [nowEpoch, transferUuid]) else { throw WalletError.writeFailed }
    changed(mainLedger: true)
  }

  /// The wallet entry of a transfer, by the main leg's transaction id (for the Details screen).
  func transferEntry(forTransactionId id: Int) -> WalletEntry? {
    guard let uuid = db.fetchSingleString(
      "SELECT wallet_transfer_uuid FROM Transactions WHERE id = ?;", orderedBindings: [id]) else { return nil }
    return db.queryRows("SELECT * FROM WalletEntries WHERE transfer_uuid = ? AND is_deleted = 0;", [uuid])
      .first.flatMap(Self.entry(from:))
  }

  // MARK: - Rows

  private func insert(_ e: WalletEntry) -> Bool {
    db.runStatement("""
      INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date, title, category,
        transfer_uuid, rate_micros, counter_currency, counter_amount_minor, user_id, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """, [e.uuid, e.walletUuid, e.kind.rawValue, e.amountMinor, e.date, e.title, e.category,
            e.transferUuid, e.rateMicros, e.counterCurrency, e.counterAmountMinor, user, nowEpoch, nowEpoch])
  }

  static func wallet(from r: [String: Any]) -> Wallet? {
    guard let uuid = r["uuid"] as? String, let name = r["name"] as? String,
          let currency = r["currency"] as? String else { return nil }
    return Wallet(
      uuid: uuid, name: name, currency: currency,
      openingBalanceMinor: r["opening_balance_minor"] as? Int ?? 0,
      openingDate: r["opening_date"] as? Int ?? 0, sortOrder: r["sort_order"] as? Int ?? 0,
      isArchived: (r["is_archived"] as? Int ?? 0) == 1)
  }

  static func entry(from r: [String: Any]) -> WalletEntry? {
    guard let uuid = r["uuid"] as? String, let wallet = r["wallet_uuid"] as? String,
          let kind = (r["kind"] as? String).flatMap(WalletEntryKind.init(rawValue:)),
          let amount = r["amount_minor"] as? Int, let date = r["date"] as? Int else { return nil }
    return WalletEntry(
      uuid: uuid, walletUuid: wallet, kind: kind, amountMinor: amount, date: date,
      title: r["title"] as? String, category: r["category"] as? String,
      transferUuid: r["transfer_uuid"] as? String, rateMicros: r["rate_micros"] as? Int,
      counterCurrency: r["counter_currency"] as? String,
      counterAmountMinor: r["counter_amount_minor"] as? Int)
  }
}

// MARK: - Follows income per currency (plan §5, Q4 = (b))

extension WalletService {
  /// What really became available in a currency each month: income from outside + transfers in −
  /// transfers out. A month that ends below 0 shows 0 and carries the minus into the next month
  /// that has activity, so over time every unit counts once. Used for the wallet currencies here and
  /// for the main currency in `BudgetFollowsIncomeService`.
  static func netAvailable(inflow: [Int: Int], outflow: [Int: Int]) -> [Int: Int] {
    guard !outflow.isEmpty else { return inflow }
    var out: [Int: Int] = [:]
    var carry = 0
    for month in Set(inflow.keys).union(outflow.keys).sorted() {
      let value = (inflow[month] ?? 0) - (outflow[month] ?? 0) + carry
      if value < 0 {
        out[month] = 0
        carry = value
      } else {
        out[month] = value
        carry = 0
      }
    }
    return out
  }

  /// Money available per month in a wallet currency (all its wallets together).
  func availableByMonth(currency: String) -> [Int: Int] {
    var inflow: [Int: Int] = [:]
    var outflow: [Int: Int] = [:]
    for e in entries(currency: currency) {
      switch e.kind {
      case .income, .transferIn: inflow[e.monthAnchor, default: 0] += e.amountMinor
      case .transferOut: outflow[e.monthAnchor, default: 0] += e.amountMinor
      case .expense, .adjustment: break
      }
    }
    return Self.netAvailable(inflow: inflow, outflow: outflow)
  }
}
