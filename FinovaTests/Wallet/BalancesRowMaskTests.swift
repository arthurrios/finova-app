//
//  BalancesRowMaskTests.swift
//  FinovaTests
//
//  The Balances rows (main balance, each currency, each wallet) hide their amounts when values are
//  hidden, like the total card above them; VoiceOver reads "value hidden", never the bullets.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class BalancesRowMaskTests: XCTestCase {
    func testShownMasksOnlyWhenHidden() {
        XCTAssertEqual(WalletText.shown("US$ 1.240,00", hidden: true), ValueMask.placeholder)
        XCTAssertEqual(WalletText.shown("US$ 1.240,00", hidden: false), "US$ 1.240,00")
    }

    func testMaskedRowIsReadAsHidden() {
        let row = WalletViews.row(
            icon: nil, title: "USD", subtitle: "USD",
            amount: WalletText.shown("US$ 1.240,00", hidden: true), chevron: true, action: {})
        let label = row.accessibilityLabel ?? ""
        XCTAssertTrue(label.contains(ValueMask.accessibilityLabel), label)
        XCTAssertFalse(label.contains(ValueMask.placeholder), label)
        XCTAssertFalse(label.contains("1.240"), label)
    }

    func testVisibleRowReadsTheAmount() {
        let row = WalletViews.row(
            icon: nil, title: "USD", subtitle: nil,
            amount: WalletText.shown("US$ 1.240,00", hidden: false), chevron: true, action: {})
        XCTAssertTrue(row.accessibilityLabel?.contains("1.240") ?? false)
    }
}
