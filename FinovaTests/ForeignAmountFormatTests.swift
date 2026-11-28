//
//  ForeignAmountFormatTests.swift
//  FinovaTests
//
//  Foreign amounts use the user's own separators.
//

import XCTest
@testable import Finova

final class ForeignAmountFormatTests: XCTestCase {
    /// NumberFormatter puts a no-break space between symbol and digits; it reads as a space.
    private func text(_ minor: Int, _ currency: String, _ locale: String) -> String {
        ForeignCurrencyService.format(amountMinor: minor, currency: currency, locale: Locale(identifier: locale))
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testPortugueseUsesPortugueseSeparators() {
        XCTAssertEqual(text(500_000, "USD", "pt_BR"), "US$ 5.000,00")
    }

    func testEnglishUsesEnglishSeparators() {
        XCTAssertEqual(text(500_000, "USD", "en_US"), "$5,000.00")
        XCTAssertEqual(text(450_000, "EUR", "en_US"), "€4,500.00")
    }

    func testCurrencyWithoutCentsKeepsNoDecimals() {
        XCTAssertEqual(text(1_500, "JPY", "en_US"), "¥1,500")
    }
}
