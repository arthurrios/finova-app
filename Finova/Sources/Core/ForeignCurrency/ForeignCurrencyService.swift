//
//  ForeignCurrencyService.swift
//  Finova
//
//  Keeps foreign-currency income converted: live before payday, locked on payday.
//  See docs/fx-salary-plan.md §3.
//

import Foundation

extension Notification.Name {
  /// Posted on the main thread when a refresh moved the converted value of live foreign income.
  /// `userInfo["message"]` is the one-line hint the dashboard shows.
  static let fxRateUpdated = Notification.Name("fxRateUpdated")
}

/// What the lock/refresh pass decided for one row. Pure: no database, no network.
enum FxRowPlanner {
  struct Row: Equatable {
    let id: Int
    let dateTimestamp: Int
    let amount: Int
    let foreign: ForeignAmount
  }

  struct Change: Equatable {
    let id: Int
    let foreign: ForeignAmount?
    let amount: Int
    /// True when this change only follows a new live rate (drives the "rate updated" hint).
    let isLiveMove: Bool
  }

  static func plan(
    row: Row, appCurrency: String, today: String, latest: FxQuote?, historical: FxQuote?,
    now: Int, calendar: Calendar = .current
  ) -> Change? {
    let fx = row.foreign
    // A row in this device's own app currency is left as it is. The app currency is a setting of
    // this device only, and this pass runs on its own: turning the row into an ordinary one here
    // wrote the dollar amount as reais, erased the conversion, and sync sent that to every device
    // (2026-12-12: a device whose app currency was USD rewrote 101 dollar incomes in a real account).
    if fx.currency == appCurrency { return nil }
    guard !fx.isLocked else { return nil }  // Frozen forever.

    let payday = FxDay.string(
      from: Date(timeIntervalSince1970: TimeInterval(row.dateTimestamp)), calendar: calendar)
    switch FxLockRule.decide(payday: payday, today: today, answer: historical) {
    case .lock(let quote):
      var locked = fx
      locked.rateMicros = quote.rateMicros
      // A market quote keeps its exact time ("20/11/2026 15:18"); an ECB rate is a whole day.
      locked.rateDate = quote.quotedAt ?? FxDay.epoch(of: quote.date, calendar: calendar)
      locked.rateSource = quote.source.rawValue
      locked.lockedAt = now
      let amount = FxConversion.convert(
        fxAmount: fx.amount, currency: fx.currency, rateMicros: quote.rateMicros,
        appCurrency: appCurrency, feeBps: fx.feeBps, spreadMicros: fx.spreadMicros)
      return Change(id: row.id, foreign: locked, amount: amount, isLiveMove: false)
    case .live, .wait:
      guard let latest = latest else { return nil }  // Offline: keep the last known amount.
      let amount = FxConversion.convert(
        fxAmount: fx.amount, currency: fx.currency, rateMicros: latest.rateMicros,
        appCurrency: appCurrency, feeBps: fx.feeBps, spreadMicros: fx.spreadMicros)
      // Write only rows that really move: a live row follows the rate only past 0.5% (Arthur,
      // 2026-12-11). Each write is a synced edit, so tiny moves made every app open sync ~200 rows.
      guard movedEnough(old: row.amount, new: amount) else { return nil }
      return Change(id: row.id, foreign: fx, amount: amount, isLiveMove: true)
    }
  }

  /// The smallest move of a live row's amount that is written: 0.5% (50 basis points).
  static let liveMoveMinBps = 50

  /// True when `new` differs from `old` by at least `liveMoveMinBps`. A zero amount moves on any change.
  static func movedEnough(old: Int, new: Int) -> Bool {
    guard new != old else { return false }
    guard old != 0 else { return true }
    return abs(Int64(new) - Int64(old)) * 10_000 >= abs(Int64(old)) * Int64(liveMoveMinBps)
  }
}

/// Editing a foreign income (docs/fx-salary-plan.md §3, "Editing a locked income"). Pure.
enum FxEditPlanner {
  struct Result: Equatable {
    let foreign: ForeignAmount?
    let amount: Int
  }

