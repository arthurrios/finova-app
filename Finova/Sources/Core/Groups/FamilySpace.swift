//
//  FamilySpace.swift
//  Finova
//
//  The active group on a limited person's phone: what the owner's phone worked out for them
//  (`FamilyPartView`) and the rows this phone holds. The dashboard, the allocation details, the tabs and
//  the balance alerts read it, so none of them adds up a ledger that is not whole.
//

import Foundation

struct FamilySpace {
    let groupId: String
    let person: FamilyPerson
    let ownerName: String
    /// False until the owner's phone sent this person's part: there is nothing true to show yet.
    let hasArrived: Bool
    private let part: FamilyPartView
    private let entries: [String: [FamilyEntry]]

    /// True when the signed-in login sees only its part of the active group. One small read.
    static func isLimited(_ space: ActiveSpace = .shared) -> Bool {
        guard let groupId = space.groupId, let uid = space.currentAccount else { return false }
        return isLimited(uid: uid, groupId: groupId, space: space)
    }

    /// The owner always sees everything, whatever a row says.
    private static func isLimited(uid: String, groupId: String, space: ActiveSpace) -> Bool {
        FamilyGroupStore.isLimited(uid: uid, groupId: groupId, db: space.database) && space.currentGroup?.isOwner(uid) == false
    }

    /// Nil in the personal space, and for everyone who sees the whole group.
    static func load(_ space: ActiveSpace = .shared) -> FamilySpace? {
        guard let groupId = space.groupId, let uid = space.currentAccount else { return nil }
        return load(groupId: groupId, uid: uid, db: space.database)
    }

    /// Any group on this phone, on screen or not.
    static func load(groupId: String, uid: String, db: DBHelper) -> FamilySpace? {
        guard let me = FamilyGroupStore.member(uid, groupId: groupId, db: db), me.isLimited,
              let group = GroupSpaceStore.load(groupId: groupId, db: db), !group.isOwner(uid) else { return nil }
        let view = FamilyGroupStore.partViewText(groupId: groupId, db: db)
        return FamilySpace(
            groupId: groupId,
            person: FamilyPerson(id: uid, name: group.activeMember(uid)?.name ?? "", email: "", hasJoined: true, access: me.access),
            ownerName: group.members.first { group.isOwner($0.uid) }?.name ?? "",
            hasArrived: view != nil, part: FamilyPartView(text: view),
            entries: FamilyLedgerReader.entries(groupId: groupId, account: uid, db: db))
    }

    func view(_ month: Date) -> FamilyMemberView {
        guard hasArrived else { return FamilyMemberView(isSettingUp: true) }
        let key = FamilyPartView.monthKey(month)
        return part.view(month: key, person: person, entries: entries[key] ?? []) { TransactionCategory(key: $0).displayName }
    }

    /// The numbers of the month card. No balance unless the owner lets them see it.
    func card(_ month: Date) -> FamilyCard {
        FamilyCard.make(for: person, view: view(month), allocations: [])
    }

    /// Nil when this person may not see the allocation.
    func detail(_ key: String, month: Date) -> FamilyAllocationDetail? {
        FamilyAllocationDetail.make(key, for: person, people: [], view: view(month), allocations: [])
    }
}
