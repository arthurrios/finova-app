//
//  GroupChangeGuardTests.swift
//  FinovaTests
//
//  Enforcement layer 2: every phone checks every incoming group change by the device id in each
//  field clock, and member rows by the identity the cloud stamped on the save.
//

import XCTest
@testable import Finova

final class GroupChangeGuardTests: XCTestCase {

    private let owner = "uid-owner", bia = "uid-bia", dani = "uid-dani", cadu = "uid-cadu", eve = "uid-eve"
    private let ownerPhone = "0000000a", biaPhone = "0000000b", daniPhone = "0000000d"
    private let caduPhone = "0000000c", evePhone = "0000000e", biaNewPhone = "0000000f", strangerPhone = "000000ff"

    private func group(bia biaPermissions: GroupPermissions = .memberDefault) -> FamilyGroup {
        var group = FamilyGroup(id: "G1", name: "Casa", ownerUid: owner, ownerName: "Ana")
        group.members[0].deviceIds = [ownerPhone]
        group.members[0].cloudId = "_ckOwner"
        group.members.append(GroupMember(uid: bia, name: "Bia", permissions: biaPermissions,
                                         deviceIds: [biaPhone], cloudId: "_ckBia"))
        group.members.append(GroupMember(uid: dani, name: "Dani", deviceIds: [daniPhone], cloudId: "_ckDani"))
        group.members.append(GroupMember(uid: cadu, name: "Cadu", isRemoved: true, deviceIds: [caduPhone]))
        return group
    }

    private var tick: Int64 = 1_000

    private func clock(_ device: String) -> HybridLogicalClock {
        tick += 1
        return HybridLogicalClock(millis: tick, counter: 0, device: device)
    }

    private func change(_ table: String, _ values: [String: SyncValue], by device: String,
                        id: String = "T1") -> SyncChange {
        SyncChange(table: table, id: id, values: values,
                   clocks: values.mapValues { _ in clock(device) }, schema: 1)
    }

    /// A local row made by `maker`, with old clocks.
    private func localRow(maker: String?, extra: [String: SyncValue] = [:]) -> SyncRowState {
        var values: [String: SyncValue] = ["title": .text("Market"), "amount": .int(5000), syncDeletedField: .bool(false)]
        if let maker { values[GroupWire.createdBy] = .text(maker) }
        values.merge(extra) { $1 }
        let old = HybridLogicalClock(millis: 10, counter: 0, device: ownerPhone)
        return SyncRowState(values: values, clocks: values.mapValues { _ in old })
    }

    private func check(_ change: SyncChange, local: SyncRowState?, bia: GroupPermissions = .memberDefault,
                       saver: String? = nil) -> GroupChangeVerdict {
        GroupChangeGuard.check(change, local: local, group: group(bia: bia), saverCloudId: saver)
    }

    // MARK: - Profile photos

    /// A member sets their own photo; another member can not (the owner can, as with the name).
    func testOnlyTheMemberSetsTheirPhoto() {
        let row = GroupWire.memberRowUuid(groupId: "G1", uid: bia)
        let local = SyncRowState(values: ["uid": .text(bia), "name": .text("Bia")],
                                 clocks: ["uid": HybridLogicalClock(millis: 10, counter: 0, device: biaPhone),
                                          "name": HybridLogicalClock(millis: 10, counter: 0, device: biaPhone)])
        let own = change(GroupWire.membersTable, [GroupWire.photo: .text("AQID")], by: biaPhone, id: row)
        XCTAssertTrue(check(own, local: local, saver: "_ckBia").isClean)
        let others = change(GroupWire.membersTable, [GroupWire.photo: .text("AQID")], by: daniPhone, id: row)
        XCTAssertEqual(check(others, local: local, saver: "_ckDani").refused[GroupWire.photo], .notAllowed(.onlyOwner))
    }

    // MARK: - Data rows

    func testMemberCreatesOwnTransaction() {
        let new = change("transactions", ["title": .text("Bread"), "amount": .int(900),
                                          GroupWire.createdBy: .text(bia)], by: biaPhone)
        XCTAssertTrue(check(new, local: nil).isClean)
    }

