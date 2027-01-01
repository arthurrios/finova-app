//
//  SlotDriveFolderTests.swift
//  FinovaTests
//
//  Group files as fixed "slots", one per person (`SlotDriveFolder`): the join proof, two phones of
//  one person writing at the same time, a slot overwritten by someone else, and no lost entry.
//

import XCTest
@testable import Finova

/// The slot files of one Drive folder, with Google's version list and writer stamp.
private final class FakeSlots {
    struct Version { let id: String; let writer: String; let data: Data }
    struct File { var person: String?; var versions: [Version] }
    var files: [String: File] = [:]
    var counter = 0
    var offline = false

    func addSlot(_ id: String, person: String?, owner: String) {
        counter += 1
        files[id] = File(person: person, versions: [Version(id: "r\(counter)", writer: owner, data: Data())])
    }
}

private final class FakeSlotStore: DriveSlotStore {
    let drive: FakeSlots
    let me: String
    var readOnly = false
    /// Runs once, right before this phone's next write (another phone writes at that moment).
    var beforeWrite: (() throws -> Void)?
    /// Runs after each version list this phone reads.
    var afterList: (() throws -> Void)?
    var reads = 0

    init(_ drive: FakeSlots, me: String) { self.drive = drive; self.me = me }

    private func online() throws { if drive.offline { throw DriveSyncError.http(503, "offline") } }

    func slots() throws -> [DriveSlot] {
        try online()
        return drive.files.sorted { $0.key < $1.key }.map { id, file in
            DriveSlot(id: id, person: file.person, revision: file.versions.last!.id, lastWriter: file.versions.last!.writer)
        }
    }

    func revisions(slot: String) throws -> [DriveSlotRevision] {
        try online()
        let list = drive.files[slot]!.versions.map { DriveSlotRevision(id: $0.id, writer: $0.writer) }
        let hook = afterList
        afterList = nil
        try hook?()
        return list
    }

    func read(slot: String, revision: String) throws -> Data {
        try online()
        reads += 1
        return drive.files[slot]!.versions.first { $0.id == revision }!.data
    }

    func write(slot: String, data: Data) throws -> String {
        try online()
        if readOnly { throw DriveSyncError.http(403, "read only") }
        let hook = beforeWrite
        beforeWrite = nil
        try hook?()
        drive.counter += 1
        let id = "r\(drive.counter)"
        drive.files[slot]!.versions.append(.init(id: id, writer: me, data: data))
        return id
    }
}

private final class MemoryJournal: DriveSlotJournal {
    var entries: [DriveSlotEntry] = []
    func load() -> [DriveSlotEntry] { entries }
    func save(_ entries: [DriveSlotEntry]) { self.entries = entries }
}

final class SlotDriveFolderTests: XCTestCase {
    private struct Phone {
        let store: FakeSlotStore
        let journal = MemoryJournal()
        let folder: SlotDriveFolder
        init(_ drive: FakeSlots, me: String) {
            store = FakeSlotStore(drive, me: me)
            folder = SlotDriveFolder(store: store, me: { me }, journal: { [journal] _ in journal })
        }
        func names() throws -> [String] { try folder.list(properties: [:]).map(\.name).sorted() }
        func add(_ name: String) throws { _ = try folder.create(name: name, properties: ["kind": "changes"], data: Data(name.utf8)) }
    }

    private var drive: FakeSlots!

    override func setUp() {
        super.setUp()
        drive = FakeSlots()
        drive.addSlot("slot-ana", person: "ana", owner: "ana")
        drive.addSlot("slot-bruno", person: "bruno", owner: "ana")
        drive.addSlot("slot-free", person: nil, owner: "ana")
    }

    func testPeopleReadEachOthersEntriesWithTheWriterStamp() throws {
        let ana = Phone(drive, me: "ana"), bruno = Phone(drive, me: "bruno")
        try ana.add("a1"); try bruno.add("b1"); try bruno.add("b2")
        let files = try ana.folder.list(properties: ["kind": "changes"])
        XCTAssertEqual(files.map(\.name).sorted(), ["a1", "b1", "b2"])
        XCTAssertEqual(files.first { $0.name == "b1" }?.ownerId, "bruno")
        XCTAssertEqual(try ana.folder.download(id: files.first { $0.name == "b2" }!.id), Data("b2".utf8))
        XCTAssertEqual(try ana.folder.list(properties: ["kind": "key"]), [])
        XCTAssertEqual(drive.files.count, 3, "no new file: a member could not see it")
    }

