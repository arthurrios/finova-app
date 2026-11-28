//
//  DisplayDateFormatterTests.swift
//  FinovaTests
//
//  Shown dates follow the user's locale; pt-BR stays exactly as before ("dd/MM/yyyy").
//

import XCTest
@testable import Finova

final class DisplayDateFormatterTests: XCTestCase {
    /// 20 Dec 2026 at noon, so no time zone can move it to another day.
    private var date: Date {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 20; parts.hour = 12
        return Calendar(identifier: .gregorian).date(from: parts)!
    }

    func testFullDateFollowsTheLocale() {
        XCTAssertEqual(DateFormatter.displayDate(locale: Locale(identifier: "en_US")).string(from: date), "12/20/2026")
        XCTAssertEqual(DateFormatter.displayDate(locale: Locale(identifier: "pt_BR")).string(from: date), "20/12/2026")
    }

    func testDayMonthFollowsTheLocale() {
        XCTAssertEqual(DateFormatter.displayDayMonth(locale: Locale(identifier: "en_US")).string(from: date), "12/20")
        XCTAssertEqual(DateFormatter.displayDayMonth(locale: Locale(identifier: "pt_BR")).string(from: date), "20/12")
    }

    /// pt-BR output must not change: it matches the old fixed "dd/MM/yyyy" exactly.
    func testPortugueseMatchesTheOldFixedFormat() {
        let pt = DateFormatter.displayDate(locale: Locale(identifier: "pt_BR"))
        XCTAssertEqual(pt.string(from: date), DateFormatter.fullDateFormatter.string(from: date))
    }

    /// The read-back formatter stays fixed whatever the locale: typed dates still parse.
    func testReadBackFormatterIsUnchanged() {
        XCTAssertEqual(DateFormatter.fullDateFormatter.dateFormat, "dd/MM/yyyy")
        XCTAssertNotNil(DateFormatter.fullDateFormatter.date(from: "20/12/2026"))
    }
}
