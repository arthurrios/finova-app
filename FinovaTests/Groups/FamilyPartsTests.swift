//
//  FamilyPartsTests.swift
//  FinovaTests
//
//  What one limited person's part holds, and what comes back from it. No database and no iCloud.
//

@testable import Finova
import XCTest

final class FamilyPartsTests: XCTestCase {
    private let groupId = "G-1"
    private var counter: Int64 = 1_000

    private func clock(_ device: String = "dadphone") -> HybridLogicalClock {
        counter += 1
        return HybridLogicalClock(millis: counter, counter: 0, device: device)
    }

    private func row(_ values: [String: SyncValue], device: String = "dadphone") -> SyncRowState {
        let clock = clock(device)
        return SyncRowState(values: values.merging([syncDeletedField: .bool(false)]) { a, _ in a },
                            clocks: values.mapValues { _ in clock }.merging([syncDeletedField: clock]) { a, _ in a })
    }

    private func expense(_ title: String, _ category: String, _ amount: Int, by uid: String,
                         _ more: [String: SyncValue] = [:]) -> SyncRowState {
        row([
            "title": .text(title), "category": .text(category), "type": .text("expense"), "amount": .int(Int64(amount)),
            "date": .int(1_767_200_000), "budget_month_date": .int(1_767_200_000), "created_by_uid": .text(uid),
            "credit_card_uuid": .text("CARD-SECRET"), "is_recurring": .bool(true), "parent_transaction_uuid": .text("SERIES"),
            "wallet_transfer_uuid": .null, "settled_by_transaction_uuid": .null,
        ].merging(more) { $1 }, device: uid + "phone")
    }

    private func member(_ uid: String) -> SyncRowState {
        row(["uid": .text(uid), "name": .text(uid), "role": .text(uid == "dad" ? "owner" : "member"),
             "permissions": .text("SECRET-\(uid)"), "push_tokens": .text("TOKEN-\(uid)"), "publishes": .int(1),
             "device_ids": .text("[\"\(uid)phone\"]"), "cloud_id": .text("cloud-\(uid)"), "photo": .text("PHOTO-\(uid)"),
             "access": .text("ACCESS-\(uid)")])
    }

    private func key(_ table: String, _ id: String) -> SyncRowKey { SyncRowKey(table: table, id: id) }

    private func groupRows() -> [SyncRowKey: SyncRowState] {
        [
            key("groups", groupId): row(["name": .text("Family"), "currency": .text("BRL"), "owner_uid": .text("dad"),
                                         "balance_offset": .int(987_654), "notice_key": .text("NOTICE-SECRET"),
                                         "family_visibility": .text("VISIBILITY-SECRET")]),
            key("group_members", "m-dad"): member("dad"),
            key("group_members", "m-ana"): member("ana"),
            key("transactions", "rent"): expense("Rent", "housing", 1_200, by: "dad"),
            key("transactions", "weekly"): expense("Weekly", "groceries", 210, by: "dad"),
            key("transactions", "snack"): expense("Snack", "groceries", 30, by: "ana"),
            key("transactions", "salary"): expense("Salary", "salary", 3_000, by: "dad", ["type": .text("income")]),
            key("transactions", "statement"): expense("Card bill", "groceries", 900, by: "dad", ["is_credit_card_statement": .bool(true)]),
            key("budgets", "b"): row(["amount": .int(5_555)]),
            key("budget_allocations", "a"): row(["allocated_amount": .int(4_444)]),
            key("wallets", "w"): row(["opening_balance_minor": .int(3_333)]),
            key("credit_cards", "c"): row(["name": .text("CARD-NAME")]),
            key("categories", "c-housing"): row(["key": .text("housing"), "name": .text("HOUSING-NAME"), "created_by_uid": .text("dad")]),
            key("categories", "c-groceries"): row(["key": .text("groceries"), "name": .text("Market"), "created_by_uid": .text("dad")]),
        ]
    }

    private func ana(_ change: (inout FamilyAccess) -> Void = { _ in }) -> FamilyPerson {
        var access = FamilyAccess(preset: .teen)
        access.setShare(.ownLimit(200), for: "groceries")
        change(&access)
        return FamilyPerson(id: "ana", name: "Ana", email: "", hasJoined: true, access: access)
    }