    func testUnchangedSlotIsNotDownloadedAgain() throws {
        let ana = Phone(drive, me: "ana"), bruno = Phone(drive, me: "bruno")
        try bruno.add("b1")
        _ = try ana.names()
        let reads = ana.store.reads
        _ = try ana.names()
        XCTAssertEqual(ana.store.reads, reads)
    }

    func testTwoPhonesOfOnePersonWritingAtOnceLoseNothing() throws {
        let one = Phone(drive, me: "bruno"), two = Phone(drive, me: "bruno")
        try one.add("first")
        one.store.beforeWrite = { try two.add("from two") }
        try one.add("from one")
        XCTAssertEqual(try one.names(), ["first", "from one", "from two"])
    }

    /// The whole slot goes up with every write, so a big copy must not write it once per file.
    func testFilesSentTogetherAreOneUpload() throws {
        let one = Phone(drive, me: "bruno")
        try one.add("first")
        let slot = try XCTUnwrap(one.store.slots().first { $0.person == "bruno" }?.id)
        let before = try one.store.revisions(slot: slot).count
        try one.folder.create(["a", "b", "c"].map { DriveNewFile(name: $0, properties: ["kind": "changes"], data: Data($0.utf8)) })
        XCTAssertEqual(try one.store.revisions(slot: slot).count, before + 1)
        XCTAssertEqual(Set(try one.folder.list(properties: [:]).map(\.name)), ["first", "a", "b", "c"])
    }

    func testAWriteRightAfterTheVersionListIsNotLost() throws {
        let one = Phone(drive, me: "bruno"), two = Phone(drive, me: "bruno")
        one.store.afterList = { try two.add("from two") }
        try one.add("from one")
        XCTAssertEqual(try one.names(), ["from one", "from two"])
    }

    func testPhoneThatStoppedHalfwayIsRepairedByTheOther() throws {
        let one = Phone(drive, me: "bruno"), two = Phone(drive, me: "bruno")
        try one.add("from one")
        // Phone two wrote over it from an old copy, then lost its connection before the check.
        drive.files["slot-bruno"]!.versions.append(.init(id: "old", writer: "bruno", data: Data()))
        XCTAssertEqual(try two.names(), [])
        XCTAssertTrue(try one.folder.repair())
        XCTAssertEqual(try two.names(), ["from one"])
        XCTAssertFalse(try one.folder.repair(), "nothing missing: no write")
    }

    func testSlotOverwrittenBySomeoneElseIsNotTrustedAndComesBack() throws {
        let ana = Phone(drive, me: "ana"), bruno = Phone(drive, me: "bruno"), mallory = Phone(drive, me: "mallory")
        try bruno.add("b1")
        let fake = DriveSlotContent(entries: [.init(id: "x", name: "forged", properties: [:], data: Data())])
        _ = try mallory.store.write(slot: "slot-bruno", data: fake.encoded())
        XCTAssertEqual(try ana.names(), [], "forged entries never count as Bruno's")
        XCTAssertTrue(try bruno.folder.repair())
        XCTAssertEqual(try ana.names(), ["b1"])
    }

    func testDeletedEntryDoesNotComeBackFromAMerge() throws {
        let one = Phone(drive, me: "bruno"), two = Phone(drive, me: "bruno")
        try one.add("keep"); try one.add("drop")
        let drop = try one.folder.list(properties: [:]).first { $0.name == "drop" }!
        two.store.beforeWrite = { try one.folder.delete(id: drop.id) }
        try two.add("new")
        XCTAssertEqual(try one.names(), ["keep", "new"])
    }

    func testOtherPeoplesEntriesCanNotBeDeleted() throws {
        let ana = Phone(drive, me: "ana"), bruno = Phone(drive, me: "bruno")
        try bruno.add("b1")
        let file = try ana.folder.list(properties: [:])[0]
        XCTAssertThrowsError(try ana.folder.delete(id: file.id))
        XCTAssertEqual(try ana.names(), ["b1"])
    }

    func testNoSlotViewOnlyAndOfflineFailWithoutAJournalEntry() throws {
        let carla = Phone(drive, me: "carla"), bruno = Phone(drive, me: "bruno")
        XCTAssertThrowsError(try carla.add("c1")) { XCTAssertEqual($0 as? DriveSlotError, .noSlot) }
        bruno.store.readOnly = true
        XCTAssertThrowsError(try bruno.add("b1"))
        bruno.store.readOnly = false
        drive.offline = true
        XCTAssertThrowsError(try bruno.add("b1"))
        XCTAssertEqual(bruno.journal.entries, [])
    }