  /// - Parameters:
  ///   - old: the row's conversion before the edit (nil for an ordinary row).
  ///   - oldDate / newDate: epoch seconds of the row's date before and after.
  ///   - currency: the currency picked in the form (the app currency means "no conversion").
  ///   - typedAmount: the amount typed in the form, in `currency`'s minor units.
  ///   - liveRateMicros: newest cached rate for `currency`, or a rate typed by hand.
  ///   - feeBps: an old row's fee, kept as it was (new rows use the provider difference instead).
  ///   - spreadMicros: the provider difference typed in the form (nil or 0 = none).
  ///   - oldAmount: the row's app-currency amount before the edit, kept to the cent when the user
  ///     typed the final value and the foreign amount did not change.
  /// - Returns: nil when a foreign currency has no rate at all (the caller must ask for one).
  static func apply(
    old: ForeignAmount?, oldDate: Int, newDate: Int, currency: String, typedAmount: Int,
    appCurrency: String, liveRateMicros: Int?, liveRateDate: Int?, feeBps: Int? = nil,
    spreadMicros: Int? = nil, oldAmount: Int? = nil, calendar: Calendar = .current
  ) -> Result? {
    let fee = (feeBps ?? 0) > 0 ? feeBps : nil
    let spread = (spreadMicros ?? 0) > 0 ? spreadMicros : nil
    // Set back to the app currency: an ordinary row; `amount` is what was typed.
    if currency == appCurrency { return Result(foreign: nil, amount: typedAmount) }

    if let old = old, old.currency == currency, old.isLocked {
      let sameDay =
        FxDay.string(from: Date(timeIntervalSince1970: TimeInterval(oldDate)), calendar: calendar)
        == FxDay.string(from: Date(timeIntervalSince1970: TimeInterval(newDate)), calendar: calendar)
      // A final value the user typed stays on another day too: the money is known, the day is not
      // what sets it. A rate the app locked belongs to its day.
      if sameDay || old.isReceivedAmount, let locked = old.rateMicros {
        if old.isReceivedAmount, typedAmount == old.amount, let oldAmount {
          return Result(foreign: old, amount: oldAmount)
        }
        // New foreign amount × the LOCKED rate. The rate stays. An "amount received" row's rate is
        // already what arrived (every fee and difference inside), so nothing is taken off again.
        let keptFee = old.isReceivedAmount ? nil : fee
        let keptSpread = old.isReceivedAmount ? nil : spread
        var kept = old
        kept.amount = typedAmount
        kept.feeBps = keptFee
        kept.spreadMicros = keptSpread
        return Result(
          foreign: kept,
          amount: FxConversion.convert(
            fxAmount: typedAmount, currency: currency, rateMicros: locked, appCurrency: appCurrency,
            feeBps: keptFee, spreadMicros: keptSpread))
      }
      // Moved to another day: unlock. The next pass locks it again with that day's rate (past)
      // or keeps it live (future). The entry rate stays: only a new currency resets it.
      guard let live = liveRateMicros ?? old.rateMicros else { return nil }
      let unlocked = ForeignAmount(
        currency: currency, amount: typedAmount,
        entryRateMicros: old.entryRateMicros, entryRateDate: old.entryRateDate, feeBps: fee,
        spreadMicros: spread)
      return Result(
        foreign: unlocked,
        amount: FxConversion.convert(
          fxAmount: typedAmount, currency: currency, rateMicros: live, appCurrency: appCurrency,
          feeBps: fee, spreadMicros: spread))
    }

    guard let live = liveRateMicros else { return nil }
    let keepsEntry = old?.currency == currency
    let foreign = ForeignAmount(
      currency: currency, amount: typedAmount,
      entryRateMicros: keepsEntry ? (old?.entryRateMicros ?? live) : live,
      entryRateDate: keepsEntry ? (old?.entryRateDate ?? liveRateDate) : liveRateDate,
      feeBps: fee, spreadMicros: spread)
    return Result(
      foreign: foreign,
      amount: FxConversion.convert(
        fxAmount: typedAmount, currency: currency, rateMicros: live, appCurrency: appCurrency,
        feeBps: fee, spreadMicros: spread))
  }

