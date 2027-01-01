//
//  AllWallets.swift
//  Finova
//
//  "All wallets" on the dashboard: the main account and every wallet added up, in the main currency.
//  It only reads and sums. Every figure is the sum of what each account's own screen shows, and the
//  only rows it joins are the two sides of a transfer, so money moved between the person's own
//  accounts is neither income nor an expense here.
//
//  The main account's figures are passed in (`MainMonth`, `mainBalance`, the main rows), because the
//  dashboard already has them; the wallets' figures come from `WalletService`.
//

import Foundation

struct AllWallets {
  /// The id the wallet picker and the dashboard use for this view. Never a wallet's uuid.
  static let accountId = "all"

  let service: WalletService
  /// Today's rate of a currency (main currency per 1 unit × 1,000,000). Nil: not known yet.
  var todayRate: (String) -> Int?
  /// The closing rate of a past month, when it is saved.
  var closeRate: (String, _ month: Int) -> Int?
  var now: Date

  init(
    service: WalletService = .shared,
    todayRate: @escaping (String) -> Int? = { ForeignCurrencyService.shared.cachedLatest(for: $0)?.rateMicros },
    closeRate: @escaping (String, Int) -> Int? = {
      ForeignCurrencyService.shared.cachedClose(for: $0, day: RateBook.closeDay(of: $1))?.rateMicros
    },
    now: Date = Date()
  ) {
    self.service = service
    self.todayRate = todayRate
    self.closeRate = closeRate
    self.now = now
  }

  private var main: String { service.mainCurrency }

  // MARK: - Sums

  /// A sum in the main currency.
  struct Total: Equatable {
    var minor = 0
    /// Money from another currency is in it, so the sum is shown with "≈".
    var isConverted = false
    /// Currencies left out because no rate is known yet.
    var missing: [String] = []
  }

  /// Each currency's total is rounded to whole cents, then added.
  private func sum(_ perCurrency: [(currency: String, minor: Int)], rate: (String) -> Int?) -> Total {
    var total = Total()
    for item in perCurrency {
      if item.currency == main { total.minor += item.minor; continue }
      guard let rate = rate(item.currency) else {
        if !total.missing.contains(item.currency) { total.missing.append(item.currency) }
        continue
      }
      total.isConverted = true
      total.minor += FxConversion.convert(
        fxAmount: item.minor, currency: item.currency, rateMicros: rate, appCurrency: main)
    }
    total.missing.sort()
    return total
  }

  /// "without US$": what a sum leaves out. Nil when nothing is missing.
  static func note(missing: [String]) -> String? {
    missing.isEmpty ? nil
      : "allWallets.without".localized(missing.map(ForeignCurrencyService.symbol(for:)).joined(separator: ", "))
  }

  // MARK: - Balance

  /// The open wallets' balances, read once: the card asks for every day of a month, and for one day
  /// at each step of the day slider. Same rule as `WalletService.balance`.
  struct Balances {
    fileprivate struct Currency {
      let code: String
      let opening: Int
      /// By date, oldest first, with the running total after each.
      let steps: [(date: Int, total: Int)]
    }
    fileprivate let currencies: [Currency]
    fileprivate let all: AllWallets

    /// The balance at the end of `date` (inclusive), with the main account's balance then.
    func total(main: Int, asOf date: Date) -> Total {
      let cutoff = Int(date.timeIntervalSince1970)
      let own = currencies.map { item -> (currency: String, minor: Int) in
        var low = 0, high = item.steps.count
        while low < high {
          let middle = (low + high) / 2
          if item.steps[middle].date <= cutoff { low = middle + 1 } else { high = middle }
        }
        return (item.code, item.opening + (low == 0 ? 0 : item.steps[low - 1].total))
      }
      return all.sum([(all.main, main)] + own, rate: all.todayRate)
    }
  }

