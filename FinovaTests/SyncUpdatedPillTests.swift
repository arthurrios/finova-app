//
//  SyncUpdatedPillTests.swift
//  FinovaTests
//

import XCTest
@testable import Finova

final class SyncUpdatedPillTests: XCTestCase {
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

  func testNothingNewIsNotAnUpdate() {
    XCTAssertFalse(SyncController.showsAsUpdate([]))
    XCTAssertFalse(SyncController.showsAsUpdate([SyncRowKey(table: GroupWire.membersTable, id: "m")]))
    XCTAssertTrue(SyncController.showsAsUpdate([SyncRowKey(table: "transactions", id: "t")]))
  }

  func testTheMarkGoesAwayByItself() {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let pill = SyncUpdatedPill(hideAfter: 0.3)
    pill.install(in: window)
    XCTAssertFalse(pill.isShown)
    pill.show()
    XCTAssertTrue(pill.isShown)
    pass(0.6)
    XCTAssertFalse(pill.isShown)
  }
}