    func testNewRowMustNameItsRealMaker() {
        let forged = change("transactions", ["title": .text("Bread"), GroupWire.createdBy: .text(owner)], by: biaPhone)
        let verdict = check(forged, local: nil, bia: .fullAccess)
        XCTAssertNil(verdict.accepted)
        XCTAssertEqual(verdict.refused["title"], .makerMismatch)
    }

    /// A phone that was offline pulls one merged record: Bia's new row plus Dani's later edit.
    func testMergedNewRowKeepsAnotherMembersAllowedEdit() {
        let merged = SyncChange(table: "transactions", id: "T1",
                                values: ["title": .text("Bread"), "amount": .int(1200), GroupWire.createdBy: .text(bia)],
                                clocks: ["title": clock(biaPhone), GroupWire.createdBy: clock(biaPhone),
                                         "amount": clock(ownerPhone)], schema: 1)
        let verdict = check(merged, local: nil)
        XCTAssertTrue(verdict.isClean)
        XCTAssertEqual(verdict.accepted?.values["amount"], .int(1200))
    }

    func testMergedNewRowRefusesAnEditTheEditorMayNotMake() {
        // Dani has the member default: she may not edit Bia's row. Only her field is refused.
        let merged = SyncChange(table: "transactions", id: "T1",
                                values: ["title": .text("Bread"), "amount": .int(1200), GroupWire.createdBy: .text(bia)],
                                clocks: ["title": clock(biaPhone), GroupWire.createdBy: clock(biaPhone),
                                         "amount": clock(daniPhone)], schema: 1)
        let verdict = check(merged, local: nil)
        XCTAssertEqual(verdict.refused, ["amount": .notAllowed(.noPermission)])
        XCTAssertEqual(verdict.accepted?.values["title"], .text("Bread"))
    }

    func testMergedNewRowWithAForgedMakerIsRefusedWhole() {
        // The maker field names Bia but is signed by Dani's phone: nothing is kept.
        let forged = SyncChange(table: "transactions", id: "T1",
                                values: ["title": .text("Bread"), GroupWire.createdBy: .text(bia)],
                                clocks: ["title": clock(ownerPhone), GroupWire.createdBy: clock(daniPhone)], schema: 1)
        let verdict = check(forged, local: nil)
        XCTAssertNil(verdict.accepted)
        XCTAssertEqual(verdict.refused["title"], .makerMismatch)
    }

    func testMakerNeverChanges() {
        let move = change("transactions", [GroupWire.createdBy: .text(bia)], by: ownerPhone)
        XCTAssertEqual(check(move, local: localRow(maker: owner)).refused[GroupWire.createdBy], .makerMismatch)
    }

    func testEditOfOthersRowNeedsEditAll() {
        let edit = change("transactions", ["amount": .int(1)], by: biaPhone)
        XCTAssertEqual(check(edit, local: localRow(maker: owner)).refused["amount"], .notAllowed(.noPermission))
        XCTAssertTrue(check(edit, local: localRow(maker: owner), bia: .fullAccess).isClean)
        XCTAssertTrue(check(edit, local: localRow(maker: bia)).isClean)
    }

    func testDeleteAndBringBackNeedDeleteSwitch() {
        let delete = change("transactions", [syncDeletedField: .bool(true)], by: biaPhone)
        XCTAssertTrue(check(delete, local: localRow(maker: bia)).isClean)
        XCTAssertEqual(check(delete, local: localRow(maker: owner)).refused[syncDeletedField], .notAllowed(.noPermission))
        let back = change("transactions", [syncDeletedField: .bool(false)], by: biaPhone)
        XCTAssertEqual(check(back, local: localRow(maker: owner)).refused[syncDeletedField], .notAllowed(.noPermission))
    }

