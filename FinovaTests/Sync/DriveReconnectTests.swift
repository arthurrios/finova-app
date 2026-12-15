//
//  DriveReconnectTests.swift
//  FinovaTests
//
//  2026-12-15: a member removed Nituva in their Google Account. The phone kept the cached Drive
//  scope, every Drive call answered 401, and the join screen said "check iCloud". A refused login
//  must ask Google again, and a Drive group's message must never name iCloud.
//

@testable import Finova
import XCTest

final class DriveReconnectTests: XCTestCase {
    private struct Other: Error {}

    func testOnlyARefusedLoginNeedsGoogleAgain() {
        XCTAssertTrue(DriveRESTClient.needsReconnect(DriveSyncError.http(401, "Invalid Credentials")))
        XCTAssertTrue(DriveRESTClient.needsReconnect(DriveSyncError.notConnected))
        XCTAssertTrue(DriveRESTClient.needsReconnect(NSError(domain: "org.openid.appauth.oauth_token", code: -10)),
                      "token refresh said invalid_grant")
        XCTAssertFalse(DriveRESTClient.needsReconnect(DriveSyncError.http(403, "storageQuotaExceeded")))
        XCTAssertFalse(DriveRESTClient.needsReconnect(DriveSyncError.http(403, "not shared")), "a folder not shared is not a login problem")
        XCTAssertFalse(DriveRESTClient.needsReconnect(DriveSyncError.http(500, "")))
        XCTAssertFalse(DriveRESTClient.needsReconnect(DriveSyncError.badFile("x")))
        XCTAssertFalse(DriveRESTClient.needsReconnect(NSError(domain: "org.openid.appauth.oauth_token", code: -2)))
        XCTAssertFalse(DriveRESTClient.needsReconnect(URLError(.notConnectedToInternet)))
    }

    func testARefusedLoginAsksGoogleOnceThenRunsAgain() throws {
        var runs = 0, asks = 0
        let result = try DriveRESTClient.retryingAfterReconnect({ () -> String in
            runs += 1
            if runs == 1 { throw DriveSyncError.http(401, "") }
            return "joined"
        }, reconnect: { asks += 1 })
        XCTAssertEqual(result, "joined")
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(asks, 1)
    }

    func testOtherErrorsDoNotAskGoogle() {
        var asks = 0
        XCTAssertThrowsError(try DriveRESTClient.retryingAfterReconnect({ throw DriveSyncError.http(500, "") },
                                                                        reconnect: { asks += 1 }))
        XCTAssertEqual(asks, 0)
    }

    func testASecondRefusalOrACancelStops() {
        var runs = 0, asks = 0
        XCTAssertThrowsError(try DriveRESTClient.retryingAfterReconnect({ runs += 1; throw DriveSyncError.http(401, "") },
                                                                        reconnect: { asks += 1 }))
        XCTAssertEqual(runs, 2, "never a loop")
        XCTAssertEqual(asks, 1)

        runs = 0
        XCTAssertThrowsError(try DriveRESTClient.retryingAfterReconnect({ runs += 1; throw DriveSyncError.http(401, "") },
                                                                        reconnect: { throw Other() })) { error in
            XCTAssertTrue(error is Other, "the user closed Google's sheet")
        }
        XCTAssertEqual(runs, 1)
    }

    func testADriveJoinMessageNeverNamesICloud() {
        let errors: [Error] = [DriveSyncError.http(401, ""), DriveSyncError.notConnected, DriveSyncError.http(404, ""),
                               DriveGroupError.folderNotReachable, Other()]
        for error in errors {
            let text = GroupJoinViewModel.message(for: error, isDrive: true)
            XCTAssertFalse(text.contains("iCloud"), "\(error): \(text)")
        }
        XCTAssertEqual(GroupJoinViewModel.message(for: DriveSyncError.http(401, ""), isDrive: true),
                       "groups.error.driveAccess".localized)
        XCTAssertEqual(GroupJoinViewModel.message(for: Other(), isDrive: true), "groups.join.error.drive".localized)
        XCTAssertEqual(GroupJoinViewModel.message(for: Other()), "groups.join.error.generic".localized, "iCloud groups keep their text")
    }

