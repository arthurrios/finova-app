//
//  GroupPhotoRelayTests.swift
//  FinovaTests
//
//  A View only member's photo reaches the group through the owner's phone (Arthur, 2026-12-31), and
//  nothing else can come in that way.
//

import CryptoKit
import XCTest
@testable import Finova

final class GroupPhotoRelayTests: XCTestCase {
    private let groupId = "0A1B2C3D-0000-4000-8000-00000000CA5A"
    private let owner = "uid-ana", leoUid = "aB3dE5gH7jK9mN1pQ3sT5vW7xY9z"
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let noticeKey = Data(repeating: 7, count: 32)
    private let leoKey = P256.Signing.PrivateKey()
    private var paths: [URL] = []
    private var ana: DBHelper!  // the owner's phone
    private var leo: DBHelper!  // a View only member's phone
    /// Three parts of JPEG-like noise.
    private let photo = Data((0..<2_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 3) })

    override func setUp() {
        super.setUp()
        ana = phone("0000000a")
        leo = phone("0000000b")
    }

    override func tearDown() {
        ana = nil
        leo = nil
        for path in paths { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        super.tearDown()
    }

    private func phone(_ device: String) -> DBHelper {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoRelay-\(UUID().uuidString).sqlite")
        paths.append(path)
        let db = DBHelper(path: path, syncDeviceId: device)
        var group = FamilyGroup(id: groupId, name: "Casa", ownerUid: owner, ownerName: "Ana")
        group.members[0].deviceIds = ["0000000a"]
        var member = GroupMember(uid: leoUid, name: "Leo", joinedAt: start, deviceIds: ["0000000b"])
        member.permissions = .viewOnly
        group.members.append(member)
        XCTAssertTrue(GroupSpaceStore.save(group, db: db, account: owner))
        db.runStatement("UPDATE FamilyGroups SET notice_key = ? WHERE uuid = ?;", [noticeKey.base64EncodedString(), groupId])
        GroupNoticeData.setMyDeviceKey(GroupDeviceKeys.publicKeyText(leoKey), groupId: groupId, uid: leoUid, deviceId: "0000000b", db: db)
        return db
    }

    private func due(_ file: Data? = nil, after seconds: TimeInterval = 0) -> [GroupNoticePhotoPart] {
        GroupPhotoRelay.due(file ?? photo, groupId: groupId, uid: leoUid, db: leo, signing: leoKey,
                            now: start.addingTimeInterval(seconds), shrink: { file, _, _ in file })
    }

    /// Through the sealed box, as the push brings it.
    private func arrive(_ part: GroupNoticePhotoPart, account: String? = nil, after seconds: TimeInterval = 0) throws -> GroupNoticeData.AddressOutcome {
        let box = try GroupPhotoRelay.box(groupId: groupId, part: part, noticeKey: noticeKey)
        XCTAssertEqual(box.count, GroupNoticeBox.boxLength, "our relay takes one size only")
        return GroupNoticeData.acceptAddress(box: box, account: account ?? owner, db: ana, now: start.addingTimeInterval(seconds))
    }

    private func face(_ db: DBHelper) -> Data? { GroupMemberPhotos.load(groupId: groupId, db: db)[leoUid] }

    private func setPhoto(_ data: Data?, _ db: DBHelper) {
        db.runStatement("UPDATE FamilyGroupMembers SET photo = ? WHERE uid = ?;", [data?.base64EncodedString(), leoUid])
    }

    func testTheOwnersPhoneWritesThePhotoOnceAllPartsArrive() throws {
        let parts = due()
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(try arrive(parts[2]), .unchanged)
        XCTAssertEqual(try arrive(parts[0]), .unchanged)
        XCTAssertNil(face(ana))
        XCTAssertEqual(try arrive(parts[1]), .written(groupId: groupId))
        XCTAssertEqual(face(ana), photo)
        XCTAssertEqual(try arrive(parts[1]), .unchanged, "the same push again")
        XCTAssertEqual(GroupSpaceStore.load(groupId: groupId, db: ana)?.activeMember(leoUid)?.permissions, .viewOnly)
    }

    /// Apple may deliver only one push of each try: the tries still add up.
    func testOnePartPerTryIsEnough() throws {
        XCTAssertEqual(try arrive(due()[0]), .unchanged)
        XCTAssertTrue(due(after: 3_500).isEmpty, "not yet")
        XCTAssertEqual(try arrive(due(after: 3_600)[0], after: 3_600), .unchanged)
        XCTAssertEqual(try arrive(due(after: 7_200)[0], after: 7_200), .written(groupId: groupId))
        XCTAssertEqual(face(ana), photo)
    }

    func testStopsOnceThePhotoIsOnTheRowAndSendsANewOne() throws {
        XCTAssertFalse(due().isEmpty)
        setPhoto(photo, leo)
        XCTAssertTrue(due(after: 90_000).isEmpty)
        let new = Data(photo.reversed())
        let parts = due(new, after: 90_000)
        XCTAssertEqual(parts.count, 3)
        setPhoto(photo, ana)
        for part in parts { _ = try arrive(part, after: 90_000) }
        XCTAssertEqual(face(ana), new)
    }

    /// Sent while this member could still write, or by their other phone: nothing to do.
    func testAPhotoAlreadyOnTheRowStays() {
        setPhoto(Data([9]), leo)
        XCTAssertTrue(due().isEmpty)
        XCTAssertTrue(due(after: 90_000).isEmpty)
    }

    func testAPhoneTheGroupDoesNotKnowWaits() {
        leo.runStatement("UPDATE FamilyGroupMembers SET device_keys = NULL WHERE uid = ?;", [leoUid])
        XCTAssertTrue(due().isEmpty)
    }

    func testForgedOldOrForeignPartsAreRefused() throws {
        let part = due(Data([1, 2, 3]))[0]
        func refused(_ message: String, _ change: (inout GroupNoticePhotoPart) -> Void) throws {
            var bad = part
            change(&bad)
            XCTAssertEqual(try arrive(bad), .refused, message)
        }
        try refused("other bytes") { $0.x = "AAAA" }
        try refused("the owner's row") { $0.u = self.owner }
        try refused("a phone that is not theirs") { $0.d = "0000000a" }
        let other = GroupPhotoRelay.parts(Data([6]), groupId: groupId, uid: leoUid, device: "0000000b",
                                          key: P256.Signing.PrivateKey(), now: start)[0]
        XCTAssertEqual(try arrive(other), .refused, "signed by another phone")
        XCTAssertEqual(try arrive(part, after: 25 * 3_600), .refused, "too old")
        XCTAssertEqual(try arrive(part, account: leoUid), .refused, "not the owner's phone")
        ana.runStatement("UPDATE FamilyGroupMembers SET is_removed = 1 WHERE uid = ?;", [leoUid])
        XCTAssertEqual(try arrive(part), .refused, "not a member any more")
        XCTAssertNil(face(ana))
    }

    func testALatePartOfAnOlderPhotoDoesNotStopTheNewOne() throws {
        let old = due()
        let new = due(Data(photo.reversed()), after: 60)
        _ = try arrive(new[0], after: 60)
        XCTAssertEqual(try arrive(old[0], after: 61), .refused)
        _ = try arrive(new[1], after: 62)
        XCTAssertEqual(try arrive(new[2], after: 63), .written(groupId: groupId))
    }

    /// The signed text is the same on both apps (Android `theSignedTextIsTheSameOnBothApps`).
    func testTheSignedTextIsTheSameOnBothApps() {
        let part = GroupNoticePhotoPart(u: "u1", d: "0000000b", h: "ab12", i: 0, n: 2, x: "x_-", ts: 1_800_000_000, s: "")
        XCTAssertEqual(String(decoding: GroupPhotoRelay.message(part, groupId: "G1"), as: UTF8.self),
                       "nituva-photo-v1|G1|u1|0000000b|ab12|0|2|1800000000|x_-")
    }

    /// Takes the next smaller step until the photo fits the parts.
    func testShrinksUntilItFits() {
        var tried: [Int] = []
        let parts = GroupPhotoRelay.due(photo, groupId: groupId, uid: leoUid, db: leo, signing: leoKey, now: start) { _, side, _ in
            tried.append(side)
            return Data(count: side > 90 ? 5_000 : 2_880)
        }
        XCTAssertEqual(tried, [112, 96, 96, 80])
        XCTAssertEqual(parts.count, GroupPhotoRelay.maxParts)
    }
}