    private func part(_ person: FamilyPerson, _ rows: [SyncRowKey: SyncRowState], mirror: [SyncRowKey: SyncRowState] = [:],
                      visibility: [String: [String: Bool]] = [:], view: String = "{}") -> [SyncRowKey: SyncRowState] {
        FamilyParts.project(rows, for: person, visibility: visibility, view: view, mirror: mirror, newClock: { self.clock() })
    }

    private func ids(_ part: [SyncRowKey: SyncRowState], _ table: String) -> Set<String> {
        Set(part.keys.filter { $0.table == table }.map(\.id))
    }

    /// Every text and number in the part, to look for something that must not be there.
    private func contents(_ part: [SyncRowKey: SyncRowState]) -> String {
        part.values.flatMap { $0.values.values }.map { "\($0)" }.joined(separator: " ")
    }

    // MARK: - What leaves

    func testLimitedPersonsPartHoldsOnlyTheirOwnExpensesAndNoSecret() {
        let result = part(ana(), groupRows())
        XCTAssertEqual(ids(result, "transactions"), ["snack"])
        XCTAssertEqual(ids(result, "categories"), ["c-groceries"])
        XCTAssertEqual(Set(result.keys.map(\.table)), ["groups", "group_members", "transactions", "categories"])
        let all = contents(result)
        for secret in ["987654", "5555", "4444", "3333", "1200", "210", "3000", "900", "CARD-SECRET", "CARD-NAME", "HOUSING-NAME",
                       "NOTICE-SECRET", "VISIBILITY-SECRET", "TOKEN-dad", "SECRET-dad", "ACCESS-dad", "cloud-dad"] {
            XCTAssertFalse(all.contains(secret), secret)
        }
        XCTAssertTrue(all.contains("PHOTO-dad"))
        XCTAssertTrue(all.contains("ACCESS-ana"))
    }

    func testOthersExpensesLoseTheirLinksAndKeepTheirClocks() throws {
        let rows = groupRows()
        let result = part(ana { $0.seesOthersExpenses = true }, rows)
        XCTAssertEqual(ids(result, "transactions"), ["snack", "weekly"])
        let weekly = try XCTUnwrap(result[key("transactions", "weekly")])
        XCTAssertEqual(weekly.values["title"], .text("Weekly"))
        XCTAssertEqual(weekly.values["credit_card_uuid"], .null)
        XCTAssertEqual(weekly.values["is_recurring"], .bool(false))
        XCTAssertEqual(weekly.clocks, rows[key("transactions", "weekly")]?.clocks)
        // Their own expense still repeats, but names no card.
        let snack = try XCTUnwrap(result[key("transactions", "snack")])
        XCTAssertEqual(snack.values["is_recurring"], .bool(true))
        XCTAssertEqual(snack.values["credit_card_uuid"], .null)
    }

    func testOneExpenseCanBeShownOrHiddenAlone() {
        XCTAssertEqual(ids(part(ana(), groupRows(), visibility: ["rent": ["ana": true]]), "transactions"), ["snack", "rent"])
        XCTAssertEqual(ids(part(ana { $0.seesOthersExpenses = true }, groupRows(), visibility: ["weekly": ["ana": false]]),
                           "transactions"), ["snack"])
    }

    func testNobodyWithoutAPresetGetsAnything() {
        XCTAssertTrue(part(FamilyPerson(id: "ana", name: "", email: "", access: nil), groupRows()).isEmpty)
    }

    /// Two groups that differ only in hidden rows must give the same part, whatever was changed.
    func testHiddenChangesDoNotChangeThePart() {
        let rows = groupRows()
        var other = rows
        other[key("transactions", "rent")] = expense("New rent", "housing", 9_999, by: "dad")
        other[key("transactions", "more")] = expense("More", "housing", 1, by: "dad")
        other[key("budgets", "b")] = nil
        let first = part(ana(), rows)
        XCTAssertEqual(part(ana(), other, mirror: first), first)
    }

    func testTheWorkedOutAmountsGetANewClockOnlyWhenTheyChange() {
        let rows = groupRows(), group = key("groups", groupId)
        let first = part(ana(), rows, view: "one")
        let same = part(ana(), rows, mirror: first, view: "one")
        let changed = part(ana(), rows, mirror: first, view: "two")
        XCTAssertEqual(first[group]?.clocks["part_view"], same[group]?.clocks["part_view"])
        XCTAssertNotEqual(first[group]?.clocks["part_view"], changed[group]?.clocks["part_view"])
    }

