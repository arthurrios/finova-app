//
//  AmountPlaceholderTests.swift
//  FinovaTests
//
//  Amount hints follow the locale; typed amounts still read the same in both locales.
//

import XCTest
@testable import Finova

final class AmountPlaceholderTests: XCTestCase {
    func testPlaceholderFollowsTheLocale() {
        XCTAssertEqual(String.zeroAmountPlaceholder(locale: Locale(identifier: "en_US")), "0.00")
        XCTAssertEqual(String.zeroAmountPlaceholder(locale: Locale(identifier: "pt_BR")), "0,00")
    }

    /// The provider fee a US user types ("0.9") reads as 0.9 %.
    func testFeeTypedWithAPointReads() {
        XCTAssertEqual(FxMath.feeBps(fromText: "0.9"), 90)
        XCTAssertEqual(FxMath.feeBps(fromText: "1.25 %"), 125)
    }

    /// The provider fee a Brazilian user types ("0,9") reads the same.
    func testFeeTypedWithACommaReads() {
        XCTAssertEqual(FxMath.feeBps(fromText: "0,9"), 90)
        XCTAssertEqual(FxMath.feeBps(fromText: "1,25 %"), 125)
    }

    /// A currency with no cents (JPY) gets a hint without decimals.
    func testPlaceholderUsesTheCurrencyDecimalPlaces() {
        XCTAssertEqual(String.zeroAmountPlaceholder(locale: Locale(identifier: "en_US"), fractionDigits: 0), "0")
        XCTAssertEqual(CurrencyUtils.fractionDigits(for: "JPY"), 0)
    }
}