  func balances() -> Balances {
    var order: [String] = []
    var groups: [String: [Wallet]] = [:]
    for wallet in service.wallets() {
      if groups[wallet.currency] == nil { order.append(wallet.currency) }
      groups[wallet.currency, default: []].append(wallet)
    }
    return Balances(currencies: order.map { code in
      let list = groups[code] ?? []
      var running = 0
      let steps = list.flatMap { service.entries(walletUuid: $0.uuid) }.sorted { $0.date < $1.date }
        .map { entry -> (date: Int, total: Int) in
          running += entry.signedAmount
          return (entry.date, running)
        }
      return Balances.Currency(
        code: code, opening: list.reduce(0) { $0 + $1.openingBalanceMinor }, steps: steps)
    }, all: self)
  }

  // MARK: - Budget, limit and allocations

  /// The main account's month, as its own card shows it.
  struct MainMonth {
    var used = 0
    var limit: Int?
    var allocations: [BudgetAllocation] = []
    var spending: [UnallocatedCategorySpending] = []
    /// Nil for a month that is over.
    var commitments: BalanceCommitments.Month?
    /// Card purchases of a month that is over, still to leave the balance.
    var deferredCardSpending = 0
  }

  struct Part: Equatable {
    /// `BudgetKey`: the main currency is the main account.
    let key: String
    let allocated: Int
    let used: Int
  }

  struct Line: Equatable {
    let category: TransactionCategory
    /// In the main currency.
    let allocated: Int
    let used: Int
    /// The budgets it comes from, each in its own money. Main first.
    let parts: [Part]
    /// Set when one budget alone plans this category.
    var repeatRule: RepeatRule?
  }

  struct Month {
    let used: Total
    /// Nil when no account has a budget.
    let limit: Total?
    /// Planned categories first.
    let lines: [Line]
    let commitments: BalanceCommitments.Month?
    let deferredCardSpending: Int

    var missing: [String] { Array(Set(used.missing + (limit?.missing ?? []))).sorted() }
    var isConverted: Bool { used.isConverted || limit?.isConverted == true }
  }

  func rate(_ currency: String, month: Int) -> Int? {
    if currency == main { return FxMath.microsPerUnit }
    if month < now.monthAnchor, let close = closeRate(currency, month) { return close }
    return todayRate(currency)
  }

  /// `includesPlan`: false leaves out the categories and what the plans hold back, for the month card,
  /// which shows only the sums.
  func month(_ month: Int, main own: MainMonth, includesPlan: Bool = true) -> Month {
    let keys = service.budgetCurrencies(since: month)
    let rate = { self.rate($0, month: month) }

    var used: [(currency: String, minor: Int)] = [(main, own.used)]
    var limits: [(currency: String, minor: Int)] = own.limit.map { [(main, $0)] } ?? []
    var parts: [String: [Part]] = [:]
    var order: [String] = []
    func add(_ part: Part, to category: String) {
      if parts[category] == nil { order.append(category) }
      parts[category, default: []].append(part)
    }
    for a in own.allocations { add(Part(key: main, allocated: a.allocatedAmount, used: a.usedAmount), to: a.category.key) }
    for s in own.spending { add(Part(key: main, allocated: 0, used: s.spentAmount), to: s.category.key) }

    for key in keys {
      let code = BudgetKey.currency(key)
      // A currency with nothing this month is not "left out" of anything.
      let usedHere = service.usedTotal(currency: code, month: month)
      if usedHere != 0 { used.append((code, usedHere)) }
      if let limit = service.budgetAmount(currency: code, month: month), limit > 0 { limits.append((code, limit)) }
      guard includesPlan else { continue }
      for line in service.categoryLines(currency: code, month: month) {
        add(Part(key: key, allocated: line.allocated, used: line.used), to: line.categoryKey)
      }
    }

    let lines = order.compactMap { categoryKey -> Line? in
      let list = parts[categoryKey] ?? []
      guard let category = TransactionCategory.stored(categoryKey) else { return nil }
      let known = list.filter { rate(BudgetKey.currency($0.key)) != nil }
      guard !known.isEmpty else { return nil }
      let planned = list.filter { $0.allocated > 0 }
      return Line(
        category: category,
        allocated: sum(known.map { (BudgetKey.currency($0.key), $0.allocated) }, rate: rate).minor,
        used: sum(known.map { (BudgetKey.currency($0.key), $0.used) }, rate: rate).minor,
        parts: list,
        repeatRule: planned.count == 1 ? repeatRule(planned[0], category: category, month: month, main: own) : nil)
    }

    return Month(
      used: sum(used, rate: rate), limit: limits.isEmpty ? nil : sum(limits, rate: rate),
      lines: lines.filter { $0.allocated > 0 || $0.used != 0 }
        .sorted { ($0.allocated, $0.used, $1.category.key) > ($1.allocated, $1.used, $0.category.key) },
      commitments: includesPlan ? commitments(month, main: own.commitments, keys: keys) : nil,
      deferredCardSpending: own.commitments?.outstandingCard ?? own.deferredCardSpending)
  }