    // MARK: - Changes to send

    func testSendsOnlyNewsAndTakesOutWhatIsHidden() {
        let rows = groupRows()
        let open = ana { $0.seesOthersExpenses = true }
        let first = part(open, rows)
        let all = FamilyParts.changes(from: [:], to: first, knows: { rows[$0] != nil })
        XCTAssertEqual(all.send.count, first.count)
        XCTAssertEqual(all.send.first?.table, "groups")
        XCTAssertTrue(FamilyParts.changes(from: first, to: part(open, rows, mirror: first), knows: { rows[$0] != nil }).isEmpty)

        let closed = FamilyParts.changes(from: first, to: part(ana(), rows, mirror: first), knows: { rows[$0] != nil })
        XCTAssertEqual(closed.remove, [key("transactions", "weekly")])
        XCTAssertTrue(closed.send.isEmpty)
    }

    func testARowTheGroupDoesNotKnowStaysInThePart() {
        let rows = groupRows()
        var mirror = part(ana(), rows)
        mirror[key("transactions", "waiting")] = expense("Waiting", "groceries", 5, by: "ana")
        XCTAssertTrue(FamilyParts.changes(from: mirror, to: part(ana(), rows, mirror: mirror), knows: { rows[$0] != nil }).isEmpty)
    }

    func testADeletedExpenseLeavesThePart() {
        var rows = groupRows()
        let mirror = part(ana(), rows)
        rows[key("transactions", "snack")]?.values[syncDeletedField] = .bool(true)
        XCTAssertEqual(FamilyParts.changes(from: mirror, to: part(ana(), rows, mirror: mirror), knows: { rows[$0] != nil }).remove,
                       [key("transactions", "snack")])
    }

    // MARK: - What comes back

    private func group(_ person: FamilyPerson) -> FamilyGroup {
        var group = FamilyGroup(id: groupId, name: "Family", ownerUid: "dad", ownerName: "Dad")
        group.members[0].deviceIds = ["dadphone"]
        group.members.append(GroupMember(uid: "ana", name: "Ana", permissions: person.access?.permissions ?? .viewOnly,
                                         deviceIds: ["anaphone"], cloudId: "cloud-ana"))
        return group
    }

    /// One change made on Ana's phone, through the part's filter and the group's own check.
    private func accepted(_ table: String, _ id: String, _ values: [String: SyncValue], person: FamilyPerson,
                          local: SyncRowState?) -> SyncChange? {
        let now = clock("anaphone")
        let change = SyncChange(table: table, id: id, values: values, clocks: values.mapValues { _ in now }, schema: 1,
                                savedBy: "cloud-ana")
        guard let inbound = FamilyParts.inbound(change, memberRowId: "m-ana", local: local) else { return nil }
        return GroupChangeGuard.check(inbound, local: local, group: group(person), saverCloudId: "cloud-ana").accepted
    }

    func testTheirNewExpenseReachesTheGroup() {
        let new = expense("Juice", "groceries", 8, by: "ana").values
        XCTAssertEqual(accepted("transactions", "juice", new, person: ana(), local: nil)?.values["title"], .text("Juice"))
        XCTAssertNil(accepted("transactions", "juice", new, person: ana { $0.canAdd = false }, local: nil)?.values["title"])
    }

    func testTheyEditOthersExpensesOnlyWhenAllowed() {
        let weekly = groupRows()[key("transactions", "weekly")]
        XCTAssertNil(accepted("transactions", "weekly", ["amount": .int(1)], person: ana(), local: weekly))
        XCTAssertNotNil(accepted("transactions", "weekly", ["amount": .int(1)], person: ana { $0.edits = .all }, local: weekly))
    }

    func testTheyNeverChangeTheirOwnLimitsOrTheGroup() {
        let rows = groupRows(), person = ana { $0.edits = .all }
        let mine = rows[key("group_members", "m-ana")]
        for field in ["access", "permissions", "place", "role", "push_tokens", "cloud_id"] {
            XCTAssertNil(accepted("group_members", "m-ana", [field: .text("x")], person: person, local: mine), field)
        }
        XCTAssertNotNil(accepted("group_members", "m-ana", ["photo": .text("new")], person: person, local: mine))
        XCTAssertNil(accepted("group_members", "m-dad", ["name": .text("x")], person: person, local: rows[key("group_members", "m-dad")]))
        XCTAssertNil(accepted("groups", groupId, ["part_view": .text("x")], person: person, local: rows[key("groups", groupId)]))
        for table in ["budgets", "budget_allocations", "credit_cards", "wallets"] {
            XCTAssertNil(accepted(table, "new", ["amount": .int(1)], person: person, local: nil), table)
        }
    }

