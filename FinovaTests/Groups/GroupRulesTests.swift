//
//  GroupRulesTests.swift
//  FinovaTests
//
//  Family groups, local model: the ownership and hydration rules, roles, and space identity.
//

import XCTest
@testable import Finova

final class GroupRulesTests: XCTestCase {

    private let owner = "uid-owner"
    private let bia = "uid-bia"
    private let cadu = "uid-cadu"

    private func group(biaPermissions: GroupPermissions = .memberDefault) -> FamilyGroup {
        var group = FamilyGroup(name: "Casa", ownerUid: owner, ownerName: "Ana")
        group.members.append(GroupMember(uid: bia, name: "Bia", permissions: biaPermissions))
        group.members.append(GroupMember(uid: cadu, name: "Cadu", isRemoved: true))
        return group
    }

    private func decide(_ action: GroupAction, me: String, hydrated: Bool = true,
                        biaPermissions: GroupPermissions = .memberDefault) -> GroupDecision {
        GroupRules.decide(action, me: me, in: group(biaPermissions: biaPermissions), hydrated: hydrated)
    }

    // MARK: - Ownership

    func testMemberDeletesOwnRowOnly() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.delete(.transaction, createdBy: owner), me: bia), .denied(.notYourRow))
    }

    func testFullAccessNeverWidensOwnership() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: owner), me: bia, biaPermissions: .fullAccess),
                       .denied(.notYourRow))
        XCTAssertEqual(decide(.automaticPass(createdBy: owner), me: bia, biaPermissions: .fullAccess),
                       .denied(.notYourRow))
    }

    func testOwnerDeletesAnyRow() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: bia), me: owner), .allowed)
        XCTAssertEqual(decide(.delete(.card, createdBy: nil), me: owner), .allowed)
    }

    func testRowWithNoCreatorIsNotMine() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: nil), me: bia), .denied(.notYourRow))
        XCTAssertEqual(decide(.automaticPass(createdBy: nil), me: bia), .denied(.notYourRow))
        XCTAssertEqual(decide(.edit(.transaction, createdBy: nil), me: bia), .denied(.noPermission))
    }

    func testPermissionsStillNarrowOwnRows() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: bia), me: bia, biaPermissions: .viewOnly),
                       .denied(.noPermission))
        XCTAssertEqual(decide(.create(.transaction), me: bia, biaPermissions: .viewOnly), .denied(.noPermission))
    }

    func testEditOthersRowsNeedsAllDataPermission() {
        XCTAssertEqual(decide(.edit(.transaction, createdBy: owner), me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.edit(.transaction, createdBy: owner), me: bia, biaPermissions: .fullAccess), .allowed)
        XCTAssertEqual(decide(.edit(.transaction, createdBy: bia), me: bia), .allowed)
    }

    // MARK: - Hydration

    func testNothingDestructiveBeforeFullPull() {
        XCTAssertEqual(decide(.delete(.transaction, createdBy: owner), me: owner, hydrated: false), .denied(.notHydrated))
        XCTAssertEqual(decide(.automaticPass(createdBy: owner), me: owner, hydrated: false), .denied(.notHydrated))
        XCTAssertEqual(decide(.generateRows, me: owner, hydrated: false), .denied(.notHydrated))
    }

    func testTypedRowsAllowedBeforeFullPull() {
        XCTAssertEqual(decide(.create(.transaction), me: bia, hydrated: false), .allowed)
    }

    // MARK: - Membership

    func testRemovedAndUnknownLoginsMayDoNothing() {
        XCTAssertEqual(decide(.create(.transaction), me: cadu), .denied(.notAMember))
        XCTAssertEqual(decide(.leave, me: "stranger"), .denied(.notAMember))
    }

    func testOnlyOwnerManagesTheGroup() {
        XCTAssertEqual(decide(.deleteGroup, me: bia), .denied(.onlyOwner))
        XCTAssertEqual(decide(.rename, me: bia), .denied(.onlyOwner))
        XCTAssertEqual(decide(.removeMember(uid: owner), me: bia), .denied(.onlyOwner))
        XCTAssertEqual(decide(.editPermissions(memberUid: bia), me: bia), .denied(.onlyOwner))
        XCTAssertEqual(decide(.deleteGroup, me: owner), .allowed)
        XCTAssertEqual(decide(.removeMember(uid: bia), me: owner), .allowed)
    }

    func testOwnerCanNotLeaveOrRemoveThemself() {
        XCTAssertEqual(decide(.leave, me: owner), .denied(.ownerCanNotLeave))
        XCTAssertEqual(decide(.removeMember(uid: owner), me: owner), .denied(.ownerCanNotLeave))
        XCTAssertEqual(decide(.leave, me: bia), .allowed)
    }

    func testInviteNeedsOwnerOrPermission() {
        XCTAssertEqual(decide(.invite, me: bia), .denied(.noPermission))
        XCTAssertEqual(decide(.invite, me: bia, biaPermissions: .fullAccess), .allowed)
        XCTAssertEqual(decide(.invite, me: owner), .allowed)
    }

    // MARK: - Transparent Mode

    func testOnlyTheMemberSetsTransparentMode() {
        XCTAssertEqual(decide(.setPublishesPersonalLedger(memberUid: bia), me: bia), .allowed)
        XCTAssertEqual(decide(.setPublishesPersonalLedger(memberUid: bia), me: owner), .denied(.noPermission))
    }

    func testTransparentModeDefaultsOff() {
        XCTAssertFalse(GroupPermissions.memberDefault.publishesPersonalLedger)
        XCTAssertFalse(GroupPermissions.fullAccess.publishesPersonalLedger)
        let old = #"{"canCreateTransactions":true,"canEditTransactions":false,"canDeleteTransactions":false,"canEditBudgets":false,"canEditAllocations":false,"canViewCreditCards":false,"canManageCreditCards":false,"canInviteMembers":false}"#
        XCTAssertFalse(GroupPermissions.fromJSON(old).publishesPersonalLedger)
        XCTAssertEqual(GroupPermissions.fromJSON(GroupPermissions.canAdd.asJSON), .canAdd)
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