    func testUnknownAndRemovedPhonesAreRefused() {
        let edit = change("transactions", ["amount": .int(1)], by: strangerPhone)
        XCTAssertEqual(check(edit, local: localRow(maker: owner)).refused["amount"], .unknownDevice)
        let late = change("transactions", ["amount": .int(1)], by: caduPhone)
        XCTAssertEqual(check(late, local: localRow(maker: cadu)).refused["amount"], .unknownDevice)
    }

    func testOnlyNewerFieldsAreJudged() {
        // A whole row comes back from CloudKit: old fields (same clocks) are not changes.
        let local = localRow(maker: owner)
        var values = local.values
        var clocks = local.clocks
        values["title"] = .text("Market, Saturday")
        clocks["title"] = clock(ownerPhone)
        let whole = SyncChange(table: "transactions", id: "T1", values: values, clocks: clocks, schema: 1)
        XCTAssertTrue(check(whole, local: local).isClean)
    }

    func testMixedChangeKeepsTheAllowedFields() {
        let local = localRow(maker: owner)
        let mixed = SyncChange(table: "transactions", id: "T1",
                               values: ["title": .text("x"), "amount": .int(1)],
                               clocks: ["title": clock(ownerPhone), "amount": clock(biaPhone)], schema: 1)
        let verdict = check(mixed, local: local)
        XCTAssertEqual(verdict.accepted?.values, ["title": .text("x")])
        XCTAssertEqual(verdict.refused, ["amount": .notAllowed(.noPermission)])
    }

    func testCardsNeedTheirOwnSwitch() {
        let card = change("credit_cards", ["name": .text("Nubank"), GroupWire.createdBy: .text(bia)], by: biaPhone)
        XCTAssertEqual(check(card, local: nil).refused["name"], .notAllowed(.noPermission))
        XCTAssertTrue(check(card, local: nil, bia: .fullAccess).isClean)
    }

    func testTablesWithNoSwitchAreOwnerOnly() {
        let wallet = change("wallets", ["name": .text("USD")], by: biaPhone)
        XCTAssertEqual(check(wallet, local: nil, bia: .fullAccess).refused["name"], .notAllowed(.onlyOwner))
        XCTAssertTrue(check(change("wallets", ["name": .text("USD")], by: ownerPhone), local: nil).isClean)
    }

    func testWalletMoneyAndBudgetsFollowTheMembersSwitches() {
        // By default a member adds money moves and budgets, but does not change the owner's.
        for table in ["wallet_entries", "currency_budgets", "currency_budget_allocations"] {
            let edit = change(table, ["amount": .int(1)], by: biaPhone)
            XCTAssertEqual(check(edit, local: localRow(maker: owner)).refused["amount"],
                           .notAllowed(.noPermission), table)
            XCTAssertTrue(check(edit, local: localRow(maker: owner), bia: .fullAccess).isClean, table)
        }
    }

    func testGroupInfoIsOwnerOnly() {
        let info = localRow(maker: nil, extra: [GroupWire.ownerUid: .text(owner)])
        let rename = change(GroupWire.groupsTable, ["name": .text("Nossa casa")], by: biaPhone, id: "G1")
        XCTAssertEqual(check(rename, local: info, bia: .fullAccess).refused["name"], .notAllowed(.onlyOwner))
        XCTAssertTrue(check(change(GroupWire.groupsTable, ["name": .text("Nossa casa")], by: ownerPhone, id: "G1"),
                            local: info).isClean)
        let adjust = change(GroupWire.groupsTable, ["balance_offset": .int(900)], by: biaPhone, id: "G1")
        XCTAssertEqual(check(adjust, local: info, bia: .fullAccess).refused["balance_offset"], .notAllowed(.onlyOwner))
        XCTAssertTrue(check(change(GroupWire.groupsTable, ["balance_offset": .int(900)], by: ownerPhone, id: "G1"),
                            local: info).isClean)
        let takeOver = change(GroupWire.groupsTable, [GroupWire.ownerUid: .text(bia)], by: ownerPhone, id: "G1")
        XCTAssertEqual(check(takeOver, local: info).refused[GroupWire.ownerUid], .fixedField)
    }

    // MARK: - Member rows