  private func repeatRule(_ part: Part, category: TransactionCategory, month: Int, main own: MainMonth) -> RepeatRule? {
    part.key == main
      ? own.allocations.first { $0.category == category }?.repeatRule
      : service.allocationRule(currency: BudgetKey.currency(part.key), month: month, categoryKey: category.key)
  }

  /// What the plans still hold back, from every budget. Cards are the main account's.
  private func commitments(_ month: Int, main own: BalanceCommitments.Month?, keys: [String]) -> BalanceCommitments.Month? {
    guard month >= now.monthAnchor else { return nil }
    var plan: [Int: Int] = (own?.planByMonth ?? []).reduce(into: [:]) { $0[$1.month, default: 0] += $1.amount }
    var creditCardPlan = own?.creditCardPlan ?? 0
    for key in keys {
      let code = BudgetKey.currency(key)
      guard let rate = rate(code, month: month),
            let held = WalletBudgetHistoryService(currency: code, wallets: service)
              .commitments(through: month, asOf: now)[month] else { continue }
      func converted(_ amount: Int) -> Int {
        code == main ? amount
          : FxConversion.convert(fxAmount: amount, currency: code, rateMicros: rate, appCurrency: main)
      }
      for item in held.planByMonth { plan[item.month, default: 0] += converted(item.amount) }
      creditCardPlan += converted(held.creditCardPlan)
    }
    let planByMonth = plan.filter { $0.value != 0 }.sorted { $0.key < $1.key }.map { (month: $0.key, amount: $0.value) }
    return BalanceCommitments.Month(
      outstandingCard: own?.outstandingCard ?? 0, reservedPlan: planByMonth.reduce(0) { $0 + $1.amount },
      planByMonth: planByMonth, cardBySettlement: own?.cardBySettlement ?? [], creditCardPlan: creditCardPlan)
  }

  // MARK: - Rows

  /// Money moved between two of the person's accounts: one row for both sides.
  struct Transfer: Equatable {
    let uuid: String
    /// The wallet entry that opens the transfer.
    let entryUuid: String
    let from: WalletTransferSide
    let to: WalletTransferSide
    /// What the sender sent, in the sender's currency.
    let sentMinor: Int
    let sentCurrency: String
    let date: Int
  }

  enum Row {
    case main(Transaction)
    case entry(WalletEntry, Wallet)
    case transfer(Transfer)

    var date: Int {
      switch self {
      case .main(let t): return t.dateTimestamp
      case .entry(let e, _): return e.date
      case .transfer(let t): return t.date
      }
    }
  }

