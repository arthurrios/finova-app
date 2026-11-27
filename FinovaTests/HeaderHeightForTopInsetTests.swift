//
//  HeaderHeightForTopInsetTests.swift
//  FinovaTests
//
//  The dashboard header height for each top safe area. Insets that iPhones and iPads have today must
//  keep the heights they always had; only an iPhone Duo (0 outside, 82 inside) gets the new rule.
//

import XCTest

@testable import Finova

final class HeaderHeightForTopInsetTests: XCTestCase {
  func testPhonesAndTabletsKeepTheirHeight() {
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 20), 116)  // iPhone SE
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 24), 116)  // iPad
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 47), 116)  // notch iPhone
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 59), 136)  // Dynamic Island
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 62), 136)  // Dynamic Island Pro Max
  }

  func testDuoScreensAddContentHeightToTheInset() {
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 0), 77)  // Duo outer screen
    XCTAssertEqual(Metrics.headerHeight(forTopInset: 82), 159)  // Duo inner screen, full-screen mode
  }
}
