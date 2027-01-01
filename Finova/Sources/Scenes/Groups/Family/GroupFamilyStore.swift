//
//  GroupFamilyStore.swift
//  Finova
//
//  A real group for the family screens: its people with what each one sees, and its months. Changes are a
//  draft until `save`: picking a preset starts moving that person's phone to its own part, so one tap
//  must not do it. Who sees one expense saves at once.
//

import UIKit

final class GroupFamilyStore: FamilyStore {
    let groupId: String
    let account: String
    private let db: DBHelper
    private var months: [String: FamilyLedger] = [:]
    private var saved: [String: FamilyAccess] = [:]
    private var roles: [String: String] = [:]
    /// The owner, in an iCloud group: the parts need iCloud, and only the owner's phone fills them.
    private(set) var mayLimit = false

    /// Nil when the group is not on this phone.
    init?(groupId: String, account: String, db: DBHelper = .shared) {
        self.groupId = groupId
        self.account = account
        self.db = db
        super.init(plan: FamilyPlan(name: "", currency: "", people: [], allocations: []),
                   ledger: FamilyLedger(balance: 0, forecast: 0, allocations: [], entries: []))
        guard reload() else { return nil }
    }

    override var isReal: Bool { true }
    override var cards: [FamilyCardChoice] { groupCards }
    private var groupCards: [FamilyCardChoice] = []
    /// What moves money for the login of this screen.
    private(set) lazy var money = FamilyMoneyService(account: account, db: db)
    override var month: Date { Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date() }

