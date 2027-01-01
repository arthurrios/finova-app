//
//  AllCurrenciesBudget.swift
//  Finova
//
//  "All wallets" in the Budgets tab (docs/plans/all-wallets-budget-tab-2.0.md §4.2, §5): every
//  currency's budget, month by month, converted to the main currency and stacked.
//
//  It only reads, converts and sums. Each currency's figures come from its own history reader: the
//  past from `BudgetHistory.wholeMonth` (the month card's figures), the months ahead from
//  `BudgetForecast.figures(for: .wholeMonth)`. No budget rule is copied here. Pure: no database, no
//  network, no `Date()`, so it is tested with fixed numbers.
//

import Foundation

/// One currency's budget history and forecast, as its own screen reads them.
struct CurrencyBudgetHistory {
    let currency: String
    let history: BudgetHistory
    let forecast: BudgetForecast
    /// The Budgets tab key (`BudgetKey`) when it is not the currency itself: the wallets in the
    /// main currency have a budget apart from the main one.
    var key: String? = nil

    var id: String { key ?? currency }
}

/// What the Budgets tab keys a budget by: a currency code, or the wallets in the main currency
/// (2.0: wallets in any currency). Those wallets keep their own budget in CurrencyBudgets under the
/// plain currency code, so only this screen layer needs the second key.
enum BudgetKey {
    static let walletsSuffix = "+wallets"

    static func mainWallets(_ mainCurrency: String) -> String { mainCurrency + walletsSuffix }
    static func isMainWallets(_ key: String) -> Bool { key.hasSuffix(walletsSuffix) }
    /// The currency a key's money is in.
    static func currency(_ key: String) -> String {
        isMainWallets(key) ? String(key.dropLast(walletsSuffix.count)) : key
    }
}

/// The rate each currency is converted at, per month (plan §5, Q1 = B).
struct RateBook: Equatable {

    enum Source: Equatable {
        /// The main currency: nothing to convert.
        case sameCurrency
        /// Today's rate: the open month and the months ahead.
        case today
        /// A past month's closing rate (its last day), saved forever.
        case monthClose
        /// A past month whose closing rate is not downloaded yet: today's rate stands in, shown "≈".
        case todayForPast
    }

    struct Rate: Equatable {
        /// Main currency per 1 unit of the foreign currency × 1,000,000.
        let rateMicros: Int
        let source: Source
    }

    let mainCurrency: String
    let currentAnchor: Int
    /// Today's rate per currency.
    var today: [String: Int]
    /// Closing rate per currency and past month.
    var closes: [String: [Int: Int]]

    init(mainCurrency: String, currentAnchor: Int, today: [String: Int] = [:], closes: [String: [Int: Int]] = [:]) {
        self.mainCurrency = mainCurrency
        self.currentAnchor = currentAnchor
        self.today = today
        self.closes = closes
    }

    /// Nil when there is no rate at all for that currency.
    func rate(for currency: String, month: Int) -> Rate? {
        if currency == mainCurrency { return Rate(rateMicros: FxMath.microsPerUnit, source: .sameCurrency) }
        if month >= currentAnchor { return today[currency].map { Rate(rateMicros: $0, source: .today) } }
        if let close = closes[currency]?[month] { return Rate(rateMicros: close, source: .monthClose) }
        return today[currency].map { Rate(rateMicros: $0, source: .todayForPast) }
    }

    /// The day whose close a past month is converted at: its last day, "yyyy-MM-dd".
    static func closeDay(of month: Int, calendar: Calendar = .current) -> String {
        let start = Date.fromMonthAnchor(month)
        let next = calendar.date(byAdding: .month, value: 1, to: start) ?? start
        let last = calendar.date(byAdding: .day, value: -1, to: next) ?? start
        return FxDay.string(from: last, calendar: calendar)
    }
}

/// One month of every currency, in the main currency.
struct AllCurrenciesMonth: Equatable, Identifiable {

