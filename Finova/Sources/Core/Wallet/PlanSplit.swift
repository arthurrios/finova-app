//
//  PlanSplit.swift
//  Finova
//
//  An amount for all accounts and the part of each one (2.0, Arthur 2027-01-01): the month's limit, or
//  one category. This is the form behind "one line, a slider for each wallet": what one account takes
//  lowers the most the others can take, so the parts never pass the total. Rules for every app:
//  all-wallets/rules.md, sections 3 and 11.
//

import Foundation

/// How a new total is split before anyone moves a slider.
enum SplitPreset: Equatable {
  /// The total stays whole. Where everyone starts.
  case none
  /// Everything goes to one account (a wallet's uuid, or `WalletService.mainAccountId`).
  case one(String)
  case equal
  /// Whole percents by account. What is missing up to 100 stays out of the wallets.
  case percent([String: Int])

  /// The synced setting's text: "one:<id>", "equal", "percent:main=60,<uuid>=40".
  init(text: String?) {
    let text = text ?? ""
    if text == "equal" { self = .equal; return }
    if text.hasPrefix("one:"), text.count > 4 { self = .one(String(text.dropFirst(4))); return }
    if text.hasPrefix("percent:") {
      var shares: [String: Int] = [:]
      for item in text.dropFirst(8).split(separator: ",") {
        let pair = item.split(separator: "=")
        if pair.count == 2, let share = Int(pair[1]), share > 0, share <= 100 { shares[String(pair[0])] = share }
      }
      if !shares.isEmpty, shares.values.reduce(0, +) <= 100 { self = .percent(shares); return }
    }
    self = .none
  }

  var text: String {
    switch self {
    case .none: return ""
    case .one(let id): return "one:\(id)"
    case .equal: return "equal"
    case .percent(let shares):
      return "percent:" + shares.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        .joined(separator: ",")
    }
  }
}

struct PlanSplit {
  enum Subject: Equatable {
    case limit
    case category(TransactionCategory)
  }

  struct Part: Equatable {
    /// The plan it is saved in: the main currency's code for the main account, otherwise a plan key.
    let key: String
    let name: String
    let currency: String
    /// Main currency per 1 unit × 1,000,000. Nil: not known yet, so there is a field but no slider.
    let rate: Int?
    /// The accounts that follow this plan. More than one: a budget they share.
    let accounts: [String]
    /// The month's spending, and what is saved now, in the part's own currency.
    let spent: Int
    let stored: Int
    var amount: Int
  }

  let mainCurrency: String
  /// What is saved as the total now. 0: nobody set one.
  let storedTotal: Int
  /// The plan the total is saved in. Nil (a view of a group's wallets): it only helps to split here.
  let totalKey: String?
  /// The total the person typed. Nil: the total is what the parts add up to.
  private(set) var typedTotal: Int?
  private(set) var parts: [Part]

  init(mainCurrency: String, storedTotal: Int, parts: [Part], totalKey: String? = BudgetKey.total) {
    self.totalKey = totalKey
    self.mainCurrency = mainCurrency
    self.storedTotal = storedTotal
    self.parts = parts
    typedTotal = storedTotal > 0 ? max(storedTotal, sum) : nil
  }

  // MARK: Figures, in the main currency

  func value(_ index: Int) -> Int { value(of: parts[index].amount, in: parts[index]) }

  func value(of amount: Int, in part: Part) -> Int {
    if part.currency == mainCurrency { return amount }
    guard let rate = part.rate else { return 0 }
    return FxConversion.convert(fxAmount: amount, currency: part.currency, rateMicros: rate, appCurrency: mainCurrency)
  }

  var sum: Int { parts.indices.reduce(0) { $0 + value($1) } }
  var total: Int { max(typedTotal ?? 0, sum) }
  var notInAWallet: Int { total - sum }
  /// The sliders need a line to share.
  var hasSliders: Bool { (typedTotal ?? 0) > 0 }
  func maximum(_ index: Int) -> Int { max(0, total - sum + value(index)) }

  /// One slider step: about 1/200 of the total, a round amount, never under 1 unit.
  var step: Int {
    let unit = Int(pow(10, Double(CurrencyUtils.fractionDigits(for: mainCurrency))))
    let wanted = max(1, Double(total) / 200)
    let power = Int(pow(10, floor(log10(wanted))))
    return max(unit, [1, 2, 5, 10].map { $0 * power }.first { Double($0) >= wanted } ?? unit)
  }