  /// "Enter final value": allowed at any time (Arthur, 2026-12-31), before payday too. Stores the
  /// implied rate and locks the row, so no rate move or payday lock replaces what the user typed.
  /// The badge then compares the entry rate with it, so it includes the bank's spread, IOF and fees.
  ///
  /// `splitPartsMinor`: the income's parts sent to wallets, in the income's currency. With parts,
  /// the typed amount is what arrived for the share that STAYED in the main account (the only money
  /// the bank converted), never for the whole income. The foreign amount and the parts stay as they
  /// are. The whole row is priced at the share's implied rate, and `amount` is chosen so that
  /// `amount − the parts' main legs` is exactly the typed amount (the legs are priced from
  /// `amount / foreign amount`, see `WalletService.splitIncomeRow`). When every unit went to wallets,
  /// the typed amount is the value of the whole income, and the parts follow it.
  static func received(
    old: ForeignAmount, typedAmount: Int, appCurrency: String, splitPartsMinor: [Int] = [],
    now: Int = Int(Date().timeIntervalSince1970)
  ) -> Result? {
    let fxDigits = CurrencyUtils.fractionDigits(for: old.currency)
    let baseDigits = CurrencyUtils.fractionDigits(for: appCurrency)
    var parts = splitPartsMinor.filter { $0 > 0 }
    var share = old.amount - parts.reduce(0, +)
    if share == 0 {
      parts = []
      share = old.amount
    }
    guard typedAmount > 0, share > 0,
      let implied = FxMath.impliedRateMicros(
        typedAmount: typedAmount, fxAmount: share, fxDigits: fxDigits, baseDigits: baseDigits)
    else { return nil }
    var updated = old
    updated.rateMicros = implied
    updated.isReceivedAmount = true
    updated.lockedAt = old.lockedAt ?? now
    guard !parts.isEmpty else { return Result(foreign: updated, amount: typedAmount) }

    // The legs depend on the row's rate, and the rate on `amount`: settle both (a few rounds at most).
    var amount = FxConversion.convert(
      fxAmount: old.amount, currency: old.currency, rateMicros: implied, appCurrency: appCurrency)
    for _ in 0..<8 {
      guard let rowRate = FxMath.impliedRateMicros(
        typedAmount: amount, fxAmount: old.amount, fxDigits: fxDigits, baseDigits: baseDigits)
      else { return nil }
      let legs = parts.reduce(0) {
        $0 + FxConversion.convert(fxAmount: $1, currency: old.currency, rateMicros: rowRate, appCurrency: appCurrency)
      }
      let next = typedAmount + legs
      if next == amount { break }
      amount = next
    }
    return Result(foreign: updated, amount: amount)
  }

  /// Takes a typed final value back: the row follows the exchange rate again. The next pass locks it
  /// when its payday came. Nil when the row has no typed value, or no rate is known.
  static func followRateAgain(old: ForeignAmount, appCurrency: String, liveRateMicros: Int?) -> Result? {
    guard old.isReceivedAmount, let live = liveRateMicros ?? old.rateMicros else { return nil }
    let foreign = old.unlockedCopy()
    return Result(
      foreign: foreign,
      amount: FxConversion.convert(
        fxAmount: foreign.amount, currency: foreign.currency, rateMicros: live, appCurrency: appCurrency,
        feeBps: foreign.feeBps, spreadMicros: foreign.spreadMicros))
  }

  /// Another device that did not know the typed value yet may re-price the row to its live rate.
  /// Fields merge one by one, so the row can end up with the typed rate and the other `amount`.
  /// The typed rate gives the value back. Nil when the two agree (within 0.5%, or one rate step).
  static func repairMovedReceived(foreign: ForeignAmount, amount: Int, appCurrency: String) -> Result? {
    guard foreign.isReceivedAmount, foreign.isLocked, foreign.currency != appCurrency,
      let rate = foreign.rateMicros, rate > 0, foreign.amount > 0
    else { return nil }
    let shown = FxMath.impliedRateMicros(
      typedAmount: amount, fxAmount: foreign.amount,
      fxDigits: CurrencyUtils.fractionDigits(for: foreign.currency),
      baseDigits: CurrencyUtils.fractionDigits(for: appCurrency)) ?? 0
    let gap = abs(shown - rate)
    guard gap > 1, gap * 200 > rate else { return nil }
    return Result(
      foreign: foreign,
      amount: FxConversion.convert(
        fxAmount: foreign.amount, currency: foreign.currency, rateMicros: rate, appCurrency: appCurrency))
  }

  /// Repair for 2.0 tester builds up to TestFlight 58: "Enter amount received" on a split income
  /// divided the typed R$ by the WHOLE foreign amount, so the row holds `amount` = the typed R$ and
  /// `rateMicros` = typed / whole. Such a row is read again as the share's amount received.
  ///
  /// A repaired row looks the same in the numbers (its rate is also amount / whole), so the rate
  /// itself decides: a wrong row's rate is near `entry rate × share / whole`, a right one near the
  /// entry rate (a bank pays a few % under the market, never 80 %). A row closer to the entry rate
  /// is left alone: already repaired, or an amount received typed for the whole income before the
  /// split. Running it twice changes nothing.
  static func repairReceivedOnSplit(
    foreign: ForeignAmount, amount: Int, splitPartsMinor: [Int], appCurrency: String
  ) -> Result? {
    let share = foreign.amount - splitPartsMinor.filter { $0 > 0 }.reduce(0, +)
    guard foreign.isReceivedAmount, foreign.isLocked, foreign.currency != appCurrency,
      splitPartsMinor.contains(where: { $0 > 0 }), share > 0, foreign.amount > 0,
      let rate = foreign.rateMicros, let entry = foreign.entryRateMicros, entry > 0,
      rate == FxMath.impliedRateMicros(
        typedAmount: amount, fxAmount: foreign.amount,
        fxDigits: CurrencyUtils.fractionDigits(for: foreign.currency),
        baseDigits: CurrencyUtils.fractionDigits(for: appCurrency))
    else { return nil }
    let scaled = Double(entry) * Double(share) / Double(foreign.amount)
    guard abs(Double(rate) - scaled) < abs(Double(rate) - Double(entry)) else { return nil }
    return received(old: foreign, typedAmount: amount, appCurrency: appCurrency, splitPartsMinor: splitPartsMinor)
  }
}

