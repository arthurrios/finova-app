//
//  WalletPlans.swift
//  Finova
//
//  Whose budget is whose (2.0, Arthur 2027-01-01): an amount for everything first, then a part for
//  each wallet, both optional. CurrencyBudgets and CurrencyBudgetAllocations name a plan in their
//  `currency` column, so a plan key goes wherever `WalletBudgets.swift` takes a `currency`:
//
//  - a currency code: the plan the wallets of that currency share, as before.
//  - "wallet:<uuid>": one wallet's own plan, in the wallet's currency.
//  - "all": the total for every account, in the main currency.
//
//  The main account's part is its own Budgets and BudgetAllocations. Builds from before this look a
//  plan up by a wallet's currency code, so they never read the two new kinds.
//

import Foundation

extension BudgetKey {
  /// The plan for every account together.
  static let total = "all"
  private static let walletPrefix = "wallet:"

  static func wallet(_ uuid: String) -> String { walletPrefix + uuid }
  static func walletUuid(_ key: String) -> String? {
    key.hasPrefix(walletPrefix) ? String(key.dropFirst(walletPrefix.count)) : nil
  }
}

/// The wallets' own plans, read once: which wallet follows its own plan in which month.
struct OwnWalletPlans {
  /// Month of a limit or a category plan → amount. An amount holds from its month on; a category
  /// row for one month only (`isOnce`) does not.
  fileprivate struct Row { let month: Int; let amount: Int; let isOnce: Bool }
  /// By wallet, then by the limit ("") or the category key. Oldest first.
  fileprivate var rows: [String: [String: [Row]]] = [:]
  fileprivate var follows: [String: WalletService.FollowSettings] = [:]

  var isEmpty: Bool { rows.isEmpty && follows.isEmpty }
  var wallets: Set<String> { Set(rows.keys).union(follows.keys) }

  /// A limit or a category above 0 in that month.
  func has(_ wallet: String, month: Int) -> Bool {
    if let s = follows[wallet],
       s.linkedMonths.contains(month) || (s.isEnabled && month >= s.startMonth && !s.optedOutMonths.contains(month)) {
      return true
    }
    return rows[wallet]?.values.contains { list in
      if let own = list.last(where: { $0.isOnce && $0.month == month }) { return own.amount > 0 }
      return (list.last { !$0.isOnce && $0.month <= month }?.amount ?? 0) > 0
    } ?? false
  }
}

extension WalletService {
  func ownPlans() -> OwnWalletPlans {
    var plans = OwnWalletPlans()
    func read(_ sql: String) {
      for row in db.queryRows(sql, inSpace.args) {
        guard let key = row["currency"] as? String, let wallet = BudgetKey.walletUuid(key),
              let month = row["month_date"] as? Int else { continue }
        plans.rows[wallet, default: [:]][row["category_key"] as? String ?? "", default: []].append(.init(
          month: month, amount: row["amount"] as? Int ?? 0, isOnce: (row["is_recurring"] as? Int ?? 1) == 0))
      }
    }
    read("""
      SELECT currency, month_date, amount FROM CurrencyBudgets
       WHERE currency LIKE 'wallet:%' AND is_deleted = 0 AND \(inSpace.sql) ORDER BY month_date, id;
      """)
    read("""
      SELECT currency, month_date, category_key, allocated_amount AS amount, is_recurring
        FROM CurrencyBudgetAllocations
       WHERE currency LIKE 'wallet:%' AND is_deleted = 0 AND \(inSpace.sql) ORDER BY month_date, id;
      """)
    for wallet in wallets(includeArchived: true) {
      let s = followSettings(currency: BudgetKey.wallet(wallet.uuid))
      if s.isEnabled || !s.linkedMonths.isEmpty { plans.follows[wallet.uuid] = s }
    }
    return plans
  }

  /// The currency a plan's money is in.
  func planCurrency(_ key: String) -> String {
    if BudgetKey.isTotal(key) { return mainCurrency }
    if let uuid = BudgetKey.walletUuid(key) { return wallet(uuid: uuid)?.currency ?? mainCurrency }
    return BudgetKey.currency(key)
  }

