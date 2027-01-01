//
//  AllCurrenciesBudgetTests.swift
//  FinovaTests
//
//  "All wallets" in the Budgets tab (docs/plans/all-wallets-budget-tab-2.0.md step 4): each currency
//  is converted at the right rate (past months at their closing rate, Q1 = B; the open month and the
//  projection at today's), segments are rounded and always add up to the bar, a currency without a
//  rate is left out, and the window is the union of every currency's.
//

import XCTest

@testable import Finova

final class AllCurrenciesBudgetTests: XCTestCase {

    /// December 2026 (anchors are the month's first second).
    private let current: Int = {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 15
        return Calendar.current.date(from: parts)!.monthAnchor
    }()
    private func anchor(_ offset: Int) -> Int {
        Date.fromMonthAnchor(current).monthAnchor(offsetByMonths: offset)
    }

    /// A whole-month history: `totals[offset] = (budget, used)`, window ending at `current`.
    private func history(_ totals: [Int: (Int?, Int)], window: Int = 13) -> BudgetHistory {
        let anchors = (0..<window).reversed().map { anchor(-$0) }
        var monthTotals: [Int: BudgetHistory.MonthTotal] = [:]
        for (offset, value) in totals { monthTotals[anchor(offset)] = .init(budget: value.0, used: value.1) }
        return BudgetHistory(
            monthAnchors: anchors, currentAnchor: current, allocations: [], spentByCategory: [:],
            monthTotals: monthTotals)
    }

    /// One month ahead with a budget and scheduled spending outside any allocation.
    private func forecast(_ months: [Int: (budget: Int, scheduled: Int)]) -> BudgetForecast {
        BudgetForecast(months: months.keys.sorted().map { offset in
            let value = months[offset]!
            let anchor = anchor(offset)
            return BudgetForecastMonth(
                monthAnchor: anchor, allocations: [],
                summary: UnallocatedBudgetSummary(
                    monthDate: anchor, totalBudget: value.budget, totalAllocated: 0,
                    totalUsedInUnallocatedCategories: value.scheduled),
                unallocatedSpending: [], closingBalance: nil, deferredCardSpending: 0, statementsDue: 0)
        })
    }

    private func item(_ code: String, _ history: BudgetHistory, _ forecast: BudgetForecast = .empty) -> CurrencyBudgetHistory {
        CurrencyBudgetHistory(currency: code, history: history, forecast: forecast)
    }

    // US$ 1 = R$ 5,00 today; R$ 5,20 at the close of last month.
    private var rates: RateBook {
        RateBook(mainCurrency: "BRL", currentAnchor: current, today: ["USD": 5_000_000],
                 closes: ["USD": [anchor(-1): 5_200_000]])
    }

