//
//  BudgetCardProjectionTapTests.swift
//  FinovaTests
//
//  The "If fully used" block opens the explainer when tapped. The first build put the tap on the
//  balance block in the other corner by mistake, so the figure the user tapped did nothing.
//

import UIKit
import XCTest

@testable import Finova

final class BudgetCardProjectionTapTests: XCTestCase {

    private func view(_ id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for sub in root.subviews { if let hit = view(id, in: sub) { return hit } }
        return nil
    }

    private func taps(_ v: UIView?) -> [UITapGestureRecognizer] {
        (v?.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
    }

    func testTheTapIsOnTheIfFullyUsedBlock() {
        let card = BudgetCard()
        XCTAssertEqual(taps(view(BudgetCard.projectionBlockIdentifier, in: card)).count, 1)
    }

    func testTheBalanceBlockHasNoTap() {
        let card = BudgetCard()
        let balance = view(BudgetCard.balanceBlockIdentifier, in: card)
        XCTAssertNotNil(balance)
        XCTAssertTrue(taps(balance).isEmpty)
        XCTAssertEqual(balance?.isUserInteractionEnabled, false)
    }

    func testTappingTheBlockCallsTheHandler() {
        let card = BudgetCard()
        var called = 0
        card.onProjectionTapped = { called += 1 }
        let tap = taps(view(BudgetCard.projectionBlockIdentifier, in: card)).first
        XCTAssertNotNil(tap)
        // UIKit gives no public way to fire a recognizer; the selector is what it would call.
        card.perform(NSSelectorFromString("projectionBlockTapped"))
        XCTAssertEqual(called, 1)
    }
}
