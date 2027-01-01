//
//  WalletBudgets.swift
//  Finova
//
//  One budget per wallet currency (docs/usd-wallet-plan.md §5, Arthur 2026-12-02). Wallets of one
//  currency share it, unless a wallet has its own: every `currency` here is a plan key
//  (`WalletPlans.swift`), which is a currency code for the shared ones. The main currency keeps today's Budgets / BudgetAllocations, untouched; these
//  tables only ever hold wallet currencies. Spending is the wallet `expense` entries.
//

import Foundation

extension WalletService {
  // MARK: - Follows-income settings (per currency)

  struct FollowSettings: Equatable {
    var isEnabled = false
    var percent = 100
    var startMonth = 0
    /// Months that keep a fixed budget while the switch is on (typed by hand, or deleted).
    var optedOutMonths: Set<Int> = []
    /// Months linked to their income one by one (at 100%), whatever the switch says.
    var linkedMonths: Set<Int> = []
  }

  private func followKey(_ currency: String, _ field: String) -> String {
    "walletFollowsIncome.\(currency).\(field).\(UIDUserDefaultsManager.shared.currentUserUID ?? "local")"
      + (groupId.map { ".\($0)" } ?? "")
  }

  func followSettings(currency: String) -> FollowSettings {
    var s = FollowSettings()
    s.isEnabled = defaults.bool(forKey: followKey(currency, "enabled"))
    let percent = defaults.integer(forKey: followKey(currency, "percent"))
    s.percent = BudgetFollowsIncomeService.percentRange.contains(percent) ? percent : 100
    s.startMonth = defaults.integer(forKey: followKey(currency, "startMonth"))
    s.optedOutMonths = Set(defaults.array(forKey: followKey(currency, "optedOut")) as? [Int] ?? [])
    s.linkedMonths = Set(defaults.array(forKey: followKey(currency, "linked")) as? [Int] ?? [])
    return s
  }