  // MARK: Changes

  /// A total can't be under what the parts already have. 0 takes the total away.
  mutating func setTotal(_ amount: Int) { typedTotal = amount > 0 ? max(amount, sum) : nil }

  /// Another total for an amount that follows a preset: it is split that way again.
  mutating func setTotal(_ amount: Int, following preset: SplitPreset) {
    for i in parts.indices { parts[i].amount = 0 }
    setTotal(amount)
    if typedTotal != nil { apply(preset) }
  }

  /// The slider: `value` in the main currency, in round steps, and exactly on the maximum at its end.
  mutating func slide(_ index: Int, to value: Int) {
    let most = maximum(index)
    var target = Int((Double(value) / Double(step)).rounded()) * step
    if target > most || most - target < step / 2 { target = most }
    give(index, max(0, target), within: most)
  }

  /// An exact amount, in the part's own currency. With a total it stops at the maximum and answers
  /// the total that the whole amount would need.
  @discardableResult
  mutating func type(_ index: Int, amount: Int) -> Int? {
    let wanted = value(of: amount, in: parts[index])
    guard hasSliders, wanted > maximum(index) else { parts[index].amount = max(0, amount); return nil }
    let needed = sum - value(index) + wanted
    give(index, maximum(index), within: maximum(index))
    return needed
  }

  /// `value` of the main currency in the part's own money, never above `most`.
  private mutating func give(_ index: Int, _ value: Int, within most: Int) {
    parts[index].amount = own(value, in: parts[index], within: most)
  }

  private func own(_ value: Int, in part: Part, within most: Int) -> Int {
    guard part.currency != mainCurrency else { return min(value, most) }
    guard let rate = part.rate, rate > 0 else { return part.amount }
    let digits = CurrencyUtils.fractionDigits(for: part.currency) - CurrencyUtils.fractionDigits(for: mainCurrency)
    var amount = Int((Double(value) * Double(FxMath.microsPerUnit) / Double(rate) * pow(10, Double(digits))).rounded())
    while amount > 0, self.value(of: amount, in: part) > most { amount -= 1 }
    return max(0, amount)
  }

  // MARK: Presets

  /// What a preset gives each part of `total`, in each part's own money. Together they make the whole
  /// total: cents left over by rounding go one by one to the first accounts.
  func amounts(for preset: SplitPreset, total: Int) -> [Int] {
    var weights = [Int](repeating: 0, count: parts.count)
    var whole = 0
    switch preset {
    case .none: break
    case .one(let id):
      for (i, part) in parts.enumerated() where part.accounts.contains(id) { weights[i] = 1 }
      whole = 1
    case .equal:
      for (i, part) in parts.enumerated() { weights[i] = part.accounts.count }
      whole = weights.reduce(0, +)
    case .percent(let shares):
      for (i, part) in parts.enumerated() { weights[i] = part.accounts.reduce(0) { $0 + (shares[$1] ?? 0) } }
      whole = 100
    }
    guard whole > 0, total > 0, weights.contains(where: { $0 > 0 }) else { return weights.map { _ in 0 } }
    var values = weights.map { total * $0 / whole }
    var left = weights.reduce(0, +) == whole ? total - values.reduce(0, +) : 0
    for i in values.indices where weights[i] > 0 && left > 0 { values[i] += 1; left -= 1 }

    // Another currency can't hold every amount: it rounds down, and the first account in the main
    // currency takes the rest. An account with no rate gets nothing; its share stays out of the wallets.
    var result = values
    var rest = 0
    for (i, part) in parts.enumerated() where part.currency != mainCurrency {
      guard part.rate != nil else { result[i] = 0; continue }
      result[i] = own(values[i], in: part, within: values[i])
      rest += values[i] - value(of: result[i], in: part)
    }
    if let first = parts.indices.first(where: { parts[$0].currency == mainCurrency && weights[$0] > 0 }) {
      result[first] += rest
    }
    return result
  }

  mutating func apply(_ preset: SplitPreset) {
    for (i, amount) in amounts(for: preset, total: typedTotal ?? sum).enumerated() { parts[i].amount = amount }
  }

