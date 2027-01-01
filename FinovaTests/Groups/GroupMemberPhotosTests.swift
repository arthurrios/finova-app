//
//  GroupMemberPhotosTests.swift
//  FinovaTests
//
//  A member's profile photo in their own member row: when it is sent, kept, sent again and cleared.
//

import XCTest
@testable import Finova

final class GroupMemberPhotosTests: XCTestCase {
    private let me = "uid-me", groupId = "G1", phone = "0000000a"
    private let first = Data([1, 2, 3]), second = Data([4, 5, 6])
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var db: DBHelper!
    private var path: URL!
    private var row: String { GroupWire.memberRowUuid(groupId: groupId, uid: me) }

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaPhotos-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: phone)
        addMember(devices: "[\"\(phone)\"]")
    }

    override func tearDown() {
        db = nil
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        super.tearDown()
    }

    private func addMember(devices: String) {
        XCTAssertTrue(db.runStatement("""
            INSERT OR REPLACE INTO FamilyGroupMembers (uuid, shared_group_id, uid, name, role, permissions, device_ids, joined_at, user_id)
            VALUES (?, ?, ?, 'Ana', 'member', '', ?, 1, ?);
            """, [row, groupId, me, devices, me]))
    }

    private func publish(_ file: Data, after seconds: TimeInterval = 0) -> Bool {
        GroupMemberPhotos.publish(file, groupId: groupId, uid: me, db: db, now: start.addingTimeInterval(seconds),
                                  shrink: { $0 })
    }

    private var sent: Data? { GroupMemberPhotos.load(groupId: groupId, db: db)[me] }

    private func setPhoto(_ text: String?) {
        db.runStatement("UPDATE FamilyGroupMembers SET photo = ? WHERE uuid = ?;", [text, row])
    }

    func testSendsOnceAndAgainWhenThePhotoChanges() {
        XCTAssertTrue(publish(first))
        XCTAssertEqual(sent, first)
        XCTAssertFalse(publish(first))
        XCTAssertTrue(publish(second))
        XCTAssertEqual(sent, second)
    }

    /// A second phone of the same person, with an older photo file, must not replace the newer photo.
    func testKeepsThePhotoAnotherPhoneSent() {
        setPhoto(second.base64EncodedString())
        XCTAssertFalse(publish(first))
        XCTAssertFalse(publish(first, after: 90_000))
        XCTAssertEqual(sent, second)
    }

    /// An older app that puts "no photo" back must not start a loop.
    func testSendsAnErasedPhotoAgainAtMostOnceADay() {
        XCTAssertTrue(publish(first))
        setPhoto(nil)
        XCTAssertFalse(publish(first, after: 3_600))
        XCTAssertTrue(publish(first, after: GroupMemberPhotos.resendSeconds))
        XCTAssertEqual(sent, first)
    }

    func testAPhoneTheGroupDoesNotKnowWaits() {
        addMember(devices: "[\"0000000b\"]")
        XCTAssertFalse(publish(first))
        XCTAssertNil(sent)
    }

    func testAPhotoThatIsTooLargeIsNotSentAndNotRead() {
        let large = Data(count: GroupMemberPhotos.maxTextLength)
        XCTAssertFalse(publish(large))
        setPhoto(large.base64EncodedString())
        XCTAssertNil(sent)
    }

    func testForgetSendsAgainOnALaterJoin() {
        XCTAssertTrue(publish(first))
        setPhoto(nil)
        GroupMemberPhotos.forget(groupId: groupId, account: me, db: db)
        XCTAssertTrue(publish(first, after: 1))
    }

    func testRemovedMemberHasNoPhoto() {
        XCTAssertTrue(publish(first))
        db.runStatement("UPDATE FamilyGroupMembers SET is_removed = 1 WHERE uuid = ?;", [row])
        XCTAssertNil(sent)
        XCTAssertFalse(publish(second))
    }

  // MARK: - The row's line

  private func line(width: Double, height: Double = 67, name: Double = 22, date: Double = 40, tall: Double = 58)
    -> GroupMemberLine
  {
    .fitting(
      width: width, height: height, photo: 22, name: name, shortestName: 48, dot: 12, date: date, extras: 0,
      twoLineHeight: tall)
  }

  func testTheRowNeverCutsTheDate() {
    XCTAssertEqual(line(width: 130), .oneLine)
    XCTAssertEqual(line(width: 130, name: 200), .oneLine, "a long name is shortened")
    XCTAssertEqual(line(width: 63, date: 55), .twoLines, "small phone")
    XCTAssertEqual(line(width: 106, name: 34, date: 14), .oneLine, "recurring, with a badge: the whole name and the day")
    XCTAssertEqual(line(width: 90, date: 60, tall: 90), .photoAndDate, "large text in a fixed row")
    XCTAssertEqual(line(width: 63, date: 60, tall: 90), .dateOnly)
    XCTAssertEqual(line(width: 30, date: 60), .dateOnly, "no room at all: the plain day, as before")
  }
}
