//
//  GroupRules.swift
//  Finova
//
//  Who may do what in a family group. Pure code, the one place every screen and every automatic
//  pass asks. Rules kept from the old groups code (they came from real data loss):
//
//  - Ownership: a device never deletes or repairs a group row it does not own. It owns a row when
//    `created_by_uid` is this login, or when this login is the group owner. A row with no
//    `created_by_uid` belongs to nobody we can prove, so only the owner may delete it (the old code
//    treated it as "mine", and 822 old rows with no creator moved into a group that way).
//  - Hydration: before this device finished a verified full pull of the group space, it deletes
//    nothing there, generates nothing and repairs nothing. It may add rows the user typed.
//  - Permissions (the old presets) narrow what a member may do. They never widen the ownership rule.
//

import Foundation

enum GroupRowKind: Equatable {
    case transaction
    case budget
    case allocation
    case card
}

enum GroupAction: Equatable {
    case create(GroupRowKind)
    case edit(GroupRowKind, createdBy: String?)
    case delete(GroupRowKind, createdBy: String?)
    /// Duplicate cleanup, generated-row repair, any pass the user did not tap.
    case automaticPass(createdBy: String?)
    /// Recurring months, installments, statements made by the app.
    case generateRows
    case invite
    case removeMember(uid: String)
    case rename
    case deleteGroup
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
    /// The row belongs to another member (ownership rule).
    case notYourRow
    case onlyOwner
    case noPermission
    /// The owner can not leave: the group lives in the owner's cloud space. Delete it instead.
    case ownerCanNotLeave
}

enum GroupRules {

    static func decide(_ action: GroupAction, me: String, in group: FamilyGroup,
                       hydrated: Bool) -> GroupDecision {
        guard let member = group.activeMember(me) else { return .denied(.notAMember) }
        let isOwner = group.isOwner(me)
        let can = member.permissions

        func owns(_ createdBy: String?) -> Bool {
            isOwner || (createdBy != nil && createdBy == me)
        }

        switch action {
        case .create(let kind):
            return allowedIf(mayCreate(kind, can))

        case .edit(let kind, let createdBy):
            let mine = createdBy != nil && createdBy == me
            return allowedIf(isOwner || mayEdit(kind, mine: mine, can))

        case .delete(let kind, let createdBy):
            guard hydrated else { return .denied(.notHydrated) }
            guard owns(createdBy) else { return .denied(.notYourRow) }
            let mine = createdBy != nil && createdBy == me
            return allowedIf(isOwner || mayDelete(kind, mine: mine, can))

        case .automaticPass(let createdBy):
            guard hydrated else { return .denied(.notHydrated) }
            return owns(createdBy) ? .allowed : .denied(.notYourRow)

        case .generateRows:
            return hydrated ? .allowed : .denied(.notHydrated)

        case .invite:
            return allowedIf(isOwner || can.canInviteMembers)

        case .removeMember(let uid):
            guard isOwner else { return .denied(.onlyOwner) }
            return uid == me ? .denied(.ownerCanNotLeave) : .allowed

        case .rename, .deleteGroup:
            return isOwner ? .allowed : .denied(.onlyOwner)

        case .editPermissions(let uid):
            guard isOwner else { return .denied(.onlyOwner) }
            return uid == me ? .denied(.noPermission) : .allowed

        case .leave:
            return isOwner ? .denied(.ownerCanNotLeave) : .allowed

        case .setPublishesPersonalLedger(let uid):
            return uid == me ? .allowed : .denied(.noPermission)
        }
    }

    private static func allowedIf(_ ok: Bool) -> GroupDecision {
        ok ? .allowed : .denied(.noPermission)
    }

    private static func mayCreate(_ kind: GroupRowKind, _ can: GroupPermissions) -> Bool {
        switch kind {
        case .transaction: return can.canCreateTransactions
        case .budget: return can.canEditBudgets || can.canEditOwnBudgets
        case .allocation: return can.canEditAllocations || can.canEditOwnAllocations
        case .card: return can.canManageCreditCards
        }
    }

    private static func mayEdit(_ kind: GroupRowKind, mine: Bool, _ can: GroupPermissions) -> Bool {
        switch kind {
        case .transaction: return can.canEditTransactions || (mine && can.canEditOwnTransactions)
        case .budget: return can.canEditBudgets || (mine && can.canEditOwnBudgets)
        case .allocation: return can.canEditAllocations || (mine && can.canEditOwnAllocations)
        case .card: return can.canManageCreditCards
        }
    }

    /// Only for rows the ownership rule already allows (`mine`, since owners return earlier).
    private static func mayDelete(_ kind: GroupRowKind, mine: Bool, _ can: GroupPermissions) -> Bool {
        guard mine else { return false }
        switch kind {
        case .transaction: return can.canDeleteTransactions || can.canDeleteOwnTransactions
        case .budget: return can.canEditBudgets || can.canEditOwnBudgets
        case .allocation: return can.canEditAllocations || can.canEditOwnAllocations
        case .card: return can.canManageCreditCards
        }
    }
}