  /// True while the parts are what the preset gives: nobody moved them by hand. Accounts that came
  /// later and have no part yet don't count.
  func follows(_ preset: SplitPreset) -> Bool {
    let now = parts.map(\.amount)
    if now == amounts(for: preset, total: total) { return true }
    // One account with everything is a choice somebody made, not equal parts.
    guard preset == .equal, now.filter({ $0 > 0 }).count > 1 else { return false }
    let holders = PlanSplit(mainCurrency: mainCurrency, storedTotal: 0, parts: parts.filter { $0.amount > 0 })
    return holders.parts.map(\.amount) == holders.amounts(for: .equal, total: total)
  }

  /// The parts as whole percents, for "use these percentages for every amount".
  var percents: [String: Int] {
    guard total > 0 else { return [:] }
    var shares: [String: Int] = [:]
    for (i, part) in parts.enumerated() where part.accounts.count == 1 || part.amount > 0 {
      guard let account = part.accounts.first else { continue }
      shares[account] = Int((Double(value(i)) / Double(total) * 100).rounded())
    }
    while shares.values.reduce(0, +) > 100, let most = shares.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) {
      shares[most.key] = most.value - 1
    }
    // All of it is in wallets: a percent lost by rounding goes to the first account.
    let left = 100 - shares.values.reduce(0, +)
    if notInAWallet == 0, left > 0, let first = parts.first(where: { $0.amount > 0 })?.accounts.first {
      shares[first, default: 0] += left
    }
    return shares.filter { $0.value > 0 }
  }

  // MARK: Saving

  /// What is different from what is saved: plan key → its new amount, the total first.
  var changes: [(key: String, amount: Int)] {
    var list: [(key: String, amount: Int)] = []
    let newTotal = typedTotal == nil ? 0 : total
    if let totalKey, newTotal != storedTotal { list.append((totalKey, newTotal)) }
    return list + parts.filter { $0.amount != $0.stored }.map { ($0.key, $0.amount) }
  }

  /// What saving the form writes. A new repeat is for the total and every part, also those whose
  /// amount stays.
  func writes(_ reach: PlanReach, repeatChanged: Bool) -> [(key: String, amount: Int)] {
    guard repeatChanged, reach != .onlyThisMonth else { return changes }
    let changed = changes
    return changed + planned.filter { plan in !changed.contains { $0.key == plan.key } }
  }

  /// Every plan that has an amount now: a new repeat is for all of them.
  var planned: [(key: String, amount: Int)] {
    (typedTotal == nil ? [] : totalKey.map { [($0, total)] } ?? []) + parts.filter { $0.amount > 0 }.map { ($0.key, $0.amount) }
  }
}

// MARK: - Reading it

extension WalletService {
  /// The form for a month's limit or category: the main account, then each open wallet. Wallets that
  /// share their currency's budget are one part until one of them gets its own.
  /// `view`: only the accounts of a person's own view, and that view's total.
  func planSplit(
    _ subject: PlanSplit.Subject, month: Int, main own: AllWallets.MainMonth, view: WalletView? = nil,
    rate: (String) -> Int? = { ForeignCurrencyService.shared.cachedLatest(for: $0)?.rateMicros }
  ) -> PlanSplit {
    func line(_ key: String) -> CategoryLine? {
      guard case .category(let category) = subject else { return nil }
      return categoryLines(currency: key, month: month).first { $0.categoryKey == category.key }
    }
    func stored(_ key: String) -> Int {
      subject == .limit ? max(0, budgetAmount(currency: key, month: month) ?? 0) : line(key)?.allocated ?? 0
    }
    var mainSpent = own.used, mainStored = own.limit ?? 0
    if case .category(let category) = subject {
      let allocation = own.allocations.first { $0.category == category }
      mainStored = allocation?.allocatedAmount ?? 0
      mainSpent = allocation?.usedAmount ?? own.spending.first { $0.category == category }?.spentAmount ?? 0
    }
    var parts = [PlanSplit.Part(
      key: mainCurrency, name: mainAccountName, currency: mainCurrency, rate: nil, accounts: [Self.mainAccountId],
      spent: mainSpent, stored: mainStored, amount: mainStored)]
    var seen = Set<String>()
    for wallet in wallets() {
      let key = planKey(for: wallet, month: month)
      guard seen.insert(key).inserted else { continue }
      let amount = stored(key)
      // The main account's key is the main currency: the wallets' shared plan in it has its own name.
      parts.append(PlanSplit.Part(
        key: key == mainCurrency ? BudgetKey.mainWallets(key) : key, name: planName(key, month: month),
        currency: wallet.currency, rate: wallet.currency == mainCurrency ? nil : rate(wallet.currency),
        accounts: planWallets(key, month: month).map(\.uuid),
        spent: subject == .limit ? usedTotal(currency: key, month: month) : line(key)?.used ?? 0,
        stored: amount, amount: amount))
    }
    guard let view else {
      return PlanSplit(mainCurrency: mainCurrency, storedTotal: stored(BudgetKey.total), parts: parts)
    }
    let totalKey = groupId == nil ? view.id : nil
    return PlanSplit(
      mainCurrency: mainCurrency, storedTotal: totalKey.map(stored) ?? 0,
      parts: parts.filter { !view.accounts.isDisjoint(with: $0.accounts) }, totalKey: totalKey)
  }

