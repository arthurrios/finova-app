//
//  AllCurrenciesBudgetViewModel.swift
//  Finova
//
//  State for "All wallets" in the Budgets tab (docs/plans/all-wallets-budget-tab-2.0.md §6): every
//  currency's spending per month, in the main currency, with the selected month broken down.
//

import Combine
import Foundation
import UIKit

final class AllCurrenciesBudgetViewModel: ObservableObject {

    typealias Span = BudgetHistoryViewModel.Span

    @Published private(set) var summary: AllCurrenciesBudgetSummary = .empty
    @Published var range: Span = .sixMonths
    @Published var selectedAnchor: Int
    @Published private(set) var isValuesHidden: Bool = ValueMask.isActive
    /// Today's quote per foreign currency, for the rate line under the chart.
    @Published private(set) var quotes: [String: FxQuote] = [:]

    /// A tap on a currency row: open that currency on this month.
    var onOpenCurrency: ((String, Int) -> Void)?

    private let loader: AllCurrenciesBudgetLoader
    private let reference: () -> Date
    private var histories: [CurrencyBudgetHistory] = []
    private var totals: [Int: Int] = [:]
    private var colorOrder: [String] = []
    private var visibilityObservation: ValueVisibilityObservation?
    private var refreshTask: Task<Void, Never>?

