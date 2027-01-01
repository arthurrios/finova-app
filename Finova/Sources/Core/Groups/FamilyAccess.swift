//
//  FamilyAccess.swift
//  Finova
//
//  What each person in a family group sees and may do (Arthur, 2026-12-31): the owner picks a preset
//  per person, and per allocation an own limit, progress only, or hidden. Pure values: no database,
//  no cloud, no UIKit, so every rule here is tested on its own (`FamilyAccessTests`).
//
//  `FamilyMemberView` is the exact part of the group a limited member's phone may receive. Saved and
//  sent by `FamilyGroupStore` and `FamilyPartService`.
//
//  Amounts are in minor units (cents).
//

import Foundation

enum FamilyPreset: String, CaseIterable, Codable {
    /// Sees and does everything.
    case partner
    /// An adult with their own money in Personal. In the group, sees only what the owner picks.
    case independent
    /// Own limit per allocation.
    case teen
    /// One simple limit: an allocation of their own.
    case child
    /// Adds expenses where allowed. No amount left is shown.
    case helper
}

/// What one person gets of one allocation.
enum FamilyShare: Equatable, Codable {
    /// The default. Not even the name is shown.
    case hidden
    /// A rounded bar, no amounts.
    case progress
    /// Money set aside for this person.
    case ownLimit(Int)
    /// May add expenses here, and sees only their own.
    case addOnly
    /// The allocation as the group has it: its amount and what everyone used. A Partner's default, so
    /// turning one switch off takes away only what that switch says.
    case full
}

enum FamilyEditScope: String, Codable, CaseIterable {
    case none, own, all
}

struct FamilyAccess: Equatable, Codable {
    /// As it is saved. An Independent is saved as a Teen with `hasOwnMoney`: a build that does not know the
    /// word must still read a limited person, and never take them for one who sees everything.
    private var base: FamilyPreset
    private var hasOwnMoney: Bool?
    var seesBalance = false
    var seesIncome = false
    var seesOthersExpenses = false
    var canAdd = true
    var edits: FamilyEditScope = .own
    var canInvite = false
    /// "Change what others see". Only for a person who sees everything (`mayHoldChangeAccess`).
    private(set) var canChangeAccess = false
    /// By category key. A missing key has `defaultShare`.
    private(set) var shares: [String: FamilyShare] = [:]
    /// The Child preset's single limit.
    private(set) var simpleLimit: Int?
    /// `FamilyAlert` names the owner turned on (`FamilyAlerts`). Nil: the usual ones. Names, not the enum:
    /// one a later version adds must not make this app lose the whole choice.
    var alertNames: [String]?
    /// Uuids of the group's cards this person may use. They see their own purchases, never the bill.
    private(set) var cards: [String]?
    /// When the owner asked to see this person's own money (`FamilyShared.answered`). Nil: never asked.
    var askedToSee: Int?

    enum CodingKeys: String, CodingKey {
        case base = "preset"
        case hasOwnMoney, seesBalance, seesIncome, seesOthersExpenses, canAdd, edits, canInvite, canChangeAccess
        case shares, simpleLimit, alertNames, cards, askedToSee
    }

    var preset: FamilyPreset { hasOwnMoney == true ? .independent : base }

    init(preset: FamilyPreset) {
        base = preset == .independent ? .teen : preset
        if preset == .independent { hasOwnMoney = true }
        if preset == .partner {
            seesBalance = true
            seesIncome = true
            seesOthersExpenses = true
            edits = .all
            canInvite = true
        }
    }

    /// Everything in the group, with no part hidden.
    var seesEverything: Bool { preset == .partner && seesBalance && seesIncome && seesOthersExpenses }

    /// A switch was changed after the preset was picked. Limits are not a change: each preset asks for them.
    var isCustom: Bool {
        let plain = FamilyAccess(preset: preset)
        return seesBalance != plain.seesBalance || seesIncome != plain.seesIncome
            || seesOthersExpenses != plain.seesOthersExpenses || canAdd != plain.canAdd
            || edits != plain.edits || canInvite != plain.canInvite || canChangeAccess != plain.canChangeAccess
    }