    private func joinRow(_ uid: String, cloudId: String, permissions: GroupPermissions = .memberDefault,
                         role: GroupRole = .member) -> SyncChange {
        change(GroupWire.membersTable, [
            GroupWire.uid: .text(uid), "name": .text("Eve"), GroupWire.role: .text(role.rawValue),
            GroupWire.permissions: .text(permissions.asJSON), GroupWire.cloudId: .text(cloudId),
            GroupWire.deviceIds: GroupWire.encodeDeviceIds([evePhone]), GroupWire.isRemoved: .bool(false),
        ], by: evePhone, id: GroupWire.memberRowUuid(groupId: "G1", uid: uid))
    }

    func testANewMemberJoinsWithDefaults() {
        XCTAssertTrue(check(joinRow(eve, cloudId: "_ckEve"), local: nil, saver: "_ckEve").isClean)
    }

    func testAJoinerCanNotGiveThemselfMore() {
        let verdict = check(joinRow(eve, cloudId: "_ckEve", permissions: .fullAccess), local: nil, saver: "_ckEve")
        XCTAssertEqual(verdict.refused[GroupWire.permissions], .notAllowed(.onlyOwner))
        XCTAssertEqual(check(joinRow(eve, cloudId: "_ckEve", role: .owner), local: nil, saver: "_ckEve")
                        .refused[GroupWire.role], .fixedField)
    }

    func testAJoinNeedsTheCloudsProof() {
        let verdict = check(joinRow(eve, cloudId: "_ckEve"), local: nil, saver: "_ckSomeoneElse")
        XCTAssertNil(verdict.accepted)
        XCTAssertEqual(verdict.refused[GroupWire.uid], .unverifiedDevice)
        XCTAssertNil(check(joinRow(eve, cloudId: "_ckEve"), local: nil, saver: nil).accepted)
        XCTAssertNil(check(joinRow(owner, cloudId: "_ckEve"), local: nil, saver: "_ckEve").accepted,
                     "nobody joins as the owner")
    }

    private func biaRow() -> SyncRowState {
        localRow(maker: nil, extra: [
            GroupWire.uid: .text(bia), GroupWire.cloudId: .text("_ckBia"),
            GroupWire.deviceIds: GroupWire.encodeDeviceIds([biaPhone]),
            GroupWire.permissions: .text(GroupPermissions.memberDefault.asJSON),
        ])
    }

    func testOnlyTheMemberOrTheOwnerMayChangeWhereTheMembersAlertsGo() {
        for field in [GroupWire.pushTokens, GroupWire.deviceKeys] {
            // Dani's changed app puts Bia's phone id on the field clock: only the cloud's stamp tells.
            let forged = change(GroupWire.membersTable, [field: .text("{\"\(biaPhone)\":\"dani\"}")], by: biaPhone, id: "M-bia")
            XCTAssertEqual(check(forged, local: biaRow(), saver: "_ckDani").refused[field], .unverifiedDevice, field)
            XCTAssertEqual(check(forged, local: biaRow(), saver: nil).refused[field], .unverifiedDevice, field)
            XCTAssertTrue(check(forged, local: biaRow(), saver: "_ckBia").isClean, "Bia herself")
            let byOwner = change(GroupWire.membersTable, [field: .text("{}")], by: ownerPhone, id: "M-bia")
            XCTAssertTrue(GroupChangeGuard.check(byOwner, local: biaRow(), group: group(), saverCloudId: "_ckOwner",
                                                 savedByZoneOwner: true).isClean, "the owner")
            XCTAssertEqual(check(byOwner, local: biaRow(), saver: "_ckDani").refused[field], .unverifiedDevice,
                           "the owner's phone id on a save Dani made")
        }
    }

