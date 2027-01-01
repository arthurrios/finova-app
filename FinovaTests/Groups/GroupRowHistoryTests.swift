//
//  GroupRowHistoryTests.swift
//  FinovaTests
//
//  Family groups item 5: who added a group row, and who changed what, derived from the field
//  clocks and the members' device ids (`GroupRowHistory`). Nothing is stored.
//

import XCTest
@testable import Finova

final class GroupRowHistoryTests: XCTestCase {
    private let ana = "uid-ana"
    private let bruno = "uid-bruno"
    private let lucas = "uid-lucas"

    private func group() -> FamilyGroup {
        var group = FamilyGroup(id: "g", name: "Casa", ownerUid: ana, ownerName: "Ana")
        group.members[0].deviceIds = ["aaaaaaaa", "a2a2a2a2"]
        group.members.append(GroupMember(uid: bruno, name: "Bruno", deviceIds: ["bbbbbbbb"]))
        group.members.append(GroupMember(uid: lucas, name: "Lucas", isRemoved: true, deviceIds: ["cccccccc"]))
        return group
    }

    private func clock(_ ms: Int64, _ device: String, counter: UInt16 = 0) -> HybridLogicalClock {
        HybridLogicalClock(millis: ms, counter: counter, device: device)
    }

    // MARK: - Pure

    func testOnTheMakersPhoneTheStarClockIsWhenItWasAdded() {
        let made = clock(1_000_000, "bbbbbbbb")
        let edit = clock(2_000_000, "aaaaaaaa")
        let history = GroupRowHistoryReader.build(
            createdBy: bruno,
            clocks: ["*": made, "amount": edit, "date": edit, "title": clock(3_000_000, "a2a2a2a2")],
            group: group(), me: ana)

        XCTAssertEqual(history.addedBy?.name, "Bruno")
        XCTAssertEqual(history.addedBy?.isMe, false)
        XCTAssertEqual(history.addedAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(history.changes.count, 2, "one edit = one clock, however many fields")
        XCTAssertEqual(history.changes[0].fields, ["title"], "newest first")
        XCTAssertEqual(history.changes[0].who.uid, ana, "Ana's second phone is still Ana")
        XCTAssertTrue(history.changes[0].who.isMe)
        XCTAssertEqual(history.changes[1].fields, ["amount", "date"])
        XCTAssertEqual(history.changes[1].at, Date(timeIntervalSince1970: 2_000))
    }

    func testOnAnotherPhoneEveryFieldCarriesTheMakingClock() {
        // A row that arrived from the cloud: no `*` clock, each field has the making clock.
        let made = clock(1_000_000, "bbbbbbbb")
        let history = GroupRowHistoryReader.build(
            createdBy: bruno,
            clocks: ["title": made, "amount": clock(5_000_000, "bbbbbbbb"), "category": made,
                     GroupWire.createdBy: made, "budget_month_date": clock(5_000_000, "bbbbbbbb")],
            group: group(), me: ana)
        XCTAssertEqual(history.addedAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(history.changes.map(\.fields), [["amount"]], "app bookkeeping fields are not shown")
        XCTAssertEqual(history.changes.first?.who.name, "Bruno")
    }

    func testAFormerMemberAndAnUnknownPhoneAreNamedSafely() {
        let history = GroupRowHistoryReader.build(
            createdBy: lucas,
            clocks: ["*": clock(1_000, "cccccccc"), "amount": clock(2_000, "cccccccc"), "title": clock(3_000, "99999999")],
            group: group(), me: ana)
        XCTAssertEqual(history.addedBy?.name, "Lucas")
        XCTAssertEqual(history.addedBy?.isFormer, true)
        XCTAssertEqual(history.changes[1].who.isFormer, true)
        XCTAssertNil(history.changes[0].who.uid, "a phone of no member")
        XCTAssertEqual(history.changes[0].who.name, "groups.history.someone".localized)
    }

    func testARowWithNoMakerAndNoClocks() {
        let history = GroupRowHistoryReader.build(createdBy: nil, clocks: [:], group: group(), me: ana)
        XCTAssertNil(history.addedBy)
        XCTAssertNil(history.addedAt)
        XCTAssertEqual(history.changes, [])
    }

    func testSentencesNameTheFieldsOnce() {
        XCTAssertEqual(GroupRowHistoryReader.fieldsText(["amount", "fx_amount", "date"]),
                       ["groups.history.field.amount".localized, "groups.history.field.date".localized].joined(separator: ", "))
        XCTAssertEqual(GroupRowHistoryReader.fieldsText(["fx_rate_micros", "fx_fee_bps"]),
                       "groups.history.field.details".localized)
        let restored = GroupRowHistory.Change(
            who: GroupRowHistory.Person(uid: ana, name: "Ana", isMe: false, isFormer: false),
            fields: [syncDeletedField], at: Date())
        XCTAssertEqual(GroupRowHistoryReader.sentence(restored, who: "Ana"), "groups.history.restored".localized("Ana"))
    }

    /// An allocation and a card have a history too; the app's own fields stay out of it.
    func testAllocationAndCardFields() {
        XCTAssertEqual(GroupRowHistoryReader.fieldsText(["allocated_amount", "category_key"]),
                       ["groups.history.field.amount".localized, "groups.history.field.category".localized].joined(separator: ", "))
        XCTAssertEqual(GroupRowHistoryReader.fieldsText(["credit_limit", "closing_day", "due_day"]),
                       ["groups.history.field.limit".localized, "groups.history.field.cardDays".localized].joined(separator: ", "))
        XCTAssertTrue(GroupRowHistory.bookkeepingFields.isSuperset(of: ["month_date", "parent_allocation_uuid"]))
    }

    // MARK: - From a real database

    func testLoadReadsTheRowsClocksAndIsNilForAPersonalRow() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("RowHistory-\(UUID().uuidString).sqlite")
        let db = DBHelper(path: path, syncDeviceId: "bbbbbbbb")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) } }
        XCTAssertTrue(GroupSpaceStore.save(group(), db: db, account: bruno))
        let month = Date(timeIntervalSince1970: 1_790_000_000).monthAnchor
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id,
                                      shared_group_id, created_by_uid)
            VALUES ('row-g', 'Mercado', 'market', 'expense', 100, 1790000000, ?, ?, 'g', ?);
            """, [month, bruno, bruno]))
        XCTAssertTrue(db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id)
            VALUES ('row-p', 'Mine', 'market', 'expense', 100, 1790000000, ?, ?);
            """, [month, bruno]))
        XCTAssertTrue(db.runStatement("UPDATE Transactions SET amount = 250 WHERE uuid = 'row-g';", []))

        let history = try XCTUnwrap(GroupRowHistoryReader.load(table: "transactions", localTable: "Transactions",
                                                               uuid: "row-g", me: bruno, db: db))
        XCTAssertEqual(history.addedBy?.uid, bruno)
        XCTAssertEqual(history.addedBy?.isMe, true)
        XCTAssertEqual(history.changes.map(\.fields), [["amount"]])
        XCTAssertEqual(history.changes.first?.who.uid, bruno)
        XCTAssertNil(GroupRowHistoryReader.load(table: "transactions", localTable: "Transactions",
                                                uuid: "row-p", me: bruno, db: db))
    }
}
