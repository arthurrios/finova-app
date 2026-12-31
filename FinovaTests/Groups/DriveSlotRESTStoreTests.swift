//
//  DriveSlotRESTStoreTests.swift
//  FinovaTests
//
//  The web calls of the group slots: which version counts, who wrote it, and what is refused.
//

import XCTest
@testable import Finova

final class DriveSlotRESTStoreTests: XCTestCase {
    private var asked: [URLRequest] = []
    private var answers: [String: String] = [:]

    private func store(_ ids: [String]) -> DriveSlotRESTStore {
        DriveSlotRESTStore(ids: ids) { [unowned self] make in
            let request = try make("token")
            self.asked.append(request)
            let path = request.url!.path.replacingOccurrences(of: "/drive/v3/files/", with: "")
            guard let answer = self.answers[path] else { throw DriveSyncError.http(404, "not found") }
            return Data(answer.utf8)
        }
    }

    func testWriterIsTheOneOfTheNewestVersionAndIsAskedOnce() throws {
        answers["a"] = #"{"id":"a","trashed":false,"headRevisionId":"r2","appProperties":{"space":"s","person":"bruno"}}"#
        answers["a/revisions"] = #"{"revisions":[{"id":"r1","lastModifyingUser":{"permissionId":"ana"}},{"id":"r2","lastModifyingUser":{"permissionId":"bruno"}}]}"#
        let store = store(["a"])
        let wanted = [DriveSlot(id: "a", person: "bruno", revision: "r2", lastWriter: "bruno")]
        XCTAssertEqual(try store.slots(), wanted)
        XCTAssertEqual(try store.slots(), wanted)
        XCTAssertEqual(asked.filter { $0.url!.path.hasSuffix("/revisions") }.count, 1)
        XCTAssertEqual(asked[0].value(forHTTPHeaderField: "Authorization"), "Bearer token")
    }

    func testFreeSlotHasNoPersonAndNoWriter() throws {
        answers["a"] = #"{"id":"a","headRevisionId":"r1","appProperties":{"space":"s","person":""}}"#
        XCTAssertEqual(try store(["a"]).slots(), [DriveSlot(id: "a", person: nil, revision: "r1", lastWriter: nil)])
    }

    func testMissingOrTrashedSlotFailsInsteadOfShowingPartOfTheGroup() {
        answers["a"] = #"{"id":"a","headRevisionId":"r1","appProperties":{"space":"s"}}"#
        answers["b"] = #"{"id":"b","trashed":true,"headRevisionId":"r1","appProperties":{"space":"s"}}"#
        XCTAssertNoThrow(try store(["a"]).slots())
        for bad in ["b", "gone"] { XCTAssertThrowsError(try store(["a", bad]).slots(), bad) }
    }

    func testASlotAddedLaterIsReadAndAClosedOneDoesNotStopTheGroup() throws {
        answers["a"] = #"{"id":"a","headRevisionId":"r1","appProperties":{"person":"","more7":"g","more8":"h"}}"#
        answers["g"] = #"{"id":"g","headRevisionId":"r1","appProperties":{"person":""}}"#
        let store = store(["a"])
        var closed: Bool?
        store.onLaterSlotClosed = { closed = $0 }
        XCTAssertEqual(try store.slots().map(\.id), ["a", "g"])
        XCTAssertEqual(closed, true)
        answers["h"] = answers["g"]!.replacingOccurrences(of: "\"g\"", with: "\"h\"")
        XCTAssertEqual(try store.slots().map(\.id), ["a", "g", "h"])
        XCTAssertEqual(closed, false)
    }

    func testVersionsComeFromEveryPage() throws {
        var pages = [#"{"nextPageToken":"p2","revisions":[{"id":"r1"}]}"#, #"{"revisions":[{"id":"r2","lastModifyingUser":{"permissionId":"ana"}}]}"#]
        var urls: [URL] = []
        let store = DriveSlotRESTStore(ids: ["a"]) { make in
            urls.append(try make("t").url!)
            return Data(pages.removeFirst().utf8)
        }
        XCTAssertEqual(try store.revisions(slot: "a"), [.init(id: "r1", writer: nil), .init(id: "r2", writer: "ana")])
        XCTAssertTrue(urls[1].query!.contains("pageToken=p2"))
    }

    func testWriteReplacesTheContentAndReturnsTheNewVersion() throws {
        var sent: URLRequest?
        let store = DriveSlotRESTStore(ids: ["a"]) { make in
            sent = try make("t")
            return Data(#"{"id":"a","headRevisionId":"r9"}"#.utf8)
        }
        XCTAssertEqual(try store.write(slot: "a", data: Data("x".utf8)), "r9")
        XCTAssertEqual(sent?.httpMethod, "PATCH")
        XCTAssertEqual(sent?.url?.path, "/upload/drive/v3/files/a")
        XCTAssertEqual(sent?.httpBody, Data("x".utf8))
    }
}