    init(loader: AllCurrenciesBudgetLoader = AllCurrenciesBudgetLoader(), reference: @escaping () -> Date = Date.init) {
        self.loader = loader
        self.reference = reference
        self.selectedAnchor = reference().monthAnchor
        visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] hidden in
            self?.isValuesHidden = hidden
        }
    }

    deinit { refreshTask?.cancel() }

    var mainCurrency: String { loader.mainCurrency }

    /// The line above the month's big number: whose spending it is.
    func spentTitle(isForecast: Bool) -> String {
        guard let view = loader.view else {
            return (isForecast ? "budgetsTab.all.expected" : "budgetsTab.all.spent").localized
        }
        return (isForecast ? "walletView.expected" : "walletView.spent").localized(view.name)
    }

    /// Reads every currency, builds the chart from the rates already saved, then downloads today's
    /// rates and the missing month closes and builds it again.
    func load() {
        histories = loader.histories()
        totals = loader.totals()
        let cached = loader.cachedRates(for: histories)
        apply(rates: cached)
        refreshTask?.cancel()
        let histories = histories
        refreshTask = Task { [weak self, loader] in
            let fresh = await loader.refreshedRates(for: histories, from: cached)
            guard !Task.isCancelled, fresh != cached else { return }
            await MainActor.run { self?.apply(rates: fresh) }
        }
    }

    /// Builds the summary from fixed inputs. A seam for tests and snapshots.
    func apply(histories: [CurrencyBudgetHistory], rates: RateBook, quotes: [String: FxQuote] = [:]) {
        self.histories = histories
        summary = AllCurrenciesBudgetSummary(histories: histories, rates: rates, mainCurrency: rates.mainCurrency, totals: totals)
        self.quotes = quotes
        // The same colours as in the split form: the plans in the wallets' order, then the rest.
        let plans = PlanColors.keys(month: reference().monthAnchor).filter { $0 != summary.mainCurrency }
        colorOrder = plans + summary.currencies.filter { $0 != summary.mainCurrency && !plans.contains($0) }
        keepSelectionVisible()
    }

    private func apply(rates: RateBook) {
        var quotes: [String: FxQuote] = [:]
        for code in histories.map(\.currency) where code != loader.mainCurrency {
            if let quote = loader.todayQuote(for: code) { quotes[code] = quote }
        }
        apply(histories: histories, rates: rates, quotes: quotes)
    }

    // MARK: - Derived

    /// The past bars on screen: the chosen range, minus leading months with nothing in them.
    var pastMonths: [AllCurrenciesMonth] {
        let shown = summary.pastMonths.suffix(range.rawValue)
        return Array(shown.drop { $0.segments.isEmpty && !$0.isCurrent })
    }

    /// The projected bars. Empty when no month ahead has anything.
    var forecastMonths: [AllCurrenciesMonth] {
        let months = summary.forecastMonths
        return months.allSatisfy { $0.segments.isEmpty } ? [] : months
    }

    var visibleMonths: [AllCurrenciesMonth] { pastMonths + forecastMonths }

    var selectedMonth: AllCurrenciesMonth? {
        visibleMonths.first { $0.monthAnchor == selectedAnchor } ?? pastMonths.last
    }

    var offersLongerRange: Bool {
        summary.pastMonths.suffix(Span.twelveMonths.rawValue)
            .drop { $0.segments.isEmpty && !$0.isCurrent }.count > Span.sixMonths.rawValue
    }

    var isEmpty: Bool { summary.isEmpty }

    /// Currencies with figures but no rate at all: the banner names them.
    var missingRates: [String] { summary.missingRates }

    /// Some past month on screen is converted at today's rate, waiting for its close.
    var hasStandInRates: Bool {
        pastMonths.contains { $0.segments.contains { $0.rate.source == .todayForPast } }
    }

    /// The colour of a segment (by `BudgetKey`): the main currency magenta, the others from a fixed list.
    func color(for currency: String) -> UIColor {
        guard currency != summary.mainCurrency else { return Colors.mainMagenta }
        guard currency != BudgetKey.total else { return Colors.gray400 }
        let others = colorOrder
        let index = others.firstIndex(of: currency) ?? 0
        return Self.palette[index % Self.palette.count]
    }

    /// Checked against gray100 and gray200 (the card and the selected band) for contrast.
    static let palette: [UIColor] = [
        UIColor(hex: "#2A9DB0"),  // teal
        UIColor(hex: "#E8833A"),  // orange
        UIColor(hex: "#4F6BED"),  // blue
        UIColor(hex: "#1FA342"),  // green
    ]

    // MARK: - Actions

    func select(month anchor: Int) {
        guard visibleMonths.contains(where: { $0.monthAnchor == anchor }) else { return }
        selectedAnchor = anchor
    }

    func select(range newRange: Span) {
        range = newRange
        keepSelectionVisible()
    }

    func neighbour(by offset: Int) -> Int? {
        let anchors = visibleMonths.map(\.monthAnchor)
        guard let index = anchors.firstIndex(of: selectedMonth?.monthAnchor ?? selectedAnchor) else { return nil }
        let target = index + offset
        return anchors.indices.contains(target) ? anchors[target] : nil
    }

    private func keepSelectionVisible() {
        if !visibleMonths.contains(where: { $0.monthAnchor == selectedAnchor }) {
            selectedAnchor = summary.currentAnchor
        }
    }

    // MARK: - Texts

    /// "≈ R$ 14.094,82" when anything was converted.
    func money(_ amount: Int, approximate: Bool) -> String {
        let text = amount.maskedCurrencyString(hidden: isValuesHidden, in: summary.mainCurrency)
        return approximate && !isValuesHidden ? "≈ " + text : text
    }

    func plainMoney(_ amount: Int, _ currency: String) -> String {
        amount.maskedCurrencyString(hidden: isValuesHidden, in: currency)
    }

    /// "US$ 1 = R$ 5,4200 · Market rate · today 14:02", one per currency.
    var rateLines: [String] {
        quotes.keys.sorted().compactMap { code in
            guard let quote = quotes[code] else { return nil }
            return ForeignCurrencyService.rateText(
                rateMicros: quote.rateMicros, currency: code, appCurrency: summary.mainCurrency)
                + " · " + ForeignCurrencyService.sourceText(quote)
        }
    }

    static func symbol(_ currency: String) -> String { ForeignCurrencyService.symbol(for: currency) }

    /// A row's name: the main account's, a currency's symbol, "Carteiras em R$" for the main-currency wallets, a wallet's
    /// own name, or what is not in a wallet yet.
    static func label(_ id: String) -> String {
        if id == BudgetKey.total { return "allWallets.split.notInAWallet".localized }
        if id == WalletService.shared.mainCurrency { return WalletService.shared.mainAccountName }
        if BudgetKey.walletUuid(id) != nil { return WalletService.shared.planName(id) }
        return BudgetKey.isMainWallets(id)
            ? "wallet.balances.currencyGroup".localized(symbol(BudgetKey.currency(id))) : symbol(id)
    }

    /// "dezembro", "December": the month alone, as a sentence uses it.
    static func monthName(_ anchor: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMM")
        let name = formatter.string(from: Date.fromMonthAnchor(anchor))
        return Locale.autoupdatingCurrent.language.languageCode?.identifier == "en" ? name : name.lowercased()
    }
}
