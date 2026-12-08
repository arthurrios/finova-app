//
//  BudgetHistoryCurrencyTests.swift
//  FinovaTests
//
//  The budget history screen in a wallet currency (docs/plans/all-wallets-budget-tab-2.0.md step 1):
//  the amount axis and every status text use the screen's currency, and the main currency is still
//  the default, so the main history does not change.
//

import XCTest

@testable import Finova

final class BudgetHistoryCurrencyTests: XCTestCase {

    private func month(planned: Int, spent: Int) -> BudgetHistoryMonth {
        BudgetHistoryMonth(monthAnchor: 202_610, planned: planned, spent: spent, isCurrent: false)
    }

    func testAxisLabelUsesTheGivenCurrency() {
        let usd = BudgetChartStyle.axisLabel(150_000, currencyCode: "USD")
        XCTAssertTrue(usd.hasPrefix(ForeignCurrencyService.symbol(for: "USD")), usd)
        XCTAssertEqual(usd, 150_000.compactCurrencyString(in: "USD"))
        // Below a thousand the axis is symbol + whole number.
        XCTAssertEqual(
            BudgetChartStyle.axisLabel(50_000, currencyCode: "USD"),
            ForeignCurrencyService.symbol(for: "USD") + "500")
    }

    func testAxisLabelDefaultsToTheMainCurrency() {
        XCTAssertEqual(
            BudgetChartStyle.axisLabel(150_000),
            BudgetChartStyle.axisLabel(150_000, currencyCode: AppConfig.currencyCode))
    }

    func testStatusTextUsesTheGivenCurrency() {
        let left = BudgetHistoryViewModel.statusText(for: month(planned: 100_000, spent: 29_790), hidden: false, in: "USD")
        XCTAssertTrue(left.contains(70_210.currencyString(in: "USD")), left)
        let over = BudgetHistoryViewModel.statusText(for: month(planned: 100_000, spent: 110_000), hidden: false, in: "USD")
        XCTAssertTrue(over.contains(10_000.currencyString(in: "USD")), over)
        // Default: the main currency, as before.
        let main = BudgetHistoryViewModel.statusText(for: month(planned: 100_000, spent: 29_790), hidden: false)
        XCTAssertTrue(main.contains(70_210.currencyString), main)
    }

    func testAccessibilityValueUsesTheGivenCurrency() {
        let value = BudgetHistoryViewModel.accessibilityValue(
            for: month(planned: 100_000, spent: 29_790), hidden: false, in: "EUR")
        XCTAssertTrue(value.contains(29_790.currencyString(in: "EUR")), value)
        XCTAssertTrue(value.contains(100_000.currencyString(in: "EUR")), value)
    }

    func testSignedAmountKeepsTheMinusInTheGivenCurrency() {
        XCTAssertEqual((-1_234).maskedSignedCurrencyString(hidden: false, in: "USD"), "-" + 1_234.currencyString(in: "USD"))
        XCTAssertEqual((-1_234).maskedSignedCurrencyString(hidden: true, in: "USD"), ValueMask.placeholder)
    }

    /// Each currency remembers its own "saved since" month.
    func testSavingsStartIsRememberedPerCurrency() {
        let suite = "BudgetHistoryCurrencyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = LedgerScope(groupId: nil, localUid: "u1")
        final class Empty: BudgetHistoryReading {
            func history(in scope: LedgerScope, includeWholeMonth: Bool, asOf reference: Date) -> BudgetHistory { .empty }
            func expenses(in scope: LedgerScope) -> [Transaction] { [] }
        }
        let main = BudgetHistoryViewModel(ledgerScope: scope, service: Empty(), defaults: defaults)
        let usd = BudgetHistoryViewModel(ledgerScope: scope, service: Empty(), defaults: defaults, currencyCode: "USD")
        main.select(savingsStart: 202_601)
        XCTAssertEqual(main.savingsStart, 202_601)
        XCTAssertNil(usd.savingsStart)
        let usdAgain = BudgetHistoryViewModel(ledgerScope: scope, service: Empty(), defaults: defaults, currencyCode: "USD")
        XCTAssertNil(usdAgain.savingsStart)
        XCTAssertEqual(usd.currencyCode, "USD")
        XCTAssertNil(main.currencyCode)
    }

    // MARK: - Step 5: the shared chart style

    func testTapMapsToTheColumnUnderTheFinger() {
        let rect = CGRect(x: 40, y: 0, width: 300, height: 200)
        let anchors = [1, 2, 3]
        XCTAssertEqual(BudgetChartStyle.anchor(atX: 41, in: rect, anchors: anchors), 1)
        XCTAssertEqual(BudgetChartStyle.anchor(atX: 190, in: rect, anchors: anchors), 2)
        XCTAssertEqual(BudgetChartStyle.anchor(atX: 339, in: rect, anchors: anchors), 3)
        XCTAssertNil(BudgetChartStyle.anchor(atX: 10, in: rect, anchors: anchors), "left of the plot")
        XCTAssertNil(BudgetChartStyle.anchor(atX: 100, in: .zero, anchors: anchors), "not laid out yet")
    }
}