    /// Income minus everyone's expenses is nearly the balance: say so when the balance is hidden.
    var nearlyRevealsBalance: Bool { !seesBalance && seesIncome && seesOthersExpenses }

    /// False once the person no longer sees everything, whatever was set before.
    var mayChangeAccess: Bool { canChangeAccess && seesEverything }

    @discardableResult
    mutating func setChangeAccess(_ on: Bool) -> Bool {
        guard !on || seesEverything else { return false }
        canChangeAccess = on
        return true
    }

    private var defaultShare: FamilyShare { preset == .partner ? .full : .hidden }

    func share(_ key: String) -> FamilyShare {
        seesEverything ? .full : shares[key] ?? defaultShare
    }

    mutating func setShare(_ share: FamilyShare, for key: String) {
        if case .ownLimit(let amount) = share {
            shares[key] = .ownLimit(max(0, amount))
        } else {
            shares[key] = share == defaultShare ? nil : share
        }
    }

    /// The categories with a choice other than hidden.
    var sharedKeys: [String] { shares.compactMap { $0.value == .hidden ? nil : $0.key } }

    mutating func setSimpleLimit(_ amount: Int?) { simpleLimit = amount.map { max(0, $0) } }

    func usesCard(_ uuid: String) -> Bool { cards?.contains(uuid) == true }

    mutating func setCard(_ uuid: String, _ on: Bool) {
        var list = Set(cards ?? [])
        if on { list.insert(uuid) } else { list.remove(uuid) }
        cards = list.isEmpty ? nil : list.sorted()
    }

    /// What the person may spend in the month, over all their limits. Nil when nobody set one.
    var totalLimit: Int? {
        var total = simpleLimit ?? 0
        var found = simpleLimit != nil
        for case .ownLimit(let amount) in shares.values {
            total += amount
            found = true
        }
        return found ? total : nil
    }
}

struct FamilyPerson: Equatable, Identifiable {
    let id: String
    var name: String
    var email: String
    var isOwner = false
    var hasJoined = false
    /// Nil until the owner picks a preset: the person then sees and downloads nothing.
    var access: FamilyAccess?
    /// The name of a picture, only for sample people.
    var photoName: String?

    var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
    var seesEverything: Bool { isOwner || access?.seesEverything == true }
}

struct FamilyAllocation: Equatable {
    let key: String
    var name: String
    var amount: Int
}

struct FamilyEntry: Equatable, Codable, Identifiable {
    let id: String
    var title: String
    /// Nil is the Child preset's own allocation, or an expense with no allocation.
    var categoryKey: String?
    var amount: Int
    var isIncome = false
    var authorId: String
    var date: Date
    /// Person id to shown or hidden. A missing person follows the allocation.
    var visibility: [String: Bool] = [:]
}

/// The whole group, as the owner's phone holds it.
struct FamilyLedger: Equatable {
    var balance: Int
    var forecast: Int
    var allocations: [FamilyAllocation]
    var entries: [FamilyEntry]
    /// The balance at the end of each day of the month, day 1 first.
    var dayBalances: [Int] = []
}

// MARK: - Who may change what

enum FamilyAccessRules {
    /// The owner, or a person who sees everything and was allowed to. Never for the owner, never for oneself.
    static func canChange(actor: FamilyPerson, target: FamilyPerson) -> Bool {
        guard !target.isOwner, actor.id != target.id else { return false }
        return actor.isOwner || actor.access?.mayChangeAccess == true
    }

    /// Only the owner hands out "Change what others see".
    static func canGrantChangeAccess(actor: FamilyPerson, target: FamilyPerson) -> Bool {
        actor.isOwner && !target.isOwner && target.access?.seesEverything == true
    }

    static func canEdit(_ entry: FamilyEntry, person: FamilyPerson) -> Bool {
        if person.isOwner { return true }
        switch person.access?.edits {
        case .all: return true
        case .own: return entry.authorId == person.id
        default: return false
        }
    }

