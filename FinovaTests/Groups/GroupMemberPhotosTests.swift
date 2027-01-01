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

  private func line(width: Double, date: Double = 14, icons: Double = 0, amount: Double? = nil) -> [Bool] {
    let line = GroupRowLine(width: width, photo: 22, date: date, icons: icons, amount: amount)
    return [line.showsPhoto, line.showsAmount]
  }

  func testTheRowNeverCutsTheDateOrTheForeignAmount() {
    XCTAssertEqual(line(width: 109), [true, false])
    XCTAssertEqual(line(width: 109, icons: 18, amount: 78), [true, false], "recurring, split and foreign: no cut amount")
    XCTAssertEqual(line(width: 180, icons: 18, amount: 78), [true, true])
    XCTAssertEqual(line(width: 63, date: 60), [false, false], "very large text: the date stays")
  }
}
