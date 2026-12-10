//
//  BudgetChartPercentLabelSnapshotTests.swift
//  FinovaTests
//
//  The percent over each bar, on the budget history chart and on "All wallets", at phone and iPad
//  widths, with 3- and 4-digit figures. The labels must never touch: each is drawn only where its
//  column has room for it.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs; the XCTAttachments are always produced.
//

import SwiftUI
import UIKit
import XCTest

@testable import Finova

@MainActor
final class BudgetChartPercentLabelSnapshotTests: XCTestCase {

    /// Chart widths: the screen less the card's outer (16pt) and inner (20pt) padding on each side.
    private let widths: [(String, CGFloat)] = [
        ("iphone-mini", 375 - 72), ("iphone-pro", 402 - 72), ("ipad", 834 - 72),
    ]

    private var current: Int { Date().monthAnchor }
    private func anchor(_ offset: Int) -> Int { Date().monthAnchor(offsetByMonths: offset) }

    // MARK: - Fit rule

    func testPercentFitsOnlyWhereTheColumnHasRoom() {
        let phoneTwelve = CGRect(x: 0, y: 0, width: 290, height: 170)
        XCTAssertFalse(BudgetChartStyle.percentLabelFits(112, in: phoneTwelve, columns: 12))
        XCTAssertTrue(BudgetChartStyle.percentLabelFits(112, in: phoneTwelve, columns: 6))
        XCTAssertFalse(BudgetChartStyle.percentLabelFits(1_250, in: phoneTwelve, columns: 9))
        XCTAssertTrue(BudgetChartStyle.percentLabelFits(1_250, in: CGRect(x: 0, y: 0, width: 720, height: 170), columns: 12))
        // Before the plot is measured nothing is drawn, so nothing can collide.
        XCTAssertFalse(BudgetChartStyle.percentLabelFits(5, in: .zero, columns: 1))
    }

    // MARK: - History chart

    /// Planned 1,000.00 each month; `percents` is what was spent, oldest first, the last one open.
    private func pastMonths(_ percents: [Int]) -> [BudgetHistoryMonth] {
        percents.enumerated().map { index, percent in
            let offset = index - (percents.count - 1)
            return BudgetHistoryMonth(
                monthAnchor: anchor(offset), planned: 100_000, spent: percent * 1_000, isCurrent: offset == 0)
        }
    }

    private func forecastMonths(_ percents: [Int]) -> [BudgetForecastFigures] {
        percents.enumerated().map { index, percent in
            BudgetForecastFigures(
                monthAnchor: anchor(index + 1), filter: .wholeMonth, planned: 100_000,
                inside: min(percent, 100) * 1_000, outside: max(percent - 100, 0) * 1_000)
        }
    }

    private func renderHistory(_ name: String, past: [Int], ahead: [Int] = []) {
        for (device, width) in widths {
            render("history-\(name)-\(device)", width: width) {
                BudgetHistoryChartView(
                    months: pastMonths(past), forecast: forecastMonths(ahead), selectedAnchor: current,
                    isValuesHidden: false, currencyCode: "BRL")
            }
        }
    }

    func testHistoryFourMonths() { renderHistory("4", past: [98, 112, 87, 64]) }
    func testHistoryFiveMonths() { renderHistory("5", past: [98, 112, 1_250, 134, 64]) }
    func testHistorySixMonths() { renderHistory("6", past: [98, 112, 134, 105, 187, 76]) }
    func testHistoryThreePlusForecast() {
        renderHistory("3+6", past: [112, 134, 76], ahead: [95, 110, 100, 90, 120, 100])
    }
    func testHistorySixPlusForecast() {
        renderHistory("6+6", past: [98, 112, 134, 105, 118, 76], ahead: [95, 110, 100, 90, 120, 100])
    }

    // MARK: - All wallets

    private func walletsMonths(past: [Int], ahead: [Int]) -> [AllCurrenciesMonth] {
        let rate = RateBook.Rate(rateMicros: 1_000_000, source: .sameCurrency)
        func month(_ offset: Int, _ percent: Int, forecast: Bool) -> AllCurrenciesMonth {
            AllCurrenciesMonth(
                monthAnchor: anchor(offset), isForecast: forecast, isCurrent: offset == 0,
                segments: [.init(currency: "BRL", usedOriginal: percent * 1_000, budgetOriginal: 100_000,
                                 usedMain: percent * 1_000, budgetMain: 100_000, rate: rate)],
                missing: [])
        }
        return past.enumerated().map { month($0.offset - (past.count - 1), $0.element, forecast: false) }
            + ahead.enumerated().map { month($0.offset + 1, $0.element, forecast: true) }
    }

    private func renderWallets(_ name: String, past: [Int], ahead: [Int] = []) {
        for (device, width) in widths {
            render("wallets-\(name)-\(device)", width: width) {
                AllCurrenciesBudgetChartView(
                    months: walletsMonths(past: past, ahead: ahead), pastCount: past.count,
                    selectedAnchor: current, isValuesHidden: false, mainCurrency: "BRL",
                    color: { _ in Colors.mainMagenta })
            }
        }
    }

    func testWalletsSixMonths() { renderWallets("6", past: [98, 112, 134, 105, 187, 76]) }
    func testWalletsSixPlusForecast() {
        renderWallets("6+6", past: [98, 112, 134, 105, 118, 76], ahead: [95, 110, 104, 90, 120, 160])
    }

    // MARK: - Rendering

    private func render<Chart: View>(_ name: String, width: CGFloat, @ViewBuilder chart: () -> Chart) {
        let content = chart()
            .frame(width: width, height: 210)
            .padding(20)
            .background(Color(Colors.gray100))
        let host = UIHostingController(rootView: content)
        let size = CGSize(width: width + 40, height: 250)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        // Several passes: the chart measures its plot on the first and draws the labels from it after.
        for _ in 0..<4 {
            host.view.setNeedsLayout()
            window.layoutIfNeeded()
            CATransaction.flush()
        }
        defer { window.isHidden = true }

        let image = UIGraphicsImageRenderer(size: size).image { context in
            window.layer.render(in: context.cgContext)
        }
        guard let data = image.pngData() else { return XCTFail("could not encode \(name)") }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        guard let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] else { return }
        XCTAssertNoThrow(try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")))
    }
}