    /// The limits given out in one allocation, and what is left to give.
    static func givenOut(_ key: String, people: [FamilyPerson]) -> Int {
        people.reduce(0) { total, person in
            guard let access = person.access, case .ownLimit(let amount) = access.share(key) else { return total }
            return total + amount
        }
    }

    /// The most `person` can get in `allocation` without giving out more than it holds.
    static func largestLimit(for person: FamilyPerson, in allocation: FamilyAllocation, people: [FamilyPerson]) -> Int {
        max(0, allocation.amount - givenOut(allocation.key, people: people.filter { $0.id != person.id }))
    }
}

// MARK: - What a person gets

/// The part of the group one person may see. For a limited member this is also all their phone may hold:
/// two groups that differ only in hidden data give the same value (tested).
struct FamilyMemberView: Equatable, Codable {
    struct Limit: Equatable, Codable {
        /// Nil is the Child preset's single limit.
        let key: String?
        let name: String
        let limit: Int
        let used: Int
        /// Negative when over.
        var left: Int { limit - used }
    }

    struct Progress: Equatable, Codable {
        let key: String
        let name: String
        /// 0, 10 ... 100. Never exact, so a known expense does not give the total away.
        let percent: Int
    }

    struct Place: Equatable, Codable {
        let key: String
        let name: String
    }

    /// The owner has not picked a preset: nothing is shown or sent.
    var isSettingUp = false
    var limits: [Limit] = []
    /// Allocations shown whole (`FamilyShare.full`): `limit` is the group's amount, `used` is everyone's.
    var whole: [Limit] = []
    var progress: [Progress] = []
    var addOnly: [Place] = []
    var entries: [FamilyEntry] = []
    var balance: Int?
    var forecast: Int?
    /// Empty unless the balance is shown.
    var dayBalances: [Int] = []

    var totalLimit: Int { limits.reduce(0) { $0 + $1.limit } }
    var totalUsed: Int { limits.reduce(0) { $0 + $1.used } }
    var totalLeft: Int { totalLimit - totalUsed }

    static func make(for person: FamilyPerson, in ledger: FamilyLedger) -> FamilyMemberView {
        if person.seesEverything {
            return FamilyMemberView(entries: ledger.entries, balance: ledger.balance, forecast: ledger.forecast,
                                    dayBalances: ledger.dayBalances)
        }
        guard let access = person.access else { return FamilyMemberView(isSettingUp: true) }

        var view = FamilyMemberView()
        let own = ledger.entries.filter { $0.authorId == person.id && !$0.isIncome }
        func spent(_ entries: [FamilyEntry]) -> Int { entries.reduce(0) { $0 + $1.amount } }

        if let limit = access.simpleLimit {
            // One limit covers every expense with no limit of its own.
            let separate = own.filter { entry in
                guard let key = entry.categoryKey, case .ownLimit = access.share(key) else { return true }
                return false
            }
            view.limits.append(Limit(key: nil, name: "", limit: limit, used: spent(separate)))
        }
        for allocation in ledger.allocations {
            switch access.share(allocation.key) {
            case .hidden: break
            case .ownLimit(let limit):
                view.limits.append(Limit(key: allocation.key, name: allocation.name, limit: limit,
                                         used: spent(own.filter { $0.categoryKey == allocation.key })))
            case .progress:
                let all = ledger.entries.filter { $0.categoryKey == allocation.key && !$0.isIncome }
                view.progress.append(Progress(key: allocation.key, name: allocation.name,
                                              percent: roundedPercent(used: spent(all), of: allocation.amount)))
            case .full:
                view.whole.append(Limit(
                    key: allocation.key, name: allocation.name, limit: allocation.amount,
                    used: spent(ledger.entries.filter { $0.categoryKey == allocation.key && !$0.isIncome })))
            case .addOnly:
                view.addOnly.append(Place(key: allocation.key, name: allocation.name))
            }
        }
        view.entries = ledger.entries.compactMap { entry in
            guard sees(entry, person: person, access: access) else { return nil }
            // Who else it is hidden from is not this person's business.
            var copy = entry
            copy.visibility = [:]
            return copy
        }
        if access.seesBalance {
            view.balance = ledger.balance
            view.forecast = ledger.forecast
            view.dayBalances = ledger.dayBalances
        }
        return view
    }