  func setFollowSettings(_ s: FollowSettings, currency: String) {
    defaults.set(s.isEnabled, forKey: followKey(currency, "enabled"))
    defaults.set(s.percent, forKey: followKey(currency, "percent"))
    defaults.set(s.startMonth, forKey: followKey(currency, "startMonth"))
    defaults.set(s.optedOutMonths.sorted(), forKey: followKey(currency, "optedOut"))
    defaults.set(s.linkedMonths.sorted(), forKey: followKey(currency, "linked"))
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  // MARK: - Budget amount

  /// The month's budget: `percent × money available` when follows-income is on for that month,
  /// otherwise the amount set for that month or, if none, the last amount set before it.
  func budgetAmount(currency: String, month: Int) -> Int? {
    let s = followSettings(currency: currency)
    let isLinked = s.linkedMonths.contains(month)
    if isLinked || (s.isEnabled && month >= s.startMonth && !s.optedOutMonths.contains(month)) {
      let available = availableByMonth(currency: currency)[month] ?? 0
      return BudgetFollowsIncomeService.budget(income: available, percent: isLinked ? 100 : s.percent)
    }
    return db.queryRows("""
      SELECT amount FROM CurrencyBudgets
       WHERE currency = ? AND month_date <= ? AND is_deleted = 0 AND \(inSpace.sql)
       ORDER BY month_date DESC LIMIT 1;
      """, [currency, month] + inSpace.args).first?["amount"] as? Int
  }

  /// The months with a budget set, newest first (the Budgets screen's list).
  func budgetRows(currency: String) -> [(month: Int, amount: Int)] {
    db.queryRows("""
      SELECT month_date, amount FROM CurrencyBudgets
       WHERE currency = ? AND is_deleted = 0 AND \(inSpace.sql)
       ORDER BY month_date DESC;
      """, [currency] + inSpace.args).compactMap { r in
        guard let month = r["month_date"] as? Int, let amount = r["amount"] as? Int else { return nil }
        return (month, amount)
      }
  }

  /// Removes the month's own budget. The month then uses the last amount set before it.
  func deleteBudget(currency: String, month: Int) throws {
    try requireBudgetRight(currency: currency, month: month, delete: true)
    let ok = db.runStatement("""
      UPDATE CurrencyBudgets SET is_deleted = 1, updated_at = ?, sync_status = 'pending'
       WHERE currency = ? AND month_date = ? AND is_deleted = 0 AND \(inSpace.sql);
      """, [nowEpochValue, currency, month] + inSpace.args)
    guard ok else { throw WalletError.writeFailed }
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  /// Sets the budget from `month` on (later months keep it until another amount is set).
  func setBudget(currency: String, month: Int, amount: Int) throws {
    try requireBudgetRight(currency: currency, month: month, delete: false)
    // Every device derives the same uuid for (account, currency, month) — in a group, for (group,
    // currency, month), so two members setting one month write one row. A month deleted before
    // keeps that uuid on its tombstone, so setting it again brings the tombstone back (sync plan
    // step 3b) rather than adding a second row with the same uuid.
    // The tombstone is found by its natural key, not by the uuid: a uuid derived before the month
    // key was zone-stable can belong to another month, and that month must not come back.
    let revived = db.runStatement("""
      UPDATE CurrencyBudgets SET amount = ?, is_deleted = 0, updated_at = ?, sync_status = 'pending'
       WHERE id = (SELECT id FROM CurrencyBudgets
                    WHERE currency = ? AND month_date = ? AND \(inSpace.sql) AND is_deleted = 1
                    ORDER BY id LIMIT 1)
         AND NOT EXISTS (SELECT 1 FROM CurrencyBudgets
                          WHERE currency = ? AND month_date = ? AND \(inSpace.sql) AND is_deleted = 0);
      """, [amount, nowEpochValue, currency, month] + inSpace.args + [currency, month] + inSpace.args) && db.lastChangeCount > 0
    if !revived {
      let derived = DeterministicIdentity.currencyBudget(
        userId: groupId.map { "group:\($0)" } ?? user ?? "", currency: currency, monthDate: month)
      // Held by another month: this month keeps a random uuid, so the save still works.
      let uuid = db.uuidIsHeld(derived, in: "CurrencyBudgets") ? UUID().uuidString : derived
      let ok = db.runStatement("""
        INSERT INTO CurrencyBudgets (uuid, currency, month_date, amount, user_id, created_at, updated_at,
          shared_group_id, created_by_uid)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(\(DBHelper.currencyBudgetOwner)) WHERE is_deleted = 0
        DO UPDATE SET amount = excluded.amount, updated_at = excluded.updated_at, sync_status = 'pending';
        """, [uuid, currency, month, amount, user, nowEpochValue, nowEpochValue, groupId, user])
      guard ok else { throw WalletError.writeFailed }
    }
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  // MARK: - Allocations per category

  struct CategoryLine: Equatable {
    let categoryKey: String
    let allocated: Int
    let used: Int
  }

  /// Allocations that apply to `month`: for each category, the month's own row, else the latest
  /// repeating row up to it (`WalletAllocationPlan`). Plus every category with spending but no
  /// allocation (allocated 0).
  func categoryLines(currency: String, month: Int, leavingOut: Set<String> = []) -> [CategoryLine] {
    // At one month its own row (is_recurring 0) comes before the repeating one, on every device.
    let rows = db.queryRows("""
      SELECT category_key, allocated_amount, month_date, is_recurring FROM CurrencyBudgetAllocations
       WHERE currency = ? AND month_date <= ? AND is_deleted = 0 AND \(inSpace.sql)
       ORDER BY month_date DESC, is_recurring ASC, id DESC;
      """, [currency, month] + inSpace.args)
    var allocated: [String: Int] = [:]
    for r in rows {
      guard let key = r["category_key"] as? String, allocated[key] == nil else { continue }
      let isThisMonth = (r["month_date"] as? Int) == month
      if isThisMonth || (r["is_recurring"] as? Int ?? 1) == 1 {
        allocated[key] = r["allocated_amount"] as? Int ?? 0
      }
    }
    let used = usage(currency: currency, month: month, leavingOut: leavingOut)
    let keys = Set(allocated.filter { $0.value > 0 }.keys).union(used.keys)
    return keys.map { CategoryLine(categoryKey: $0, allocated: allocated[$0] ?? 0, used: used[$0] ?? 0) }
      .sorted { ($0.allocated, $0.used) > ($1.allocated, $1.used) }
  }

  /// One category's stored allocations in a currency, with the month rules.
  func allocationPlan(currency: String, categoryKey: String) -> WalletAllocationPlan {
    WalletAllocationPlan(
      rows: allocationRows(currency: currency, categoryKey: categoryKey).map(\.row),
      next: { BudgetsViewModel.monthAnchor($0, plusMonths: 1) })
  }

  /// A new allocation: for `month` only, or repeating through `end` (nil = always). Months that
  /// already have one keep it, unless `overwrite`.
  func createAllocation(currency: String, month: Int, categoryKey: String, amount: Int, isRecurring: Bool,
                        through end: Int? = nil, overwrite: Bool = false) throws {
    guard amount > 0 else { throw WalletError.invalidAmount }
    try changeAllocations(currency: currency, categoryKey: categoryKey) { plan in
      if isRecurring {
        plan.createRepeating(amount, from: month, through: end, overwrite: overwrite)
      } else {
        plan.createOnce(amount, in: month)
      }
    }
  }

  // MARK: - Allocations with a repeat rule (`AllocationRepeat`)

  func allocationRepeat(_ currency: String) -> AllocationRepeat {
    AllocationRepeat(
      .wallet(currency), db: db, scope: LedgerScope(groupId: groupId, localUid: user), now: nowDate, space: space)
  }

  /// The rule of the row that gives the month its allocation. Nil: one month, or a plain series.
  func allocationRule(currency: String, month: Int, categoryKey: String) -> RepeatRule? {
    allocationRepeat(currency).row(category: categoryKey, month: month)?.rule
  }

  /// The category's expenses in the currency, by month (yyyymm).
  private func spendingByMonth(currency: String, categoryKey: String) -> [Int: Int] {
    if BudgetKey.isTotal(currency) { return totalSpendingByMonth(categoryKey: categoryKey, view: view(id: currency)) }
    return entries(currency: currency)
      .filter { $0.kind == .expense && ($0.category ?? TransactionCategory.miscellaneous.key) == categoryKey }
      .reduce(into: [:]) { $0[DeterministicIdentity.monthKey($1.monthAnchor), default: 0] += $1.amountMinor }
  }

  /// The same for every account together, or those of a view, at today's rates. A currency with no rate
  /// yet is left out.
  private func totalSpendingByMonth(categoryKey: String, view: WalletView?) -> [Int: Int] {
    let out = view.map(accountsLeftOut(of:)) ?? []
    var total = out.contains(Self.mainAccountId) ? [:] : mainSpending(categoryKey)
    for code in Set(wallets(includeArchived: true).map(\.currency)) {
      for entry in entries(ofCurrency: code) where entry.kind == .expense && !out.contains(entry.walletUuid)
        && (entry.category ?? TransactionCategory.miscellaneous.key) == categoryKey {
        guard let amount = crossAmount(entry.amountMinor, from: code, to: mainCurrency) else { continue }
        total[DeterministicIdentity.monthKey(entry.monthAnchor), default: 0] += amount
      }
    }
    return total
  }

  /// What a new repeat, or a new repeat for the month's allocation (`changing`), does to the category.
  func repeatEffect(currency: String, month: Int, categoryKey: String, pattern: RepeatPattern, start: DayNumber,
                    changing: Bool) -> AllocationRepeat.Effect {
    let repeats = allocationRepeat(currency)
    let spending = spendingByMonth(currency: currency, categoryKey: categoryKey)
    if changing, let row = repeats.row(category: categoryKey, month: month) {
      return repeats.effect(changing: row.id, to: pattern, start: start, spending: spending)
    }
    return repeats.effect(
      category: categoryKey, pattern: pattern, start: start, month: month,
      ownMonths: changing ? seriesMonths(currency: currency, month: month, categoryKey: categoryKey) : [],
      spending: spending)
  }

  private func seriesMonths(currency: String, month: Int, categoryKey: String) -> [Int] {
    allocationPlan(currency: currency, categoryKey: categoryKey)
      .seriesMonths(from: month, limit: SeriesMonths.horizonMonths + 1)
  }

  /// A new repeating allocation. `amount` is per time. See `BudgetAllocationService.createRepeating`.
  func createRepeating(currency: String, month: Int, categoryKey: String, amount: Int, pattern: RepeatPattern,
                       start: DayNumber, overwrite: Bool) throws {
    guard amount > 0 else { throw WalletError.invalidAmount }
    if pattern.isPlainMonthlyAllocation {
      return try createAllocation(
        currency: currency, month: AllocationRepeat.anchor(start / 100), categoryKey: categoryKey, amount: amount,
        isRecurring: true, overwrite: overwrite)
    }
    try allocationRepeat(currency).create(
      category: categoryKey, each: amount, pattern: pattern, start: start, month: month, overwrite: overwrite,
      spending: spendingByMonth(currency: currency, categoryKey: categoryKey))
  }

  /// Changes how the month's allocation repeats, from that month (or this one, if later) on.
  func changeRepeat(currency: String, month: Int, categoryKey: String, pattern: RepeatPattern, start: DayNumber,
                    newAmount: Int?) throws {
    let repeats = allocationRepeat(currency)
    let spending = spendingByMonth(currency: currency, categoryKey: categoryKey)
    if let row = repeats.row(category: categoryKey, month: month) {
      return try repeats.change(id: row.id, to: pattern, start: start, newEach: newAmount, spending: spending)
    }
    // A plain series is one row for all its months: it ends here and the repeat takes over.
    let plan = allocationPlan(currency: currency, categoryKey: categoryKey)
    try repeats.create(
      category: categoryKey, each: newAmount ?? plan.amount(in: month), pattern: pattern, start: start,
      month: max(month, nowDate.monthAnchor), overwrite: true, spending: spending)
  }

  func editAllocation(currency: String, month: Int, categoryKey: String, amount: Int,
                      option: AllocationEditOption) throws {
    guard amount > 0 else { throw WalletError.invalidAmount }
    let repeats = allocationRepeat(currency)
    if let row = repeats.row(category: categoryKey, month: month) {
      return try repeats.edit(id: row.id, each: amount, option: option)
    }
    try requireAllocationRight(currency: currency, month: month, categoryKey: categoryKey, delete: false)
    try changeAllocations(currency: currency, categoryKey: categoryKey) {
      $0.edit(amount, at: month, option: option)
    }
  }

  func deleteAllocation(currency: String, month: Int, categoryKey: String, option: AllocationDeleteOption) throws {
    let repeats = allocationRepeat(currency)
    if let row = repeats.row(category: categoryKey, month: month) {
      return try repeats.delete(id: row.id, option: option)
    }
    try requireAllocationRight(currency: currency, month: month, categoryKey: categoryKey, delete: true)
    try changeAllocations(currency: currency, categoryKey: categoryKey) {
      $0.delete(at: month, option: option)
    }
  }

  private func allocationRows(
    currency: String, categoryKey: String
  ) -> [(row: WalletAllocationPlan.Row, createdBy: String?)] {
    db.queryRows("""
      SELECT id, month_date, is_recurring, allocated_amount, created_by_uid FROM CurrencyBudgetAllocations
       WHERE currency = ? AND category_key = ? AND is_deleted = 0 AND \(inSpace.sql)
       ORDER BY id;
      """, [currency, categoryKey] + inSpace.args).compactMap { r in
        guard let id = r["id"] as? Int, let month = r["month_date"] as? Int else { return nil }
        return (WalletAllocationPlan.Row(
          id: id, month: month, isRecurring: (r["is_recurring"] as? Int ?? 1) == 1,
          amount: r["allocated_amount"] as? Int ?? 0), r["created_by_uid"] as? String)
      }
  }

  /// Changing one month of someone's series writes a new row, so the right is checked on the row the
  /// month's allocation comes from, as on the main account.
  private func requireAllocationRight(currency: String, month: Int, categoryKey: String, delete: Bool) throws {
    guard groupId != nil else { return }
    let rows = allocationRows(currency: currency, categoryKey: categoryKey)
    let source = rows.last { $0.row.month == month && !$0.row.isRecurring }
      ?? rows.filter { $0.row.isRecurring && $0.row.month <= month }
        .max { ($0.row.month, $0.row.id ?? 0) < ($1.row.month, $1.row.id ?? 0) }
    guard let source else { return }
    try requireRight(delete ? .delete(.budgets, createdBy: source.createdBy)
                            : .edit(.budgets, createdBy: source.createdBy), groupId: groupId)
  }

  /// Applies a change of one category's rows and writes only what differs, all or nothing.
  private func changeAllocations(
    currency: String, categoryKey: String, _ change: (inout WalletAllocationPlan) -> Void
  ) throws {
    let before = allocationRows(currency: currency, categoryKey: categoryKey)
    var plan = allocationPlan(currency: currency, categoryKey: categoryKey)
    change(&plan)
    let after = Dictionary(uniqueKeysWithValues: plan.rows.compactMap { row in row.id.map { ($0, row) } })
    let added = plan.rows.filter { $0.id == nil }
    let removed = before.filter { after[$0.row.id ?? -1] == nil }
    let edited = before.filter { old in after[old.row.id ?? -1].map { $0 != old.row } ?? false }
    // Every right first: a refused row must not leave half of the change behind.
    if !added.isEmpty { try requireRight(.create(.budgets), groupId: groupId) }
    for old in edited { try requireRight(.edit(.budgets, createdBy: old.createdBy), groupId: groupId) }
    for old in removed { try requireRight(.delete(.budgets, createdBy: old.createdBy), groupId: groupId) }

    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      try db.inTransaction {
        for old in removed {
          guard db.runStatement("""
            UPDATE CurrencyBudgetAllocations SET is_deleted = 1, updated_at = ?, sync_status = 'pending' WHERE id = ?;
            """, [nowEpochValue, old.row.id]) else { throw WalletError.writeFailed }
        }
        for old in edited {
          guard let id = old.row.id, let row = after[id], db.runStatement("""
            UPDATE CurrencyBudgetAllocations SET allocated_amount = ?, updated_at = ?, sync_status = 'pending'
             WHERE id = ?;
            """, [row.amount, nowEpochValue, id]) else { throw WalletError.writeFailed }
        }
        for row in added {
          guard db.runStatement("""
            INSERT INTO CurrencyBudgetAllocations
              (uuid, currency, month_date, category_key, allocated_amount, is_recurring, user_id, created_at,
               updated_at, shared_group_id, created_by_uid)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, [UUID().uuidString, currency, row.month, categoryKey, row.amount, row.isRecurring ? 1 : 0, user,
                  nowEpochValue, nowEpochValue, groupId, user]) else { throw WalletError.writeFailed }
        }
      }
    }
    NotificationCenter.default.post(name: .walletDataChanged, object: nil)
  }

  /// Wallet expenses of a currency in a month, by category key ("other" when none).
  func usage(currency: String, month: Int, leavingOut: Set<String> = []) -> [String: Int] {
    planEntries(currency, leavingOut: leavingOut).filter { $0.kind == .expense && $0.monthAnchor == month }
      .reduce(into: [:]) { $0[$1.category ?? TransactionCategory.miscellaneous.key, default: 0] += $1.amountMinor }
  }

  func usedTotal(currency: String, month: Int, leavingOut: Set<String> = []) -> Int {
    usage(currency: currency, month: month, leavingOut: leavingOut).values.reduce(0, +)
  }

  /// Changing a month's budget that exists is an edit (or delete) of its maker's row; else a new one.
  private func requireBudgetRight(currency: String, month: Int, delete: Bool) throws {
    guard groupId != nil else { return }
    let row = db.queryRows("""
      SELECT created_by_uid FROM CurrencyBudgets
       WHERE currency = ? AND month_date = ? AND is_deleted = 0 AND \(inSpace.sql);
      """, [currency, month] + inSpace.args).first
    guard let row else {
      if !delete { try requireRight(.create(.budgets), groupId: groupId) }
      return
    }
    let createdBy = row["created_by_uid"] as? String
    try requireRight(delete ? .delete(.budgets, createdBy: createdBy) : .edit(.budgets, createdBy: createdBy),
                     groupId: groupId)
  }
}
