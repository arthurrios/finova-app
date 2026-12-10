//
//  ImportFinishMonthTests.swift
//  FinovaTests
//
//  The month a finished import opens on, and the warning for statements older than the dashboard.
//

import XCTest
@testable import Finova

final class ImportFinishMonthTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int = 15) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = 12
        return Calendar.current.date(from: c)!
    }

    private var now: Date { date(2026, 12, 9) }

    func testThisMonthIsShown() {
        XCTAssertTrue(ImportReviewViewModel.dashboardShows(date(2026, 12, 1), now: now))
    }

    func testTwelveMonthsBackIsShown() {
        XCTAssertTrue(ImportReviewViewModel.dashboardShows(date(2025, 12, 1), now: now))
    }

    func testThirteenMonthsBackIsNotShown() {
        XCTAssertFalse(ImportReviewViewModel.dashboardShows(date(2025, 11, 30), now: now))
    }

    func testAStatementFrom2023IsNotShown() {
        XCTAssertFalse(ImportReviewViewModel.dashboardShows(date(2023, 5, 31), now: now))
    }

    func testTwoYearsAheadIsTheLastShownMonth() {
        XCTAssertTrue(ImportReviewViewModel.dashboardShows(date(2028, 12, 31), now: now))
        XCTAssertFalse(ImportReviewViewModel.dashboardShows(date(2029, 1, 1), now: now))
    }
}
