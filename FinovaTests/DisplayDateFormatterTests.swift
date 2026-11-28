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
        let old = DateFormatter()
        old.locale = Locale(identifier: "en_US_POSIX")
        old.timeZone = TimeZone.current
        old.dateFormat = "dd/MM/yyyy"
        let field = DateFormatter.fullDate(locale: Locale(identifier: "pt_BR"))
        let shown = DateFormatter.displayDate(locale: Locale(identifier: "pt_BR"))
        var day = midnight(2026, 1, 1)
        for _ in 0..<365 {
            XCTAssertEqual(field.string(from: day), old.string(from: day))
            XCTAssertEqual(shown.string(from: day), old.string(from: day))
            XCTAssertEqual(field.date(from: old.string(from: day)), day)  // old text still reads back
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }
    }

    // MARK: Date fields (written and read back with the same formatter)

    /// A US user's date field "12/20/2026" saves 20 Dec 2026.
    func testUSFieldTextReadsBackAsTheSameDay() {
        let field = DateFormatter.fullDate(locale: Locale(identifier: "en_US"))
        XCTAssertEqual(field.date(from: "12/20/2026"), midnight(2026, 12, 20))
    }

    /// A Brazilian user's date field "20/12/2026" saves 20 Dec 2026, exactly as before.
    func testBrazilFieldTextReadsBackAsTheSameDay() {
        let field = DateFormatter.fullDate(locale: Locale(identifier: "pt_BR"))
        XCTAssertEqual(field.date(from: "20/12/2026"), midnight(2026, 12, 20))
    }

    /// Format then parse gives the same date back, in both locales, for every day of a year
    /// (catches any day/month swap, e.g. 1 Feb vs 2 Jan).
    func testRoundTripEveryDayOfAYearInBothLocales() {
        for id in ["en_US", "pt_BR"] {
            let field = DateFormatter.fullDate(locale: Locale(identifier: id))
            var day = midnight(2026, 1, 1)
            for _ in 0..<365 {
                XCTAssertEqual(field.date(from: field.string(from: day)), day, "\(id) \(field.string(from: day))")
                day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
            }
        }
    }

    /// Editing an existing transaction: its date goes into the field as text and comes back out
    /// on save. The saved day must not move, in either locale.
    func testEditedTransactionKeepsItsDateInBothLocales() {
        let saved = midnight(2026, 2, 1)  // 1 Feb: day and month differ, so a swap would show
        for id in ["en_US", "pt_BR"] {
            let field = DateFormatter.fullDate(locale: Locale(identifier: id))
            let shown = field.string(from: saved)
            XCTAssertEqual(field.date(from: shown), saved, "\(id) showed \(shown)")
        }
        XCTAssertEqual(DateFormatter.fullDate(locale: Locale(identifier: "en_US")).string(from: saved), "02/01/2026")
        XCTAssertEqual(DateFormatter.fullDate(locale: Locale(identifier: "pt_BR")).string(from: saved), "01/02/2026")
    }

    /// The app's own field formatter (current locale) round-trips too: the view and the view
    /// model both use it.
    func testAppFieldFormatterRoundTrips() {
        let day = midnight(2026, 12, 20)
        let text = DateFormatter.fullDateFormatter.string(from: day)
        XCTAssertEqual(DateFormatter.fullDateFormatter.date(from: text), day)
    }

    private func midnight(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var parts = DateComponents()
        parts.year = year; parts.month = month; parts.day = day
        return Calendar.current.date(from: parts)!
    }
}