  /// The entries a plan counts. A wallet with its own plan that month leaves its currency's one.
  /// `leavingOut`: wallets not counted ("All wallets" shows only some).
  func planEntries(_ key: String, leavingOut: Set<String> = []) -> [WalletEntry] {
    if BudgetKey.isTotal(key) { return [] }
    if let uuid = BudgetKey.walletUuid(key) {
      guard !leavingOut.contains(uuid) else { return [] }
      return entries(walletUuid: uuid).reversed() + cards.spending.filter { $0.walletUuid == uuid }.map(\.entry)
    }
    let all = (entries(ofCurrency: key) + (key == mainCurrency ? cards.spending.map(\.entry) : []))
      .filter { !leavingOut.contains($0.walletUuid) }
    let plans = ownPlans()
    guard !plans.isEmpty else { return all }
    let own = plans.wallets
    return all.filter { !(own.contains($0.walletUuid) && plans.has($0.walletUuid, month: $0.monthAnchor)) }
  }

  /// The wallets that follow a plan in a month.
  func planWallets(_ key: String, month: Int, includeArchived: Bool = false) -> [Wallet] {
    let all = wallets(includeArchived: includeArchived)
    if key == BudgetKey.total { return all }
    if BudgetKey.viewUuid(key) != nil {
      let accounts = view(id: key)?.accounts ?? []
      return all.filter { accounts.contains($0.uuid) }
    }
    if let uuid = BudgetKey.walletUuid(key) { return all.filter { $0.uuid == uuid } }
    let plans = ownPlans()
    return all.filter { $0.currency == key && !plans.has($0.uuid, month: month) }
  }

  /// True when a plan has a limit or a category above 0 in that month.
  func hasPlan(_ key: String, month: Int) -> Bool {
    (budgetAmount(currency: key, month: month) ?? 0) > 0
      || categoryLines(currency: key, month: month).contains { $0.allocated > 0 }
  }

  /// The plan a wallet's own view compares with: its own, or its currency's while that one has amounts.
  /// With neither, its own, which is where its first amount goes.
  func planKey(for wallet: Wallet, month: Int) -> String {
    let own = BudgetKey.wallet(wallet.uuid)
    if ownPlans().has(wallet.uuid, month: month) { return own }
    return hasPlan(wallet.currency, month: month) ? wallet.currency : own
  }

  /// Every plan that counts in a month, as `BudgetKey`s A→Z: the shared one of each currency some
  /// wallet still follows, and the wallets' own. An archived wallet only while it has spending then
  /// (its currency also while that one has a budget).
  func planKeys(month: Int) -> [String] {
    let plans = ownPlans()
    let all = wallets(includeArchived: true)
    var keys = all.filter { wallet in
      plans.has(wallet.uuid, month: month)
        && (!wallet.isArchived || usedTotal(currency: BudgetKey.wallet(wallet.uuid), month: month) != 0)
    }.map { BudgetKey.wallet($0.uuid) }
    for code in Set(all.map(\.currency)) {
      let followers = all.filter { $0.currency == code && !plans.has($0.uuid, month: month) }
      guard !followers.isEmpty else { continue }
      if followers.contains(where: { !$0.isArchived }) || hasPlan(code, month: month)
        || usedTotal(currency: code, month: month) != 0 {
        keys.append(code == mainCurrency ? BudgetKey.mainWallets(code) : code)
      }
    }
    return keys.sorted()
  }

  /// The main account's expenses in a category, by month (yyyymm).
  func mainSpending(_ categoryKey: String) -> [Int: Int] {
    guard let category = TransactionCategory.stored(categoryKey) else { return [:] }
    return BudgetAllocationService(transactionRepo: TransactionRepository(db: db))
      .spendingByMonth(category: category, in: LedgerScope(groupId: groupId, localUid: user))
  }

  /// A plan shared by more than one open wallet: a new amount has to ask which one it is for.
  func isShared(_ key: String, month: Int) -> Bool { planWallets(key, month: month).count > 1 && !BudgetKey.isTotal(key) }

