//
//  LaunchRouteTests.swift
//  FinovaTests
//
//  Where the app opens after iOS ended it (or gave it a new scene). Build 55, 2026-12-15: a normal
//  home swipe, and 1-2 minutes later the app showed the splash and the login again.
//

import XCTest
@testable import Finova

final class LaunchRouteTests: XCTestCase {

    private func coldStart(savedUID: String? = "u1", firebaseUID: String = "u1", settings: Bool = true,
                           saved: Bool = true, faceID: Bool, faceIDAvailable: Bool = true) -> LaunchRoute {
        LaunchRoute.coldStart(savedUID: savedUID, firebaseUID: firebaseUID, hasSettingsOnThisInstall: settings,
                              isUserSaved: saved, biometricEnabled: faceID, faceIDAvailable: faceIDAvailable)
    }

    func testFaceIDOffOpensHomeAfterARestart() {
        XCTAssertEqual(coldStart(faceID: false), .home, "iOS ended the app; it is not a logout")
    }

    func testFaceIDOnStillAsksForFaceID() {
        XCTAssertEqual(coldStart(faceID: true), .faceID)
        XCTAssertEqual(coldStart(faceID: true, faceIDAvailable: false), .home, "as before: no Face ID on the phone")
    }

    func testTheLoginStaysWhenThisInstallDidNotKnowTheLogin() {
        XCTAssertEqual(coldStart(savedUID: nil, faceID: false), .login, "Logout clears the saved uid")
        XCTAssertEqual(coldStart(savedUID: "other", faceID: false), .login, "a different login")
        XCTAssertEqual(coldStart(settings: false, faceID: false), .login,
                       "a new install: the Firebase login came back from the keychain")
        XCTAssertEqual(coldStart(saved: false, faceID: false), .login, "the user is not saved on this phone")
    }

    func testANewSceneInALiveProcessOpensHomeAtOnce() {
        XCTAssertTrue(LaunchRoute.resumesHomeOnNewScene(
            homeShownInProcess: true, firebaseUID: "u1", savedUID: "u1", biometricEnabled: false))
        XCTAssertFalse(LaunchRoute.resumesHomeOnNewScene(
            homeShownInProcess: true, firebaseUID: "u1", savedUID: "u1", biometricEnabled: true),
            "Face ID on: the splash asks for it")
        XCTAssertFalse(LaunchRoute.resumesHomeOnNewScene(
            homeShownInProcess: false, firebaseUID: "u1", savedUID: "u1", biometricEnabled: false),
            "the first scene, or the login was showing")
        XCTAssertFalse(LaunchRoute.resumesHomeOnNewScene(
            homeShownInProcess: true, firebaseUID: nil, savedUID: "u1", biometricEnabled: false),
            "the Firebase login is gone")
        XCTAssertFalse(LaunchRoute.resumesHomeOnNewScene(
            homeShownInProcess: true, firebaseUID: "u2", savedUID: "u1", biometricEnabled: false))
    }

    func testAFlowControllerOpensHomeUnderAStillSplash() throws {
        let flow = AppFlowController()
        let nav = try XCTUnwrap(flow.resumeHomeFlow())
        XCTAssertEqual(nav.viewControllers.count, 2)
        let splash = try XCTUnwrap(nav.viewControllers.first as? SplashViewController)
        XCTAssertFalse(splash.decidesLaunch, "it must not decide again if it ever shows")
        XCTAssertTrue(nav.topViewController is DashboardViewController)
        XCTAssertTrue(AppFlowController.homeShownInProcess)
        flow.navigateToLogin()
        XCTAssertFalse(AppFlowController.homeShownInProcess, "after the login, a new scene starts from the splash")
    }
}

final class ProcessAgeTests: XCTestCase {
    func testTheProcessAgeIsTheKernelStartNotTheFirstUse() {
        let age = ProcessAge.seconds()
        XCTAssertGreaterThanOrEqual(age, 0)
        XCTAssertLessThan(ProcessAge.startedAt, Date().addingTimeInterval(1))
        XCTAssertEqual(ProcessAge.seconds(now: ProcessAge.startedAt.addingTimeInterval(90)), 90)
        XCTAssertTrue(ProcessAge.summary.hasPrefix("pid \(getpid()), up "))
    }
}
