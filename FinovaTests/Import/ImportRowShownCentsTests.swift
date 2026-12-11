//
//  ImportRowShownCentsTests.swift
//  FinovaTests
//
//  A review row's sign and colour come from one number: the bank's sign, or the direction the
//  user picked (the sign question or "invert all"). Before, a flipped row kept the bank's sign.
//

import XCTest

@testable import Finova

final class ImportRowShownCentsTests: XCTestCase {
    func testNoChoiceKeepsTheBanksSign() {
        XCTAssertEqual(ImportRowCell.shownCents(-4_200, chosenType: nil), -4_200)
        XCTAssertEqual(ImportRowCell.shownCents(1_500, chosenType: nil), 1_500)
        XCTAssertEqual(ImportRowCell.shownCents(0, chosenType: nil), 0)
    }

    func testPickedIncomeIsPositiveAndGreen() {
        let cents = ImportRowCell.shownCents(-4_200, chosenType: .income)
        XCTAssertEqual(cents, 4_200)
        XCTAssertEqual(Colors.signedAmount(cents), Colors.mainGreen)
    }

    func testPickedExpenseIsNegativeAndRed() {
        let cents = ImportRowCell.shownCents(4_200, chosenType: .expense)
        XCTAssertEqual(cents, -4_200)
        XCTAssertEqual(Colors.signedAmount(cents), Colors.mainRed)
    }

    func testZeroStaysNeutral() {
        XCTAssertEqual(Colors.signedAmount(ImportRowCell.shownCents(0, chosenType: .expense)), Colors.gray700)
    }
}
