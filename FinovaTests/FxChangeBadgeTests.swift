//
//  FxChangeBadgeTests.swift
//  FinovaTests
//
//  The foreign-income change badge uses the user's decimal mark.
//

import XCTest
@testable import Finova

final class FxChangeBadgeTests: XCTestCase {
    private let us = Locale(identifier: "en_US")
    private let br = Locale(identifier: "pt_BR")

    func testUSUsesAPoint() {
        XCTAssertEqual(FxMath.formatChange(tenths: 80, locale: us), "+8.0%")
        XCTAssertEqual(FxMath.formatChange(tenths: -23, locale: us), "\u{2212}2.3%")
        XCTAssertEqual(FxMath.formatChange(tenths: 0, locale: us), "0.0%")
    }

    func testBrazilUsesAComma() {
        XCTAssertEqual(FxMath.formatChange(tenths: 80, locale: br), "+8,0%")
        XCTAssertEqual(FxMath.formatChange(tenths: -23, locale: br), "\u{2212}2,3%")
        XCTAssertEqual(FxMath.formatChange(tenths: 0, locale: br), "0,0%")
    }

    /// Big changes keep every digit: 123.4% is 1234 tenths.
    func testLargeChangeKeepsAllDigits() {
        XCTAssertEqual(FxMath.formatChange(tenths: 1234, locale: br), "+123,4%")
    }

    /// VoiceOver reads the same number as the badge shows.
    func testVoiceOverNumberMatchesTheBadge() {
        XCTAssertEqual(FxMath.changeMagnitude(tenths: -23, locale: us), "2.3")
        XCTAssertEqual(FxMath.changeMagnitude(tenths: -23, locale: br), "2,3")
    }
}