enum FxConversion {
  static func convert(
    fxAmount: Int, currency: String, rateMicros: Int, appCurrency: String, feeBps: Int? = nil,
    spreadMicros: Int? = nil
  ) -> Int {
    FxMath.convert(
      fxAmount: fxAmount, rateMicros: rateMicros,
      fxDigits: CurrencyUtils.fractionDigits(for: currency),
      baseDigits: CurrencyUtils.fractionDigits(for: appCurrency), feeBps: feeBps ?? 0,
      spreadMicros: spreadMicros ?? 0)
  }
}

/// The IO side: rate cache, network, database writes, notifications.
final class ForeignCurrencyService {
  static let shared = ForeignCurrencyService()

  /// The live market quote is refreshed at most this often (and on every return to the
  /// foreground). Before payday the converted value follows the market; the saved quote is the
  /// offline backup.
  static let latestMaxAge: TimeInterval = 5 * 60
  /// The "Rate updated" hint shows at most once an hour: the market moves all day.
  static let rateHintMinInterval: TimeInterval = 60 * 60
  private static let lastRateHintKey = "fxLastRateHintAt"

  /// Currencies offered first in the picker. The full list is the provider's (`allCurrencies`).
  static let commonCurrencies = ["USD", "EUR", "GBP"]
  /// Frankfurter's ECB set (the fallback must cover every offered pair). Built in, so the picker
  /// works offline.
  static let allCurrencies = [
    "AUD", "BGN", "BRL", "CAD", "CHF", "CNY", "CZK", "DKK", "EUR", "GBP", "HKD", "HUF", "IDR",
    "ILS", "INR", "ISK", "JPY", "KRW", "MXN", "MYR", "NOK", "NZD", "PHP", "PLN", "RON", "SEK",
    "SGD", "THB", "TRY", "USD", "ZAR",
  ]

  private let provider: FxRateProvider
  private let db: DBHelper
  private let now: () -> Date
  private let calendar: Calendar
  private var isRunning = false

  init(
    provider: FxRateProvider = FallbackRateProvider(
      primary: AwesomeRateProvider(), fallback: FrankfurterRateProvider()),
    db: DBHelper = .shared,
    now: @escaping () -> Date = Date.init, calendar: Calendar = .current
  ) {
    self.provider = provider
    self.db = db
    self.now = now
    self.calendar = calendar
  }

  var appCurrency: String { AppConfig.currencyCode }

  /// Whether the app currency is one the provider can convert into.
  var isAvailable: Bool { Self.allCurrencies.contains(appCurrency) }

  // MARK: Cache (synchronous)

  func cachedLatest(for currency: String) -> FxQuote? {
    if let same = sameCurrencyQuote(currency, day: FxDay.string(from: now(), calendar: calendar)) { return same }
    return db.cachedFxRate(base: currency, quote: appCurrency, requested: "latest")?.quote
  }

  /// A past day's closing rate, if `historical(for:day:)` already saved it. Never the network.
  func cachedClose(for currency: String, day: String) -> FxQuote? {
    if let same = sameCurrencyQuote(currency, day: day) { return same }
    return db.cachedFxRate(base: currency, quote: appCurrency, requested: "close:" + day)?.quote
  }

  /// 1 = 1 for the app currency itself: a wallet in the main currency (2.0) converts at no rate.
  /// Nil for any other currency.
  func sameCurrencyQuote(_ currency: String, day: String) -> FxQuote? {
    guard currency.uppercased() == appCurrency.uppercased() else { return nil }
    return FxQuote(base: currency, quote: appCurrency, date: day, rateMicros: FxMath.microsPerUnit, source: .market)
  }

  // MARK: Network