    struct Segment: Equatable {
        let currency: String
        /// In the currency's own money.
        let usedOriginal: Int
        let budgetOriginal: Int
        /// Converted and rounded to whole main minor units.
        let usedMain: Int
        let budgetMain: Int
        let rate: RateBook.Rate
        /// `BudgetKey` when it is not the currency (the wallets in the main currency).
        var key: String? = nil

        var id: String { key ?? currency }
        var isConverted: Bool { rate.source != .sameCurrency }
        var percentUsed: Int? {
            budgetOriginal > 0 ? Int((Double(usedOriginal) / Double(budgetOriginal) * 100).rounded()) : nil
        }
    }

    let monthAnchor: Int
    /// A month ahead: its figures are the projection.
    let isForecast: Bool
    let isCurrent: Bool
    /// Main currency first, then the others A→Z. Only currencies with a budget or spending.
    let segments: [Segment]
    /// Currencies with a budget or spending this month but no rate: left out of the totals.
    let missing: [String]
    /// The `missing` currencies' figures in their own money. Their own line needs no rate.
    var unconverted: [OwnFigures] = []

    /// A currency's month in its own money, unconverted.
    struct OwnFigures: Equatable {
        let currency: String
        let used: Int
        let budget: Int
        var key: String? = nil

        var id: String { key ?? currency }
    }

    var id: Int { monthAnchor }

    /// The sum of the rounded segments, so the breakdown always adds up to the bar.
    var totalUsed: Int { segments.reduce(0) { $0 + $1.usedMain } }
    var totalBudget: Int { segments.reduce(0) { $0 + $1.budgetMain } }
    var hasPlan: Bool { totalBudget > 0 }
    var isOver: Bool { hasPlan && totalUsed > totalBudget }
    /// Some money was converted, so the totals are approximate ("≈").
    var isApproximate: Bool { segments.contains(where: \.isConverted) }
    var percentUsed: Int? {
        hasPlan ? Int((Double(totalUsed) / Double(totalBudget) * 100).rounded()) : nil
    }
    var isEmpty: Bool { segments.isEmpty && missing.isEmpty }

    /// By `BudgetKey` (a currency code, or the main-currency wallets).
    func segment(_ id: String) -> Segment? { segments.first { $0.id == id } }

    /// A currency's used and budget in its own money, whether or not it had a rate. Nil when it had
    /// nothing this month.
    func ownFigures(_ id: String) -> OwnFigures? {
        if let segment = segment(id) {
            return OwnFigures(
                currency: segment.currency, used: segment.usedOriginal, budget: segment.budgetOriginal, key: segment.key)
        }
        return unconverted.first { $0.id == id }
    }
}

struct AllCurrenciesBudgetSummary: Equatable {

    let mainCurrency: String
    let currentAnchor: Int
    /// The `BudgetKey`s in order: main first, then A→Z (the main-currency wallets right after it).
    let currencies: [String]
    /// Past months then months ahead, oldest first.
    let months: [AllCurrenciesMonth]

    static let empty = AllCurrenciesBudgetSummary(mainCurrency: "", currentAnchor: 0, currencies: [], months: [])

    var pastMonths: [AllCurrenciesMonth] { months.filter { !$0.isForecast } }
    var forecastMonths: [AllCurrenciesMonth] { months.filter(\.isForecast) }
    var isEmpty: Bool { months.allSatisfy { $0.segments.isEmpty } }
    func month(_ anchor: Int) -> AllCurrenciesMonth? { months.first { $0.monthAnchor == anchor } }

    /// Currencies left out of some month for want of a rate.
    var missingRates: [String] {
        currencies.filter { code in months.contains { $0.missing.contains(code) } }
    }

    init(mainCurrency: String, currentAnchor: Int, currencies: [String], months: [AllCurrenciesMonth]) {
        self.mainCurrency = mainCurrency
        self.currentAnchor = currentAnchor
        self.currencies = currencies
        self.months = months
    }

