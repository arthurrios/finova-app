//
//  FoldedCardMonthSwipeTests.swift
//  FinovaTests
//
//  Arthur (2026-12-12): with the card folded, a sideways swipe still pages the months. The slim bar
//  lets the carousel take the swipe, and a right swipe on a row is left to the carousel.
//

import XCTest

@testable import Finova

final class FoldedCardMonthSwipeTests: XCTestCase {
  private func carousel() -> MonthCarouselView {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    return MonthCarouselView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), collectionViewLayout: layout)
  }

  func testTheCarouselTakesASwipeThatStartsOnTheFoldedBar() {
    XCTAssertTrue(carousel().touchesShouldCancel(in: CollapsedCardBar()))
  }

  func testOtherControlsKeepTheirTouches() {
    XCTAssertFalse(carousel().touchesShouldCancel(in: UIButton()))
  }

  func testOnlyALeftSwipeOpensDeleteOnAClosedRow() {
    XCTAssertTrue(TransactionCell.swipeOpensDelete(velocity: CGPoint(x: -400, y: 10), rowOffset: 0))
    XCTAssertFalse(TransactionCell.swipeOpensDelete(velocity: CGPoint(x: 400, y: 10), rowOffset: 0),
                   "a right swipe goes to the carousel: the month before")
    XCTAssertFalse(TransactionCell.swipeOpensDelete(velocity: CGPoint(x: -10, y: 400), rowOffset: 0),
                   "a vertical drag scrolls the list")
  }

  func testARowPulledOpenCanBeSwipedClosed() {
    XCTAssertTrue(TransactionCell.swipeOpensDelete(velocity: CGPoint(x: 400, y: 0), rowOffset: -120))
  }
}