  /// Newest rate for `currency` → app currency. Uses the cache unless it is older than
  /// `latestMaxAge` (5 minutes). Offline, it returns the saved quote however old: good enough to
  /// show a live value, never good enough to lock (see `lockableLatest`).
  @discardableResult
  func latest(for currency: String, force: Bool = false) async -> FxQuote? {
    let base = currency, quote = appCurrency
    if let same = sameCurrencyQuote(currency, day: FxDay.string(from: now(), calendar: calendar)) { return same }
    if !force, let cached = db.cachedFxRate(base: base, quote: quote, requested: "latest"),
      now().timeIntervalSince1970 - TimeInterval(cached.fetchedAt) < Self.latestMaxAge
    {
      return cached.quote
    }
    do {
      let fresh = try await provider.latest(base: base, quote: quote)
      db.storeFxRate(fresh, requested: "latest", fetchedAt: Int(now().timeIntervalSince1970))
      return fresh
    } catch {
      logWarning("[FX] latest \(base)->\(quote) failed: \(error)")
      return db.cachedFxRate(base: base, quote: quote, requested: "latest")?.quote
    }
  }

  /// A live quote that may freeze a payday row: fetched (or confirmed) within `latestMaxAge` and
  /// dated `payday` itself. A stale offline quote, or yesterday's ECB rate given by the fallback
  /// before the noon publication, returns nil, so the row stays live and locks on a later pass.
  func lockableLatest(for currency: String, payday: String) -> FxQuote? {
    guard let cached = db.cachedFxRate(base: currency, quote: appCurrency, requested: "latest"),
      now().timeIntervalSince1970 - TimeInterval(cached.fetchedAt) < Self.latestMaxAge,
      cached.quote.date == payday
    else { return nil }
    return cached.quote
  }

  /// The closing rate of `day` (the newest quote on or before it). Only past days are cached:
  /// today's "close" keeps moving. Cached under "close:<day>": the earlier build stored ECB
  /// answers under the bare day, and those must not be reused now that the market rate rules.
  func historical(for currency: String, day: String) async -> FxQuote? {
    let base = currency, quote = appCurrency
    if let same = sameCurrencyQuote(currency, day: day) { return same }
    let key = "close:" + day
    if let cached = db.cachedFxRate(base: base, quote: quote, requested: key) {
      return cached.quote
    }
    do {
      let answer = try await provider.historical(base: base, quote: quote, day: day)
      let today = FxDay.string(from: now(), calendar: calendar)
      if day < today {
        db.storeFxRate(answer, requested: key, fetchedAt: Int(now().timeIntervalSince1970))
      }
      return answer
    } catch {
      logWarning("[FX] historical \(base)->\(quote) \(day) failed: \(error)")
      return nil
    }
  }

  // MARK: The pass

  /// Locks every due row and moves every live row to the newest rate. Runs at launch, on return to
  /// the foreground, and after a foreign income is saved.
  func refresh(force: Bool = false) async {
    // During sync's first download the rows arrive in batches: repricing them (and remaking their
    // split transfers) would stamp newer edits over what is still on its way. The next launch or
    // return to the front runs the pass on the whole ledger.
    guard !LegacySyncState.isFirstDownloadRunning else { return }
    let rows: [FxRowPlanner.Row] = await MainActor.run {
      guard !isRunning else { return [] }
      isRunning = true
      // Split parts whose income is gone (left by older builds and one-sided deletes). Same gate
      // as the pass: never during a first download, only rows this login's phones move.
      WalletService.shared.repairOrphanSplitLegs(skipping: Self.groupRowsOfOthers(
        me: UIDUserDefaultsManager.shared.currentUserUID ?? "", db: db, foreignOnly: false))
      repairReceivedOnSplits()
      return pendingRows()
    }
    guard !rows.isEmpty else {
      await MainActor.run { isRunning = false }
      return
    }
    defer { Task { @MainActor in self.isRunning = false } }

    let today = FxDay.string(from: now(), calendar: calendar)
    let app = appCurrency
    var latestByCurrency: [String: FxQuote] = [:]
    for currency in Set(rows.map { $0.foreign.currency }) where currency != app {
      if let quote = await latest(for: currency, force: force) { latestByCurrency[currency] = quote }
    }
    var historicalByKey: [String: FxQuote] = [:]
    for row in rows where row.foreign.currency != app {
      let payday = FxDay.string(
        from: Date(timeIntervalSince1970: TimeInterval(row.dateTimestamp)), calendar: calendar)
      guard payday <= today else { continue }
      let key = "\(row.foreign.currency)|\(payday)"
      guard historicalByKey[key] == nil else { continue }
      if payday == today {
        // Payday, app open: lock with the live market rate right now, but only a fresh one dated
        // today. Otherwise nil: the row stays live and locks on the next pass with a real rate.
        historicalByKey[key] = lockableLatest(for: row.foreign.currency, payday: payday)
      } else if let answer = await historical(for: row.foreign.currency, day: payday) {
        // The app was closed on payday: that day's closing rate.
        historicalByKey[key] = answer
      }
    }

    let stamp = Int(now().timeIntervalSince1970)
    let changes = rows.compactMap { row -> FxRowPlanner.Change? in
      let payday = FxDay.string(
        from: Date(timeIntervalSince1970: TimeInterval(row.dateTimestamp)), calendar: calendar)
      return FxRowPlanner.plan(
        row: row, appCurrency: app, today: today,
        latest: latestByCurrency[row.foreign.currency],
        historical: historicalByKey["\(row.foreign.currency)|\(payday)"],
        now: stamp, calendar: calendar)
    }
    let rowsById = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let fresh = changes.filter { change in
      guard change.isLiveMove, let currency = rowsById[change.id]?.foreign.currency else { return true }
      return Self.rateMayReplace(
        lastAmountWriteMs: db.syncClockMs(table: "transactions", localTable: "Transactions",
                                          localId: change.id, field: "amount"),
        rateQuotedAt: latestByCurrency[currency].flatMap(quoteTime))
    }
    guard !fresh.isEmpty else { return }
    await MainActor.run { self.apply(fresh, read: rowsById, latest: latestByCurrency) }
  }