    func testANewPhoneOfAMemberRegistersWithTheCloudsProof() {
        let add = change(GroupWire.membersTable, [GroupWire.deviceIds: GroupWire.encodeDeviceIds([biaPhone, biaNewPhone])],
                         by: biaNewPhone, id: "M-bia")
        XCTAssertTrue(check(add, local: biaRow(), saver: "_ckBia").isClean)
        XCTAssertEqual(check(add, local: biaRow(), saver: "_ckDani").refused[GroupWire.deviceIds], .unverifiedDevice)
        let swap = change(GroupWire.membersTable, [GroupWire.deviceIds: GroupWire.encodeDeviceIds([biaNewPhone])],
                          by: biaNewPhone, id: "M-bia")
        XCTAssertEqual(check(swap, local: biaRow(), saver: "_ckBia").refused[GroupWire.deviceIds], .unverifiedDevice,
                       "an unknown phone may only add itself")
    }

    func testNobodyAddsAPhoneToAnotherMember() {
        let add = change(GroupWire.membersTable, [GroupWire.deviceIds: GroupWire.encodeDeviceIds([biaPhone, daniPhone])],
                         by: daniPhone, id: "M-bia")
        XCTAssertEqual(check(add, local: biaRow(), saver: "_ckDani").refused[GroupWire.deviceIds], .notAllowed(.noPermission))
    }

    func testAMemberEditsOnlyTheirOwnSafeFields() {
        let publish = change(GroupWire.membersTable, [GroupWire.publishes: .bool(true)], by: biaPhone, id: "M-bia")
        XCTAssertTrue(check(publish, local: biaRow()).isClean)
        let promote = change(GroupWire.membersTable, [GroupWire.permissions: .text(GroupPermissions.fullAccess.asJSON)],
                             by: biaPhone, id: "M-bia")
        XCTAssertEqual(check(promote, local: biaRow(), bia: .fullAccess).refused[GroupWire.permissions], .notAllowed(.onlyOwner))
        let rename = change(GroupWire.membersTable, ["name": .text("B")], by: daniPhone, id: "M-bia")
        XCTAssertEqual(check(rename, local: biaRow()).refused["name"], .notAllowed(.onlyOwner))
        let ownerSets = change(GroupWire.membersTable, [GroupWire.permissions: .text(GroupPermissions.fullAccess.asJSON)],
                               by: ownerPhone, id: "M-bia")
        XCTAssertTrue(check(ownerSets, local: biaRow()).isClean)
        // The cloud identity is fixed, even for the owner, until the group moved to Google Drive.
        let recloud = change(GroupWire.membersTable, [GroupWire.cloudId: .text("_ckX")], by: ownerPhone, id: "M-bia")
        XCTAssertEqual(check(recloud, local: biaRow()).refused[GroupWire.cloudId], .fixedField)
        let selfRecloud = change(GroupWire.membersTable, [GroupWire.cloudId: .text("_ckX")], by: biaPhone, id: "M-bia")
        XCTAssertEqual(check(selfRecloud, local: biaRow()).refused[GroupWire.cloudId], .fixedField)
        let otherRecloud = change(GroupWire.membersTable, [GroupWire.cloudId: .text("_ckX")], by: daniPhone, id: "M-bia")
        XCTAssertEqual(check(otherRecloud, local: biaRow()).refused[GroupWire.cloudId], .fixedField)
    }

