//
//  GroupRulesTests.swift
//  FinovaTests
//
//  Family groups, local model: per-member permissions, the hydration rule, owner-only actions,
//  and space identity.
//

import XCTest
@testable import Finova

final class GroupRulesTests: XCTestCase {

    private let owner = "uid-owner"
    private let bia = "uid-bia"
    private let cadu = "uid-cadu"
    private let dani = "uid-dani"

    private func group(bia biaPermissions: GroupPermissions = .memberDefault) -> FamilyGroup {
        var group = FamilyGroup(name: "Casa", ownerUid: owner, ownerName: "Ana")
        group.members.append(GroupMember(uid: bia, name: "Bia", permissions: biaPermissions))
        group.members.append(GroupMember(uid: cadu, name: "Cadu", isRemoved: true))
        group.members.append(GroupMember(uid: dani, name: "Dani"))
        return group
    }

    private func decide(_ action: GroupAction, me: String, hydrated: Bool = true,
                        bia biaPermissions: GroupPermissions = .memberDefault) -> GroupDecision {
        GroupRules.decide(action, me: me, in: group(bia: biaPermissions), hydrated: hydrated)
    }

    private func only(_ action: GroupDataAction, on kind: GroupDataKind) -> GroupPermissions {
        var permissions = GroupPermissions.viewOnly
        permissions.set(action, on: kind, true)
        return permissions
    }

    // MARK: - Default member