  /// Synced devices each fetch their own rate (real run, 2026-12-11): a device holding an older rate
  /// re-priced rows another device had just moved to a newer one, and the two kept overwriting each
  /// other. A live move is allowed only with a rate QUOTED after the row's amount last changed, on
  /// any device (the amount's sync clock). The amount written then used a rate quoted no later than
  /// that write, so a rate quoted before it can not be newer: a late fetch of an old quote (an ECB
  /// fallback dated yesterday, a stale market quote) is refused. A row with no clock is free to move.
  static func rateMayReplace(lastAmountWriteMs: Int64?, rateQuotedAt: Int?) -> Bool {
    guard let last = lastAmountWriteMs else { return true }
    guard let quoted = rateQuotedAt else { return false }
    return Int64(quoted) * 1000 > last
  }

  /// When a quote was made: the market's exact time, or an ECB day's local midnight.
  func quoteTime(_ quote: FxQuote) -> Int? {
    quote.quotedAt ?? FxDay.epoch(of: quote.date, calendar: calendar)
  }

  /// Foreign rows the pass may still change: live ones in another currency than the app's.
  private func pendingRows() -> [FxRowPlanner.Row] {
    let app = appCurrency
    // Amounts are written in `app`: only when that is the account's currency on every device.
    guard SyncedSettings.allowsAutomaticConversion(
      appCurrency: app, uid: UIDUserDefaultsManager.shared.currentUserUID, db: db) else {
      logWarning("[FX] App currency \(app) is not the account's: no automatic conversion")
      return []
    }
    let others = Self.groupRowsOfOthers(me: UIDUserDefaultsManager.shared.currentUserUID ?? "", db: db)
    let transactions = TransactionRepository(db: db).fetchAllTransactions()
    return transactions.compactMap { tx in
      guard let id = tx.id, !others.contains(id), let fx = tx.foreign, !fx.isLocked, fx.currency != app else {
        return nil
      }
      return FxRowPlanner.Row(id: id, dateTimestamp: tx.dateTimestamp, amount: tx.amount, foreign: fx)
    }
  }

  @MainActor
  private func apply(_ planned: [FxRowPlanner.Change], read: [Int: FxRowPlanner.Row], latest: [String: FxQuote]) {
    // The rates came over the network. A row the user (or sync) changed meanwhile, for one a final
    // value just typed, is left alone: the next pass reads it again.
    let current = db.fetchForeignAmounts()
    let changes = planned.filter { current[$0.id] == read[$0.id]?.foreign }
    var written: [Int] = []
    try? db.inTransaction {
      for change in changes
      where db.updateForeign(transactionId: change.id, foreign: change.foreign, amount: change.amount) {
        written.append(change.id)
      }
    }
    guard !written.isEmpty else { return }
    TransactionRepository.invalidateCache()
    // A split income's parts follow its new rate.
    WalletService.shared.resyncSplits(incomeIds: written)
    reconcileNotifications(for: written)
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)