  /// The month's list. `mainRows`: the main account's own list of the month, a split income with its
  /// whole amount (its parts are left out here).
  func rows(month: Int, mainRows: [Transaction]) -> [Row] {
    let wallets = service.wallets(includeArchived: true)
    let byUuid = Dictionary(wallets.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
    let entries = wallets.flatMap { service.entries(walletUuid: $0.uuid) }.filter { $0.monthAnchor == month }
    let legs = service.mainLegTransfers()
    var transfers: [String: [WalletEntry]] = [:]
    for entry in entries { if let uuid = entry.transferUuid { transfers[uuid, default: []].append(entry) } }

    var rows: [Row] = []
    var joined = Set<String>()
    func join(_ uuid: String) {
      guard joined.insert(uuid).inserted, let sides = transfers[uuid], !isSplitPart(sides),
            let transfer = transfer(uuid, sides: sides, wallets: byUuid) else { return }
      rows.append(.transfer(transfer))
    }
    for row in mainRows {
      guard let uuid = row.id.flatMap({ legs[$0] }), transfers[uuid] != nil else { rows.append(.main(row)); continue }
      join(uuid)
    }
    for entry in entries {
      guard let wallet = byUuid[entry.walletUuid], !wallet.isArchived else { continue }
      if let uuid = entry.transferUuid { join(uuid) } else { rows.append(.entry(entry, wallet)) }
    }
    // A stable order inside one moment: as read (the main account first).
    return rows.enumerated()
      .sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element)
  }

  /// A part of an income that still exists: the income's own row already shows the whole amount.
  private func isSplitPart(_ sides: [WalletEntry]) -> Bool {
    sides.contains { side in
      side.splitOfTransactionId.map { service.isLiveTransaction($0) } ?? false
    }
  }

  private func transfer(_ uuid: String, sides: [WalletEntry], wallets: [String: Wallet]) -> Transfer? {
    let sender = sides.first { $0.kind == .transferOut }, receiver = sides.first { $0.kind == .transferIn }
    guard let any = sender ?? receiver, let wallet = wallets[any.walletUuid] else { return nil }
    let sent: (minor: Int, currency: String)
    if let sender { sent = (sender.amountMinor, wallet.currency) }
    else { sent = (any.counterAmountMinor ?? any.amountMinor, any.counterCurrency ?? wallet.currency) }
    return Transfer(
      uuid: uuid, entryUuid: any.uuid, from: sender.map { .wallet($0.walletUuid) } ?? .main,
      to: receiver.map { .wallet($0.walletUuid) } ?? .main, sentMinor: sent.minor, sentCurrency: sent.currency,
      date: any.date)
  }

  /// "Itaú → Nubank".
  func title(of transfer: Transfer) -> String {
    "allWallets.transfer.title".localized(service.name(of: transfer.from), service.name(of: transfer.to))
  }

  /// The rows a search and the income/expense filter keep. A transfer is neither.
  func filter(_ rows: [Row], query: String, type: TransactionType?) -> [Row] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines).normalizedForSearch()
    return rows.filter { row in
      let title: String, kind: TransactionType?
      switch row {
      case .main(let t): (title, kind) = (t.title, t.type)
      case .entry(let e, _): (title, kind) = (Self.title(of: e), e.signedAmount >= 0 ? .income : .expense)
      case .transfer(let t): (title, kind) = (self.title(of: t), nil)
      }
      return (type == nil || kind == type) && (query.isEmpty || title.normalizedForSearch().contains(query))
    }
  }

  /// A wallet's own income, expense or adjustment.
  static func title(of entry: WalletEntry) -> String {
    if entry.kind == .adjustment { return "wallet.entry.adjustment".localized }
    return entry.title?.isEmpty == false ? entry.title! : (TransactionCategory.stored(entry.category)?.description ?? "")
  }

  /// What the rows add up to, at today's rate. A transfer adds nothing.
  func total(of rows: [Row]) -> Total {
    var perCurrency: [String: Int] = [main: 0]
    for row in rows {
      switch row {
      case .main(let t): perCurrency[main, default: 0] += t.type == .income ? t.amount : -t.amount
      case .entry(let e, let wallet): perCurrency[wallet.currency, default: 0] += e.signedAmount
      case .transfer: break
      }
    }
    return sum(perCurrency.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }, rate: todayRate)
  }
}