    func testNewerFormatIsNeverOverwritten() throws {
        let bruno = Phone(drive, me: "bruno")
        var newer = DriveSlotContent(); newer.version = 2
        _ = try bruno.store.write(slot: "slot-bruno", data: newer.encoded())
        let versions = drive.files["slot-bruno"]!.versions.count
        XCTAssertThrowsError(try bruno.add("b1")) { XCTAssertEqual($0 as? DriveSlotError, .needsNewerApp) }
        XCTAssertEqual(drive.files["slot-bruno"]!.versions.count, versions)
    }

    func testPlaceKeepsFolderAndSlotsInOneTextAndOlderGroupsStayFolders() {
        let place = DriveSlotPlace(folder: "f1", slots: ["a", "b"])
        XCTAssertEqual(DriveSlotPlace(text: place.text), place)
        XCTAssertNil(DriveSlotPlace(text: "f1"))
        XCTAssertEqual(DriveSlotPlace.folderId(place.text), "f1")
        XCTAssertEqual(DriveSlotPlace.folderId("f1"), "f1")
        let target = GroupZoneTarget.drive(groupId: "g", folderId: place.text, ownerCloudId: "g-ana")
        XCTAssertEqual(target.driveFolderId, place.text)
        XCTAssertEqual(target.cloudOwner, "g-ana")
        let invite = DriveGroupInvite(groupId: "g", folderId: place.text, ownerCloudId: "o", epoch: 0,
                                      key: Data(repeating: 1, count: 32), groupName: "Casa", ownerName: "Ana")
        XCTAssertTrue(invite.fragment.hasPrefix("d2."), "an older app refuses the link")
        XCTAssertEqual(DriveGroupInvite(url: invite.url), invite)
    }

    /// The Android test `theFileFormatIsTheIphoneOne` reads this exact text.
    func testTheFileFormatIsTheAndroidOne() throws {
        var content = DriveSlotContent(gone: ["e0"])
        content.add([DriveSlotEntry(id: "e1", name: "n", properties: ["kind": "changes", "seq": "1"], data: Data([1, 2, 255]))])
        let text = #"{"entries":[{"data":"AQL\/","id":"e1","name":"n","properties":{"kind":"changes","seq":"1"}}],"gone":["e0"],"version":1}"#
        XCTAssertEqual(String(decoding: try content.encoded(), as: UTF8.self), text)
        let android = text.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertEqual(try DriveSlotContent.decode(Data(android.utf8), slot: "s"), content)
    }

    func testFileJournalSurvivesARestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = DriveSlotEntry(id: "1", name: "n", properties: ["k": "v"], data: Data([1]))
        XCTAssertEqual(DriveSlotFileJournal(name: "a/b", root: root).load(), [])
        try DriveSlotFileJournal(name: "a/b", root: root).save([entry])
        XCTAssertEqual(DriveSlotFileJournal(name: "a/b", root: root).load(), [entry])
        XCTAssertEqual(DriveSlotFileJournal(name: "other", root: root).load(), [])
    }

    /// The real sync transport on top: numbered files, sealed or not, work unchanged.
    func testSyncTransportRunsOnSlots() throws {
        let ana = Phone(drive, me: "ana"), bruno = Phone(drive, me: "bruno")
        let sender = DriveSyncCloud(api: bruno.folder, space: "s", device: "0000000b", seqStore: MemoryDriveSeqStore())
        let reader = DriveSyncCloud(api: ana.folder, space: "s", device: "0000000a", seqStore: MemoryDriveSeqStore())
        _ = try bruno.folder.create(name: "1", properties: ["space": "s", "kind": "changes", "device": "0000000b", "seq": "1"], data: Data())
        _ = try bruno.folder.create(name: "2", properties: ["space": "s", "kind": "changes", "device": "0000000b", "seq": "2"], data: Data())
        XCTAssertEqual(try sender.fileCount(), 2)
        let page = try reader.pull(after: nil, limit: 100)
        XCTAssertEqual(DriveSyncCloud.decodeToken(page.nextToken), ["0000000b": 2])
        XCTAssertFalse(page.hasMore)
    }
}