  // MARK: The preset

  private var presetSetting: String { SyncedSettings.walletSplit + (groupId.map { "|\($0)" } ?? "") }

  /// How this person splits a new total. A default account that is gone splits nothing.
  var splitPreset: SplitPreset {
    guard let user else { return .none }
    let preset = SplitPreset(text: SyncedSettings.text(presetSetting, uid: user, limit: nil, db: db))
    if case .one(let id) = preset, id != Self.mainAccountId, !wallets().contains(where: { $0.uuid == id }) { return .none }
    return preset
  }

  func setSplitPreset(_ preset: SplitPreset) {
    guard let user else { return }
    SyncedSettings.recordTextEdit(presetSetting, value: preset.text, uid: user, limit: nil, db: db)
  }
}

// MARK: - Saving it

/// What a saved amount is for. The form's "Repeat": only this month, or this month and the ones its
/// repeat reaches.
enum PlanReach: Equatable {
  case onlyThisMonth
  case repeating(RepeatPattern)
}

/// One plan's rows: the main account's, or a wallet plan's (`BudgetKey`).
protocol PlanRows {
  /// What the month has: how many times the amount counts, and its repeat. Nil: nothing planned.
  func current(_ category: TransactionCategory, month: Int) -> (times: Int, pattern: RepeatPattern?)?
  func create(_ category: TransactionCategory, month: Int, amount: Int) throws
  func create(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws
  func edit(_ category: TransactionCategory, month: Int, each: Int, onwards: Bool) throws
  func change(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws
  func delete(_ category: TransactionCategory, month: Int, onwards: Bool) throws
  func setLimit(_ amount: Int, month: Int, onwards: Bool) throws
}

extension PlanRows {
  /// Saves one amount of the form. `amount` is for the whole month, also when it repeats by weeks.
  func save(_ amount: Int, for subject: PlanSplit.Subject, month: Int, reach: PlanReach) throws {
    guard case .category(let category) = subject else {
      return try setLimit(amount, month: month, onwards: reach != .onlyThisMonth)
    }
    let now = current(category, month: month)
    func each(_ times: Int) -> Int { max(1, Int((Double(amount) / Double(max(1, times))).rounded())) }
    guard case .repeating(let pattern) = reach else {
      if amount == 0 { return now == nil ? () : try delete(category, month: month, onwards: false) }
      guard let now else { return try create(category, month: month, amount: amount) }
      return try edit(category, month: month, each: each(now.times), onwards: false)
    }
    if amount == 0 {
      return now == nil ? () : try delete(category, month: month, onwards: now?.pattern != nil)
    }
    let start = AllocationRepeat.firstDay(ofMonth: month)
    let times = AllocationRepeat.times(
      RepeatRule(group: "new", pattern: pattern, from: start), in: DeterministicIdentity.monthKey(month))
    guard let now, let old = now.pattern else {
      // One month's amount becomes the first of the repeat.
      if now != nil { try delete(category, month: month, onwards: false) }
      return try create(category, month: month, each: each(times), pattern: pattern, start: start)
    }
    if old.isSameRepeat(as: pattern) { return try edit(category, month: month, each: each(now.times), onwards: true) }
    try change(category, month: month, each: each(times), pattern: pattern, start: start)
  }
}

extension RepeatPattern {
  static let everyMonth = RepeatPattern(days: [.day(1)])
  func isSameRepeat(as other: RepeatPattern) -> Bool {
    unit == other.unit && every == other.every && until == other.until
  }
}

/// A wallet's own plan, a currency's shared one, or the total.
struct WalletPlanRows: PlanRows {
  let service: WalletService
  let key: String

  func current(_ category: TransactionCategory, month: Int) -> (times: Int, pattern: RepeatPattern?)? {
    if let rule = service.allocationRule(currency: key, month: month, categoryKey: category.key) {
      return (max(1, AllocationRepeat.times(rule, in: DeterministicIdentity.monthKey(month))), rule.pattern.forAllocation)
    }
    let plan = service.allocationPlan(currency: key, categoryKey: category.key)
    guard plan.amount(in: month) > 0 else { return nil }
    return (1, plan.series(at: month) == nil ? nil : .everyMonth)
  }

  func create(_ category: TransactionCategory, month: Int, amount: Int) throws {
    try service.createAllocation(
      currency: key, month: month, categoryKey: category.key, amount: amount, isRecurring: false)
  }

  func create(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws {
    try service.createRepeating(
      currency: key, month: month, categoryKey: category.key, amount: each, pattern: pattern, start: start,
      overwrite: true)
  }

  func edit(_ category: TransactionCategory, month: Int, each: Int, onwards: Bool) throws {
    try service.editAllocation(
      currency: key, month: month, categoryKey: category.key, amount: each, option: onwards ? .futureOnly : .currentOnly)
  }

  func change(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws {
    try service.changeRepeat(
      currency: key, month: month, categoryKey: category.key, pattern: pattern, start: start, newAmount: each)
  }

  func delete(_ category: TransactionCategory, month: Int, onwards: Bool) throws {
    try service.deleteAllocation(
      currency: key, month: month, categoryKey: category.key, option: onwards ? .futureOnly : .currentOnly)
  }

  /// A limit holds until the next one, so "only this month" puts the old one back in the next month.
  func setLimit(_ amount: Int, month: Int, onwards: Bool) throws {
    let next = BudgetsViewModel.monthAnchor(month, plusMonths: 1)
    let later = service.budgetRows(currency: key).map(\.month).filter { $0 > month }
    let before = service.budgetAmount(currency: key, month: next) ?? 0
    var follow = service.followSettings(currency: key)
    follow.linkedMonths.remove(month)
    if follow.isEnabled {
      if onwards { follow.isEnabled = false } else { follow.optedOutMonths.insert(month) }
    }
    try service.setBudget(currency: key, month: month, amount: amount)
    service.setFollowSettings(follow, currency: key)
    if onwards {
      for other in later { try service.deleteBudget(currency: key, month: other) }
    } else if !later.contains(next), before != amount, !follow.isEnabled {
      try service.setBudget(currency: key, month: next, amount: before)
    }
  }
}

/// The main account's own budget and allocations.
struct MainPlanRows: PlanRows {
  var allocations = BudgetAllocationService()
  /// The main account's limits are one for each month: "and later" writes them as far ahead as
  /// repeating allocations go.
  private static func months(from month: Int) -> [Int] {
    let last = Date().monthAnchor(offsetByMonths: SeriesMonths.horizonMonths)
    return Array(sequence(first: month) { BudgetsViewModel.monthAnchor($0, plusMonths: 1) }.prefix { $0 <= last })
  }

  private func stored(_ category: TransactionCategory, _ month: Int) -> BudgetAllocation? {
    allocations.getAllocationsWithUsage(forMonth: month, in: .active).first { $0.category == category }
  }

  func current(_ category: TransactionCategory, month: Int) -> (times: Int, pattern: RepeatPattern?)? {
    guard let row = stored(category, month) else { return nil }
    if let rule = row.repeatRule { return (row.times, rule.pattern.forAllocation) }
    return (1, row.dbId.map(allocations.isPartOfRecurringSeries) ?? row.repeats ? .everyMonth : nil)
  }

  func create(_ category: TransactionCategory, month: Int, amount: Int) throws {
    try allocations.createAllocation(category: category, amount: amount, monthAnchor: month, isRecurring: false)
  }

  func create(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws {
    try allocations.createRepeating(category: category, amount: each, pattern: pattern, start: start, overwrite: true)
  }

  func edit(_ category: TransactionCategory, month: Int, each: Int, onwards: Bool) throws {
    guard let id = stored(category, month)?.dbId else { return }
    try allocations.updateAllocationWithOption(id: id, newAmount: each, option: onwards ? .futureOnly : .currentOnly)
  }

  func change(_ category: TransactionCategory, month: Int, each: Int, pattern: RepeatPattern, start: DayNumber) throws {
    guard let id = stored(category, month)?.dbId else { return }
    try allocations.changeRepeat(id: id, category: category, pattern: pattern, start: start, newAmount: each)
  }

  func delete(_ category: TransactionCategory, month: Int, onwards: Bool) throws {
    guard let id = stored(category, month)?.dbId else { return }
    try allocations.deleteAllocation(id: id, deleteAllFuture: onwards)
  }

  func setLimit(_ amount: Int, month: Int, onwards: Bool) throws {
    let budgets = BudgetRepository()
    let held = budgets.fetchBudgets().map(\.monthDate)
    let months = onwards
      ? Set([month] + Self.months(from: month) + held.filter { $0 > month })
      : [month]
    let follow = BudgetFollowsIncomeService.shared
    months.forEach { follow.optOut(month: $0) }
    if amount > 0 {
      _ = try budgets.upsertBudgets(monthDates: months.sorted(), amount: amount, replaceExisting: true)
    } else {
      for other in months.sorted() where held.contains(other) { try budgets.delete(monthDate: other) }
    }
  }
}

extension WalletService {
  func planRows(_ key: String) -> PlanRows {
    key == mainCurrency ? MainPlanRows() : WalletPlanRows(service: self, key: BudgetKey.currency(key))
  }

  /// The repeat the form opens with: the total's, or the first part's that has an amount.
  func planReach(
    _ subject: PlanSplit.Subject, month: Int, split: PlanSplit, rows: ((String) -> PlanRows)? = nil
  ) -> PlanReach {
    guard case .category(let category) = subject else { return .repeating(.everyMonth) }
    for plan in split.planned {
      guard let now = (rows ?? planRows)(plan.key).current(category, month: month) else { continue }
      return now.pattern.map(PlanReach.repeating) ?? .onlyThisMonth
    }
    return .repeating(.everyMonth)
  }

  /// Saves the form.
  func save(
    _ split: PlanSplit, _ subject: PlanSplit.Subject, month: Int, reach: PlanReach, repeatChanged: Bool,
    rows: ((String) -> PlanRows)? = nil
  ) throws {
    for write in split.writes(reach, repeatChanged: repeatChanged) {
      try (rows ?? planRows)(write.key).save(write.amount, for: subject, month: month, reach: reach)
    }
  }

  /// The totals nobody split by hand, as `old` left them, for a new preset. One with another amount in
  /// a later month is not among them: a change from here on would write over that month.
  func totalsFollowing(
    _ old: SplitPreset, month: Int, main own: AllWallets.MainMonth,
    rate: (String) -> Int? = { ForeignCurrencyService.shared.cachedLatest(for: $0)?.rateMicros }
  ) -> [PlanSplit.Subject] {
    let limit: [PlanSplit.Subject] = (budgetAmount(currency: BudgetKey.total, month: month) ?? 0) > 0 ? [.limit] : []
    let categories = categoryLines(currency: BudgetKey.total, month: month).filter { $0.allocated > 0 }
      .compactMap { TransactionCategory.stored($0.categoryKey) }.map(PlanSplit.Subject.category)
    return (limit + categories).filter {
      let split = planSplit($0, month: month, main: own, rate: rate)
      return split.follows(old) && !changesLater(split, $0, after: month)
    }
  }

  private func changesLater(_ split: PlanSplit, _ subject: PlanSplit.Subject, after month: Int) -> Bool {
    func later(_ key: String) -> [Int] {
      switch subject {
      case .limit:
        let rows = key == mainCurrency
          ? BudgetRepository(db: db).fetchBudgets().map { (month: $0.monthDate, amount: $0.amount) }
          : budgetRows(currency: BudgetKey.currency(key))
        return rows.filter { $0.month > month }.map(\.amount)
      case .category(let category):
        if key == mainCurrency {
          return BudgetAllocationRepository(db: db).fetchAllAllocations()
            .filter { $0.category == category && $0.monthDate > month && $0.allocatedAmount > 0 }.map(\.allocatedAmount)
        }
        let plan = allocationPlan(currency: BudgetKey.currency(key), categoryKey: category.key)
        return (1...SeriesMonths.horizonMonths).map { plan.amount(in: BudgetsViewModel.monthAnchor(month, plusMonths: $0)) }
          .filter { $0 > 0 }
      }
    }
    let now = [(key: BudgetKey.total, amount: split.storedTotal)] + split.parts.map { (key: $0.key, amount: $0.stored) }
    return now.contains { plan in later(plan.key).contains { $0 != plan.amount } }
  }
}