    /// Own rows always. Then the row's own setting, then its allocation's.
    static func sees(_ entry: FamilyEntry, person: FamilyPerson, access: FamilyAccess) -> Bool {
        if person.seesEverything || entry.authorId == person.id { return true }
        if let shown = entry.visibility[person.id] { return shown }
        if entry.isIncome { return access.seesIncome }
        guard access.seesOthersExpenses else { return false }
        guard let key = entry.categoryKey else { return access.preset == .partner }
        // Progress only means no amounts, so its expenses stay hidden too.
        switch access.share(key) {
        case .ownLimit, .addOnly, .full: return true
        case .hidden, .progress: return false
        }
    }

    /// Steps of 10. "100" only when it is really full, "0" only when nothing was used.
    static func roundedPercent(used: Int, of amount: Int) -> Int {
        guard used > 0 else { return 0 }
        guard amount > 0, used < amount else { return 100 }
        let nearest = Int((Double(used) / Double(amount) * 10).rounded()) * 10
        return min(90, max(10, nearest))
    }
}

// MARK: - What the month card says

/// The number on a person's month card. A balance only for someone who may see it: every other kind
/// carries no balance at all, so no screen can show one by mistake.
struct FamilyCard: Equatable {
    enum Kind: Equatable {
        /// The group's balance, day by day.
        case balance
        /// What is left of this person's own limits.
        case ownLimit
        /// What is left of the group's allocations shown whole.
        case groupLimit
        /// Nothing to compare with: what this person spent.
        case spent
    }

    let kind: Kind
    let used: Int
    /// Nil when this person has no limit.
    let limit: Int?
    let balance: Int?
    let forecast: Int?
    let dayBalances: [Int]

    /// The number shown big.
    var headline: Int {
        switch kind {
        case .balance: return balance ?? 0
        case .ownLimit, .groupLimit: return (limit ?? 0) - used
        case .spent: return used
        }
    }

    static func make(for person: FamilyPerson, view: FamilyMemberView, allocations: [FamilyAllocation]) -> FamilyCard {
        let used: Int, limit: Int?
        var kind = Kind.spent
        if person.seesEverything {
            used = view.entries.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount }
            limit = allocations.reduce(0) { $0 + $1.amount }
        } else if !view.whole.isEmpty {
            // Money set aside for this person inside an allocation is part of what they can use.
            used = view.whole.reduce(0) { $0 + $1.used } + view.totalUsed
            limit = view.whole.reduce(0) { $0 + $1.limit } + view.totalLimit
            kind = .groupLimit
        } else if !view.limits.isEmpty {
            used = view.totalUsed
            limit = view.totalLimit
            kind = .ownLimit
        } else {
            used = view.entries.filter { $0.authorId == person.id && !$0.isIncome }.reduce(0) { $0 + $1.amount }
            limit = nil
        }
        let showsBalance = person.seesEverything || person.access?.seesBalance == true
        return FamilyCard(kind: showsBalance ? .balance : kind, used: used, limit: limit,
                          balance: showsBalance ? view.balance : nil, forecast: showsBalance ? view.forecast : nil,
                          dayBalances: showsBalance ? view.dayBalances : [])
    }
}

// MARK: - One allocation's details

/// What one person's details screen of an allocation says. Made from what they may see, so the screen has
/// no amount to hide.
struct FamilyAllocationDetail: Equatable {
    enum Amounts: Equatable {
        /// The whole allocation, and what everyone used.
        case group(limit: Int, used: Int)
        /// This person's own limit, and what they used.
        case own(limit: Int, used: Int)
        /// Rounded, and no amount.
        case percent(Int)
        /// May only add here: what they spent themselves.
        case spent(Int)
    }