    /// - Parameters:
    ///   - histories: one per currency, as each currency's own screen reads it.
    ///   - rates: filled before, so this stays pure.
    ///   - totals: what the person set for every account together, by month. What no account has of it
    ///     yet is a segment of its own (`BudgetKey.total`), with nothing spent.
    init(
        histories: [CurrencyBudgetHistory], rates: RateBook, mainCurrency: String, totals: [Int: Int] = [:]
    ) {
        let ordered = histories.sorted { lhs, rhs in
            if (lhs.id == mainCurrency) != (rhs.id == mainCurrency) { return lhs.id == mainCurrency }
            return lhs.id < rhs.id
        }
        let current = rates.currentAnchor

        // The union of every currency's window, the newest `maximumWindowMonths`.
        let pastAnchors = Array(Set(ordered.flatMap(\.history.monthAnchors)).filter { $0 <= current }.sorted()
            .suffix(BudgetHistory.maximumWindowMonths))
        let aheadAnchors = Set(ordered.flatMap { $0.forecast.months.map(\.monthAnchor) }).filter { $0 > current }.sorted()

        func month(_ anchor: Int, isForecast: Bool) -> AllCurrenciesMonth {
            var segments: [AllCurrenciesMonth.Segment] = []
            var missing: [String] = []
            var unconverted: [AllCurrenciesMonth.OwnFigures] = []
            for item in ordered {
                let figures: (used: Int, budget: Int)?
                if isForecast {
                    figures = item.forecast.figures(for: .wholeMonth).first { $0.monthAnchor == anchor }
                        .map { ($0.expected, $0.planned) }
                } else {
                    figures = item.history.wholeMonth.month(anchor).map { ($0.spent, $0.planned) }
                }
                guard let figures, figures.used > 0 || figures.budget > 0 else { continue }
                guard let rate = rates.rate(for: item.currency, month: anchor) else {
                    missing.append(item.id)
                    unconverted.append(.init(currency: item.currency, used: figures.used, budget: figures.budget, key: item.key))
                    continue
                }
                segments.append(AllCurrenciesMonth.Segment(
                    currency: item.currency, usedOriginal: figures.used, budgetOriginal: figures.budget,
                    usedMain: Self.convert(figures.used, item.currency, rate, mainCurrency),
                    budgetMain: Self.convert(figures.budget, item.currency, rate, mainCurrency),
                    rate: rate, key: item.key))
            }
            let left = (totals[anchor] ?? 0) - segments.reduce(0) { $0 + $1.budgetMain }
            if left > 0 {
                segments.append(AllCurrenciesMonth.Segment(
                    currency: mainCurrency, usedOriginal: 0, budgetOriginal: left, usedMain: 0, budgetMain: left,
                    rate: RateBook.Rate(rateMicros: FxMath.microsPerUnit, source: .sameCurrency),
                    key: BudgetKey.total))
            }
            return AllCurrenciesMonth(
                monthAnchor: anchor, isForecast: isForecast, isCurrent: anchor == current,
                segments: segments, missing: missing, unconverted: unconverted)
        }

        self.init(
            mainCurrency: mainCurrency, currentAnchor: current,
            currencies: ordered.map(\.id) + (totals.isEmpty ? [] : [BudgetKey.total]),
            months: pastAnchors.map { month($0, isForecast: false) } + aheadAnchors.map { month($0, isForecast: true) })
    }

    /// No fee and no spread: this is a view, not a transfer.
    static func convert(_ amount: Int, _ currency: String, _ rate: RateBook.Rate, _ main: String) -> Int {
        guard rate.source != .sameCurrency, amount != 0 else { return amount }
        return FxConversion.convert(fxAmount: amount, currency: currency, rateMicros: rate.rateMicros, appCurrency: main)
    }
}
