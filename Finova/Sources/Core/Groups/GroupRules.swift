//
//  GroupRules.swift
//  Finova
//
//  Who may do what in a family group. Pure code: the one function that screens, the data layer and
//  automatic passes are meant to ask (none calls it yet; the group screens and group sync will).
//
//  Arthur's model (2026-12-10): group data belongs to the GROUP, not to the member who made it.
//  The owner can do everything. Every other member has their own switches (`GroupPermissions`).
//
//  Safety rules kept from the old groups code (they came from real data loss):
//  - Hydration: before this device finished a verified full pull of the group space, it deletes
//    nothing there, generates nothing and repairs nothing. It may add rows the user typed.
//  - Delete is allowed by permission only: "own" for rows this login made, "all" for everyone
//    else's. A row with no known maker is never "own" (822 old rows with no maker once moved into
//    a group because the old code called them "mine").
//  - Automatic passes (duplicate cleanup, repairs) need the "delete all" switch for the kind.
//  - Rows are always found by zone + uuid (see `SyncSpace`), never by record name alone.
//

import Foundation

enum GroupAction: Equatable {
    case create(GroupDataKind)
    case edit(GroupDataKind, createdBy: String?)
    case delete(GroupDataKind, createdBy: String?)
    /// Duplicate cleanup, generated-row repair, any pass the user did not tap.
    case automaticPass(GroupDataKind)
    /// Recurring months, installments, statements made by the app.
    case generateRows
    case invite
    case removeMember(uid: String)
    case rename
    case deleteGroup
    /// The owner moves the group to the other cloud (iCloud or Google Drive) (`GroupCloudMove`).
    case moveCloud
    /// Creating, renaming, archiving or deleting a group wallet, and correcting its balance.
    case manageWallets
    case leave
    /// Transparent Mode of one member. Only that member may change it.
    case setPublishesPersonalLedger(memberUid: String)
    case editPermissions(memberUid: String)
}

enum GroupDecision: Equatable {
    case allowed
    case denied(GroupDenial)

    var isAllowed: Bool { self == .allowed }
}

enum GroupDenial: Equatable {
    case notAMember
    /// The group space's first full pull is not done on this device yet.
    case notHydrated
    /// The owner did not give this member the switch.
    case noPermission
    case onlyOwner
    /// The owner can not leave: the group lives in the owner's cloud space. Delete it instead.
    case ownerCanNotLeave
    case cannotRemoveOwner
}

enum GroupRules {

    static func decide(_ action: GroupAction, me: String, in group: FamilyGroup,
                       hydrated: Bool) -> GroupDecision {
        guard let member = group.activeMember(me) else { return .denied(.notAMember) }
        let isOwner = group.isOwner(me)
        let can = member.permissions

        func dataSwitch(_ kind: GroupDataKind, own: GroupDataAction, all: GroupDataAction,
                        createdBy: String?) -> GroupDecision {
            if isOwner { return .allowed }
            let mine = createdBy != nil && createdBy == me
            let ok = can.allows(all, on: kind) || (mine && can.allows(own, on: kind))
            return ok ? .allowed : .denied(.noPermission)
        }

        switch action {
        case .create(let kind):
            return isOwner || can.allows(.create, on: kind) ? .allowed : .denied(.noPermission)

        case .edit(let kind, let createdBy):
            return dataSwitch(kind, own: .editOwn, all: .editAll, createdBy: createdBy)

        case .delete(let kind, let createdBy):
            guard hydrated else { return .denied(.notHydrated) }
            return dataSwitch(kind, own: .deleteOwn, all: .deleteAll, createdBy: createdBy)

        case .automaticPass(let kind):
            guard hydrated else { return .denied(.notHydrated) }
            return isOwner || can.allows(.deleteAll, on: kind) ? .allowed : .denied(.noPermission)

        case .generateRows:
            return hydrated ? .allowed : .denied(.notHydrated)

        case .invite:
            return isOwner || can.canInvite ? .allowed : .denied(.noPermission)

        case .removeMember(let uid):
            if group.isOwner(uid) { return .denied(isOwner ? .ownerCanNotLeave : .cannotRemoveOwner) }
            if uid == me { return .denied(.noPermission) }  // leaving is `.leave`
            return isOwner || can.canRemoveMembers ? .allowed : .denied(.noPermission)

        case .manageWallets:
            guard hydrated else { return .denied(.notHydrated) }
            return isOwner ? .allowed : .denied(.onlyOwner)

        case .rename, .deleteGroup:
            return isOwner ? .allowed : .denied(.onlyOwner)

        case .moveCloud:
            guard isOwner else { return .denied(.onlyOwner) }
            return hydrated ? .allowed : .denied(.notHydrated)

        case .editPermissions(let uid):
            guard isOwner else { return .denied(.onlyOwner) }
            return uid == me ? .denied(.noPermission) : .allowed

        case .leave:
            return isOwner ? .denied(.ownerCanNotLeave) : .allowed

        case .setPublishesPersonalLedger(let uid):
            return uid == me ? .allowed : .denied(.noPermission)
        }
    }
}
