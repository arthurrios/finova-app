//
//  GroupPhotosAfterUpdateTests.swift
//  FinovaTests
//
//  Arthur's case (2026-12-31): two people already in a group, each with a profile photo, who only
//  update Nituva. Both must see both photos, whoever updates first, without setting a photo again or
//  rejoining. Real databases, the real guard and sync session; the zone is a fake.
//

import CloudKit
import CryptoKit
import XCTest
@testable import Finova

/// One group zone in "iCloud", stamping every save with the saver (as CloudKit does).
private final class PhotoZone {
    let inner = MergingFakeCloud()
    var savers: [SyncRowKey: String] = [:]
    /// Who iCloud or Google made a reader: their saves fail.
    var readers: Set<String> = []
    /// Rows iCloud never takes: the rest of the batch is saved, then the send fails.
    var refusedRows: Set<String> = []
}

private final class PhotoZoneView: SyncCloud {
    let zone: PhotoZone
    let saver: String
    init(_ zone: PhotoZone, saver: String) { self.zone = zone; self.saver = saver }
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws {
        if zone.readers.contains(saver) { throw NSError(domain: "read only", code: 403) }
        let taken = changes.filter { !zone.refusedRows.contains($0.id) }
        try zone.inner.push(taken, from: device)
        for change in taken { zone.savers[SyncRowKey(table: change.table, id: change.id)] = saver }
        if taken.count < changes.count { throw NSError(domain: "row refused", code: 1) }
    }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let page = try zone.inner.pull(after: token, limit: limit)
        return SyncPullPage(changes: page.changes.map {
            SyncChange(table: $0.table, id: $0.id, values: $0.values, clocks: $0.clocks, schema: $0.schema,
                       savedBy: zone.savers[SyncRowKey(table: $0.table, id: $0.id)])
        }, nextToken: page.nextToken, hasMore: page.hasMore)
    }
}

final class GroupPhotosAfterUpdateTests: XCTestCase {
    private static let groupId = "group-photos"

    private final class Phone {
        let uid: String, device: String, cloudId: String, photo: Data, zone: PhotoZone, path: URL
        private(set) var db: DBHelper!
        private(set) var refused = 0

        init(uid: String, device: String, photo: Data, zone: PhotoZone) {
            self.uid = uid
            self.device = device
            self.photo = photo
            self.zone = zone
            cloudId = "_\(uid)"
            path = FileManager.default.temporaryDirectory.appendingPathComponent("GroupPhotos-\(device)-\(UUID().uuidString).sqlite")
            db = DBHelper(path: path, syncDeviceId: device)
        }

        /// The file a build from before the photos leaves: no column, no clock, triggers without it.
        func goBackToTheOldBuild() {
            for row in db.queryRows("SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'FamilyGroupMembers';", []) {
                db.runStatement("DROP TRIGGER \"\(row["name"] as? String ?? "")\";", [])
            }
            db.runStatement("DELETE FROM SyncFieldState WHERE field = 'photo';", [])
            db.runStatement("DELETE FROM SyncState WHERE key = 'clock_triggers_hash' OR key LIKE 'group_photo:%';", [])
            XCTAssertTrue(db.runStatement("ALTER TABLE FamilyGroupMembers DROP COLUMN photo;", []))
        }

        /// Opens the same file with this build, as the first launch after the update does.
        func update() {
            db = nil
            db = DBHelper(path: path, syncDeviceId: device)
        }

        /// The steps of `GroupSyncController.run` that carry a photo.
        func sync(sendsPhoto: Bool = true) throws {
            let store = GroupSpaceStore.syncStore(db: db, account: uid, groupId: groupId, backup: { _ in true })
            if sendsPhoto {
                GroupMemberPhotos.publishBeforeRun(photo, store: store, groupId: groupId, uid: uid, db: db, shrink: { $0 })
            }
            let clock = HybridLogicalClockGenerator(device: device)
            if let local = store.currentLocalClock() { clock.observe(local) }
            let guarded = GroupGuardedCloud(
                inner: PhotoZoneView(zone, saver: cloudId), groupId: groupId, me: uid, myCloudId: cloudId,
                zoneOwnerCloudId: "_ana", store: store, clock: clock,
                loadGroup: { [db] in db.flatMap { GroupSpaceStore.load(groupId: groupId, db: $0) } })
            _ = try SyncSession(store: store, cloud: guarded, clock: clock) { _ in }.run()
            if sendsPhoto, store.firstPullDone,
               GroupMemberPhotos.publish(photo, groupId: groupId, uid: uid, db: db, shrink: { $0 }) {
                _ = try SyncSession(store: store, cloud: guarded, clock: clock) { _ in }.run()
            }
            refused += guarded.refusals.count
        }

        var faces: [String: Data] { GroupMemberPhotos.load(groupId: groupId, db: db) }

        func remove() {
            db = nil
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        }
    }

    private var ana: Phone!  // the owner
    private var leo: Phone!
    private let both = ["ana": Data([1, 1, 1]), "leo": Data([2, 2, 2])]