    /// Reads the group again. Drops a draft.
    @discardableResult
    func reload() -> Bool {
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db), group.activeMember(group.ownerUid) != nil else { return false }
        let access = Dictionary(FamilyGroupStore.members(groupId: groupId, db: db).map { ($0.uid, $0.access) }) { first, _ in first }
        let people = group.activeMembers.map { member in
            FamilyPerson(id: member.uid, name: GroupText.displayName(member), email: "", isOwner: group.isOwner(member.uid),
                         hasJoined: true, access: group.isOwner(member.uid) ? nil : access[member.uid] ?? nil)
        }
        saved = Dictionary(people.compactMap { person in person.access.map { (person.id, $0) } }) { first, _ in first }
        roles = Dictionary(group.activeMembers.map { ($0.uid, GroupText.roleLabel($0, in: group, db: db)) }) { first, _ in first }
        let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db)
        mayLimit = group.isOwner(account) && zone != nil && zone?.isDrive == false && zone?.ownedHere == true

        groupCards = db.queryRows("""
            SELECT uuid, name, last_four_digits FROM CreditCards
             WHERE shared_group_id = ? AND IFNULL(is_deleted, 0) = 0 AND uuid IS NOT NULL ORDER BY name, uuid;
            """, [groupId]).compactMap { row in
            guard let uuid = row["uuid"] as? String, let name = row["name"] as? String else { return nil }
            return FamilyCardChoice(id: uuid, name: [name, row["last_four_digits"] as? String].compactMap { $0 }.joined(separator: " · "))
        }

        months = FamilyLedgerReader.ledgers(groupId: groupId, account: account, withBalance: true, db: db,
                                            visibility: FamilyGroupStore.visibility(groupId: groupId, db: db))
            .mapValues { ledger in
                var ledger = ledger
                ledger.allocations = ledger.allocations.map(Self.named)
                return ledger
            }
        let current = months[FamilyPartView.monthKey(month)]
        var allocations = current?.allocations ?? []
        // Someone may have a limit in an allocation this month does not have.
        let keys = Set(allocations.map(\.key)), more = Set(saved.values.flatMap(\.sharedKeys)).subtracting(keys)
        allocations += more.sorted().map { Self.named(FamilyAllocation(key: $0, name: "", amount: 0)) }
        replace(FamilyPlan(name: group.name, currency: group.currency, people: people, allocations: allocations),
                ledger: FamilyLedger(balance: current?.balance ?? 0, forecast: current?.forecast ?? 0, allocations: allocations,
                                     entries: months.values.flatMap(\.entries)))
        return true
    }

    private static func named(_ allocation: FamilyAllocation) -> FamilyAllocation {
        FamilyAllocation(key: allocation.key, name: TransactionCategory(key: allocation.key).displayName, amount: allocation.amount)
    }

    override func ledger(in month: Date, today: Date = Date()) -> FamilyLedger {
        months[FamilyPartView.monthKey(month)] ?? FamilyLedger(balance: 0, forecast: 0, allocations: [], entries: [])
    }

    override func photo(of person: FamilyPerson) -> UIImage? { GroupFaces.shared.photo(of: person.id, groupId: groupId) }

    /// No choice yet: today's role, which sees everything.
    override func caption(of person: FamilyPerson) -> String {
        person.access == nil ? roles[person.id] ?? "" : super.caption(of: person)
    }

    // MARK: - Changes

    override var changed: [FamilyPerson] { plan.invited.filter { $0.access != saved[$0.id] } }

    /// The people Save takes something away from.
    var newlyLimited: [FamilyPerson] {
        changed.filter { !$0.seesEverything && (saved[$0.id].map(\.seesEverything) ?? true) }
    }

    override func discard() { reload() }

    override func save() async throws {
        let people = changed
        // The Drive copy of the group is whole: a limit would not hold for someone who reads it.
        let onDrive = Set((GroupSpaceStore.load(groupId: groupId, db: db)?.activeMembers ?? []).filter(GroupDriveCopy.isOnDrive).map(\.uid))
        guard !people.contains(where: { !$0.seesEverything && onDrive.contains($0.id) }) else {
            throw DriveGroupError.peopleOnDrive
        }
        for person in people {
            guard let access = person.access else { continue }
            guard mayLimit, FamilyGroupStore.save(access, uid: person.id, groupId: groupId, db: db) else {
                throw SyncStoreError.writeFailed("family access")
            }
            saved[person.id] = access
        }
        // Sent while the person waits, with the full sync screen. Saved on this phone already: without
        // iCloud it goes with the next sync, and the toast says so.
        if db === DBHelper.shared {
            let groupId = groupId, account = account
            let problem = await GroupSyncController.shared.sendSavedAccess(groupId: groupId, account: account) {
                // Someone who sees the whole group may have been View only, which iCloud holds too.
                for person in people where person.seesEverything {
                    try GroupCloudKitService.shared.updatePermissions(
                        groupId: groupId, memberUid: person.id, permissions: person.access?.permissions ?? .fullAccess, account: account)
                }
            }
            if let problem { await MainActor.run { SyncToastWindow.shared.show(.problem(problem.message(place: .icloud))) } }
        }
        tellTheApp()
    }

    override func setVisibility(_ shown: Bool?, of entryId: String, for personId: String) {
        guard mayLimit, FamilyGroupStore.setVisibility(shown, of: entryId, for: personId, groupId: groupId, db: db) else { return }
        for key in months.keys {
            guard let index = months[key]?.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            months[key]?.entries[index].visibility[personId] = shown
        }
        super.setVisibility(shown, of: entryId, for: personId)
        tellTheApp()
    }

    // MARK: - An adult's own money

    enum Question: Equatable { case canAsk, asked }

    /// Nil when there is nothing to ask: no own money, not saved yet, or they share already.
    func question(to person: FamilyPerson) -> Question? {
        guard mayLimit, let held = saved[person.id], held.preset == .independent, person.access?.preset == .independent,
              !money.sharedWithMe(groupId: groupId).contains(where: { $0.person.uid == person.id }) else { return nil }
        // After a month the owner may ask again.
        if let time = held.askedToSee, Date().timeIntervalSince1970 - TimeInterval(time) < 30 * 24 * 3600 { return .asked }
        return .canAsk
    }

    /// Saves only the question: what else was changed on the screen still waits for Save.
    func askToSee(_ person: FamilyPerson) throws {
        try money.askToSee(person.id, groupId: groupId)
        let time = FamilyGroupStore.member(person.id, groupId: groupId, db: db)?.access?.askedToSee
        saved[person.id]?.askedToSee = time
        update { $0.updateAccess(of: person.id) { $0.askedToSee = time } }
        tellTheApp()
    }

    /// "See as" and the access screens never delete an expense.
    override func remove(_ entryId: String) {}

    func removeFromGroup(_ person: FamilyPerson) async throws {
        try await GroupCloudKitService.shared.removeMember(groupId: groupId, memberUid: person.id, account: account)
    }

    private func tellTheApp() {
        let post = { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        SyncController.shared.requestSync(reason: "family access changed", delay: 0)
    }
}