    func testMainFirstThenOthersAToZ() {
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("USD", history([0: (1, 1)])), item("EUR", history([0: (1, 1)])),
                        item("BRL", history([0: (1, 1)]))],
            rates: RateBook(mainCurrency: "BRL", currentAnchor: current, today: ["USD": 1, "EUR": 1]),
            mainCurrency: "BRL")
        XCTAssertEqual(summary.currencies, ["BRL", "EUR", "USD"])
        XCTAssertEqual(summary.month(current)?.segments.map(\.currency), ["BRL", "EUR", "USD"])
    }

    func testWhatNoWalletHasOfTheTotalIsItsOwnSegment() {
        let histories = [item("BRL", history([0: (100_000, 20_000)])), item("USD", history([0: (10_000, 1_000)]))]
        let summary = AllCurrenciesBudgetSummary(
            histories: histories, rates: rates, mainCurrency: "BRL", totals: [current: 200_000, anchor(-1): 30_000])
        let month = summary.month(current)
        XCTAssertEqual(month?.segment(BudgetKey.total)?.budgetMain, 50_000)
        XCTAssertEqual(month?.totalBudget, 200_000)
        XCTAssertEqual(month?.totalUsed, 25_000)
        XCTAssertEqual(summary.month(anchor(-1))?.totalBudget, 30_000)
        XCTAssertEqual(summary.currencies.last, BudgetKey.total)
        // Parts above the total: nothing is left.
        let over = AllCurrenciesBudgetSummary(
            histories: histories, rates: rates, mainCurrency: "BRL", totals: [current: 120_000])
        XCTAssertNil(over.month(current)?.segment(BudgetKey.total))
        XCTAssertEqual(over.month(current)?.totalBudget, 150_000)
    }

    func testMainCurrencyWalletsAreTheirOwnSegmentAtOneToOne() {
        let key = BudgetKey.mainWallets("BRL")
        var wallets = item("BRL", history([0: (200_000, 50_000)]))
        wallets.key = key
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("USD", history([0: (100_000, 10_000)])), wallets, item("BRL", history([0: (1_000_000, 500_000)]))],
            rates: rates, mainCurrency: "BRL")

        XCTAssertEqual(summary.currencies, ["BRL", key, "USD"], "main, then the R$ wallets, then the others")
        let month = summary.month(current)
        let segment = month?.segment(key)
        XCTAssertEqual(segment?.currency, "BRL")
        XCTAssertEqual(segment?.rate.source, .sameCurrency)
        XCTAssertEqual(segment?.usedMain, 50_000, "never converted")
        XCTAssertEqual(month?.segment("BRL")?.usedMain, 500_000, "the main budget stays its own segment")
        XCTAssertEqual(month?.totalUsed, 500_000 + 50_000 + 50_000)
        XCTAssertEqual(month?.ownFigures(key)?.budget, 200_000)
        XCTAssertEqual(BudgetKey.currency(key), "BRL")
        XCTAssertEqual(BudgetKey.currency("USD"), "USD")
    }

    func testRatesPerMonth() {
        let summary = AllCurrenciesBudgetSummary(
            histories: [
                item("BRL", history([0: (1_000_000, 500_000), -1: (1_000_000, 900_000)])),
                item("USD", history([0: (100_000, 10_000), -1: (100_000, 50_000), -2: (100_000, 20_000)]),
                     forecast([1: (budget: 100_000, scheduled: 20_000)])),
            ],
            rates: rates, mainCurrency: "BRL")

        let now = summary.month(current)?.segment("USD")
        XCTAssertEqual(now?.rate.source, .today)
        XCTAssertEqual(now?.usedMain, 50_000, "US$ 100 × 5,00")
        XCTAssertEqual(now?.budgetMain, 500_000)

        let last = summary.month(anchor(-1))?.segment("USD")
        XCTAssertEqual(last?.rate.source, .monthClose, "a past month uses its closing rate")
        XCTAssertEqual(last?.usedMain, 260_000, "US$ 500 × 5,20")

        let older = summary.month(anchor(-2))?.segment("USD")
        XCTAssertEqual(older?.rate.source, .todayForPast, "no close saved yet: today's, shown ≈")
        XCTAssertEqual(older?.usedMain, 100_000)

        let ahead = summary.month(anchor(1))
        XCTAssertEqual(ahead?.isForecast, true)
        XCTAssertEqual(ahead?.segment("USD")?.rate.source, .today, "the projection uses today's rate")
        XCTAssertEqual(ahead?.segment("USD")?.usedMain, 100_000, "what is expected: US$ 200 scheduled × 5,00")
        XCTAssertEqual(ahead?.segment("USD")?.budgetMain, 500_000)

        let main = summary.month(current)?.segment("BRL")
        XCTAssertEqual(main?.rate.source, .sameCurrency)
        XCTAssertEqual(main?.usedMain, 500_000, "the main currency is never converted")
        XCTAssertEqual(summary.month(current)?.isApproximate, true)
    }

    func testSegmentsAreRoundedAndAddUpToTheBar() {
        // US$ 0,01 × 5,4321 = R$ 0,054321 → 5 centavos each, so a total of 3 segments is never 16.
        let odd = RateBook(mainCurrency: "BRL", currentAnchor: current, today: ["USD": 5_432_100, "EUR": 6_123_400])
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("BRL", history([0: (333, 111)])), item("USD", history([0: (777, 333)])),
                        item("EUR", history([0: (999, 101)]))],
            rates: odd, mainCurrency: "BRL")
        let month = summary.month(current)!
        XCTAssertEqual(month.totalUsed, month.segments.reduce(0) { $0 + $1.usedMain })
        XCTAssertEqual(month.totalBudget, month.segments.reduce(0) { $0 + $1.budgetMain })
        XCTAssertEqual(month.segment("USD")?.usedMain,
                       FxConversion.convert(fxAmount: 333, currency: "USD", rateMicros: 5_432_100, appCurrency: "BRL"))
    }

    func testMissingRateLeavesTheCurrencyOut() {
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("BRL", history([0: (100, 50)])), item("EUR", history([0: (100, 50)]))],
            rates: RateBook(mainCurrency: "BRL", currentAnchor: current), mainCurrency: "BRL")
        let month = summary.month(current)!
        XCTAssertEqual(month.segments.map(\.currency), ["BRL"])
        XCTAssertEqual(month.missing, ["EUR"])
        XCTAssertEqual(month.totalUsed, 50)
        XCTAssertEqual(summary.missingRates, ["EUR"])
        XCTAssertFalse(month.isApproximate)
    }

    /// The Budgets tab's currency row reads its own money: no rate is needed, so a currency left out
    /// of All for want of one still has its line.
    func testMissingRateKeepsTheCurrencysOwnFigures() {
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("BRL", history([0: (100, 50)])), item("USD", history([0: (130_000, 63_400)]))],
            rates: RateBook(mainCurrency: "BRL", currentAnchor: current), mainCurrency: "BRL")
        let month = summary.month(current)!
        XCTAssertNil(month.segment("USD"))
        XCTAssertEqual(month.ownFigures("USD"), .init(currency: "USD", used: 63_400, budget: 130_000))
        XCTAssertEqual(month.ownFigures("BRL"), .init(currency: "BRL", used: 50, budget: 100))
        XCTAssertNil(month.ownFigures("EUR"))
        XCTAssertEqual(month.totalUsed, 50, "still left out of the totals")
    }

    func testWindowIsTheUnionAndEmptyCurrenciesAddNothing() {
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("BRL", history([0: (100, 50)], window: 13)),
                        item("USD", history([-20: (100, 10)], window: 21))],
            rates: rates, mainCurrency: "BRL")
        XCTAssertEqual(summary.pastMonths.count, 21, "the longer window wins")
        XCTAssertEqual(summary.pastMonths.first?.monthAnchor, anchor(-20))
        XCTAssertEqual(summary.month(anchor(-20))?.segments.map(\.currency), ["USD"])
        XCTAssertEqual(summary.month(current)?.segments.map(\.currency), ["BRL"], "USD had nothing this month")
        XCTAssertTrue(summary.month(anchor(-5))?.segments.isEmpty ?? false)
    }

    func testSumsEqualEachCurrencysOwnTotals() {
        let brl = history([0: (1_400_000, 1_248_020), -1: (1_400_000, 1_500_000)])
        let usd = history([0: (100_000, 29_790), -1: (100_000, 80_000)])
        let summary = AllCurrenciesBudgetSummary(
            histories: [item("BRL", brl), item("USD", usd)], rates: rates, mainCurrency: "BRL")
        for offset in [0, -1] {
            let month = summary.month(anchor(offset))!
            XCTAssertEqual(month.segment("BRL")?.usedOriginal, brl.wholeMonth.month(anchor(offset))?.spent)
            XCTAssertEqual(month.segment("USD")?.usedOriginal, usd.wholeMonth.month(anchor(offset))?.spent)
            XCTAssertEqual(month.segment("USD")?.budgetOriginal, usd.wholeMonth.month(anchor(offset))?.planned)
        }
        XCTAssertEqual(summary.month(current)?.segment("USD")?.percentUsed, 30)
    }

    func testCloseDayIsTheMonthsLastDay() {
        XCTAssertEqual(RateBook.closeDay(of: Date.fromMonthAnchor(current).monthAnchor(offsetByMonths: -10)), "2026-02-28")
        XCTAssertEqual(RateBook.closeDay(of: current), "2026-12-31")
    }
}