    /// Moving a group to Google Drive (`GroupCloudMove`): the owner may set a member's Google account
    /// only once the group row says it moved; each member writes only their own move fields; only
    /// the owner marks the move.
    func testMoveToDriveFieldsFollowTheGuard() {
        var moved = group(bia: .memberDefault)
        moved.hasMoved = true
        func checkMoved(_ change: SyncChange, local: SyncRowState?) -> GroupChangeVerdict {
            GroupChangeGuard.check(change, local: local, group: moved, saverCloudId: nil)
        }
        let recloud = change(GroupWire.membersTable, [GroupWire.cloudId: .text("g-bia")], by: ownerPhone, id: "M-bia")
        XCTAssertTrue(checkMoved(recloud, local: biaRow()).isClean, "owner, moved group")
        XCTAssertEqual(check(recloud, local: biaRow()).refused[GroupWire.cloudId], .fixedField, "owner, not moved")
        let memberRecloud = change(GroupWire.membersTable, [GroupWire.cloudId: .text("g-x")], by: biaPhone, id: "M-bia")
        XCTAssertEqual(checkMoved(memberRecloud, local: biaRow()).refused[GroupWire.cloudId], .fixedField)

        let ask = change(GroupWire.membersTable, [GroupWire.moveAccount: .text("bia@gmail.com"),
                                                  GroupWire.movedFor: .text("m1")], by: biaPhone, id: "M-bia")
        XCTAssertTrue(checkMoved(ask, local: biaRow()).isClean, "own row")
        let forBia = change(GroupWire.membersTable, [GroupWire.moveAccount: .text("dani@gmail.com"),
                                                     GroupWire.movedFor: .text("m1")], by: daniPhone, id: "M-bia")
        let refused = checkMoved(forBia, local: biaRow()).refused
        XCTAssertEqual(refused[GroupWire.moveAccount], .notAllowed(.onlyOwner))
        XCTAssertEqual(refused[GroupWire.movedFor], .notAllowed(.onlyOwner))

        let groupRow = localRow(maker: nil, extra: ["name": .text("Casa")])
        let memberMoves = change(GroupWire.groupsTable, [GroupWire.movedTo: .text("https://nituva.com/join#d1.x")],
                                 by: biaPhone, id: "G1")
        XCTAssertEqual(check(memberMoves, local: groupRow).refused[GroupWire.movedTo], .notAllowed(.onlyOwner))
        let ownerMoves = change(GroupWire.groupsTable, [GroupWire.movedTo: .text("https://nituva.com/join#d1.x")],
                                by: ownerPhone, id: "G1")
        XCTAssertTrue(check(ownerMoves, local: groupRow).isClean)
    }

    func testLeaveAndRemove() {
        let leave = change(GroupWire.membersTable, [GroupWire.isRemoved: .bool(true)], by: biaPhone, id: "M-bia")
        XCTAssertTrue(check(leave, local: biaRow()).isClean)
        let removeBia = change(GroupWire.membersTable, [GroupWire.isRemoved: .bool(true)], by: daniPhone, id: "M-bia")
        XCTAssertEqual(check(removeBia, local: biaRow()).refused[GroupWire.isRemoved], .notAllowed(.noPermission))
        let ownerRow = localRow(maker: nil, extra: [GroupWire.uid: .text(owner), GroupWire.cloudId: .text("_ckOwner")])
        let removeOwner = change(GroupWire.membersTable, [GroupWire.isRemoved: .bool(true)], by: biaPhone, id: "M-owner")
        XCTAssertEqual(check(removeOwner, local: ownerRow, bia: .fullAccess).refused[GroupWire.isRemoved],
                       .notAllowed(.noPermission))
        let ownerLeaves = change(GroupWire.membersTable, [GroupWire.isRemoved: .bool(true)], by: ownerPhone, id: "M-owner")
        XCTAssertEqual(check(ownerLeaves, local: ownerRow).refused[GroupWire.isRemoved], .notAllowed(.ownerCanNotLeave))
    }

    func testFullAccessMemberMayRemoveAnother() {
        let daniRow = localRow(maker: nil, extra: [GroupWire.uid: .text(dani), GroupWire.cloudId: .text("_ckDani")])
        let remove = change(GroupWire.membersTable, [GroupWire.isRemoved: .bool(true)], by: biaPhone, id: "M-dani")
        XCTAssertTrue(check(remove, local: daniRow, bia: .fullAccess).isClean)
    }

    func testOwnerPhonesRestore() {
        XCTAssertTrue(GroupChangeGuard.ownerRestores(me: owner, group: group()))
        XCTAssertFalse(GroupChangeGuard.ownerRestores(me: bia, group: group()))
    }

    func testDeviceIdsRoundTrip() {
        XCTAssertEqual(GroupWire.decodeDeviceIds(GroupWire.encodeDeviceIds([biaPhone, ownerPhone])), [biaPhone, ownerPhone])
        XCTAssertEqual(GroupWire.decodeDeviceIds(.text("nope")), [])
        XCTAssertEqual(GroupWire.decodeDeviceIds(nil), [])
    }
}
