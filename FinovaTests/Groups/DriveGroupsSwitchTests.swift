//
//  DriveGroupsSwitchTests.swift
//  FinovaTests
//
//  2026-12-15, Arthur: Family is iPhone-only in 2.0. Google Drive groups are hidden behind ONE
//  switch (`SyncPlace.driveGroupsEnabled`), OFF in every build, until Google verifies Nituva.
//

@testable import Finova
import XCTest

final class DriveGroupsSwitchTests: XCTestCase {

    func testDriveGroupsAreOffInEveryBuild() {
        XCTAssertFalse(SyncPlace.driveGroupsEnabled, "Turn on only when Google approves (one line)")
        XCTAssertFalse(SyncPlace.driveGroupsAvailable)
    }

    func testCreateGroupStartsOnICloud() {
        let vm = CreateGroupViewModel(currency: "BRL", canOwn: { true }, switchTo: { _ in true })
        XCTAssertEqual(vm.place, .icloud)
    }

    func testADriveInviteShowsANoteNotAJoin() {
        let alert = GroupsUI.driveGroupsUnavailableAlert()
        XCTAssertEqual(alert.title, "groups.invite.drive.unavailable.title".localized)
        XCTAssertEqual(alert.message, "groups.invite.drive.unavailable.message".localized)
        XCTAssertEqual(alert.actions.map(\.title), ["OK"], "Only OK: nothing joins")
    }

    func testTheNoteHasRealTextInBothLanguages() {
        for key in ["groups.invite.drive.unavailable.title", "groups.invite.drive.unavailable.message"] {
            for language in ["en", "pt-BR"] {
                let path = Bundle(for: SceneDelegate.self).path(forResource: language, ofType: "lproj")
                let bundle = path.flatMap(Bundle.init(path:))
                let text = bundle?.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertNotNil(text, "\(language) bundle")
                XCTAssertNotEqual(text, key, "\(key) has no \(language) text")
            }
        }
    }
}
