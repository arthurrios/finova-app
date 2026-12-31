//
//  DriveFilePickerTests.swift
//  FinovaTests
//
//  Google's file list: the request, the reply, the files that are still missing, and the memory that
//  tells "not picked" from "deleted".
//

import XCTest
@testable import Finova

final class DriveFilePickerTests: XCTestCase {
    private let request = DrivePickerRequest(clientId: "123-abc.apps.googleusercontent.com", fileIds: ["a", "b"],
                                             loginHint: "ana+x@gmail.com", state: "s1", verifier: "v")

    func testTheRequestShowsOnlyTheGroupsFilesAndAsksOnlyForThem() throws {
        let items = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["scope"], "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(query["file_ids"], "a,b")
        XCTAssertEqual(query["allow_multiple"], "true")
        XCTAssertEqual(query["trigger_onepick"], "true")
        XCTAssertEqual(query["prompt"], "consent")
        XCTAssertEqual(query["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertNil(query["include_granted_scopes"])
    }

    func testTheReplyNeedsOurStateACodeAndThePickedFiles() throws {
        func answer(_ query: String) -> Result<(code: String, picked: Set<String>), DriveFilePickError> {
            request.answer(from: URL(string: "x:/oauth2redirect?\(query)")!)
        }
        let good = try answer("state=s1&code=c&picked_file_ids=a,b").get()
        XCTAssertEqual(good.code, "c")
        XCTAssertEqual(good.picked, ["a", "b"])
        XCTAssertThrowsError(try answer("state=other&code=c&picked_file_ids=a").get()) { XCTAssertEqual($0 as? DriveFilePickError, .stateMismatch) }
        XCTAssertThrowsError(try answer("state=s1&error=access_denied").get()) { XCTAssertEqual($0 as? DriveFilePickError, .cancelled) }
        XCTAssertThrowsError(try answer("state=s1&code=c").get())
    }

    func testMissingFilesAreAskedAgainAndAPickWithNothingNewStops() throws {
        var asked: [[String]] = []
        try DriveFilePicker.pickAll(["a", "b", "c"]) { asked.append($0); return asked.count == 1 ? ["a", "c"] : ["b"] }
        XCTAssertEqual(asked, [["a", "b", "c"], ["b"]])
        XCTAssertThrowsError(try DriveFilePicker.pickAll(["a"]) { _ in ["other"] }) { XCTAssertEqual($0 as? DriveSlotError, .notAllPicked) }
    }

    // MARK: - "Not found": deleted, or not picked?

    private func access() -> DriveSlotAccess {
        let name = "slots-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return DriveSlotAccess(defaults: UserDefaults(suiteName: name)!)
    }

    func testNotFoundMeansGoneOnlyForTheLoginThatOpenedTheFiles() throws {
        let access = access()
        let gone: [String?] = [nil, nil], open: [String?] = ["ana", "ana"]
        XCTAssertThrowsError(try access.owner(gone, folder: "f", me: "bruno", fullDrive: false), "never opened: the files must be picked")
        XCTAssertTrue(access.needsPick("f"))
        XCTAssertEqual(try access.owner(open, folder: "f", me: "bruno", fullDrive: false), "ana")
        XCTAssertFalse(access.needsPick("f"))
        XCTAssertNil(try access.owner(gone, folder: "f", me: "bruno", fullDrive: false), "opened before, now closed: gone")
        XCTAssertThrowsError(try access.owner(gone, folder: "f", me: "carla", fullDrive: false), "another Google account")
        XCTAssertThrowsError(try access.owner(["ana", nil], folder: "f", me: "bruno", fullDrive: false), "part of the files")

        access.accessTakenBack()  // the person removed Nituva in their Google Account, then connected again
        XCTAssertThrowsError(try access.owner(gone, folder: "f", me: "bruno", fullDrive: false), "not gone: pick again")
    }

    /// An older login opens every file without a pick. That access ends one day; the pick must exist by then.
    func testAnOlderWholeDriveLoginMustPickTooButNotTheOwner() throws {
        let access = access()
        XCTAssertThrowsError(try access.owner(["ana"], folder: "f", me: "bruno", fullDrive: true))
        XCTAssertEqual(try access.owner(["ana"], folder: "f", me: "ana", fullDrive: true), "ana")
        access.noteOpened("g", me: "bruno")
        XCTAssertEqual(try access.owner(["ana"], folder: "g", me: "bruno", fullDrive: true), "ana")
    }
}