    func testAFailedDriveJoinShowsTheDriveText() {
        let invite = GroupInvite(groupName: "Casa", ownerName: "Ana",
                                 target: .drive(groupId: "g1", folderId: "f1", ownerCloudId: "o1"), accept: nil)
        let vm = GroupJoinViewModel(invite: invite, join: { throw DriveSyncError.http(401, "") }, countRows: { 0 })
        let failed = expectation(description: "failed")
        vm.onChange = { state in
            if case .failed(let text) = state {
                XCTAssertEqual(text, "groups.error.driveAccess".localized)
                failed.fulfill()
            }
        }
        vm.accept()
        wait(for: [failed], timeout: 5)
    }

    /// Cancel on Google's sheet during Join goes back to the invite, with no error text.
    func testClosingGoogleSheetOnJoinGoesBackToTheInvite() {
        let invite = GroupInvite(groupName: "Casa", ownerName: "Ana",
                                 target: .drive(groupId: "g1", folderId: "f1", ownerCloudId: "o1"), accept: nil)
        let vm = GroupJoinViewModel(invite: invite, join: { throw NSError(domain: "com.google.GIDSignIn", code: -5) },
                                    countRows: { 0 })
        let back = expectation(description: "back to invite")
        vm.onChange = { state in
            if case .failed = state { XCTFail("Cancel is not a failure") }
            if state == .invited { back.fulfill() }
        }
        vm.accept()
        wait(for: [back], timeout: 5)
        XCTAssertFalse(vm.isBusy)
    }

    /// 2026-12-15 hand test: Cancel on Google's sheet said "Check your connection and iCloud".
    func testClosingGoogleSheetIsNotAnICloudError() {
        let cancel = NSError(domain: "com.google.GIDSignIn", code: -5)
        XCTAssertTrue(GroupsUI.isGoogleSignInCancel(cancel))
        XCTAssertFalse(GroupsUI.isGoogleSignInCancel(NSError(domain: "com.google.GIDSignIn", code: -1)))
        XCTAssertFalse(GroupsUI.isGoogleSignInCancel(DriveSyncError.notConnected))
        XCTAssertEqual(GroupsUI.message(for: NSError(domain: "com.google.GIDSignIn", code: -1)),
                       "groups.error.driveAccess".localized)
    }

    func testAnOwnerActionRefusedByGoogleSaysDriveAccess() {
        XCTAssertEqual(GroupsUI.message(for: DriveSyncError.http(401, "")), "groups.error.driveAccess".localized)
        XCTAssertFalse("groups.join.error.drive".localized.contains("iCloud"))
    }

    // MARK: - Consent before full Drive access (lawyer: the text must match the `drive` scope)

    func testFullDriveConsentNamesTheScopeItsPurposeAndItsLimits() {
        let alert = DriveRESTClient.groupConsentAlert(onContinue: {}, onCancel: {})
        let title = alert.title ?? ""
        let message = alert.message ?? ""
        XCTAssertNotEqual(title, "groups.driveConsent.title", "the key must have a text")
        XCTAssertNotEqual(message, "groups.driveConsent.message")
        XCTAssertEqual(DriveRESTClient.groupScope, "https://www.googleapis.com/auth/drive",
                       "the text names full Drive access: change it if the scope changes")
        XCTAssertEqual(alert.actions.count, 2)
        XCTAssertEqual(alert.actions.first?.style, .cancel)
        XCTAssertEqual(alert.preferredAction?.title, "groups.driveConsent.continue".localized)
    }

    func testNotNowOnTheConsentCountsAsCancelOnGooglesSheet() {
        XCTAssertTrue(GroupsUI.isGoogleSignInCancel(DriveRESTClient.googleSheetCancelled),
                      "no error alert after Not now, like Cancel on Google's sheet")
    }

    func testBothLanguagesSayWholeDriveWhyGroupOnlyAndWhereDataStays() throws {
        let bundle = Bundle(for: DriveRESTClient.self)
        for (language, words) in [("en", ["whole Google Drive", "all the files", "share it with the people you invite",
                                           "only for the group's files", "does not read your other files", "stays in Google Drive"]),
                                  ("pt-BR", ["todo o seu Google Drive", "todos os arquivos", "compartilhá-la com as pessoas",
                                              "só para os arquivos do grupo", "não lê seus outros arquivos", "ficam no Google Drive"])] {
            let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"), language)
            let strings = try XCTUnwrap(Bundle(path: path))
            let text = strings.localizedString(forKey: "groups.driveConsent.title", value: nil, table: nil)
                + " " + strings.localizedString(forKey: "groups.driveConsent.message", value: nil, table: nil)
            for word in words { XCTAssertTrue(text.contains(word), "\(language) misses: \(word)") }
        }
    }
}