    func testDefaultMemberHandlesOwnTransactionsAndBudgets() {
        XCTAssertEqual(decide(.create(.transactions), me: bia), .allowed)
        XCTAssertEqual(decide(.edit(.transactions, createdBy: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.delete(.transactions, createdBy: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.edit(.transactions, createdBy: owner), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.delete(.transactions, createdBy: owner), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.create(.budgets), me: bia), .allowed)
        XCTAssertEqual(decide(.delete(.budgets, createdBy: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.edit(.budgets, createdBy: owner), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.create(.cards), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.invite, me: bia), .denied(.noPermission))
    }

    // MARK: - Every switch on its own

    func testEachSwitchAllowsOnlyItself() {
        for kind in GroupDataKind.allCases {
            for action in GroupDataAction.allCases {
                let permissions = only(action, on: kind)
                for otherKind in GroupDataKind.allCases {
                    let sameKind = otherKind == kind
                    XCTAssertEqual(decide(.create(otherKind), me: bia, bia: permissions).isAllowed,
                                   sameKind && action == .create, "\(kind).\(action) create \(otherKind)")
                    XCTAssertEqual(decide(.edit(otherKind, createdBy: bia), me: bia, bia: permissions).isAllowed,
                                   sameKind && (action == .editOwn || action == .editAll), "\(kind).\(action) edit own")
                    XCTAssertEqual(decide(.edit(otherKind, createdBy: dani), me: bia, bia: permissions).isAllowed,
                                   sameKind && action == .editAll, "\(kind).\(action) edit others")
                    XCTAssertEqual(decide(.delete(otherKind, createdBy: bia), me: bia, bia: permissions).isAllowed,
                                   sameKind && (action == .deleteOwn || action == .deleteAll), "\(kind).\(action) delete own")
                    XCTAssertEqual(decide(.delete(otherKind, createdBy: dani), me: bia, bia: permissions).isAllowed,
                                   sameKind && action == .deleteAll, "\(kind).\(action) delete others")
                }
            }
        }
    }

    func testDeleteAllLetsAMemberDeleteOthersRows() {
        let permissions = only(.deleteAll, on: .transactions)
        XCTAssertEqual(decide(.delete(.transactions, createdBy: owner), me: bia, bia: permissions), .allowed)
    }

    func testRowWithNoMakerIsNeverOwn() {
        XCTAssertEqual(decide(.delete(.transactions, createdBy: nil), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.edit(.transactions, createdBy: nil), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.delete(.transactions, createdBy: nil), me: bia, bia: .fullAccess), .allowed)
    }

    func testOwnerDoesEverything() {
        for kind in GroupDataKind.allCases {
            XCTAssertEqual(decide(.create(kind), me: owner), .allowed)
            XCTAssertEqual(decide(.edit(kind, createdBy: bia), me: owner), .allowed)
            XCTAssertEqual(decide(.delete(kind, createdBy: nil), me: owner), .allowed)
            XCTAssertEqual(decide(.automaticPass(kind), me: owner), .allowed)
        }
    }

    // MARK: - Hydration

    func testNothingDestructiveBeforeFullPull() {
        XCTAssertEqual(decide(.delete(.transactions, createdBy: owner), me: owner, hydrated: false), .denied(.notHydrated))
        XCTAssertEqual(decide(.delete(.transactions, createdBy: bia), me: bia, hydrated: false), .denied(.notHydrated))
        XCTAssertEqual(decide(.automaticPass(.transactions), me: owner, hydrated: false), .denied(.notHydrated))
        XCTAssertEqual(decide(.generateRows, me: owner, hydrated: false), .denied(.notHydrated))
    }

    func testTypedRowsAllowedBeforeFullPull() {
        XCTAssertEqual(decide(.create(.transactions), me: bia, hydrated: false), .allowed)
        XCTAssertEqual(decide(.edit(.transactions, createdBy: bia), me: bia, hydrated: false), .allowed)
    }

    func testAutomaticPassNeedsDeleteAll() {
        XCTAssertEqual(decide(.automaticPass(.transactions), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.automaticPass(.transactions), me: bia, bia: only(.deleteAll, on: .transactions)), .allowed)
        XCTAssertEqual(decide(.automaticPass(.budgets), me: bia, bia: only(.deleteAll, on: .transactions)),
                       .denied(.noPermission))
    }

    // MARK: - Members

    func testRemovedAndUnknownLoginsMayDoNothing() {
        XCTAssertEqual(decide(.create(.transactions), me: cadu), .denied(.notAMember))
        XCTAssertEqual(decide(.leave, me: "stranger"), .denied(.notAMember))
    }

    func testOnlyOwnerManagesTheGroup() {
        XCTAssertEqual(decide(.deleteGroup, me: bia, bia: .fullAccess), .denied(.onlyOwner))
        XCTAssertEqual(decide(.rename, me: bia, bia: .fullAccess), .denied(.onlyOwner))
        XCTAssertEqual(decide(.editPermissions(memberUid: bia), me: bia, bia: .fullAccess), .denied(.onlyOwner))
        XCTAssertEqual(decide(.editPermissions(memberUid: dani), me: bia, bia: .fullAccess), .denied(.onlyOwner))
        XCTAssertEqual(decide(.deleteGroup, me: owner), .allowed)
        XCTAssertEqual(decide(.editPermissions(memberUid: bia), me: owner), .allowed)
    }

    func testRemoveMembers() {
        XCTAssertEqual(decide(.removeMember(uid: dani), me: owner), .allowed)
        XCTAssertEqual(decide(.removeMember(uid: dani), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.removeMember(uid: dani), me: bia, bia: .fullAccess), .allowed)
        XCTAssertEqual(decide(.removeMember(uid: owner), me: bia, bia: .fullAccess), .denied(.cannotRemoveOwner))
        XCTAssertEqual(decide(.removeMember(uid: owner), me: owner), .denied(.ownerCanNotLeave))
    }

    func testLeave() {
        XCTAssertEqual(decide(.leave, me: owner), .denied(.ownerCanNotLeave))
        XCTAssertEqual(decide(.leave, me: bia), .allowed)
    }

    func testInviteNeedsOwnerOrSwitch() {
        XCTAssertEqual(decide(.invite, me: bia, bia: .memberDefault), .denied(.noPermission))
        XCTAssertEqual(decide(.invite, me: bia, bia: .fullAccess), .allowed)
        XCTAssertEqual(decide(.invite, me: owner), .allowed)
    }

    // MARK: - Presets and wire

    func testPresets() {
        for kind in GroupDataKind.allCases {
            for action in GroupDataAction.allCases {
                XCTAssertFalse(GroupPermissions.viewOnly.allows(action, on: kind))
                XCTAssertTrue(GroupPermissions.fullAccess.allows(action, on: kind))
            }
        }
        XCTAssertFalse(GroupPermissions.memberDefault.canInvite)
        XCTAssertTrue(GroupPermissions.fullAccess.canInvite && GroupPermissions.fullAccess.canRemoveMembers)
    }

    func testWireRoundTripAndMissingKeysAreOff() {
        var custom = only(.editOwn, on: .budgets)
        custom.set(.create, on: .cards, true)
        custom.canRemoveMembers = true
        custom.publishesPersonalLedger = true
        XCTAssertEqual(GroupPermissions.fromJSON(custom.asJSON), custom)
        for preset in [GroupPermissions.viewOnly, .memberDefault, .fullAccess] {
            XCTAssertEqual(GroupPermissions.fromJSON(preset.asJSON), preset)
        }
        XCTAssertEqual(GroupPermissions.fromJSON(#"{"transactions.create":true,"future.switch":true}"#),
                       only(.create, on: .transactions))
        XCTAssertEqual(GroupPermissions.fromJSON("not json"), .viewOnly)
    }

    func testOldCanAddSwitchesReadAsMemberDefault() {
        // A member saved with the old "Can add" preset carries exactly these switches.
        let canAdd = #"{"transactions.create":true,"transactions.editOwn":true,"transactions.deleteOwn":true,"budgets.create":true,"budgets.editOwn":true,"budgets.deleteOwn":true}"#
        XCTAssertEqual(GroupPermissions.fromJSON(canAdd), .memberDefault)
    }

    func testSwitchOffRemovesIt() {
        var permissions = GroupPermissions.memberDefault
        for kind in [GroupDataKind.transactions, .budgets] {
            for action in [GroupDataAction.create, .editOwn, .deleteOwn] { permissions.set(action, on: kind, false) }
        }
        XCTAssertEqual(permissions, .viewOnly)
    }

    // MARK: - Transparent Mode

    func testOnlyTheMemberSetsTransparentMode() {
        XCTAssertEqual(decide(.setPublishesPersonalLedger(memberUid: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.setPublishesPersonalLedger(memberUid: bia), me: owner), .denied(.noPermission))
    }

    func testTransparentModeDefaultsOff() {
        for preset in [GroupPermissions.viewOnly, .memberDefault, .fullAccess] {
            XCTAssertFalse(preset.publishesPersonalLedger)
        }
        XCTAssertFalse(GroupPermissions.fromJSON("{}").publishesPersonalLedger)
    }

    func testOwnerAlwaysHasFullAccess() {
        let made = FamilyGroup(name: "Casa", ownerUid: owner, ownerName: "Ana")
        XCTAssertEqual(made.members.first?.role, .owner)
        XCTAssertEqual(made.members.first?.permissions, .fullAccess)
    }

    // MARK: - Space identity

    func testSpaceZoneNamesRoundTrip() {
        XCTAssertEqual(SyncSpace(cloudKitZoneName: SyncCloudRecordFormat.zoneName), .personal)
        XCTAssertEqual(SyncSpace(cloudKitZoneName: SyncSpace.group("G1").cloudKitZoneName), .group("G1"))
        XCTAssertNil(SyncSpace(cloudKitZoneName: "Group-"))
        XCTAssertNil(SyncSpace(cloudKitZoneName: "com.apple.coredata.cloudkit.zone"))
        XCTAssertEqual(SyncSpace.personal.stateSuffix, "", "personal state keys must not move")
        XCTAssertNotEqual(SyncSpace.group("G1").stateSuffix, SyncSpace.group("G2").stateSuffix)
    }

    func testPublishedCopyNeverReusesThePersonalUuid() {
        let personal = "8F0C1A2B-0000-4000-8000-000000000001"
        let copyA = GroupIdentity.publishedCopyUuid(groupId: "G1", personalUuid: personal)
        XCTAssertNotEqual(copyA, personal)
        XCTAssertEqual(copyA, GroupIdentity.publishedCopyUuid(groupId: "G1", personalUuid: personal),
                       "two devices of one member must make the same copy")
        XCTAssertNotEqual(copyA, GroupIdentity.publishedCopyUuid(groupId: "G2", personalUuid: personal))
    }

    func testBuiltInCategoriesStayOutOfGroupSpaces() {
        XCTAssertFalse(GroupIdentity.isSentInGroupSpace(table: "categories", uuid: "builtin.food"))
        XCTAssertTrue(GroupIdentity.isSentInGroupSpace(table: "categories", uuid: UUID().uuidString))
        XCTAssertTrue(GroupIdentity.isSentInGroupSpace(table: "transactions", uuid: "builtin.food"))
    }
}
