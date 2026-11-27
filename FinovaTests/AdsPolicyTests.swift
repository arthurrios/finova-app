//
//  AdsPolicyTests.swift
//  FinovaTests
//
//  Ads (1.7.0): the rules for when an ad may show. Mirrors AdsPolicyTest.kt on Android.
//

import XCTest
@testable import Finova

final class AdsPolicyTests: XCTestCase {
    private let day: TimeInterval = 24 * 60 * 60
    private let on = AdsRemoteValues(enabled: true)
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testDefaultsFollowTheOneConstant() {
        XCTAssertEqual(AdsRemoteValues.defaults.enabled, adsEnabledByDefault)
        XCTAssertEqual(AdsRemoteValues.defaultsDictionary[AdsRemoteValues.keyEnabled] as? Bool, adsEnabledByDefault)
    }

    func testRemoteSwitchOffKeepsAdsOff() {
        let off = AdsRemoteValues(enabled: false)
        XCTAssertFalse(AdsPolicy.adsAllowed(
            remote: off, forced: false, firstLaunch: start, now: start.addingTimeInterval(100 * day)))
    }

    func testGraceDaysHoldAdsBackForNewInstalls() {
        XCTAssertFalse(AdsPolicy.adsAllowed(remote: on, forced: false, firstLaunch: start, now: start.addingTimeInterval(3 * day - 1)))
        XCTAssertTrue(AdsPolicy.adsAllowed(remote: on, forced: false, firstLaunch: start, now: start.addingTimeInterval(3 * day)))
        var noGrace = on
        noGrace.graceDays = 0
        XCTAssertTrue(AdsPolicy.adsAllowed(remote: noGrace, forced: false, firstLaunch: start, now: start))
    }

    func testForcedSkipsSwitchAndGrace() {
        XCTAssertTrue(AdsPolicy.adsAllowed(remote: AdsRemoteValues(enabled: false), forced: true, firstLaunch: start, now: start))
        var dashboardOff = on
        dashboardOff.dashboardEnabled = false
        XCTAssertTrue(AdsPolicy.placementAllowed(.dashboard, remote: dashboardOff, forced: true))
    }

    func testPlacementsFollowTheirSwitch() {
        var dashboardOff = on
        dashboardOff.dashboardEnabled = false
        XCTAssertFalse(AdsPolicy.placementAllowed(.dashboard, remote: dashboardOff, forced: false))
        XCTAssertTrue(AdsPolicy.placementAllowed(.settings, remote: dashboardOff, forced: false))
        var settingsOff = on
        settingsOff.settingsEnabled = false
        XCTAssertFalse(AdsPolicy.placementAllowed(.settings, remote: settingsOff, forced: false))
    }

    func testDashboardAdRowOnlyWithALoadedAdAndThreeRows() {
        XCTAssertNil(AdsPolicy.dashboardAdRow(transactionCount: 2, adLoaded: true))
        XCTAssertNil(AdsPolicy.dashboardAdRow(transactionCount: 10, adLoaded: false))
        XCTAssertEqual(AdsPolicy.dashboardAdRow(transactionCount: 3, adLoaded: true), 3)
    }

    func testRowsAfterTheAdMoveDownByOne() {
        XCTAssertEqual(AdsPolicy.transactionIndex(forRow: 2, adRow: nil), 2)
        XCTAssertEqual(AdsPolicy.transactionIndex(forRow: 2, adRow: 3), 2)
        XCTAssertNil(AdsPolicy.transactionIndex(forRow: 3, adRow: 3))
        XCTAssertEqual(AdsPolicy.transactionIndex(forRow: 4, adRow: 3), 3)
    }

    func testLoadedAdIsReusedForTheRefreshWindow() {
        XCTAssertTrue(AdsPolicy.needsReload(loadedAt: nil, now: start, refreshSeconds: 60))
        XCTAssertFalse(AdsPolicy.needsReload(loadedAt: start, now: start.addingTimeInterval(59), refreshSeconds: 60))
        XCTAssertTrue(AdsPolicy.needsReload(loadedAt: start, now: start.addingTimeInterval(60), refreshSeconds: 60))
    }

    func testAdFreeListMatchesTheSignedInUidOnly() {
        let list = " uidA , uidB,uidC "
        XCTAssertTrue(AdsPolicy.isAdFree(uid: "uidB", disabledUids: list))
        XCTAssertTrue(AdsPolicy.isAdFree(uid: "uidA", disabledUids: list))
        XCTAssertFalse(AdsPolicy.isAdFree(uid: "uidD", disabledUids: list))
        XCTAssertFalse(AdsPolicy.isAdFree(uid: "uid", disabledUids: list)) // no partial matches
        XCTAssertFalse(AdsPolicy.isAdFree(uid: nil, disabledUids: list))
        XCTAssertFalse(AdsPolicy.isAdFree(uid: "", disabledUids: ""))
        XCTAssertFalse(AdsPolicy.isAdFree(uid: "uidA", disabledUids: AdsRemoteValues.defaults.disabledUids))
        XCTAssertEqual(AdsRemoteValues.defaultsDictionary[AdsRemoteValues.keyDisabledUids] as? String, "")
    }
}
