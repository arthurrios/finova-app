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
  /// The accounts the person left out of this view (`WalletService.accountsLeftOut`).
  let leftOut: Set<String>
  /// The person's own view these sums are for. Nil: "All wallets".
  let view: WalletView?

  init(
    service: WalletService = .shared,
    todayRate: @escaping (String) -> Int? = { ForeignCurrencyService.shared.cachedLatest(for: $0)?.rateMicros },
    closeRate: @escaping (String, Int) -> Int? = {
      ForeignCurrencyService.shared.cachedClose(for: $0, day: RateBook.closeDay(of: $1))?.rateMicros
    },
    now: Date = Date(),
    leftOut: Set<String>? = nil,
    view: WalletView? = nil
  ) {
    self.service = service
    self.view = view
    self.leftOut = leftOut ?? view.map(service.accountsLeftOut(of:)) ?? service.accountsLeftOut
    self.todayRate = todayRate
    self.closeRate = closeRate
    self.now = now
  }

  private var main: String { service.mainCurrency }
  /// The plan with the amounts set for all these accounts together. A view of a group's wallets has
  /// none: the view is one person's, the budgets are everyone's.
  var totalKey: String? {
    guard let view else { return BudgetKey.total }
    return service.groupId == nil ? view.id : nil
  }
  private var countsMain: Bool { !leftOut.contains(WalletService.mainAccountId) }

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
      return all.sum([(all.main, all.countsMain ? main : 0)] + own, rate: all.todayRate)
    }
  }

  func balances() -> Balances {
    var order: [String] = []
    var groups: [String: [Wallet]] = [:]
    for wallet in service.wallets() where !leftOut.contains(wallet.uuid) {
      if groups[wallet.currency] == nil { order.append(wallet.currency) }
      groups[wallet.currency, default: []].append(wallet)
    }
    return Balances(currencies: order.map { code in
      let list = groups[code] ?? []
      var running = 0
      let uuids = Set(list.map(\.uuid))
      let cards = service.cards.cash.filter { uuids.contains($0.walletUuid) }.map(\.entry)
      let steps = (list.flatMap { service.entries(walletUuid: $0.uuid) } + cards).sorted { $0.date < $1.date }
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
    /// In the main currency: the category's total, less the parts of the accounts left out.
    let allocated: Int
    let used: Int
    /// The accounts it comes from, each in its own money. Main first. Those left out are not here.
    let parts: [Part]
    /// The part of the total no account has yet.
    var notInAWallet = 0
    /// The person set an amount for all accounts together.
    var hasTotal = false
    /// The repeat of the total, or of the one account that plans this category.
    var repeatRule: RepeatRule?
  }

  struct Month {
    let used: Total
    /// Nil when there is no total and no account has a budget.
    let limit: Total?
    let limitNotInAWallet: Int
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

  /// One plan's figure: a month limit, or a category.
  private struct Share { let currency: String; let amount: Int; let isShown: Bool }

  /// The total: what the person set for everything, or the parts together when they are more. The
  /// accounts left out take their own parts with them. A view's total is only for its own accounts, so
  /// the parts of the others were never in it.
  private func total(
    typed: Int?, shares: [Share], rate: (String) -> Int?
  ) -> (total: Total, notInAWallet: Int) {
    let shares = view == nil ? shares : shares.filter(\.isShown)
    let parts = sum(shares.map { ($0.currency, $0.amount) }, rate: rate)
    let hidden = sum(shares.filter { !$0.isShown }.map { ($0.currency, $0.amount) }, rate: rate)
    let whole = max(typed ?? 0, parts.minor)
    var total = Total(minor: whole - hidden.minor, isConverted: hidden.isConverted, missing: parts.missing)
    if whole == parts.minor { total.isConverted = parts.isConverted }
    return (total, whole - parts.minor)
  }

  /// `includesPlan`: false leaves out the categories and what the plans hold back, for the month card,
  /// which shows only the sums. `mainMonth`: the main account's other months, for what a total holds
  /// back from the current month on.
  func month(
    _ month: Int, main own: MainMonth, includesPlan: Bool = true, mainMonth: ((Int) -> MainMonth)? = nil
  ) -> Month {
    let keys = service.planKeys(month: month)
    let rate = { self.rate($0, month: month) }

    var used: [(currency: String, minor: Int)] = [(main, countsMain ? own.used : 0)]
    var limits: [Share] = own.limit.map { [Share(currency: main, amount: $0, isShown: countsMain)] } ?? []
    for key in keys {
      let store = BudgetKey.currency(key), code = service.planCurrency(key)
      // A currency with nothing this month is not "left out" of anything.
      let usedHere = service.usedTotal(currency: store, month: month, leavingOut: leftOut)
      if usedHere != 0 { used.append((code, usedHere)) }
      if let limit = service.budgetAmount(currency: store, month: month), limit > 0 {
        limits.append(Share(currency: code, amount: limit, isShown: isShown(store, month: month)))
      }
    }
    let typed = totalKey.flatMap { service.budgetAmount(currency: $0, month: month) }.flatMap { $0 > 0 ? $0 : nil }
    let limit = total(typed: typed, shares: limits, rate: rate)
    let hasLimit = typed != nil || limits.contains(where: \.isShown)

    let lines = includesPlan ? self.lines(month, main: own, keys: keys) : []
    return Month(
      used: sum(used, rate: rate), limit: hasLimit ? limit.total : nil,
      limitNotInAWallet: hasLimit ? limit.notInAWallet : 0, lines: lines,
      commitments: includesPlan
        ? commitments(month, main: own, keys: keys, lines: lines, mainMonth: mainMonth) : nil,
      deferredCardSpending: (countsMain ? own.commitments?.outstandingCard ?? own.deferredCardSpending : 0)
        + cardsOwe(month))
  }

  /// The wallets shown, for their cards.
  private var cardWallets: Set<String> { Set(service.wallets().map(\.uuid)).subtracting(leftOut) }

  /// What the wallets' cards still owe after `month`'s balance.
  private func cardsOwe(_ month: Int) -> Int {
    let cards = service.cards
    guard !cards.accounts.isEmpty else { return 0 }
    guard month >= now.monthAnchor else { return cards.deferred(month: month, wallets: cardWallets) }
    return BalanceCommitments(
      anchors: [month], cardRows: cards.commitments(of: cardWallets).rows, allocations: [:], statementsDue: [:]
    )[month]?.outstandingCard ?? 0
  }

  /// A plan is shown while one open account that follows it is. One that only archived wallets follow
  /// always is in "All wallets", never in a view.
  private func isShown(_ store: String, month: Int) -> Bool {
    let followers = service.planWallets(store, month: month)
    return followers.isEmpty ? view == nil : followers.contains { !leftOut.contains($0.uuid) }
  }

  private func lines(_ month: Int, main own: MainMonth, keys: [String]) -> [Line] {
    let rate = { self.rate($0, month: month) }
    var parts: [String: [(part: Part, isShown: Bool)]] = [:]
    var order: [String] = []
    func add(_ part: Part, shown: Bool, to category: String) {
      if parts[category] == nil { order.append(category) }
      parts[category, default: []].append((part, shown))
    }
    for a in own.allocations {
      add(Part(key: main, allocated: a.allocatedAmount, used: a.usedAmount), shown: countsMain, to: a.category.key)
    }
    for s in own.spending { add(Part(key: main, allocated: 0, used: s.spentAmount), shown: countsMain, to: s.category.key) }
    for key in keys {
      let store = BudgetKey.currency(key)
      let shown = isShown(store, month: month)
      for line in service.categoryLines(currency: store, month: month, leavingOut: leftOut) {
        add(Part(key: key, allocated: line.allocated, used: line.used), shown: shown, to: line.categoryKey)
      }
    }
    let typed = totalLines(month).reduce(into: [String: Int]()) { $0[$1.categoryKey] = $1.allocated }
    for key in typed.keys.sorted() where parts[key] == nil { order.append(key) }

    return order.compactMap { categoryKey -> Line? in
      guard let category = TransactionCategory.stored(categoryKey) else { return nil }
      let all = parts[categoryKey] ?? []
      let shown = all.filter(\.isShown).map(\.part)
      guard typed[categoryKey] != nil || shown.contains(where: { rate(service.planCurrency($0.key)) != nil }) else { return nil }
      let plan = total(
        typed: typed[categoryKey],
        shares: all.map { Share(currency: service.planCurrency($0.part.key), amount: $0.part.allocated, isShown: $0.isShown) },
        rate: rate)
      let planned = shown.filter { $0.allocated > 0 }
      let rule = typed[categoryKey] != nil
        ? service.allocationRule(currency: totalKey ?? BudgetKey.total, month: month, categoryKey: categoryKey)
        : planned.count == 1 ? repeatRule(planned[0], category: category, month: month, main: own) : nil
      return Line(
        category: category, allocated: plan.total.minor,
        used: sum(shown.map { (service.planCurrency($0.key), $0.used) }, rate: rate).minor,
        parts: shown, notInAWallet: plan.notInAWallet, hasTotal: typed[categoryKey] != nil, repeatRule: rule)
    }
    .filter { $0.allocated > 0 || $0.used != 0 }
    .sorted { ($0.allocated, $0.used, $1.category.key) > ($1.allocated, $1.used, $0.category.key) }
  }

  /// The categories with an amount for all these accounts together.
  private func totalLines(_ month: Int) -> [WalletService.CategoryLine] {
    totalKey.map { service.categoryLines(currency: $0, month: month).filter { $0.allocated > 0 } } ?? []
  }

  private func repeatRule(_ part: Part, category: TransactionCategory, month: Int, main own: MainMonth) -> RepeatRule? {
    part.key == main
      ? own.allocations.first { $0.category == category }?.repeatRule
      : service.allocationRule(currency: BudgetKey.currency(part.key), month: month, categoryKey: category.key)
  }

  /// What the plans still hold back and the cards still owe, from every account shown. A
  /// category with a total holds back what is left of the total, not of each part.
  private func commitments(
    _ month: Int, main own: MainMonth, keys: [String], lines: [Line], mainMonth: ((Int) -> MainMonth)?
  ) -> BalanceCommitments.Month? {
    guard month >= now.monthAnchor else { return nil }
    let mine = countsMain ? own.commitments : nil
    var plan: [Int: Int] = (mine?.planByMonth ?? []).reduce(into: [:]) { $0[$1.month, default: 0] += $1.amount }
    var creditCardPlan = mine?.creditCardPlan ?? 0
    func converted(_ amount: Int, _ code: String) -> Int? {
      if code == main { return amount }
      return rate(code, month: month).map {
        FxConversion.convert(fxAmount: amount, currency: code, rateMicros: $0, appCurrency: main)
      }
    }
    // A wallet may follow another plan in the months before this one, so each month has its own keys.
    var months: [Int] = []
    var next = now.monthAnchor
    while next <= month { months.append(next); next = BudgetsViewModel.monthAnchor(next, plusMonths: 1) }
    for m in months {
      let isThis = m == month
      for key in isThis ? keys : service.planKeys(month: m) where isShown(BudgetKey.currency(key), month: m) {
        let allocations = service.categoryLines(currency: BudgetKey.currency(key), month: m, leavingOut: leftOut)
          .filter { $0.allocated > 0 }.map {
            BudgetAllocation(
              monthDate: m, category: WalletBudgetHistoryService.category($0.categoryKey),
              allocatedAmount: $0.allocated, usedAmount: $0.used)
          }
        let followers = Set(service.planWallets(BudgetKey.currency(key), month: m).map(\.uuid)).subtracting(leftOut)
        let held = BalanceCommitments(
          anchors: [m], cardRows: [], allocations: [m: allocations],
          statementsDue: service.cards.commitments(of: followers).bills)[m]
        let code = service.planCurrency(key)
        guard let held, let amount = converted(held.reservedPlan, code),
              let card = converted(held.creditCardPlan, code) else { continue }
        plan[m, default: 0] += amount
        creditCardPlan += card
      }
      guard isThis || !totalLines(m).isEmpty
      else { continue }
      let list = isThis ? lines : self.lines(m, main: mainMonth?(m) ?? MainMonth(), keys: service.planKeys(month: m))
      for line in list where line.hasTotal {
        let held = line.parts.reduce(0) { $0 + (converted(max(0, $1.allocated - $1.used), service.planCurrency($1.key)) ?? 0) }
        plan[m, default: 0] += max(0, line.allocated - line.used) - held
      }
    }
    let planByMonth = plan.filter { $0.value != 0 }.sorted { $0.key < $1.key }.map { (month: $0.key, amount: $0.value) }
    let owed = BalanceCommitments(
      anchors: [month], cardRows: service.cards.commitments(of: cardWallets).rows, allocations: [:], statementsDue: [:])[month]
    var settling = mine?.cardBySettlement ?? []
    for part in owed?.cardBySettlement ?? [] {
      if let index = settling.firstIndex(where: { $0.settles == part.settles }) { settling[index].amount += part.amount }
      else { settling.append(part) }
    }
    settling.sort { ($0.settles ?? .max) < ($1.settles ?? .max) }
    return BalanceCommitments.Month(
      outstandingCard: (mine?.outstandingCard ?? 0) + (owed?.outstandingCard ?? 0), reservedPlan: planByMonth.reduce(0) { $0 + $1.amount },
      planByMonth: planByMonth, cardBySettlement: settling, creditCardPlan: creditCardPlan)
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
    /// The repeat this transfer is one of.
    var series: String? = nil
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

  /// The month's list, or every month's for a search (nil). `mainRows`: the main account's own list
  /// of the same time, a split income with its whole amount (its parts are left out here).
  func rows(month: Int?, mainRows: [Transaction]) -> [Row] {
    let wallets = service.wallets(includeArchived: true)
    let byUuid = Dictionary(wallets.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
    let entries = wallets.flatMap { service.entries(walletUuid: $0.uuid) }
      .filter { month == nil || $0.monthAnchor == month }
    let legs = service.mainLegTransfers()
    var transfers: [String: [WalletEntry]] = [:]
    for entry in entries { if let uuid = entry.transferUuid { transfers[uuid, default: []].append(entry) } }

    var rows: [Row] = []
    var joined = Set<String>()
    func join(_ uuid: String) {
      guard joined.insert(uuid).inserted, let sides = transfers[uuid], !isSplitPart(sides),
            let transfer = transfer(uuid, sides: sides, wallets: byUuid),
            isShown(transfer.from) || isShown(transfer.to) else { return }
      rows.append(.transfer(transfer))
    }
    for row in mainRows {
      guard let uuid = row.id.flatMap({ legs[$0] }), transfers[uuid] != nil else {
        if countsMain { rows.append(.main(withoutHiddenParts(row, entries: entries))) }
        continue
      }
      join(uuid)
    }
    for entry in entries {
      guard let wallet = byUuid[entry.walletUuid], !wallet.isArchived else { continue }
      if let uuid = entry.transferUuid {
        // With the main account left out, its income's part is this wallet's own income.
        if !countsMain, !leftOut.contains(wallet.uuid), isSplitPart(transfers[uuid] ?? []) {
          rows.append(.entry(entry, wallet))
        } else {
          join(uuid)
        }
      } else if !leftOut.contains(wallet.uuid) {
        rows.append(.entry(entry, wallet))
      }
    }
    for item in service.cards.listed where !leftOut.contains(item.walletUuid) {
      let entry = item.entry
      guard month == nil || entry.monthAnchor == month, let wallet = byUuid[entry.walletUuid], !wallet.isArchived else { continue }
      rows.append(.entry(entry, wallet))
    }
    // A stable order inside one moment: as read (the main account first).
    return rows.enumerated()
      .sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element)
  }

  private func isShown(_ side: WalletTransferSide) -> Bool {
    switch side {
    case .main: return countsMain
    case .wallet(let uuid): return !leftOut.contains(uuid)
    }
  }

  /// A split income without the parts that went to wallets left out.
  private func withoutHiddenParts(_ row: Transaction, entries: [WalletEntry]) -> Transaction {
    guard !leftOut.isEmpty, let id = row.id else { return row }
    let hidden = entries.filter { $0.splitOfTransactionId == id && leftOut.contains($0.walletUuid) }
    guard !hidden.isEmpty else { return row }
    return row.keepingSplitRest(
      mainMinor: hidden.reduce(0) { $0 + ($1.counterAmountMinor ?? 0) },
      sourceMinor: hidden.reduce(0) { $0 + ($1.splitSourceMinor ?? 0) })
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
      date: any.date, series: any.series?.uuid)
  }

  /// "Itaú → Nubank".
  func title(of transfer: Transfer) -> String {
    "allWallets.transfer.title".localized(service.name(of: transfer.from), service.name(of: transfer.to))
  }

  /// The rows the income/expense filter keeps. A transfer is neither.
  func filter(_ rows: [Row], type: TransactionType?) -> [Row] { rows.filter { Self.isKept($0, type: type) } }

  static func isKept(_ row: Row, type: TransactionType?) -> Bool {
    guard let type else { return true }
    switch row {
    case .main(let t): return t.type == type
    case .entry(let e, _): return type == (e.signedAmount >= 0 ? TransactionType.income : .expense)
    case .transfer: return false
    }
  }

  /// Every month's rows, for a search. `mainRows`: every month's too.
  func searchIndex(mainRows: [Transaction]) -> SearchIndex<Row> {
    SearchIndex(
      rows(month: nil, mainRows: mainRows), title: title(of:), date: { $0.date },
      series: { row in
        switch row {
        case .main(let t): return t.searchSeries
        case .entry(let e, _): return e.searchSeries
        case .transfer(let t): return "transfer:" + (t.series ?? t.uuid)
        }
      })
  }

  private func title(of row: Row) -> String {
    switch row {
    case .main(let t): return t.title
    case .entry(let e, _): return Self.title(of: e)
    case .transfer(let t): return title(of: t)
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
