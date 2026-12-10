//
//  GroupPermissions.swift
//  Finova
//
//  What one member may do in a family group (Arthur, 2026-12-10): one switch per kind of data and
//  per action, set per member by the owner. The old presets (release/v1.6.0-sync-family) are kept
//  as quick starting points. The owner can always do everything (`GroupRules`).
//
//  Travels inside the `group_members` row payload as a flat JSON object of
//  `"<kind>.<action>": true/false`. A key that is missing is OFF, so an older app never gives a
//  member more than the owner set, and a new switch starts OFF everywhere. The old `canXxx` keys
//  are not read: they only ever lived in the old sync's CloudKit container, which the new sync
//  never opens, and no shipped build had groups.
//

import Foundation

/// The kinds of group data a switch is about.
enum GroupDataKind: String, CaseIterable, Codable {
    case transactions
    /// Budgets and allocations.
    case budgets
    /// Credit cards and their statements, paying a statement included.
    case cards
}

/// "Own" = rows this member made. "All" = everyone's rows, and rows with no known maker.
enum GroupDataAction: String, CaseIterable, Codable {
    case create
    case editOwn
    case editAll
    case deleteOwn
    case deleteAll
}

struct GroupPermissions: Equatable {
    private(set) var data: [GroupDataKind: Set<GroupDataAction>]
    var canInvite: Bool
    /// Remove other members. Never the owner.
    var canRemoveMembers: Bool
    /// Transparent Mode. Set by the member themselves, never by the group owner: it is a decision
    /// to publish, not a permission that is granted. Default OFF. ON publishes a COPY of the
    /// member's personal rows into the group; personal rows never change.
    var publishesPersonalLedger: Bool

    init(data: [GroupDataKind: Set<GroupDataAction>] = [:], canInvite: Bool = false,
         canRemoveMembers: Bool = false, publishesPersonalLedger: Bool = false) {
        self.data = data.filter { !$0.value.isEmpty }
        self.canInvite = canInvite
        self.canRemoveMembers = canRemoveMembers
        self.publishesPersonalLedger = publishesPersonalLedger
    }

    func allows(_ action: GroupDataAction, on kind: GroupDataKind) -> Bool {
        data[kind]?.contains(action) ?? false
    }

    mutating func set(_ action: GroupDataAction, on kind: GroupDataKind, _ on: Bool) {
        var actions = data[kind] ?? []
        if on { actions.insert(action) } else { actions.remove(action) }
        data[kind] = actions.isEmpty ? nil : actions
    }

    // MARK: - Presets

    private static let allData = Dictionary(uniqueKeysWithValues:
        GroupDataKind.allCases.map { ($0, Set(GroupDataAction.allCases)) })

    // Three presets (Arthur, 2026-12-10), from the old groups code, mapped onto the new switches.
    // The old "own budgets" and "own allocations" switches become the one budgets kind. The old
    // "Can add" preset is dropped: without "view cards" it had the same switches as Member default.
    // A member's switches are saved, never a preset name, so a member set up with "Can add" keeps
    // working: its saved switches are Member default's.

    static let viewOnly = GroupPermissions()

    /// The default for a new member: their own transactions, budgets and allocations.
    static let memberDefault = GroupPermissions(data: [
        .transactions: [.create, .editOwn, .deleteOwn],
        .budgets: [.create, .editOwn, .deleteOwn],
    ])

    static let fullAccess = GroupPermissions(data: allData, canInvite: true, canRemoveMembers: true)

    // MARK: - Wire

    private static let inviteKey = "members.invite"
    private static let removeKey = "members.remove"
    private static let publishKey = "publishesPersonalLedger"

    private static func key(_ kind: GroupDataKind, _ action: GroupDataAction) -> String {
        "\(kind.rawValue).\(action.rawValue)"
    }

    var asJSON: String {
        var flags: [String: Bool] = [:]
        for kind in GroupDataKind.allCases {
            for action in GroupDataAction.allCases { flags[Self.key(kind, action)] = allows(action, on: kind) }
        }
        flags[Self.inviteKey] = canInvite
        flags[Self.removeKey] = canRemoveMembers
        flags[Self.publishKey] = publishesPersonalLedger
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(flags), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// Missing or unreadable keys are OFF. An unreadable object is View only, never more.
    static func fromJSON(_ json: String) -> GroupPermissions {
        let flags = (try? JSONDecoder().decode([String: Bool].self, from: Data(json.utf8))) ?? [:]
        var permissions = GroupPermissions()
        for kind in GroupDataKind.allCases {
            for action in GroupDataAction.allCases where flags[key(kind, action)] == true {
                permissions.set(action, on: kind, true)
            }
        }
        permissions.canInvite = flags[inviteKey] == true
        permissions.canRemoveMembers = flags[removeKey] == true
        permissions.publishesPersonalLedger = flags[publishKey] == true
        return permissions
    }
}
