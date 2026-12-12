//
//  GroupOwnershipGate.swift
//  Finova
//
//  Who may OWN (create) a family group (docs/family-groups-build.md rule 9). Joining is free.
//

import Foundation

enum GroupOwnershipGate {
    /// True for now. When branch claude/subscriptions-acf4d3 merges, this returns
    /// `Entitlements.shared.canOwnGroup` (the Family plan).
    static func canOwnGroup() -> Bool {
        true
    }
}
