//
//  InputPickerTextTests.swift
//  FinovaTests
//
//  The plain picker field (cards, days, brands) shares code with the old category wheel. A value
//  is shown as a category only when it IS one (a default or a live category of this user). Bug:
//  after categories became user data, every card name showed as "Unknown category".
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class InputPickerTextTests: XCTestCase {

    private func picker(_ values: [String]) -> Input {
        let input = Input(type: .picker(values: []), placeholder: "Select")
        input.updatePickerValues(values)
        return input
    }

    func testACardNameIsShownAsTheCardName() {
        let input = picker(["Nubank Roxinho", "Inter"])

        input.selectPickerValue(at: 0)
        XCTAssertEqual(input.textField.text, "Nubank Roxinho")
        XCTAssertNotEqual(input.textField.text, "categories.unknown".localized)

        XCTAssertEqual(input.pickerView(UIPickerView(), titleForRow: 1, forComponent: 0), "Inter",
                       "the wheel rows show the card name too")
    }

    func testPlainValuesAreNotCategories() {
        XCTAssertNil(Input.pickerCategory("Nubank Roxinho"))
        XCTAssertNil(Input.pickerCategory("15"))
        XCTAssertNil(Input.pickerCategory("custom_not-a-live-category"))
    }

    func testADefaultCategoryKeyIsStillShownByItsName() {
        let input = picker([BuiltInCategory.market.rawValue])

        input.selectPickerValue(at: 0)

        XCTAssertEqual(input.textField.text, TransactionCategory.market.displayName)
        XCTAssertEqual(Input.pickerCategory(BuiltInCategory.market.rawValue), .market)
    }
}