    /// The emptied fields carry the group's clocks, so sending them back changes nothing.
    func testEmptiedFieldsNeverComeBack() throws {
        let rows = groupRows(), weekly = key("transactions", "weekly")
        let sent = try XCTUnwrap(part(ana { $0.seesOthersExpenses = true }, rows)[weekly])
        let echo = SyncChange(table: weekly.table, id: weekly.id, values: sent.values, clocks: sent.clocks, schema: 1)
        XCTAssertNil(FamilyParts.inbound(echo, memberRowId: "m-ana", local: rows[weekly]))
    }

    // MARK: - Settings, places and worked-out amounts

    func testAccessSurvivesTheTripAndMapsToTodaysSwitches() {
        let access = ana { $0.setShare(.progress, for: "savings"); $0.edits = .own }.access
        XCTAssertEqual(FamilyAccess(text: access?.text), access)
        XCTAssertNil(FamilyAccess(text: nil))
        XCTAssertNil(FamilyAccess(text: "{"))
        XCTAssertEqual(access?.permissions, GroupPermissions(data: [.transactions: [.create, .editOwn, .deleteOwn]]))
        XCTAssertEqual(FamilyAccess(preset: .partner).permissions,
                       GroupPermissions(data: GroupPermissions.fullAccess.data, canInvite: true))
    }

    func testZoneNames() {
        let name = FamilyParts.zoneName(groupId: "AB-12", uid: "ana")
        XCTAssertFalse(name.hasPrefix("Group-"), "an old build would take it for a group")
        XCTAssertEqual(FamilyParts.groupId(ofZone: name), "AB-12")
        XCTAssertNotEqual(name, FamilyParts.zoneName(groupId: "AB-12", uid: "leo"))
        XCTAssertNil(FamilyParts.groupId(ofZone: "Group-AB-12"))
        XCTAssertEqual(FamilyPlace(text: FamilyPlace(zone: "z", url: "u").text), FamilyPlace(zone: "z", url: "u"))
    }

    func testWorkedOutAmountsSayNoMoreThanTheChoices() {
        func entry(_ id: String, _ key: String?, _ amount: Int, _ author: String) -> FamilyEntry {
            FamilyEntry(id: id, title: id, categoryKey: key, amount: amount, authorId: author, date: Date(timeIntervalSince1970: 0))
        }
        let snack = entry("snack", "groceries", 30, "ana")
        let ledger = FamilyLedger(balance: 777_777, forecast: 888_888, allocations: [
            FamilyAllocation(key: "groceries", name: "Market", amount: 1_001),
            FamilyAllocation(key: "savings", name: "Savings", amount: 503),
            FamilyAllocation(key: "housing", name: "Housing", amount: 1_207),
        ], entries: [snack, entry("weekly", "groceries", 211, "dad"), entry("saved", "savings", 203, "dad")], dayBalances: [777_777])
        let person = ana { $0.setShare(.progress, for: "savings") }
        let view = FamilyPartView.make(for: person, ledgers: ["2027-01": ledger])
        for secret in ["777777", "888888", "1001", "503", "1207", "211", "203", "housing", "Market", "weekly"] {
            XCTAssertFalse(view.text.contains(secret), secret)
        }
        let read = FamilyPartView(text: view.text).view(month: "2027-01", person: person, entries: [snack], name: { $0.uppercased() })
        XCTAssertEqual(read.limits, [.init(key: "groceries", name: "GROCERIES", limit: 200, used: 30)])
        XCTAssertEqual(read.progress, [.init(key: "savings", name: "SAVINGS", percent: 40)])
        XCTAssertNil(read.balance)
        // A new limit counts at once, before the owner's phone works the month out again.
        var raised = person
        raised.access?.setShare(.ownLimit(500), for: "groceries")
        XCTAssertEqual(FamilyPartView(text: view.text).view(month: "2027-01", person: raised, entries: [], name: { $0 }).limits.first?.limit, 500)
    }
}