    let moved = changes.filter { $0.isLiveMove && written.contains($0.id) }
    let lastHint = UserDefaults.standard.double(forKey: Self.lastRateHintKey)
    if let currency = moved.first?.foreign?.currency, let quote = latest[currency],
      now().timeIntervalSince1970 - lastHint >= Self.rateHintMinInterval
    {
      UserDefaults.standard.set(now().timeIntervalSince1970, forKey: Self.lastRateHintKey)
      NotificationCenter.default.post(
        name: .fxRateUpdated, object: nil,
        userInfo: ["message": Self.rateUpdatedMessage(quote)])
    }
  }

  /// One reconcile per series, not one per row: recurring reminders are month-bucketed per parent,
  /// and per-row cancel calls block bulk changes.
  func reconcileNotifications(for ids: [Int]) {
    let repo = TransactionRepository()
    var seenParents = Set<Int>()
    for id in ids {
      if let parent = repo.fetchTransaction(byId: id)?.parentTransactionId {
        guard seenParents.insert(parent).inserted else { continue }
      }
      repo.reconcileNotifications(forLocalId: id)
    }
  }

  /// A group row is repaired only on a phone that may edit it (the group owner, or the row's maker
  /// with "edit own"). Another member's phone would write a change the other phones refuse, and the
  /// owner's phones would put the old value back: the two would undo each other on every pass.
  /// The edit then syncs like any edit (field clocks, personal or group place). Personal rows: yes.
  static func mayRepair(
    transactionId: Int, db: DBHelper, requireRight: (GroupAction, String?) throws -> Void
  ) -> Bool {
    guard let row = db.queryRows(
      "SELECT shared_group_id, created_by_uid FROM Transactions WHERE id = ?;", [transactionId]).first
    else { return false }
    let groupId = row["shared_group_id"] as? String
    guard groupId != nil else { return true }
    return (try? requireRight(.edit(.transactions, createdBy: row["created_by_uid"] as? String), groupId)) != nil
  }

  /// Foreign group rows this login's phones leave alone in the automatic passes (rate moves, payday
  /// locks, received-amount repair). Each group row is moved by ONE person's phones: its maker's,
  /// or the owner's when the maker is no longer in the group. Before, every member's phone fetched
  /// its own rate and wrote it under its own name: the others were told "Julia edited" for rows
  /// Arthur made, and the other way around (Arthur 2026-12-17: 69 changes at once).
  static func groupRowsOfOthers(me: String, db: DBHelper, foreignOnly: Bool = true) -> Set<Int> {
    var groups: [String: FamilyGroup] = [:]
    var others = Set<Int>()
    for row in db.queryRows("""
      SELECT id, shared_group_id, created_by_uid FROM Transactions
       WHERE shared_group_id IS NOT NULL AND shared_group_id != ''\(foreignOnly ? " AND fx_currency IS NOT NULL" : "");
      """, []) {
      guard let id = row["id"] as? Int, let groupId = row["shared_group_id"] as? String else { continue }
      if groups[groupId] == nil, let group = GroupSpaceStore.load(groupId: groupId, db: db) { groups[groupId] = group }
      if !movesRates(me: me, maker: row["created_by_uid"] as? String, group: groups[groupId]) { others.insert(id) }
    }
    return others
  }

  /// The split incomes a series edit re-prices on this phone: every income except other members'
  /// group incomes, but always the edited series (the person changed it, so its parts follow).
  static func splitIncomesToResync(all: Set<Int>, editedId: Int, db: DBHelper, me: String) -> [Int] {
    let others = groupRowsOfOthers(me: me, db: db, foreignOnly: false)
    let series = Set(db.queryRows("""
      SELECT id FROM Transactions
       WHERE id = ? OR id = (SELECT parent_transaction_id FROM Transactions WHERE id = ?)
          OR parent_transaction_id = (SELECT COALESCE(parent_transaction_id, id) FROM Transactions WHERE id = ?);
      """, [editedId, editedId, editedId]).compactMap { $0["id"] as? Int })
    return all.filter { !others.contains($0) || series.contains($0) }.sorted()
  }

  /// Whether this login's phones move the rate of a group row made by `maker`.
  static func movesRates(me: String, maker: String?, group: FamilyGroup?) -> Bool {
    guard !me.isEmpty, let group else { return false }
    if let maker, !maker.isEmpty {
      if maker == me { return true }
      if group.activeMember(maker) != nil { return false }
    }
    return group.isOwner(me)
  }

  /// Runs `FxEditPlanner.repairReceivedOnSplit` (rows from TestFlight ≤ 58) and
  /// `repairMovedReceived` (another device moved the amount) on every pass. It is
  /// safe to repeat: a repaired row's rate is near the entry rate, so it is left alone. Every pass,
  /// not once: a row or its split may arrive by sync after the first pass. Same rule as the pass:
  /// amounts are written only in the account's own currency.
  @MainActor
  private func repairReceivedOnSplits() {
    let uid = UIDUserDefaultsManager.shared.currentUserUID
    let app = appCurrency
    guard SyncedSettings.allowsAutomaticConversion(appCurrency: app, uid: uid, db: db) else { return }
    let wallets = WalletService.shared
    let others = Self.groupRowsOfOthers(me: uid ?? "", db: db)
    var repaired: [Int] = []
    for (id, fx) in db.fetchForeignAmounts() where fx.isReceivedAmount && !others.contains(id) {
      let parts = wallets.splitParts(incomeId: id).map(\.sourceMinor)
      guard let amount = db.fetchSingleInt(
          "SELECT amount FROM Transactions WHERE id = ? AND (is_deleted IS NULL OR is_deleted = 0);",
          intBindings: [id]),
        let result = FxEditPlanner.repairReceivedOnSplit(
          foreign: fx, amount: amount, splitPartsMinor: parts, appCurrency: app)
          ?? FxEditPlanner.repairMovedReceived(foreign: fx, amount: amount, appCurrency: app),
        Self.mayRepair(transactionId: id, db: db, requireRight: wallets.requireRight),
        db.updateForeign(transactionId: id, foreign: result.foreign, amount: result.amount)
      else { continue }
      repaired.append(id)
    }
    guard !repaired.isEmpty else { return }
    logInfo("[FX] Repaired the amount received on \(repaired.count) income(s)")
    TransactionRepository.invalidateCache()
    wallets.resyncSplits(incomeIds: repaired)
    reconcileNotifications(for: repaired)
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
  }

  // MARK: Writes from the UI

  /// Saves an edit's conversion on one row and reconciles its notification.
  @MainActor
  func save(_ result: FxEditPlanner.Result, transactionId: Int) {
    db.updateForeign(transactionId: transactionId, foreign: result.foreign, amount: result.amount)
    TransactionRepository.invalidateCache()
    WalletService.shared.resyncSplits(incomeIds: [transactionId])
    reconcileNotifications(for: [transactionId])
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
  }

  // MARK: Text

  static func rateUpdatedMessage(_ quote: FxQuote) -> String {
    String(
      format: "fx.rateUpdated".localized,
      rateText(rateMicros: quote.rateMicros, currency: quote.base, appCurrency: quote.quote))
  }

  /// `US$ 1 = R$ 5,7651`
  static func rateText(rateMicros: Int, currency: String, appCurrency: String) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.locale = .autoupdatingCurrent
    formatter.currencyCode = appCurrency
    formatter.minimumFractionDigits = 4
    formatter.maximumFractionDigits = 4
    let rate = Decimal(rateMicros) / Decimal(FxMath.microsPerUnit)
    let right = formatter.string(from: NSDecimalNumber(decimal: rate)) ?? "\(rate)"
    return "\(symbol(for: currency)) 1 = \(right)"
  }

  static func symbol(for currency: String) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.locale = .autoupdatingCurrent
    formatter.currencyCode = currency
    return formatter.currencySymbol ?? currency
  }

  /// A foreign amount in the user's own number style: "US$ 5.000,00" in pt-BR, "$5,000.00" in
  /// en-US, with the currency's own decimal places. DISPLAY ONLY: nothing parses this text.
  static func format(amountMinor: Int, currency: String, locale: Locale = .autoupdatingCurrent) -> String {
    let digits = CurrencyUtils.fractionDigits(for: currency)
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.locale = locale
    formatter.currencyCode = currency
    formatter.minimumFractionDigits = digits
    formatter.maximumFractionDigits = digits
    let value = NSDecimalNumber(value: amountMinor).dividing(
      by: NSDecimalNumber(decimal: pow(10, digits)))
    return formatter.string(from: value) ?? "\(currency) \(value)"
  }

  /// "Market rate · 18:59" for a live quote, "ECB, 26/11" for the fallback.
  static func sourceText(_ quote: FxQuote) -> String {
    if quote.source == .market, let at = quote.quotedAt {
      return "fx.source.market".localized(dayAndTime(epoch: at))
    }
    return "fx.hint.ecb".localized(FxDay.epoch(of: quote.date).map { shortDate(epoch: $0) } ?? quote.date)
  }

  /// "hoje 08:30", "ontem 08:30", or "26/11 08:30" for an older quote.
  static func dayAndTime(epoch: Int) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(epoch))
    let calendar = Calendar.current
    let day = calendar.isDateInToday(date) ? "fx.day.today".localized
      : calendar.isDateInYesterday(date) ? "fx.day.yesterday".localized
      : shortDate(epoch: epoch)
    return day + " " + shortTime(epoch: epoch)
  }

  static func shortTime(epoch: Int) -> String {
    let formatter = DateFormatter()
    formatter.locale = .autoupdatingCurrent
    formatter.timeStyle = .short
    formatter.dateStyle = .none
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
  }

  /// Short date for rate labels: 26/11.
  static func shortDate(epoch: Int) -> String {
    let formatter = DateFormatter()
    formatter.locale = .autoupdatingCurrent
    formatter.setLocalizedDateFormatFromTemplate("ddMM")
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
  }
}