extension WalletService {
  /// The transfer each main-account leg belongs to, by transaction id.
  func mainLegTransfers() -> [Int: String] {
    db.queryRows("""
      SELECT id, wallet_transfer_uuid FROM Transactions
       WHERE wallet_transfer_uuid IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
      """, []).reduce(into: [:]) { acc, row in
      if let id = row["id"] as? Int, let uuid = row["wallet_transfer_uuid"] as? String { acc[id] = uuid }
    }
  }

  func isLiveTransaction(_ id: Int) -> Bool {
    !db.queryRows(
      "SELECT 1 AS live FROM Transactions WHERE id = ? AND (is_deleted IS NULL OR is_deleted = 0);", [id]).isEmpty
  }

  /// The account on the other side of a transfer's entry: another wallet, or the main account.
  func otherSide(of entry: WalletEntry) -> WalletTransferSide {
    guard let transfer = entry.transferUuid, let other = db.queryRows("""
      SELECT wallet_uuid FROM WalletEntries WHERE transfer_uuid = ? AND uuid <> ? AND is_deleted = 0 LIMIT 1;
      """, [transfer, entry.uuid]).first?["wallet_uuid"] as? String else { return .main }
    return .wallet(other)
  }

  /// The name a person reads for an account: the wallet's, or the main account's (`mainAccountName`).
  func name(of side: WalletTransferSide) -> String {
    switch side {
    case .main: return mainAccountName
    case .wallet(let uuid): return wallet(uuid: uuid)?.name ?? "wallet.details.wallet".localized
    }
  }

  /// "From Itaú" / "To Nubank", from the side of `entry`.
  func transferTitle(of entry: WalletEntry) -> String {
    let side = otherSide(of: entry)
    let incoming = entry.kind == .transferIn
    if side == .main, customMainAccountName == nil {
      return (incoming ? "wallet.entry.fromMain" : "wallet.entry.toMain").localized
    }
    return (incoming ? "wallet.transfer.fromTitle" : "wallet.transfer.toTitle").localized(name(of: side))
  }

  /// An amount in another currency at the latest known rates, through the main currency. Nil with a
  /// rate missing.
  func crossAmount(
    _ minor: Int, from: String, to: String,
    todayRate: (String) -> Int? = { ForeignCurrencyService.shared.cachedLatest(for: $0)?.rateMicros }
  ) -> Int? {
    if from == to { return minor }
    func rate(_ code: String) -> Int? { code == mainCurrency ? FxMath.microsPerUnit : todayRate(code) }
    guard let sent = rate(from), let received = rate(to), received > 0 else { return nil }
    let digits = CurrencyUtils.fractionDigits(for: to) - CurrencyUtils.fractionDigits(for: from)
    return Int((Double(minor) * Double(sent) / Double(received) * pow(10, Double(digits))).rounded())
  }

  // MARK: - The main account's name

  /// What the main account is called: its own name, for example the bank, or "Main account". In a
  /// family group always "Main account": the name is the person's own setting.
  var mainAccountName: String { customMainAccountName ?? "wallet.balances.main".localized }

  var customMainAccountName: String? {
    guard groupId == nil, let user else { return nil }
    return SyncedSettings.text(SyncedSettings.mainAccountName, uid: user, db: db)
  }

  var canNameMainAccount: Bool { groupId == nil && user != nil }

  /// Empty goes back to "Main account". Cut to `SyncedSettings.maxNameLength`.
  func setMainAccountName(_ name: String) {
    guard groupId == nil, let user else { return }
    SyncedSettings.recordTextEdit(SyncedSettings.mainAccountName, value: name, uid: user, db: db)
    notifyChanged()
  }
}
