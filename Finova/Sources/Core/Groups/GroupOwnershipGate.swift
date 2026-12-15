//
//  GroupOwnershipGate.swift
//  Finova
//
//  Who may OWN (create) a family group (docs/family-groups-build.md rule 9). Joining is free.
//

import Foundation

enum GroupOwnershipGate {
    /// Only the Family plan owns a group: bought on this Apple ID, or a Family gift (gift list).
    /// Plus, Founders, Apple Family Sharing copies and the `paywall_enabled` kill switch do not
    /// (EntitlementPolicy.canOwnGroup).
    static func canOwnGroup() -> Bool {
        #if DEBUG
        if let ownerForTests { return ownerForTests }
        #endif
        return Entitlements.shared.canOwnGroup
    }

    #if DEBUG
    /// Tests of the group services only: they are not about the plan. Reset it in tearDown.
    static var ownerForTests: Bool?
    #endif
}
