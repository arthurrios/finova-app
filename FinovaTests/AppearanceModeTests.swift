//
//  AppearanceModeTests.swift
//  FinovaTests
//

import UIKit
import XCTest
@testable import Finova

final class AppearanceModeTests: XCTestCase {
    private var saved: Any?

    override func setUp() {
        super.setUp()
        saved = UserDefaults.standard.object(forKey: AppearanceMode.storageKey)
        UserDefaults.standard.removeObject(forKey: AppearanceMode.storageKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(saved, forKey: AppearanceMode.storageKey)
        super.tearDown()
    }

    func testDefaultFollowsThePhone() {
        XCTAssertEqual(AppearanceMode.current, .system)
        XCTAssertEqual(AppearanceMode.current.interfaceStyle, .unspecified)
    }

    func testUnknownValueFallsBackToSystem() {
        UserDefaults.standard.set("sepia", forKey: AppearanceMode.storageKey)
        XCTAssertEqual(AppearanceMode.current, .system)
    }

    func testChoiceIsSavedAndMapsToStyle() {
        AppearanceMode.current = .dark
        XCTAssertEqual(AppearanceMode.current, .dark)
        XCTAssertEqual(AppearanceMode.dark.interfaceStyle, .dark)
        AppearanceMode.current = .light
        XCTAssertEqual(AppearanceMode.current.interfaceStyle, .light)
    }
}
