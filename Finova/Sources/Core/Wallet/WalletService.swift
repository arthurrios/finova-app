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
  /// No longer thrown (2.0 allows a wallet in the main currency). Kept for old callers.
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
  /// The space on screen: personal wallets, or one family group's wallets.
  let space: ActiveSpace

  init(
    db: DBHelper = .shared,
    mainCurrency: @escaping () -> String = { AppConfig.currencyCode },
    user: @escaping () -> String? = { UIDUserDefaultsManager.shared.currentUserUID },
    defaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init,
    space: ActiveSpace = .shared
  ) {
    self.db = db
    self.mainCurrencyProvider = mainCurrency
    self.userProvider = user
    self.defaults = defaults
    self.now = now
    self.space = space
  }

  // MARK: - Space (personal or one family group)

  var groupId: String? { space.groupId }

  /// The rows of the space on screen: an SQL condition and its values.
  var inSpace: (sql: String, args: [Any?]) {
    if let groupId { return ("shared_group_id = ?", [groupId]) }
    return ("shared_group_id IS NULL AND user_id IS ?", [user])
  }

  /// The group a row belongs to (nil = personal) and who made it.
  func owner(_ table: String, uuid: String) -> (groupId: String?, createdBy: String?) {
    let row = db.queryRows("SELECT shared_group_id, created_by_uid FROM \(table) WHERE uuid = ?;", [uuid]).first
    return (row?["shared_group_id"] as? String, row?["created_by_uid"] as? String)
  }

  /// Family groups: the member's rights are checked before anything is written. Personal = allowed.
  func requireRight(_ action: GroupAction, groupId: String?) throws {
    guard let groupId else { return }
    if case .denied(let denial) = GroupWriteGate.decide(action, groupId: groupId, space: space) {
      throw GroupWriteDenied(action: action, denial: denial, groupId: groupId)
    }
  }

  func requireEntryRight(_ uuid: String, delete: Bool) throws {
    let row = owner("WalletEntries", uuid: uuid)
    try requireRight(delete ? .delete(.transactions, createdBy: row.createdBy)
                            : .edit(.transactions, createdBy: row.createdBy), groupId: row.groupId)
  }

  var mainCurrency: String { mainCurrencyProvider() }
  var user: String? { userProvider() }
  private var nowEpoch: Int { Int(now().timeIntervalSince1970) }
  var nowEpochValue: Int { nowEpoch }
  /// The service's clock (tests set it), for the series extension.
  var nowDate: Date { now() }

  /// For the split-income extension (another file).
  func notifyChanged(mainLedger: Bool = false) { changed(mainLedger: mainLedger) }

  private func changed(mainLedger: Bool = false) {
    if mainLedger { TransactionRepository.invalidateCache() }
    batchLock.lock()
    if batchDepth > 0 {
      batchPending = true
      batchPendingMain = batchPendingMain || mainLedger
      batchLock.unlock()
      return
    }
    batchLock.unlock()
    post(mainLedger: mainLedger)
  }

  private func post(mainLedger: Bool) {
    if mainLedger { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  // MARK: - Batched change notices

  private let batchLock = NSLock()
  private var batchDepth = 0
  private var batchPending = false
  private var batchPendingMain = false

  /// Runs `work` with change notices held back, then sends one notice for the lot. Every notice
  /// makes the dashboard, the budget services and the wallet screens read the whole ledger again on
  /// the main thread; a recurring split writes hundreds of rows, and one notice per row froze the
  /// app long enough for it to be killed halfway through the series.
  func batchingChanges<T>(_ work: () throws -> T) rethrows -> T {
    batchLock.lock()
    batchDepth += 1
    batchLock.unlock()
    defer {
      batchLock.lock()
      batchDepth -= 1
      let flush = batchDepth == 0 && batchPending
      let main = batchPendingMain
      if batchDepth == 0 { batchPending = false; batchPendingMain = false }
      batchLock.unlock()
      if flush { post(mainLedger: main) }
    }
    return try work()
  }

  // MARK: - Wallets

  func wallets(includeArchived: Bool = false) -> [Wallet] {
    db.queryRows("""
      SELECT * FROM Wallets
       WHERE is_deleted = 0 AND \(inSpace.sql) \(includeArchived ? "" : "AND is_archived = 0")
       ORDER BY sort_order, created_at, id;
      """, inSpace.args).compactMap(Self.wallet(from:))
  }

  func wallet(uuid: String) -> Wallet? {
    db.queryRows("SELECT * FROM Wallets WHERE uuid = ? AND is_deleted = 0;", [uuid])
      .first.flatMap(Self.wallet(from:))
  }

  var hasWallets: Bool { !wallets().isEmpty }

  /// Any currency, the main one included (2.0, Arthur 2026-12-14): a wallet in the main currency
  /// keeps money apart by bank or purpose. Its balance stays out of the main balance, and the
  /// main-currency wallets share one budget of their own (CurrencyBudgets), never the main budget.
  @discardableResult
  func createWallet(
    name: String, currency: String, openingBalanceMinor: Int, date: Date? = nil, costs: WalletCosts? = nil
  ) throws -> Wallet {
    let code = currency.uppercased()
    let wallet = Wallet(
      uuid: UUID().uuidString, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      currency: code, openingBalanceMinor: openingBalanceMinor,
      openingDate: Int((date ?? now()).timeIntervalSince1970),
      sortOrder: wallets(includeArchived: true).count, isArchived: false,
      costs: costs ?? .defaults(for: code, mainCurrency: mainCurrency))
    try requireRight(.manageWallets, groupId: groupId)
    let c = wallet.costs
    let ok = db.runStatement("""
      INSERT INTO Wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order,
                           is_archived, user_id, created_at, updated_at, cost_spread_micros, cost_fee_bps,
                           cost_iof_bps, cost_fixed_fee_minor, cost_fixed_fee_currency, shared_group_id, created_by_uid)
      VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """, [wallet.uuid, wallet.name, wallet.currency, wallet.openingBalanceMinor, wallet.openingDate,
            wallet.sortOrder, user, nowEpoch, nowEpoch, c.spreadMicros, c.feeBps, c.iofBps,
            c.fixedFeeMinor, c.fixedFeeCurrency ?? code, groupId, user])
    guard ok else { throw WalletError.writeFailed }
    changed()
    return wallet
  }

  func updateWallet(
    uuid: String, name: String, openingBalanceMinor: Int, openingDate: Date? = nil, costs: WalletCosts? = nil
  ) throws {
    guard let current = wallet(uuid: uuid) else { throw WalletError.notFound }
    try requireRight(.manageWallets, groupId: owner("Wallets", uuid: uuid).groupId)
    let c = costs ?? current.costs
    let ok = db.runStatement("""
      UPDATE Wallets SET name = ?, opening_balance_minor = ?, opening_date = ?, cost_spread_micros = ?,
             cost_fee_bps = ?, cost_iof_bps = ?, cost_fixed_fee_minor = ?, cost_fixed_fee_currency = ?,
             updated_at = ?, sync_status = 'pending'
       WHERE uuid = ?;
      """, [name.trimmingCharacters(in: .whitespacesAndNewlines), openingBalanceMinor,
            openingDate.map { Int($0.timeIntervalSince1970) } ?? current.openingDate,
            c.spreadMicros, c.feeBps, c.iofBps, c.fixedFeeMinor, c.fixedFeeCurrency ?? current.currency,
            nowEpoch, uuid])
    guard ok else { throw WalletError.writeFailed }
    changed()
  }

  /// Deletes a wallet, its entries and every transfer it took part in (both legs: the reais of a
  /// transfer go back to the main balance as if it never happened). Soft delete, like the rest.
  func deleteWallet(uuid: String) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      try requireRight(.manageWallets, groupId: owner("Wallets", uuid: uuid).groupId)
      let transfers = Set(entries(walletUuid: uuid).compactMap(\.transferUuid))
      for t in transfers { try deleteTransfer(transferUuid: t) }
      guard releaseCards(ofWallet: uuid, isDeleted: true) else { throw WalletError.writeFailed }
      guard db.runStatement("""
        UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending'
         WHERE wallet_uuid = ? AND is_deleted = 0;
        """, [nowEpoch, uuid]),
        db.runStatement(
          "UPDATE Wallets SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
          [nowEpoch, uuid]),
        deletePlan(ofWallet: uuid, now: nowEpoch)
      else { throw WalletError.writeFailed }
      changed(mainLedger: !transfers.isEmpty)
    }
  }

  /// How many entries and transfers a delete would remove (the confirm text).
  func deleteImpact(walletUuid: String) -> (entries: Int, transfers: Int) {
    let list = entries(walletUuid: walletUuid)
    return (list.count, Set(list.compactMap(\.transferUuid)).count)
  }

  func entry(uuid: String) -> WalletEntry? {
    db.queryRows("SELECT * FROM WalletEntries WHERE uuid = ? AND is_deleted = 0;", [uuid])
      .first.flatMap(Self.entry(from:))
  }

  /// Changes an income or expense made in a wallet. A transfer leg is changed with
  /// `replaceTransfer`, which changes both legs.
  /// `kind` may switch an income to an expense or back (never to or from a transfer or adjustment).
  /// `rule`, when given, moves `date` off a weekend and keeps the picked date (nil = leave the
  /// stored rule alone and store `date` as it is).
  /// A new amount keeps the rate of a final value the user typed, so that value grows or shrinks with
  /// it (`setFinalValue`). Takes the new amount twice.
  static let scaleFinalValueSQL = """
    counter_amount_minor = CASE WHEN transfer_uuid IS NULL AND market_rate_micros IS NOT NULL
      AND counter_amount_minor IS NOT NULL AND amount_minor > 0 AND amount_minor <> ?
      THEN CAST(ROUND(counter_amount_minor * 1.0 * ? / amount_minor) AS INTEGER) ELSE counter_amount_minor END
    """

  func updateEntry(
    uuid: String, amountMinor: Int, date: Date, title: String?, category: String?, kind: WalletEntryKind? = nil,
    rule: BusinessDayRule? = nil
  ) throws {
    guard let e = entry(uuid: uuid), e.transferUuid == nil else { throw WalletError.invalidSides }
    try requireEntryRight(uuid, delete: false)
    guard e.kind == .adjustment ? amountMinor != 0 : amountMinor > 0 else { throw WalletError.invalidAmount }
    let newKind = kind ?? e.kind
    guard newKind == e.kind || ([e.kind, newKind].allSatisfy { $0 == .income || $0 == .expense }) else {
      throw WalletError.invalidSides
    }
    guard db.runStatement("""
      UPDATE WalletEntries SET \(Self.scaleFinalValueSQL),
             amount_minor = ?, date = ?, title = ?, category = ?, kind = ?, updated_at = ?,
             sync_status = 'pending' WHERE uuid = ?;
      """, [amountMinor, amountMinor, amountMinor, Int(date.timeIntervalSince1970), title, category, newKind.rawValue, nowEpoch, uuid])
    else { throw WalletError.writeFailed }
    if let rule {
      let p = OccurrenceDateCalculator.pair(for: date, rule: rule, calendar: Self.calendar)
      let shifts = rule != .exact
      guard db.runStatement("""
        UPDATE WalletEntries SET date = ?, business_day_rule = ?, unadjusted_date = ? WHERE uuid = ?;
        """, [Int(p.adjusted.timeIntervalSince1970), shifts ? rule.rawValue : nil,
              shifts ? Int(p.unadjusted.timeIntervalSince1970) : nil, uuid])
      else { throw WalletError.writeFailed }
    }
    changed()
  }

  /// "Enter final value" on an income kept in a wallet of another currency: what it is worth in the
  /// main currency. Only this entry changes, never the other months of its series, and no balance
  /// or budget moves. Nil takes the typed value back.
  func setFinalValue(uuid: String, mainMinor: Int?) throws {
    guard let e = entry(uuid: uuid), e.kind == .income, e.transferUuid == nil,
          let wallet = wallet(uuid: e.walletUuid), wallet.currency != mainCurrency else { throw WalletError.invalidSides }
    try requireEntryRight(uuid, delete: false)
    var counter: Int?
    var rate: Int?
    var market: Int?
    if let mainMinor {
      guard mainMinor > 0, let implied = FxMath.impliedRateMicros(
        typedAmount: mainMinor, fxAmount: e.amountMinor,
        fxDigits: CurrencyUtils.fractionDigits(for: wallet.currency),
        baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency)) else { throw WalletError.invalidAmount }
      counter = mainMinor
      rate = implied
      market = e.marketRateMicros ?? e.rateMicros
        ?? ForeignCurrencyService.shared.cachedLatest(for: wallet.currency)?.rateMicros ?? implied
    } else {
      guard e.hasFinalValue, let before = e.marketRateMicros else { return }
      rate = before
      counter = FxConversion.convert(
        fxAmount: e.amountMinor, currency: wallet.currency, rateMicros: before, appCurrency: mainCurrency)
    }
    guard db.runStatement("""
      UPDATE WalletEntries SET counter_currency = ?, counter_amount_minor = ?, rate_micros = ?, market_rate_micros = ?,
             updated_at = ?, sync_status = 'pending' WHERE uuid = ?;
      """, [mainCurrency, counter, rate, market, nowEpoch, uuid]) else { throw WalletError.writeFailed }
    changed()
  }

  func setArchived(uuid: String, _ archived: Bool) throws {
    try requireRight(.manageWallets, groupId: owner("Wallets", uuid: uuid).groupId)
    if archived, !releaseCards(ofWallet: uuid, isDeleted: false) { throw WalletError.writeFailed }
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
    let cardCash = cards.cash.filter { $0.walletUuid == walletUuid && $0.transaction.dateTimestamp <= cutoff }
      .reduce(0) { $0 + $1.entry.signedAmount }
    return wallet.openingBalanceMinor + sum + cardCash
  }

  struct CurrencyBalance: Equatable {
    let currency: String
    let totalMinor: Int
    let wallets: [Wallet]
  }

  /// One row per wallet currency; wallets of one currency are summed (the Balances screen).
  /// `asOf` nil counts every entry, future ones included.
  func balancesByCurrency(asOf: Date? = nil) -> [CurrencyBalance] {
    var order: [String] = []
    var groups: [String: [Wallet]] = [:]
    for w in wallets() {
      if groups[w.currency] == nil { order.append(w.currency) }
      groups[w.currency, default: []].append(w)
    }
    return order.map { code in
      let list = groups[code] ?? []
      return CurrencyBalance(
        currency: code, totalMinor: list.reduce(0) { $0 + balance(walletUuid: $1.uuid, asOf: asOf) }, wallets: list)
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

  /// The entries a budget counts (`planEntries`): `currency` is a plan key (`WalletPlans.swift`).
  func entries(currency: String) -> [WalletEntry] { planEntries(currency) }

  /// Every live entry of the wallets of one currency.
  func entries(ofCurrency currency: String) -> [WalletEntry] {
    let uuids = wallets(includeArchived: true).filter { $0.currency == currency }.map(\.uuid)
    guard !uuids.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: uuids.count).joined(separator: ",")
    return db.queryRows("""
      SELECT * FROM WalletEntries WHERE wallet_uuid IN (\(marks)) AND is_deleted = 0 ORDER BY date;
      """, uuids).compactMap(Self.entry(from:))
  }

  /// The fixed fee a wallet charges to receive money in its own currency (no conversion, so no
  /// spread, fee % or IOF). Zero when its fixed fee is in the main currency.
  static func receiveFee(_ wallet: Wallet) -> Int {
    (wallet.costs.fixedFeeCurrency ?? wallet.currency) == wallet.currency ? wallet.costs.fixedFeeMinor : 0
  }

  /// An income or expense made directly in the wallet (plan Q1-A, Q2-A). Never touches the main
  /// balance. An income keeps its value in the main currency on the day received, for history only.
  @discardableResult
  func addEntry(
    walletUuid: String, kind: WalletEntryKind, amountMinor: Int, date: Date, title: String?,
    category: String?, rateMicros: Int? = nil, counterAmountMinor: Int? = nil, costs: WalletCosts? = nil,
    businessDayRule: BusinessDayRule? = nil, unadjustedDate: Date? = nil
  ) throws -> WalletEntry {
    guard kind == .income || kind == .expense || kind == .adjustment else { throw WalletError.invalidSides }
    guard kind == .adjustment ? amountMinor != 0 : amountMinor > 0 else { throw WalletError.invalidAmount }
    guard wallet(uuid: walletUuid) != nil else { throw WalletError.notFound }
    try requireRight(kind == .adjustment ? .manageWallets : .create(.transactions),
                     groupId: owner("Wallets", uuid: walletUuid).groupId)
    let entry = WalletEntry(
      uuid: UUID().uuidString, walletUuid: walletUuid, kind: kind, amountMinor: amountMinor,
      date: Int(date.timeIntervalSince1970), title: title, category: category, transferUuid: nil,
      rateMicros: rateMicros, counterCurrency: counterAmountMinor == nil ? nil : mainCurrency,
      counterAmountMinor: counterAmountMinor, costs: costs, businessDayRule: businessDayRule,
      unadjustedDate: unadjustedDate.map { Int($0.timeIntervalSince1970) })
    guard insert(entry) else { throw WalletError.writeFailed }
    changed()
    return entry
  }

  /// Deletes an entry; a transfer leg deletes the whole transfer (both sides).
  func deleteEntry(uuid: String) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      guard let row = db.queryRows("SELECT * FROM WalletEntries WHERE uuid = ?;", [uuid]).first,
            let entry = Self.entry(from: row) else { throw WalletError.notFound }
      try requireEntryRight(uuid, delete: true)
      if let transfer = entry.transferUuid { return try deleteTransfer(transferUuid: transfer) }
      guard db.runStatement(
        "UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE uuid = ?;",
        [nowEpoch, uuid]) else { throw WalletError.writeFailed }
      changed()
    }
  }

  // MARK: - Transfers (two legs, one DB transaction)

  /// Main ↔ wallet. `sentMinor` is in the sending side's currency, `receivedMinor` in the receiving
  /// side's. Writes an ordinary `Transactions` row for the main side (so balances, forecasts and
  /// the negative-balance alert see the money move) and a wallet entry for the other, linked by
  /// `transfer_uuid`, with the real rate implied from the two amounts. All or nothing.
  /// Wallet → wallet: two wallet entries and no `Transactions` row (`transferBetweenWallets`).
  @discardableResult
  func transfer(
    from: WalletTransferSide, to: WalletTransferSide, sentMinor: Int, receivedMinor: Int, date: Date,
    marketRateMicros: Int? = nil, costs: WalletCosts? = nil, breakdown: WalletCostBreakdown? = nil,
    splitOf split: SplitLink? = nil
  ) throws -> String {
    guard sentMinor > 0, receivedMinor > 0 else { throw WalletError.invalidAmount }
    if case (.wallet(let sender), .wallet(let receiver)) = (from, to) {
      guard split == nil else { throw WalletError.invalidSides }
      return try transferBetweenWallets(
        from: sender, to: receiver, sentMinor: sentMinor, receivedMinor: receivedMinor, date: date)
    }
    let walletUuid: String
    let mainToWallet: Bool
    switch (from, to) {
    case (.main, .wallet(let w)): walletUuid = w; mainToWallet = true
    case (.wallet(let w), .main): walletUuid = w; mainToWallet = false
    default: throw WalletError.invalidSides
    }
    guard let wallet = wallet(uuid: walletUuid) else { throw WalletError.notFound }
    let walletGroup = owner("Wallets", uuid: walletUuid).groupId
    // A group wallet moves the group's money, so its group must be the space on screen.
    guard walletGroup == nil || walletGroup == groupId else { throw WalletError.notFound }
    try requireRight(.create(.transactions), groupId: walletGroup)

    let mainMinor = mainToWallet ? sentMinor : receivedMinor
    let walletMinor = mainToWallet ? receivedMinor : sentMinor
    let rate = FxMath.impliedRateMicros(
      typedAmount: mainMinor, fxAmount: walletMinor,
      fxDigits: CurrencyUtils.fractionDigits(for: wallet.currency),
      baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
    let transferUuid = UUID().uuidString
    let epoch = Int(date.timeIntervalSince1970)
    // A wallet in the main currency: 1 = 1, no spread, fee % or IOF (only a fixed fee can apply).
    let same = wallet.currency.uppercased() == mainCurrency.uppercased()
    let marketRateMicros = same ? FxMath.microsPerUnit : marketRateMicros
    let costs = same ? costs?.withoutConversionCosts : costs
    let breakdown = same ? nil : breakdown

    // The main-ledger leg lands in the wallet's space: a personal wallet never writes into a group.
    let write = { [self] in try db.inTransaction {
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
        counterCurrency: mainCurrency, counterAmountMinor: mainMinor,
        marketRateMicros: marketRateMicros ?? breakdown?.marketRateMicros, costs: costs,
        feeMainMinor: breakdown?.feeMainMinor, iofMainMinor: breakdown?.iofMainMinor)
      guard insert(entry) else { throw WalletError.writeFailed }
      // A part of a split income is linked in the same DB transaction, so a stop between the two
      // writes can never leave a part that does not know its income.
      if let split {
        guard db.runStatement(
          "UPDATE WalletEntries SET split_of_tx_id = ?, split_source_minor = ?, title = ? WHERE transfer_uuid = ?;",
          [split.incomeId, split.sourceMinor, split.title, transferUuid])
        else { throw WalletError.writeFailed }
      }
    } }
    if walletGroup == nil { try space.performInPersonalSpace(write) } else { try write() }
    changed(mainLedger: true)
    return transferUuid
  }

  /// Money from one wallet straight to another, without passing through the main account: an entry on
  /// each side with the same `transfer_uuid`, each keeping the other side's money. The rate is main
  /// currency per unit, so it exists only when one of the two wallets is in the main currency.
  private func transferBetweenWallets(
    from sender: String, to receiver: String, sentMinor: Int, receivedMinor: Int, date: Date
  ) throws -> String {
    guard sender != receiver else { throw WalletError.invalidSides }
    guard let source = wallet(uuid: sender), let target = wallet(uuid: receiver) else { throw WalletError.notFound }
    let group = owner("Wallets", uuid: sender).groupId
    // Both in one space, and a group's must be the one on screen.
    guard group == owner("Wallets", uuid: receiver).groupId, group == nil || group == groupId
    else { throw WalletError.notFound }
    try requireRight(.create(.transactions), groupId: group)

    var rate: Int?
    if source.currency == target.currency {
      rate = source.currency == mainCurrency ? FxMath.microsPerUnit : nil
    } else if source.currency == mainCurrency || target.currency == mainCurrency {
      let sentMain = source.currency == mainCurrency
      rate = FxMath.impliedRateMicros(
        typedAmount: sentMain ? sentMinor : receivedMinor, fxAmount: sentMain ? receivedMinor : sentMinor,
        fxDigits: CurrencyUtils.fractionDigits(for: sentMain ? target.currency : source.currency),
        baseDigits: CurrencyUtils.fractionDigits(for: mainCurrency))
    }
    let transferUuid = UUID().uuidString
    let epoch = Int(date.timeIntervalSince1970)
    func leg(_ wallet: Wallet, _ kind: WalletEntryKind, _ amount: Int, _ other: Wallet, _ otherAmount: Int) -> WalletEntry {
      WalletEntry(
        uuid: UUID().uuidString, walletUuid: wallet.uuid, kind: kind, amountMinor: amount, date: epoch,
        title: nil, category: nil, transferUuid: transferUuid, rateMicros: rate,
        counterCurrency: other.currency, counterAmountMinor: otherAmount)
    }
    try db.inTransaction {
      guard insert(leg(source, .transferOut, sentMinor, target, receivedMinor)),
            insert(leg(target, .transferIn, receivedMinor, source, sentMinor)) else { throw WalletError.writeFailed }
    }
    changed()
    return transferUuid
  }

  /// Removes both legs. The main leg goes through the repository, which also removes the wallet
  /// leg and reconciles notifications. Not wrapped in `inTransaction`: `deleteBatch` must not run
  /// inside one (see its comment).
  func deleteTransfer(transferUuid: String) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      for row in db.queryRows("SELECT uuid FROM WalletEntries WHERE transfer_uuid = ? AND is_deleted = 0;", [transferUuid]) {
        if let uuid = row["uuid"] as? String { try requireEntryRight(uuid, delete: true) }
      }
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
  }

  /// Edits a transfer: both legs change together. The old pair is removed and the new pair written;
  /// the new one keeps nothing of the old except what the form passes in.
  @discardableResult
  func replaceTransfer(
    transferUuid: String, from: WalletTransferSide, to: WalletTransferSide, sentMinor: Int,
    receivedMinor: Int, date: Date, marketRateMicros: Int?, costs: WalletCosts?,
    breakdown: WalletCostBreakdown?
  ) throws -> String {
    guard sentMinor > 0, receivedMinor > 0 else { throw WalletError.invalidAmount }
    // A part of a split income stays linked to its income (and keeps its "Do <título>" title).
    let old = db.queryRows(
      "SELECT title, split_of_tx_id, split_source_minor FROM WalletEntries WHERE transfer_uuid = ? AND is_deleted = 0 LIMIT 1;",
      [transferUuid]).first
    try deleteTransfer(transferUuid: transferUuid)
    let newUuid = try transfer(
      from: from, to: to, sentMinor: sentMinor, receivedMinor: receivedMinor, date: date,
      marketRateMicros: marketRateMicros, costs: costs, breakdown: breakdown)
    if let old, let income = old["split_of_tx_id"] as? Int {
      _ = db.runStatement(
        "UPDATE WalletEntries SET split_of_tx_id = ?, split_source_minor = ?, title = ? WHERE transfer_uuid = ?;",
        [income, old["split_source_minor"] as? Int, old["title"] as? String, newUuid])
      changed(mainLedger: true)
    }
    return newUuid
  }

  /// The main leg of a transfer (amount in the main currency and its id), for the details screen.
  func mainLeg(transferUuid: String) -> (id: Int, amount: Int, isIncome: Bool)? {
    guard let row = db.queryRows("""
      SELECT id, amount, type FROM Transactions
       WHERE wallet_transfer_uuid = ? AND (is_deleted IS NULL OR is_deleted = 0) LIMIT 1;
      """, [transferUuid]).first, let id = row["id"] as? Int, let amount = row["amount"] as? Int
    else { return nil }
    return (id, amount, (row["type"] as? String) == "income")
  }

  /// The wallet entry of a transfer, by the main leg's transaction id (for the Details screen).
  func transferEntry(forTransactionId id: Int) -> WalletEntry? {
    guard let uuid = db.fetchSingleString(
      "SELECT wallet_transfer_uuid FROM Transactions WHERE id = ?;", orderedBindings: [id]) else { return nil }
    return db.queryRows("SELECT * FROM WalletEntries WHERE transfer_uuid = ? AND is_deleted = 0;", [uuid])
      .first.flatMap(Self.entry(from:))
  }

  // MARK: - Rows

  /// One row as it is. Callers check the entry first (the series extension writes many at once).
  func insert(_ e: WalletEntry) -> Bool {
    db.runStatement("""
      INSERT INTO WalletEntries (uuid, wallet_uuid, kind, amount_minor, date, title, category,
        transfer_uuid, rate_micros, counter_currency, counter_amount_minor, user_id, created_at, updated_at,
        market_rate_micros, cost_spread_micros, cost_fee_bps, cost_iof_bps, cost_fixed_fee_minor,
        cost_fixed_fee_currency, fee_main_minor, iof_main_minor,
        series_uuid, series_kind, series_period, installment_number, total_installments, original_amount_minor,
        business_day_rule, unadjusted_date, credit_card_uuid, statement_uuid, series_end_period, created_by_uid, shared_group_id)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
        (SELECT shared_group_id FROM Wallets WHERE uuid = ?));
      """, [e.uuid, e.walletUuid, e.kind.rawValue, e.amountMinor, e.date, e.title, e.category,
            e.transferUuid, e.rateMicros, e.counterCurrency, e.counterAmountMinor, user, nowEpoch, nowEpoch,
            e.marketRateMicros, e.costs?.spreadMicros, e.costs?.feeBps, e.costs?.iofBps,
            e.costs?.fixedFeeMinor, e.costs?.fixedFeeCurrency, e.feeMainMinor, e.iofMainMinor,
            e.series?.uuid, e.series?.kind.rawValue, e.series?.period, e.series?.installmentNumber,
            e.series?.totalInstallments, e.series?.originalAmountMinor,
            e.businessDayRule?.rawValue, e.unadjustedDate, e.creditCardUuid, e.statementUuid, e.series?.endPeriod, user, e.walletUuid])
  }

  static func wallet(from r: [String: Any]) -> Wallet? {
    guard let uuid = r["uuid"] as? String, let name = r["name"] as? String,
          let currency = r["currency"] as? String else { return nil }
    return Wallet(
      uuid: uuid, name: name, currency: currency,
      openingBalanceMinor: r["opening_balance_minor"] as? Int ?? 0,
      openingDate: r["opening_date"] as? Int ?? 0, sortOrder: r["sort_order"] as? Int ?? 0,
      isArchived: (r["is_archived"] as? Int ?? 0) == 1,
      costs: WalletCosts(
        spreadMicros: r["cost_spread_micros"] as? Int ?? 0, feeBps: r["cost_fee_bps"] as? Int ?? 0,
        iofBps: r["cost_iof_bps"] as? Int, fixedFeeMinor: r["cost_fixed_fee_minor"] as? Int ?? 0,
        fixedFeeCurrency: r["cost_fixed_fee_currency"] as? String ?? currency))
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
      counterAmountMinor: r["counter_amount_minor"] as? Int,
      marketRateMicros: r["market_rate_micros"] as? Int,
      costs: r["cost_fee_bps"] == nil && r["cost_spread_micros"] == nil && r["cost_fixed_fee_minor"] == nil
        ? nil
        : WalletCosts(
          spreadMicros: r["cost_spread_micros"] as? Int ?? 0, feeBps: r["cost_fee_bps"] as? Int ?? 0,
          iofBps: r["cost_iof_bps"] as? Int, fixedFeeMinor: r["cost_fixed_fee_minor"] as? Int ?? 0,
          fixedFeeCurrency: r["cost_fixed_fee_currency"] as? String),
      feeMainMinor: r["fee_main_minor"] as? Int, iofMainMinor: r["iof_main_minor"] as? Int,
      splitOfTransactionId: r["split_of_tx_id"] as? Int, splitSourceMinor: r["split_source_minor"] as? Int,
      series: seriesInfo(from: r),
      businessDayRule: (r["business_day_rule"] as? String).flatMap(BusinessDayRule.init(rawValue:)),
      unadjustedDate: r["unadjusted_date"] as? Int,
      creditCardUuid: r["credit_card_uuid"] as? String, statementUuid: r["statement_uuid"] as? String)
  }

  /// Nil unless the row names its series, its kind and its month (a half-written row reads as a
  /// one-off rather than as a broken series).
  static func seriesInfo(from r: [String: Any]) -> WalletSeriesInfo? {
    guard let uuid = r["series_uuid"] as? String,
          let kind = (r["series_kind"] as? String).flatMap(WalletSeriesKind.init(rawValue:)),
          let period = r["series_period"] as? Int else { return nil }
    return WalletSeriesInfo(
      uuid: uuid, kind: kind, period: period, installmentNumber: r["installment_number"] as? Int,
      totalInstallments: r["total_installments"] as? Int, originalAmountMinor: r["original_amount_minor"] as? Int,
      endPeriod: r["series_end_period"] as? Int)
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
  func availableByMonth(currency: String, leavingOut: Set<String> = []) -> [Int: Int] {
    var inflow: [Int: Int] = [:]
    var outflow: [Int: Int] = [:]
    for e in planEntries(currency, leavingOut: leavingOut) {
      switch e.kind {
      case .income, .transferIn: inflow[e.monthAnchor, default: 0] += e.amountMinor
      case .transferOut: outflow[e.monthAnchor, default: 0] += e.amountMinor
      case .expense, .adjustment: break
      }
    }
    return Self.netAvailable(inflow: inflow, outflow: outflow)
  }
}
