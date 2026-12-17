//
//  GroupNoticeBoxTests.swift
//  FinovaTests
//

import CryptoKit
@testable import Finova
import XCTest

final class GroupNoticeBoxTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })

    func testThePushShowsEachChangeNotOnlyTheCount() throws {
        let one = GroupNoticeContent(g: "G1", id: "n1", b: "Ana added Market, R$ 50,00 in Casa")
        XCTAssertEqual(one.display.title, "")
        XCTAssertEqual(one.display.body, "Ana added Market, R$ 50,00 in Casa")

        let key = Data(repeating: 7, count: 32)
        let several = GroupNoticeContent(g: "G1", id: "n2", b: "Ana made 2 changes in Casa",
                                         d: ["Ana added Market, R$ 50,00", "Ana deleted Gym"])
        // Through a real box, as the extension gets it.
        let opened = try GroupNoticeBox.open(try GroupNoticeBox.seal(several, noticeKey: key), noticeKey: key)
        XCTAssertEqual(opened.display.title, "Ana made 2 changes in Casa")
        XCTAssertEqual(opened.display.body, "Ana added Market, R$ 50,00\nAna deleted Gym")
    }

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

    /// The box content as builds before 2026-12-17 read it (no t, n, w, e).
    private struct OldContent: Codable, Equatable {
        var v: Int
        var g: String
        var id: String
        var b: String
        var d: [String]
        var r: [String]
        var a: GroupNoticeAddress?
    }

    func testOldAndNewBuildsOpenEachOthersBoxes() throws {
        let stacked = GroupNoticeContent(g: "G1", id: "n1", b: "Ana made 32 changes in Casa",
                                         d: ["30 deleted · 2 edited", "Gym, R$ 90.00 · and 31 more"],
                                         r: ["transactions|t1"], t: 1_797_000_000, n: "Casa", w: "Ana made 32 changes",
                                         e: [GroupNoticeLine(k: "h", x: "DELETED (30)"),
                                             GroupNoticeLine(k: "e", x: "Gym, R$ 90.00", r: "transactions|t1")])
        // An old build opens a new box: it ignores the new fields and shows the summary over the
        // counts and the examples.
        let plain = try JSONEncoder().encode(stacked)
        let old = try JSONDecoder().decode(OldContent.self, from: plain)
        XCTAssertEqual(old, OldContent(v: 1, g: "G1", id: "n1", b: stacked.b, d: stacked.d, r: stacked.r, a: nil))

        // A new build opens an old box: no time, no stack; shown as before.
        let oldJSON = try JSONEncoder().encode(OldContent(v: 1, g: "G1", id: "n2", b: "Ana made 2 changes in Casa",
                                                          d: ["Ana added Gym", "Ana deleted Rent"], r: [], a: nil))
        XCTAssertFalse(String(decoding: oldJSON, as: UTF8.self).contains("\"t\""))
        let new = try JSONDecoder().decode(GroupNoticeContent.self, from: oldJSON)
        XCTAssertNil(new.t)
        XCTAssertNil(new.w)
        XCTAssertNil(new.e)
        XCTAssertEqual(new.shown(suffix: nil).title, "Ana made 2 changes in Casa")
        XCTAssertEqual(new.shown(suffix: nil).body, "Ana added Gym\nAna deleted Rent")
        XCTAssertNil(new.alertUserInfo["groupHeadline"])
        XCTAssertEqual(new.alertUserInfo["groupDetails"] as? [String], new.d)

        // Nil fields stay out of the JSON (the box has room for the text).
        let single = try JSONEncoder().encode(GroupNoticeContent(g: "G", id: "1", b: "x"))
        for key in ["\"t\"", "\"n\"", "\"w\"", "\"e\""] {
            XCTAssertFalse(String(decoding: single, as: UTF8.self).contains(key), key)
        }

        let opened = try GroupNoticeBox.open(GroupNoticeBox.seal(stacked, noticeKey: key), noticeKey: key)
        XCTAssertEqual(opened, stacked)
        XCTAssertEqual(opened.shown(suffix: "(today, 9:15 AM)").title, "Casa")
        XCTAssertEqual(opened.shown(suffix: "(today, 9:15 AM)").body,
                       "Ana made 32 changes (today, 9:15 AM)\n30 deleted · 2 edited\nGym, R$ 90.00 · and 31 more")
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

/// 2026-12-16: "added" reached the other phone only when the sender opened the app again. The call
/// that asks for the alert ran after the sync run ended, so iOS paused the app first.
final class GroupNoticeSendHoldTests: XCTestCase {
    func testTheAppStaysAwakeUntilTheAlertCallEnds() throws {
        var held = 0
        let keep = SendHold.take
        SendHold.take = { _ in
            held += 1
            return { held -= 1 }
        }
        defer { SendHold.take = keep }
        var waiting: [(Bool, Int) -> Void] = []
        let sender = GroupNoticeSender(defaults: UserDefaults(suiteName: "hold-\(UUID().uuidString)")!,
                                       transport: { _, _, done in waiting.append(done) })
        sender.send(groupId: "G1", notices: [GroupActivityNotice(groupId: "G1", memberUid: "a", body: "Ana added Pharmacy",
                                                                details: [])],
                    rows: [], noticeKey: Data(repeating: 7, count: 32), tokens: ["token-of-bruno-phone-0000"])
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(held, 1, "the call is still out: the app is held awake")
        waiting.removeFirst()(true, 200)
        XCTAssertEqual(held, 0, "answered: let go")
    }
}

final class GroupNoticePendingDeletesTests: XCTestCase {
    private final class Secrets: OwnerSecrets {
        var saved: [String: String] = [:]
        func secret(groupId: String) -> String? { saved[groupId] }
        func existing(groupId: String) -> String? { saved[groupId] }
        func remove(groupId: String) { saved[groupId] = nil }
    }

    /// Stands for the synced keychain: it outlives a sender (sign-out, reinstall, another phone).
    private final class Pending: GroupNoticePendingStore {
        var items: [String: GroupNoticePendingDelete] = [:]
        func all() -> [String: GroupNoticePendingDelete] { items }
        func save(_ entry: GroupNoticePendingDelete, groupId: String) { items[groupId] = entry }
        func remove(groupId: String) { items[groupId] = nil }
    }

    private final class Server {
        var calls: [[String: String]] = []
        var held: [(Bool, Int) -> Void] = []
        var status = 200
        var hold = false
        func call(_ name: String, _ data: [String: Any], _ done: @escaping (Bool, Int) -> Void) {
            XCTAssertEqual(name, "deleteNoticeGroup")
            calls.append(data.compactMapValues { $0 as? String })
            if hold { held.append(done) } else { done(status == 200, status) }
        }
    }

    private var defaults: UserDefaults!
    private var suite = ""
    private var secrets = Secrets()
    private let pending = Pending()
    private let server = Server()
    private let secret = String(repeating: "a", count: 64)
    private lazy var sender = makeSender()

    private func makeSender() -> GroupNoticeSender {
        GroupNoticeSender(defaults: defaults, ownerSecrets: secrets, pending: pending,
                          transport: { [server] in server.call($0, $1, $2) })
    }

    override func setUp() {
        suite = "pending-deletes-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        secrets.saved["G1"] = secret
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func settle(_ sender: GroupNoticeSender) {
        sender.waitForQueue()
        sender.waitForQueue()
    }

    func testAFailedDeleteKeepsTheEntryAndTheSecret() {
        for status in [0, 403, 404, 429, 500] {
            server.status = status
            sender.deleteOwner(groupId: "G1")
            settle(sender)
            XCTAssertEqual(pending.items["G1"]?.secret, secret, "\(status): try again later")
            XCTAssertNotNil(secrets.saved["G1"])
        }
        XCTAssertEqual(pending.items["G1"]?.tries, 4, "no answer (offline) does not use up a try")
    }

    func testTheServersOkEndsItAndDropsTheSecret() {
        server.status = 500
        sender.deleteOwner(groupId: "G1")
        settle(sender)
        server.status = 200
        sender.retryPendingDeletes()
        settle(sender)
        XCTAssertEqual(server.calls.count, 2)
        XCTAssertEqual(server.calls.last, ["groupId": "G1", "ownerSecret": secret])
        XCTAssertTrue(pending.items.isEmpty)
        XCTAssertNil(secrets.saved["G1"])
    }

    func testAccountDeletedOfflineThenTheAppOpensSignedOutAndTheRetryRuns() {
        server.status = 0  // offline
        sender.deleteOwner(groupId: "G1")
        settle(sender)
        XCTAssertNotNil(pending.items["G1"])

        // Account gone, app reinstalled or signed out: no defaults, no owner secret store, no groups.
        defaults.removePersistentDomain(forName: suite)
        secrets = Secrets()
        let relaunched = makeSender()
        server.status = 200
        relaunched.retryPendingDeletes()  // what AppDelegate does at launch, before any sign-in
        settle(relaunched)

        XCTAssertEqual(server.calls.last, ["groupId": "G1", "ownerSecret": secret], "the keychain entry carries the secret")
        XCTAssertTrue(pending.items.isEmpty)
    }

    func testOfflineLaunchesNeverUseUpTheTries() {
        server.status = 0
        sender.deleteOwner(groupId: "G1")
        for _ in 0..<(GroupNoticePendingDeletes.maxAttempts + 5) {
            sender.retryPendingDeletes()
            settle(sender)
        }
        XCTAssertEqual(pending.items["G1"]?.tries, 0)
    }

    func testNoSecondCallWhileOneIsOnItsWay() {
        server.hold = true
        sender.deleteOwner(groupId: "G1")
        settle(sender)
        sender.retryPendingDeletes()
        settle(sender)
        XCTAssertEqual(server.calls.count, 1)
        server.held.first?(true, 200)
        settle(sender)
        XCTAssertTrue(pending.items.isEmpty)
    }

    func testAGroupThisLoginNeverPutOnTheRelayHasNothingToDelete() {
        sender.deleteOwner(groupId: "G2")
        settle(sender)
        XCTAssertTrue(server.calls.isEmpty)
        XCTAssertTrue(pending.items.isEmpty)
    }

    func testItGivesUpAfterTheLastTry() {
        server.status = 403
        sender.deleteOwner(groupId: "G1")
        settle(sender)
        for _ in 0..<GroupNoticePendingDeletes.maxAttempts {
            sender.retryPendingDeletes()
            settle(sender)
        }
        XCTAssertEqual(server.calls.count, GroupNoticePendingDeletes.maxAttempts, "stops after the last refusal")
        XCTAssertTrue(pending.items.isEmpty, "a lasting refusal does not call forever")
    }
}