    /// A group both phones already share, synced by the old build.
    override func setUpWithError() throws {
        let zone = PhotoZone()
        ana = Phone(uid: "ana", device: "0000000a", photo: Data([1, 1, 1]), zone: zone)
        leo = Phone(uid: "leo", device: "0000000b", photo: Data([2, 2, 2]), zone: zone)
        var group = FamilyGroup(id: Self.groupId, name: "Casa", ownerUid: "ana", ownerName: "Ana")
        group.members[0].deviceIds = [ana.device]
        group.members[0].cloudId = ana.cloudId
        group.members.append(GroupMember(uid: "leo", name: "Leo", joinedAt: Date(timeIntervalSince1970: 1_790_000_100),
                                         deviceIds: [leo.device], cloudId: leo.cloudId))
        XCTAssertTrue(GroupSpaceStore.save(group, db: ana.db, account: "ana", zoneOwner: CKCurrentUserDefaultName))
        try ana.sync(sendsPhoto: false)
        try leo.sync(sendsPhoto: false)
        try ana.sync(sendsPhoto: false)
        XCTAssertEqual(GroupSpaceStore.load(groupId: Self.groupId, db: leo.db)?.members.count, 2)
        ana.goBackToTheOldBuild()
        leo.goBackToTheOldBuild()
    }

    override func tearDown() {
        ana?.remove()
        leo?.remove()
        super.tearDown()
    }

    private func assertBothSeeBoth(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ana.faces, both, "the owner's phone, \(message)", file: file, line: line)
        XCTAssertEqual(leo.faces, both, "the member's phone, \(message)", file: file, line: line)
        XCTAssertEqual(ana.refused + leo.refused, 0, message, file: file, line: line)
    }

    func testBothUpdateAndTheOwnerSyncsFirst() throws {
        ana.update()
        leo.update()
        try ana.sync()
        try leo.sync()
        try ana.sync()
        assertBothSeeBoth("owner first")
    }

    func testBothUpdateAndTheMemberSyncsFirst() throws {
        ana.update()
        leo.update()
        try leo.sync()
        try ana.sync()
        try leo.sync()
        assertBothSeeBoth("member first")
    }

    /// The old build read past the other person's photo: the update reads the group once more.
    func testTheOtherPhoneUpdatesDaysLater() throws {
        ana.update()
        try ana.sync()
        leo.update()
        try leo.sync(sendsPhoto: false)
        leo.goBackToTheOldBuild()

        leo.update()
        try leo.sync()
        try ana.sync()
        assertBothSeeBoth("the member updated later")
    }

    /// One row of Leo's that iCloud never takes: every pass of his phone fails there, while Ana's
    /// changes still reach him. His photo must leave all the same.
    func testAPhotoLeavesAlthoughAnotherRowCanNotBeSent() throws {
        ana.update()
        leo.update()
        try ana.sync()
        XCTAssertTrue(leo.db.runStatement("""
            INSERT INTO Categories (key, uuid, name, user_id, shared_group_id, created_by_uid)
             VALUES ('custom.stuck', 'stuck-row', 'Stuck', 'leo', ?, 'leo');
            """, [Self.groupId]))
        leo.zone.refusedRows = ["stuck-row"]
        XCTAssertThrowsError(try leo.sync())
        XCTAssertThrowsError(try leo.sync())
        try ana.sync()
        XCTAssertEqual(leo.faces["ana"], both["ana"], "the member sees the owner's photo")
        XCTAssertEqual(ana.faces, both, "and the owner sees the member's")
    }

    /// Leo is View only, and has been since before the photos: his photo goes through Ana's phone.
    func testAViewOnlyMembersPhotoReachesEveryone() throws {
        ana.update()
        leo.update()
        try ana.sync()
        let key = P256.Signing.PrivateKey(), group = Self.groupId
        GroupNoticeData.ensureNoticeKey(groupId: group, db: ana.db)
        GroupNoticeData.setMyDeviceKey(GroupDeviceKeys.publicKeyText(key), groupId: group, uid: "leo", deviceId: leo.device, db: ana.db)
        var member = try XCTUnwrap(GroupSpaceStore.load(groupId: group, db: ana.db)?.activeMember("leo"))
        member.permissions = .viewOnly
        XCTAssertTrue(GroupSpaceStore.saveMember(member, groupId: group, db: ana.db, account: "ana"))
        try ana.sync()
        leo.zone.readers = [leo.cloudId]
        try leo.sync(sendsPhoto: false)

        let parts = GroupPhotoRelay.due(leo.photo, groupId: group, uid: "leo", db: leo.db, signing: key, shrink: { file, _, _ in file })
        let notice = try XCTUnwrap(GroupNoticeData.noticeKey(groupId: group, db: leo.db))
        let box = try GroupPhotoRelay.box(groupId: group, part: XCTUnwrap(parts.first), noticeKey: notice)
        XCTAssertEqual(GroupNoticeData.acceptAddress(box: box, account: "ana", db: ana.db), .written(groupId: group))
        try ana.sync()
        try leo.sync(sendsPhoto: false)
        assertBothSeeBoth("Leo is View only")
        XCTAssertTrue(GroupPhotoRelay.due(leo.photo, groupId: group, uid: "leo", db: leo.db, signing: key,
                                          now: Date().addingTimeInterval(90_000), shrink: { file, _, _ in file }).isEmpty)
    }
}
