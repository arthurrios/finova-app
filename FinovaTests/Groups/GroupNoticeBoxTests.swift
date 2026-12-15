//
//  GroupNoticeBoxTests.swift
//  FinovaTests
//

import CryptoKit
@testable import Finova
import XCTest

final class GroupNoticeBoxTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })

    func testABoxOpensWithItsKeyOnly() throws {
        let content = GroupNoticeContent(g: "G1", id: "n1", b: "Ana added Groceries, R$ 50,00 in Casa",
                                         d: [], r: ["transactions|t1"])
        let box = try GroupNoticeBox.seal(content, noticeKey: key)
        XCTAssertEqual(try GroupNoticeBox.open(box, noticeKey: key), content)
        let other = Data(repeating: 9, count: 32)
        XCTAssertThrowsError(try GroupNoticeBox.open(box, noticeKey: other))
    }

    func testEveryBoxHasTheSameLengthAsTheServerExpects() throws {
        let short = try GroupNoticeBox.seal(GroupNoticeContent(g: "G", id: "1", b: "x"), noticeKey: key)
        let long = try GroupNoticeBox.seal(GroupNoticeContent(g: "G", id: "1", b: String(repeating: "y", count: 900),
                                                              d: Array(repeating: "line", count: 50)), noticeKey: key)
        XCTAssertEqual(short.count, 2088, "functions/notice.js BOX_LENGTH")
        XCTAssertEqual(long.count, 2088)
        XCTAssertNotEqual(short, try GroupNoticeBox.seal(GroupNoticeContent(g: "G", id: "1", b: "x"), noticeKey: key),
                          "a new nonce each time")
    }

    func testTooMuchTextDropsLinesFirstThenCutsTheBody() throws {
        let lines = (1...80).map { "Ana added item number \($0), R$ 1.000,00 in Casa" }
        let content = GroupNoticeContent(g: "G1", id: "n1", b: "Ana changed 80 items in Casa", d: lines)
        let opened = try GroupNoticeBox.open(GroupNoticeBox.seal(content, noticeKey: key), noticeKey: key)
        XCTAssertEqual(opened.b, content.b, "the summary stays whole")
        XCTAssertLessThan(opened.d.count, 80)
        XCTAssertEqual(opened.d, Array(lines.prefix(opened.d.count)), "the first lines stay, in order")

        let huge = GroupNoticeContent(g: "G1", id: "n1", b: String(repeating: "é", count: 3000))
        let cut = try GroupNoticeBox.open(GroupNoticeBox.seal(huge, noticeKey: key), noticeKey: key)
        XCTAssertFalse(cut.b.isEmpty)
        XCTAssertLessThan(cut.b.count, 3000)
    }

    func testTheJoinSecretMatchesTheServer() {
        // functions/relay.js joinSecretFor: HMAC-SHA256(key, "wake-join") as lowercase hex.
        let expected = Data(HMAC<SHA256>.authenticationCode(for: Data("wake-join".utf8), using: SymmetricKey(data: key)))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(GroupNoticeBox.joinSecret(noticeKey: key), expected)
        XCTAssertEqual(GroupNoticeBox.sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testAWrongSizeKeyOrABoxOfAnotherLengthIsRefused() {
        XCTAssertThrowsError(try GroupNoticeBox.seal(GroupNoticeContent(g: "G", id: "1", b: "x"), noticeKey: Data(count: 16)))
        XCTAssertThrowsError(try GroupNoticeBox.open("abc", noticeKey: key))
    }
}

final class GroupNoticeSharedTests: XCTestCase {
    func testShownNoticesAreKeptForThreeDaysAndCapped() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        GroupNoticeShared.recordShown(id: "n1", rows: ["transactions|a"], file: file, now: now)
        GroupNoticeShared.recordShown(id: "n2", rows: ["transactions|b", "wallets|c"], file: file, now: now)
        XCTAssertEqual(GroupNoticeShared.shownRows(file: file, now: now), ["transactions|a", "transactions|b", "wallets|c"])
        XCTAssertEqual(GroupNoticeShared.shownRows(file: file, now: now.addingTimeInterval(GroupNoticeShared.shownMemory)), [],
                       "forgotten after three days")
        for i in 0..<(GroupNoticeShared.shownLimit + 5) {
            GroupNoticeShared.recordShown(id: "x\(i)", rows: ["r|\(i)"], file: file, now: now)
        }
        XCTAssertEqual(GroupNoticeShared.shown(file: file, now: now).count, GroupNoticeShared.shownLimit)
    }

    func testNoFileMeansNothingShown() {
        XCTAssertEqual(GroupNoticeShared.shownRows(file: nil), [])
        GroupNoticeShared.recordShown(id: "n", rows: ["a|b"], file: nil)
    }
}

final class GroupNoticeReportTests: XCTestCase {
    func testTheLogLineHasCountsAndCodesButNoToken() {
        let token = "fcmTokenOfPhoneB:APA91bXYZ"
        let body = Data("""
        {"result":{"sent":1,"failed":{"messaging/third-party-auth-error":2,"\(token)":1},"dead":[3]}}
        """.utf8)
        let line = GroupNoticeReport.line(call: "groupNotice", status: 200, body: body)
        XCTAssertEqual(line, "groupNotice answered 200 delivered 1 messaging/third-party-auth-error 2 other 1 gone 1")
        XCTAssertFalse(line.contains(token))
    }

    func testNoAnswerOrAnErrorBodyGivesOnlyTheStatus() {
        XCTAssertEqual(GroupNoticeReport.line(call: "groupNotice", status: 0, body: nil), "groupNotice answered 0")
        let error = Data(#"{"error":{"status":"PERMISSION_DENIED","message":"wrong proof"}}"#.utf8)
        XCTAssertEqual(GroupNoticeReport.line(call: "registerNoticeGroup", status: 403, body: error),
                       "registerNoticeGroup answered 403")
    }
}

final class GroupNoticePendingDeletesTests: XCTestCase {
    func testAPendingDeleteStaysUntilTheServerSaysGone() {
        let suite = "pending-deletes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pending = GroupNoticePendingDeletes(defaults: defaults)
        pending.add("G1")
        pending.add("G1")
        pending.add("G2")
        XCTAssertEqual(pending.ids, ["G1", "G2"], "once each")
        for status in [0, 403, 429, 500] {
            XCTAssertFalse(GroupNoticePendingDeletes.isFinished(status: status), "\(status): try again later")
        }
        XCTAssertTrue(GroupNoticePendingDeletes.isFinished(status: 200))
        XCTAssertTrue(GroupNoticePendingDeletes.isFinished(status: 404), "already gone")
        pending.remove("G1")
        XCTAssertEqual(pending.ids, ["G2"])
    }
}
