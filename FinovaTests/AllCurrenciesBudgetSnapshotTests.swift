//
//  AllCurrenciesBudgetSnapshotTests.swift
//  FinovaTests
//
//  Renders "All wallets" (docs/plans/all-wallets-budget-tab-2.0.md step 6) in light, dark, with
//  values hidden, and with a projected month selected, from fixed figures, so the chart and the
//  per-currency card can be reviewed without a database or the network.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs; the XCTAttachments are always produced.
//

import SwiftUI
import UIKit
import XCTest

@testable import Finova

@MainActor
final class AllCurrenciesBudgetSnapshotTests: XCTestCase {

    private let width: CGFloat = 393

    private var current: Int { Date().monthAnchor }
    private func anchor(_ offset: Int) -> Int { Date().monthAnchor(offsetByMonths: offset) }

    private func history(_ figures: [Int: (Int?, Int)]) -> BudgetHistory {
        let anchors = (0..<13).reversed().map { anchor(-$0) }
        var totals: [Int: BudgetHistory.MonthTotal] = [:]
        for (offset, value) in figures { totals[anchor(offset)] = .init(budget: value.0, used: value.1) }
        return BudgetHistory(
            monthAnchors: anchors, currentAnchor: current, allocations: [], spentByCategory: [:], monthTotals: totals)
    }

    private func forecast(_ figures: [Int: (Int, Int)]) -> BudgetForecast {
        BudgetForecast(months: figures.keys.sorted().map { offset in
            let value = figures[offset]!
            return BudgetForecastMonth(
                monthAnchor: anchor(offset), allocations: [],
                summary: UnallocatedBudgetSummary(
                    monthDate: anchor(offset), totalBudget: value.0, totalAllocated: 0,
                    totalUsedInUnallocatedCategories: value.1),
                unallocatedSpending: [], closingBalance: nil, deferredCardSpending: 0, statementsDue: 0)
        })
    }

    /// The preview's figures: R$ every month, US$ from the third, Nov over plan.
    private func makeViewModel() -> AllCurrenciesBudgetViewModel {
        let brl = history([
            -5: (1_200_000, 1_090_000), -4: (1_200_000, 1_280_000), -3: (1_400_000, 1_180_000),
            -2: (1_400_000, 1_230_000), -1: (1_400_000, 1_560_000), 0: (1_400_000, 1_248_020),
        ])
        let usd = history([-3: (100_000, 40_000), -2: (100_000, 65_000), -1: (100_000, 80_000), 0: (100_000, 29_790)])
        let brlAhead = forecast([1: (1_400_000, 1_270_000), 2: (1_400_000, 1_330_000), 3: (1_400_000, 1_250_000),
                                 4: (1_400_000, 1_260_000), 5: (1_400_000, 1_240_000), 6: (1_400_000, 1_230_000)])
        let usdAhead = forecast([1: (100_000, 60_000), 2: (100_000, 64_000), 3: (100_000, 50_000),
                                 4: (100_000, 55_000), 5: (100_000, 48_000), 6: (100_000, 46_000)])
        let viewModel = AllCurrenciesBudgetViewModel(loader: AllCurrenciesBudgetLoader())
        let rates = RateBook(
            mainCurrency: "BRL", currentAnchor: current, today: ["USD": 5_420_000],
            closes: ["USD": [anchor(-1): 5_510_000, anchor(-2): 5_380_000, anchor(-3): 5_600_000]])
        let quote = FxQuote(base: "USD", quote: "BRL", date: "2026-12-08", rateMicros: 5_420_000,
                            source: .market, quotedAt: Int(Date().timeIntervalSince1970))
        viewModel.apply(
            histories: [
                CurrencyBudgetHistory(currency: "BRL", history: brl, forecast: brlAhead),
                CurrencyBudgetHistory(currency: "USD", history: usd, forecast: usdAhead),
            ],
            rates: rates, quotes: ["USD": quote])
        return viewModel
    }

    private func render(_ name: String, style: UIUserInterfaceStyle = .light, configure: (AllCurrenciesBudgetViewModel) -> Void = { _ in }) {
        let viewModel = makeViewModel()
        configure(viewModel)
        let host = UIHostingController(rootView: AllCurrenciesBudgetContentView(viewModel: viewModel))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 1_500))
        window.overrideUserInterfaceStyle = style
        window.backgroundColor = Colors.gray200
        window.rootViewController = host
        host.view.backgroundColor = Colors.gray200
        window.isHidden = false
        // Two layout passes draw SwiftUI and the chart. No run-loop spin: spinning lets the host app's
        // own launch (the splash picking the signed-in user) run in the middle of the suite and
        // change the current user under the tests that follow.
        window.layoutIfNeeded()
        host.view.setNeedsLayout()
        window.layoutIfNeeded()
        defer { window.isHidden = true }

        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { context in
            window.layer.render(in: context.cgContext)
        }
        guard let data = image.pngData() else { return XCTFail("could not encode \(name)") }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertFalse(viewModel.isEmpty)
        guard let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("all-wallets-\(name).png")
        XCTAssertNoThrow(try data.write(to: url))
    }

    func testRenderLight() {
        render("light")
    }

    func testRenderDark() {
        render("dark", style: .dark)
    }

    func testRenderValuesHidden() {
        let before = ValueVisibilityStore.shared.isHidden
        if !before { ValueVisibilityStore.shared.toggle() }
        defer { if ValueVisibilityStore.shared.isHidden != before { ValueVisibilityStore.shared.toggle() } }
        render("hidden")
    }

    func testRenderForecastMonthSelected() {
        render("forecast") { viewModel in
            viewModel.select(month: self.anchor(2))
            XCTAssertEqual(viewModel.selectedMonth?.isForecast, true)
        }
    }

    // MARK: - The view model

    func testViewModelPicksTheVisibleMonthsAndColors() {
        let viewModel = makeViewModel()
        XCTAssertEqual(viewModel.pastMonths.count, 6, "leading empty months trimmed")
        XCTAssertEqual(viewModel.forecastMonths.count, 6)
        XCTAssertEqual(viewModel.selectedMonth?.monthAnchor, current)
        XCTAssertEqual(viewModel.neighbour(by: 1), anchor(1))
        XCTAssertEqual(viewModel.color(for: "BRL"), Colors.mainMagenta)
        XCTAssertEqual(viewModel.color(for: "USD"), AllCurrenciesBudgetViewModel.palette[0])
        XCTAssertTrue(viewModel.money(100, approximate: true).hasPrefix("≈ ") || ValueMask.isActive)
        XCTAssertEqual(viewModel.rateLines.count, 1)
        var opened: (String, Int)?
        viewModel.onOpenCurrency = { opened = ($0, $1) }
        viewModel.onOpenCurrency?("USD", current)
        XCTAssertEqual(opened?.0, "USD")
    }
}