    /// A person's limit inside the allocation. Nil is the rest, shared by everyone with no limit here.
    struct Part: Equatable {
        let personId: String?
        let limit: Int
        let used: Int
        var left: Int { limit - used }
    }

    let amounts: Amounts
    /// How the allocation is divided, only for someone who sees everything. Empty when it is not divided.
    /// The parts add up to the allocation.
    let parts: [Part]
    let entries: [FamilyEntry]

    /// Nil when this person may not see the allocation at all.
    static func make(_ key: String, for person: FamilyPerson, people: [FamilyPerson], ledger: FamilyLedger) -> FamilyAllocationDetail? {
        make(key, for: person, people: people, view: FamilyMemberView.make(for: person, in: ledger), allocations: ledger.allocations)
    }

    /// - Parameter view: what this person may see of the month.
    static func make(_ key: String, for person: FamilyPerson, people: [FamilyPerson], view: FamilyMemberView,
                     allocations: [FamilyAllocation]) -> FamilyAllocationDetail? {
        let entries = view.entries.filter { $0.categoryKey == key && !$0.isIncome }
        func spent(_ entries: [FamilyEntry]) -> Int { entries.reduce(0) { $0 + $1.amount } }

        if person.seesEverything {
            guard let allocation = allocations.first(where: { $0.key == key }) else { return nil }
            return FamilyAllocationDetail(
                amounts: .group(limit: allocation.amount, used: spent(entries)),
                parts: split(allocation, people: people, entries: entries), entries: entries)
        }
        let amounts: Amounts
        if let own = view.limits.first(where: { $0.key == key }) {
            amounts = .own(limit: own.limit, used: own.used)
        } else if let whole = view.whole.first(where: { $0.key == key }) {
            amounts = .group(limit: whole.limit, used: whole.used)
        } else if let progress = view.progress.first(where: { $0.key == key }) {
            amounts = .percent(progress.percent)
        } else if view.addOnly.contains(where: { $0.key == key }) {
            amounts = .spent(spent(entries.filter { $0.authorId == person.id }))
        } else {
            return nil
        }
        return FamilyAllocationDetail(amounts: amounts, parts: [], entries: entries)
    }

    private static func split(_ allocation: FamilyAllocation, people: [FamilyPerson], entries: [FamilyEntry]) -> [Part] {
        var parts = people.compactMap { person -> Part? in
            guard case .ownLimit(let limit)? = person.access?.share(allocation.key), limit > 0 else { return nil }
            let used = entries.filter { $0.authorId == person.id }.reduce(0) { $0 + $1.amount }
            return Part(personId: person.id, limit: limit, used: used)
        }
        guard !parts.isEmpty else { return [] }
        parts.sort { $0.limit > $1.limit }
        let rest = Part(personId: nil, limit: allocation.amount - parts.reduce(0) { $0 + $1.limit },
                        used: entries.reduce(0) { $0 + $1.amount } - parts.reduce(0) { $0 + $1.used })
        return rest.limit == 0 && rest.used == 0 ? parts : parts + [rest]
    }
}

// MARK: - Before saving an expense

enum FamilySpendCheck: Equatable {
    /// Fits. What is left after.
    case fits(Int)
    /// Goes over by this much. The person may still save; the people who see everything get an alert.
    case over(Int)
    /// Nothing to compare with: no limit here.
    case noLimit

    /// - Parameter replacing: the amount this expense already had there, when it is edited.
    static func make(amount: Int, categoryKey: String?, view: FamilyMemberView, replacing: Int = 0) -> FamilySpendCheck {
        guard let limit = view.limits.first(where: { $0.key == categoryKey && $0.key != nil })
                ?? view.limits.first(where: { $0.key == nil }) else { return .noLimit }
        let after = limit.left + replacing - amount
        return after < 0 ? .over(-after) : .fits(after)
    }
}

// MARK: - Setting up a group

/// What the owner builds in the onboarding, before and after people join.
struct FamilyPlan: Equatable {
    enum Step: Int, CaseIterable { case name, people, presets, limits, ready }

