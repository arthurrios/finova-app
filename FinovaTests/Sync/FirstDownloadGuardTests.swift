//
//  FirstDownloadGuardTests.swift
//  FinovaTests
//
//  While sync's first download runs, the passes that decide on the whole ledger wait
//  (LegacySyncState.isFirstDownloadRunning; real-device run 4, 2026-12-10).
//

import XCTest
@testable import Finova

final class FirstDownloadGuardTests: XCTestCase {
    private let key = LegacySyncState.firstDownloadRunningKey
    private var saved: Any?

    override func setUp() {
        super.setUp()
        saved = UserDefaults.standard.object(forKey: key)
    }

    override func tearDown() {
        UserDefaults.standard.set(saved, forKey: key)
        super.tearDown()
    }

    func testEveryGuardIsOffWhileTheFirstDownloadRuns() {
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(LegacySyncState.isFirstDownloadRunning)
        XCTAssertFalse(LegacySyncState.canRunHydratedOnlyPasses)
        XCTAssertFalse(LegacySyncState.canRunLocalRepairs)
        XCTAssertFalse(LegacySyncState.mayCreateStatements)
    }

    func testWalletTopUpWritesNothingWhileTheFirstDownloadRuns() {
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertEqual(WalletService.shared.topUpSeries(), 0)
    }

    func testFlagOffLeavesTheOldRulesAsTheyWere() {
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(LegacySyncState.isFirstDownloadRunning)
        XCTAssertEqual(LegacySyncState.canRunHydratedOnlyPasses,
                       LegacySyncState.neverSynced || LegacySyncState.isHydrated)
        XCTAssertEqual(LegacySyncState.canRunLocalRepairs,
                       LegacySyncState.isHydrated || !LegacySyncState.wasSyncEnabled)
    }
}
