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
    private final class Secrets: OwnerSecrets {
        var saved: [String: String] = [:]
        func secret(groupId: String) -> String? { saved[groupId] }
        func existing(groupId: String) -> String? { saved[groupId] }
        func remove(groupId: String) { saved[groupId] = nil }
    }

    private final class Server {
        var calls: [String] = []
        var held: [(Bool, Int) -> Void] = []
        var status = 200
        var hold = false
        func call(_ name: String, _ data: [String: Any], _ done: @escaping (Bool, Int) -> Void) {
            calls.append(name)
            if hold { held.append(done) } else { done(status == 200, status) }
        }
    }

    private var defaults: UserDefaults!
    private var suite = ""
    private let secrets = Secrets()
    private let server = Server()
    private lazy var sender = GroupNoticeSender(defaults: defaults, ownerSecrets: secrets,
                                                transport: { [server] in server.call($0, $1, $2) })
    private var pending: GroupNoticePendingDeletes { GroupNoticePendingDeletes(defaults: defaults) }

    override func setUp() {
        suite = "pending-deletes-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        secrets.saved["G1"] = String(repeating: "a", count: 64)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func settle() {
        sender.waitForQueue()
        sender.waitForQueue()
    }

    func testAFailedDeleteKeepsTheEntryAndTheSecret() {
        for status in [0, 403, 404, 429, 500] {
            server.status = status
            sender.deleteOwner(groupId: "G1")
            settle()
            XCTAssertEqual(pending.ids, ["G1"], "\(status): try again later")
            XCTAssertNotNil(secrets.saved["G1"])
        }
    }

    func testTheServersOkEndsItAndDropsTheSecret() {
        server.status = 500
        sender.deleteOwner(groupId: "G1")
        settle()
        server.status = 200
        sender.retryPendingDeletes()
        settle()
        XCTAssertEqual(server.calls, ["deleteNoticeGroup", "deleteNoticeGroup"])
        XCTAssertEqual(pending.ids, [])
        XCTAssertNil(secrets.saved["G1"])
    }

    func testNoSecondCallWhileOneIsOnItsWay() {
        server.hold = true
        sender.deleteOwner(groupId: "G1")
        settle()
        sender.retryPendingDeletes()
        settle()
        XCTAssertEqual(server.calls.count, 1)
        server.held.first?(true, 200)
        settle()
        XCTAssertEqual(pending.ids, [])
    }

    func testNoSecretMeansNothingToDelete() {
        pending.add("G2")
        sender.retryPendingDeletes()
        settle()
        XCTAssertEqual(server.calls, [])
        XCTAssertEqual(pending.ids, [])
    }

    func testItGivesUpAfterTheLastTry() {
        server.status = 403
        sender.deleteOwner(groupId: "G1")
        settle()
        for _ in 0..<GroupNoticePendingDeletes.maxAttempts {
            sender.retryPendingDeletes()
            settle()
        }
        XCTAssertEqual(server.calls.count, GroupNoticePendingDeletes.maxAttempts)
        XCTAssertEqual(pending.ids, [], "a lasting refusal does not call forever")
    }
}