    enum AddError: Error, Equatable { case noName, badEmail, duplicate }

    var name = ""
    var currency: String
    private(set) var people: [FamilyPerson]
    private(set) var allocations: [FamilyAllocation] = []

    /// A group that exists. The owner comes first.
    init(name: String, currency: String, people: [FamilyPerson], allocations: [FamilyAllocation]) {
        self.name = name
        self.currency = currency
        self.people = people.filter(\.isOwner) + people.filter { !$0.isOwner }
        self.allocations = allocations
    }

    init(currency: String, owner: FamilyPerson) {
        self.currency = currency
        var me = owner
        me.isOwner = true
        me.hasJoined = true
        me.access = nil
        people = [me]
    }

    var owner: FamilyPerson { people[0] }
    /// The people to set up, in the order they were invited.
    var invited: [FamilyPerson] { people.filter { !$0.isOwner } }
    /// The people who need limits.
    var limited: [FamilyPerson] { invited.filter { $0.access != nil && !$0.seesEverything && $0.access?.preset != .helper } }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func person(_ id: String) -> FamilyPerson? { people.first { $0.id == id } }

    /// Nobody has to accept first. A person with no preset just sees nothing yet.
    func canContinue(from step: Step) -> Bool {
        step == .name ? !trimmedName.isEmpty && trimmedName.count <= 40 : true
    }

    /// The limits step has nothing to ask when everybody sees everything.
    func next(after step: Step) -> Step? {
        switch step {
        case .name: return .people
        case .people: return invited.isEmpty ? .ready : .presets
        case .presets: return limited.isEmpty ? .ready : .limits
        case .limits: return .ready
        case .ready: return nil
        }
    }

    func previous(before step: Step) -> Step? {
        switch step {
        case .name: return nil
        case .people: return .name
        case .presets: return .people
        case .limits: return .presets
        case .ready: return !limited.isEmpty ? .limits : invited.isEmpty ? .people : .presets
        }
    }

    @discardableResult
    mutating func invite(name: String, email: String, id: String = UUID().uuidString,
                         photoName: String? = nil) throws -> FamilyPerson {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { throw AddError.noName }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."),
              !parts[1].hasSuffix("."), !email.contains(" ") else { throw AddError.badEmail }
        guard !people.contains(where: { $0.email.lowercased() == email }) else { throw AddError.duplicate }
        let person = FamilyPerson(id: id, name: name, email: email, photoName: photoName)
        people.append(person)
        return person
    }

    mutating func remove(_ id: String) {
        people.removeAll { $0.id == id && !$0.isOwner }
    }

    /// Picking the same preset again keeps the person's limits; another one starts clean.
    mutating func setPreset(_ preset: FamilyPreset, for id: String) {
        update(id) { person in
            guard person.access?.preset != preset else { return }
            person.access = FamilyAccess(preset: preset)
        }
    }

    mutating func updateAccess(of id: String, _ change: (inout FamilyAccess) -> Void) {
        update(id) { person in
            guard var access = person.access else { return }
            change(&access)
            person.access = access
        }
    }

    private mutating func update(_ id: String, _ change: (inout FamilyPerson) -> Void) {
        guard let index = people.firstIndex(where: { $0.id == id && !$0.isOwner }) else { return }
        change(&people[index])
    }

    mutating func markJoined(_ ids: [String]) {
        for id in ids { update(id) { $0.hasJoined = true } }
    }

    mutating func setAllocations(_ list: [FamilyAllocation]) { allocations = list }

    /// A new group has no allocations: each one is made as big as the limits given out in it, and an
    /// existing one grows when the limits no longer fit.
    func allocationsToSave() -> [FamilyAllocation] {
        allocations.compactMap { allocation in
            let given = FamilyAccessRules.givenOut(allocation.key, people: people)
            let amount = max(allocation.amount, given)
            guard amount > 0 else { return nil }
            return FamilyAllocation(key: allocation.key, name: allocation.name, amount: amount)
        }
    }
}
