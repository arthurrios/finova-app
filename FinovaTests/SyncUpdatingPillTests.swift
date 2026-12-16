//
//  SyncUpdatingPillTests.swift
//  FinovaTests
//

import XCTest
@testable import Finova

final class SyncUpdatingPillTests: XCTestCase {
  private var window: UIWindow!
  private var pill: SyncUpdatingPill!

  override func setUp() {
    super.setUp()
    window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    pill = SyncUpdatingPill(showAfter: 0.2, hideAfter: 0.4)
    pill.install(in: window)
  }

  private func pass(_ seconds: TimeInterval) {
    let done = expectation(description: "time passed")
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.fulfill() }
    wait(for: [done], timeout: seconds + 2)
  }

  func testOnlyOpeningTheAppAsksForTheMark() {
    XCTAssertTrue(SyncController.opensTheApp("foreground"))
    XCTAssertTrue(SyncController.opensTheApp("past login"))
    for reason in ["local edit", "push", "poll", "plus"] {
      XCTAssertFalse(SyncController.opensTheApp(reason), reason)
    }
  }

  func testAShortRunShowsNothing() {
    pill.set(true)
    pill.set(false)
    pass(0.35)
    XCTAssertFalse(pill.isShown)
  }

  func testALongRunShowsTheMarkUntilItEnds() {
    pill.set(true)
    XCTAssertFalse(pill.isShown, "not at once")
    pass(0.3)
    XCTAssertTrue(pill.isShown)
    pill.set(false)
    XCTAssertFalse(pill.isShown)
  }

  func testAHungRunStopsBeingAnnounced() {
    pill.set(true)
    pass(0.9)
    XCTAssertFalse(pill.isShown)
  }
}
