//
//  GroupWriteGate.swift
//  Finova
//
//  Layer 1 of the group permissions (docs/family-groups-plan.md 9.3 A) at the data layer: every
//  write in a group space asks `GroupRules` first, and a denied write changes nothing. Screens ask
//  the same questions to show a lock (`GroupLockedAction`).
//
//  Personal rows (`shared_group_id IS NULL`) are always allowed: nothing here changes how the
//  personal space works.
//

import Foundation

/// A write a group member may not make. Nothing was written.
struct GroupWriteDenied: Error, Equatable {
    let action: GroupAction
    let denial: GroupDenial
    let groupId: String
}

/// The local tables a group space writes, and the permission kind of each.
enum GroupDataTable: String {
    case transactions = "Transactions"
    case allocations = "BudgetAllocations"
    case walletAllocations = "CurrencyBudgetAllocations"
    case cards = "CreditCards"
    case statements = "CreditCardStatements"

    var kind: GroupDataKind {
        switch self {
        case .transactions: return .transactions
        case .allocations, .walletAllocations: return .budgets
        case .cards, .statements: return .cards
        }
    }
}

enum GroupWriteGate {

    // MARK: - Active space

    /// A decision in the active space. Personal → allowed.
    static func decide(_ action: GroupAction, space: ActiveSpace = .shared) -> GroupDecision {
        guard let groupId = space.groupId else { return .allowed }
        return decide(action, groupId: groupId, space: space)
    }

    static func allows(_ action: GroupAction, space: ActiveSpace = .shared) -> Bool {
        decide(action, space: space).isAllowed
    }

    /// Adding a row of `kind` in the active space.
    static func checkCreate(_ kind: GroupDataKind, space: ActiveSpace = .shared) throws {
        guard let groupId = space.groupId else { return }
        try require(.create(kind), groupId: groupId, space: space)
    }

    /// Generated rows (recurring months, installments, statements the app makes) and repairs in the
    /// active space. Personal → true. A group: only after its first full pull.
    static func mayGenerateRows(space: ActiveSpace = .shared) -> Bool {
        allows(.generateRows, space: space)
    }

    /// Duplicate cleanup and other passes the user did not tap. A group: full pull done AND the
    /// delete-everyone's switch for the kind (or the owner).
    static func mayRunAutomaticPass(_ kind: GroupDataKind, space: ActiveSpace = .shared) -> Bool {
        allows(.automaticPass(kind), space: space)
    }

    // MARK: - One row

    /// The decision for editing or deleting one row, by the row's own space (not the screen's).
    /// Rows that are personal, or not found, are allowed (the write itself then does nothing).
    static func decideRow(_ table: GroupDataTable, id: Int, delete: Bool,
                          space: ActiveSpace = .shared) -> GroupDecision {
        guard let owner = rowOwner(table, id: id, db: space.database), let groupId = owner.groupId else {
            return .allowed
        }
        let action: GroupAction = delete ? .delete(table.kind, createdBy: owner.createdBy)
                                         : .edit(table.kind, createdBy: owner.createdBy)
        return decide(action, groupId: groupId, space: space)
    }

    /// Throws `GroupWriteDenied` when any of the rows may not be changed. Checked before the first
    /// write, so a denied batch writes nothing.
    static func checkRows(_ table: GroupDataTable, ids: [Int], delete: Bool,
                          space: ActiveSpace = .shared) throws {
        for id in ids {
            if case .denied(let denial) = decideRow(table, id: id, delete: delete, space: space),
               let owner = rowOwner(table, id: id, db: space.database), let groupId = owner.groupId {
                let action: GroupAction = delete ? .delete(table.kind, createdBy: owner.createdBy)
                                                 : .edit(table.kind, createdBy: owner.createdBy)
                throw GroupWriteDenied(action: action, denial: denial, groupId: groupId)
            }
        }
    }

    /// True when the row belongs to a group (so a delete must leave a tombstone).
    static func isGroupRow(_ table: GroupDataTable, id: Int, space: ActiveSpace = .shared) -> Bool {
        rowOwner(table, id: id, db: space.database)?.groupId != nil
    }

    // MARK: - Budgets (keyed by month, not by id)

    /// Editing or deleting the active space's budget of one month. Personal → no-op.
    static func checkBudget(monthDate: Int, delete: Bool, space: ActiveSpace = .shared) throws {
        guard let groupId = space.groupId else { return }
        let row = space.database.queryRows("""
            SELECT created_by_uid FROM Budgets
             WHERE month_date = ? AND shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0)
             ORDER BY updated_at DESC LIMIT 1;
            """, [monthDate, groupId]).first
        guard let row else { return }
        let createdBy = row["created_by_uid"] as? String
        let action: GroupAction = delete ? .delete(.budgets, createdBy: createdBy) : .edit(.budgets, createdBy: createdBy)
        try require(action, groupId: groupId, space: space)
    }

    // MARK: - Helpers

    static func decide(_ action: GroupAction, groupId: String, space: ActiveSpace = .shared) -> GroupDecision {
        guard let uid = space.currentAccount else { return .denied(.notAMember) }
        guard let group = GroupSpaceStore.load(groupId: groupId, db: space.database) else {
            return .denied(.notAMember)
        }
        return GroupRules.decide(action, me: uid, in: group, hydrated: space.isHydrated(groupId, uid))
    }

    private static func require(_ action: GroupAction, groupId: String, space: ActiveSpace) throws {
        if case .denied(let denial) = decide(action, groupId: groupId, space: space) {
            throw GroupWriteDenied(action: action, denial: denial, groupId: groupId)
        }
    }

    private static func rowOwner(_ table: GroupDataTable, id: Int, db: DBHelper) -> (groupId: String?, createdBy: String?)? {
        guard let row = db.queryRows(
            "SELECT shared_group_id, created_by_uid FROM \(table.rawValue) WHERE id = ?;", [id]).first
        else { return nil }
        return (row["shared_group_id"] as? String, row["created_by_uid"] as? String)
    }
}

extension DBHelper {
    /// The group new rows go into: the active space's group, nil for personal. Read by the insert
    /// paths (transactions, cards, allocations, budgets), so a write never lands in the wrong space.
    var activeWriteGroupId: String? { ActiveSpace.shared.groupId }
}
