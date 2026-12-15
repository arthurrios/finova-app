//
//  GroupOwnershipGateTests.swift
//  FinovaTests
//
//  Owning an iCloud group is the Family plan's feature: never "true for everyone".
//

import XCTest
@testable import Finova

final class GroupOwnershipGateTests: XCTestCase {
    func testGateFollowsEntitlements() {
        GroupOwnershipGate.ownerForTests = nil
        XCTAssertEqual(GroupOwnershipGate.canOwnGroup(), Entitlements.shared.canOwnGroup)
    }

    func testOnlyTheFamilyPlanOwnsAGroup() {
        func owns(_ s: EntitlementPolicy.State) -> Bool { EntitlementPolicy.canOwnGroup(s) }
        XCTAssertFalse(owns(.init(tier: .free)))
        XCTAssertFalse(owns(.init(tier: .plus)))
        XCTAssertFalse(owns(.init(tier: .familyMember)), "Apple Family Sharing copy")
        XCTAssertFalse(owns(.init(tier: nil)), "not known yet")
        XCTAssertFalse(owns(.init(tier: .free, isFounder: true)), "Founders get Plus, not Family")
        XCTAssertFalse(owns(.init(tier: .free, paywallEnabled: false)), "kill switch opens Plus, not groups")
        XCTAssertTrue(owns(.init(tier: .familyOwner)))
        // A Family gift on iPhone owns a group like a buyer; a Plus gift does not.
        XCTAssertTrue(owns(.init(tier: EntitlementPolicy.combine(store: .free, gift: .familyOwner).tier)))
        XCTAssertFalse(owns(.init(tier: EntitlementPolicy.combine(store: .free, gift: .plus).tier)))
    }

}