  /// "Nubank", "Wallets in US$", "All wallets". `key` may be a `BudgetKey` of the Budgets tab.
  func planName(_ key: String, month: Int? = nil) -> String {
    if key == BudgetKey.total { return "budgetsTab.all".localized }
    if BudgetKey.viewUuid(key) != nil { return view(id: key)?.name ?? "budgetsTab.all".localized }
    if let uuid = BudgetKey.walletUuid(key) { return name(of: .wallet(uuid)) }
    let code = BudgetKey.currency(key)
    let followers = planWallets(code, month: month ?? nowDate.monthAnchor)
    return followers.count == 1
      ? followers[0].name : "wallet.balances.currencyGroup".localized(ForeignCurrencyService.symbol(for: code))
  }

  /// A deleted wallet takes its own plan along.
  func deletePlan(ofWallet uuid: String, now epoch: Int) -> Bool {
    deletePlan(key: BudgetKey.wallet(uuid), now: epoch)
  }

  func deletePlan(key: String, now epoch: Int) -> Bool {
    ["CurrencyBudgets", "CurrencyBudgetAllocations"].allSatisfy { table in
      db.runStatement(
        "UPDATE \(table) SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE currency = ? AND is_deleted = 0;",
        [epoch, key])
    }
  }

  // MARK: - Which accounts "All wallets" counts

  /// The main account's id in the list of accounts left out.
  static let mainAccountId = "main"

  private var leftOutSetting: String { SyncedSettings.allWalletsOut + (groupId.map { "|\($0)" } ?? "") }

  /// The accounts this person left out of "All wallets": wallet uuids, `mainAccountId` for the main
  /// account. Each person's own choice, one for each space. At least one open account always counts.
  var accountsLeftOut: Set<String> {
    guard let user, let text = SyncedSettings.text(leftOutSetting, uid: user, limit: nil, db: db) else { return [] }
    let accounts = Set(wallets().map(\.uuid) + [Self.mainAccountId])
    let out = Set(text.split(separator: ",").map(String.init)).intersection(accounts)
    return out == accounts ? [] : out
  }

  func setAccountsLeftOut(_ out: Set<String>) {
    guard let user else { return }
    SyncedSettings.recordTextEdit(
      leftOutSetting, value: out.sorted().joined(separator: ","), uid: user, limit: nil, db: db)
    notifyChanged()
  }
}

// MARK: - Copies between Personal and a group

extension WalletService {
  /// Copied plan rows still name the wallets they came from: point them at the copies (`wallets`: old
  /// row → new row). A row whose wallet did not come along is deleted, and so is one whose month the
  /// wallet already has. A view is one person's, so its total never comes along.
  static func relinkPlans(_ table: String, rows: [Int], wallets: [Int: Int], db: DBHelper) -> Bool {
    func uuid(_ row: Int) -> String? {
      db.queryRows("SELECT uuid FROM Wallets WHERE rowid = ?;", [row]).first?["uuid"] as? String
    }
    var copies: [String: String] = [:]
    for (old, new) in wallets { if let old = uuid(old), let new = uuid(new) { copies[old] = new } }
    for row in rows {
      guard let key = db.queryRows("SELECT currency FROM \(table) WHERE rowid = ?;", [row]).first?["currency"] as? String
      else { continue }
      if BudgetKey.viewUuid(key) != nil {
        guard db.runStatement("UPDATE \(table) SET is_deleted = 1 WHERE rowid = ?;", [row]) else { return false }
        continue
      }
      guard let wallet = BudgetKey.walletUuid(key) else { continue }
      let moved = copies[wallet].map { BudgetKey.wallet($0) }
      let isTaken = table == "CurrencyBudgets" && moved != nil && !db.queryRows("""
        SELECT 1 AS taken FROM CurrencyBudgets a, CurrencyBudgets b
         WHERE a.rowid = ? AND b.rowid <> a.rowid AND b.currency = ? AND b.month_date = a.month_date
           AND b.shared_group_id IS a.shared_group_id AND b.is_deleted = 0;
        """, [row, moved]).isEmpty
      let ok = moved == nil || isTaken
        ? db.runStatement("UPDATE \(table) SET is_deleted = 1 WHERE rowid = ?;", [row])
        : db.runStatement("UPDATE \(table) SET currency = ? WHERE rowid = ?;", [moved, row])
      guard ok else { return false }
    }
    return true
  }
}
