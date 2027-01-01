//
//  FamilyParts.swift
//  Finova
//
//  Private family sharing: what goes into one limited person's own copy of a group, and what comes
//  back from it. Pure code, tested on its own (`FamilyPartsTests`); `FamilyPartService` does the
//  iCloud and database work.
//
//  How it works (Arthur, 2027-01-01):
//  - The group's zone stays as it is, for the people who see everything.
//  - Each limited person gets their own zone, a PART, shared with nobody else. It holds only the rows
//    and amounts they may see, so nothing else ever reaches their phone.
//  - Only the owner's phone fills a part, and carries that person's changes into the group.
//  - A row keeps the clocks it has in the group. A field the person may not have goes empty, with its
//    clock, so their phone never sends an emptiness of its own.
//  - A row they may no longer see is taken out of the part as a cloud record. It is not marked deleted:
//    that would delete it for everybody.
//

import Foundation

/// The amounts that need rows the person does not get, worked out on the owner's phone.
struct FamilyPartView: Equatable, Codable {
    /// By month ("2027-01": the phones may be in two time zones). Without expenses (they are rows), and with no amount used in the person's own
    /// limits (their phone adds up their own rows).
    var months: [String: FamilyMemberView] = [:]
    /// This person's questions for money that got a no (`FamilyRequest.id`).
    var refused: [String]?

    static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    init() {}

    init(text: String?) {
        guard let text, let view = try? JSONDecoder().decode(FamilyPartView.self, from: Data(text.utf8)) else { return }
        self = view
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func make(for person: FamilyPerson, ledgers: [String: FamilyLedger]) -> FamilyPartView {
        var result = FamilyPartView()
        for (month, ledger) in ledgers {
            var view = FamilyMemberView.make(for: person, in: ledger)
            view.entries = []
            view.limits = view.limits.map { .init(key: $0.key, name: "", limit: $0.limit, used: 0) }
            view.whole = view.whole.map { .init(key: $0.key, name: "", limit: $0.limit, used: $0.used) }
            view.progress = view.progress.map { .init(key: $0.key, name: "", percent: $0.percent) }
            view.addOnly = view.addOnly.map { .init(key: $0.key, name: "") }
            // A month with nothing to say is not sent.
            if view != FamilyMemberView() { result.months[month] = view }
        }
        return result
    }

    /// The person's month on their own phone: what the owner worked out, and the rows they hold.
    func view(month: String, person: FamilyPerson, entries: [FamilyEntry], name: (String) -> String) -> FamilyMemberView {
        guard let access = person.access else { return FamilyMemberView(isSettingUp: true) }
        var view = months[month] ?? FamilyMemberView()
        // The limits from the person's settings, not from the last calculation.
        let limited = view.limits.compactMap(\.key)
        let own = entries.filter { $0.authorId == person.id && !$0.isIncome }
        func spent(_ entries: [FamilyEntry]) -> Int { entries.reduce(0) { $0 + $1.amount } }
        view.limits = []
        if let limit = access.simpleLimit {
            let rest = own.filter { entry in
                guard let key = entry.categoryKey, case .ownLimit = access.share(key) else { return true }
                return false
            }
            view.limits.append(.init(key: nil, name: "", limit: limit, used: spent(rest)))
        }
        for key in limited {
            guard case .ownLimit(let limit) = access.share(key) else { continue }
            view.limits.append(.init(key: key, name: name(key), limit: limit,
                                     used: spent(own.filter { $0.categoryKey == key })))
        }
        view.whole = view.whole.map { .init(key: $0.key, name: $0.key.map(name) ?? "", limit: $0.limit, used: $0.used) }
        view.progress = view.progress.map { .init(key: $0.key, name: name($0.key), percent: $0.percent) }
        view.addOnly = view.addOnly.map { .init(key: $0.key, name: name($0.key)) }
        view.entries = entries
        return view
    }
}

/// Where a person's phone should sync the group: their part, or the group itself. On the person's own
/// member row, written by the owner's phone once the place is ready.
struct FamilyPlace: Equatable, Codable {
    let zone: String
    let url: String

    init(zone: String, url: String) {
        self.zone = zone
        self.url = url
    }

    init?(text: String?) {
        guard let text, !text.isEmpty,
              let place = try? JSONDecoder().decode(FamilyPlace.self, from: Data(text.utf8)) else { return nil }
        self = place
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

extension FamilyAccess {
    /// Nil for no text or one this app can not read.
    init?(text: String?) {
        guard let text, let access = try? JSONDecoder().decode(FamilyAccess.self, from: Data(text.utf8)) else { return nil }
        self = access
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Today's switches that say the same, so every phone that checks a change (`GroupChangeGuard`), old
    /// builds too, goes by the person's preset. Budgets and cards belong to people who see everything.
    var permissions: GroupPermissions {
        var result = GroupPermissions(canInvite: canInvite && seesEverything)
        for kind in seesEverything ? GroupDataKind.allCases : [.transactions] {
            if canAdd { result.set(.create, on: kind, true) }
            if edits != .none {
                result.set(.editOwn, on: kind, true)
                result.set(.deleteOwn, on: kind, true)
            }
            if edits == .all {
                result.set(.editAll, on: kind, true)
                result.set(.deleteAll, on: kind, true)
            }
        }
        // A purchase can be the first one in a month of the card: that month's statement is made with it.
        if !seesEverything, canAdd, cards?.isEmpty == false { result.set(.create, on: .cards, true) }
        return result
    }
}

enum FamilyParts {
    static let zonePrefix = "GroupPart-"

    /// The same name on each of the owner's phones, and again when the person is limited a second time.
    static func zoneName(groupId: String, uid: String) -> String {
        let tag = DeterministicIdentity.v5("grouppart|\(groupId)|\(uid)").replacingOccurrences(of: "-", with: "")
        return "\(zonePrefix)\(groupId)-\(tag)"
    }

    static func groupId(ofZone name: String) -> String? {
        guard name.hasPrefix(zonePrefix), let end = name.lastIndex(of: "-") else { return nil }
        let start = name.index(name.startIndex, offsetBy: zonePrefix.count)
        guard start < end else { return nil }
        return String(name[start..<end])
    }

    // MARK: - From the group to the part

    /// The fields another person's expense keeps. Nothing that links it to a card, a wallet, a statement
    /// or a series.
    private static let othersTransaction: Set<String> = [
        "title", "category", "type", "amount", "date", "budget_month_date", GroupWire.createdBy, syncDeletedField,
        GroupWire.transfer,
    ]
    /// A deleted transfer still says so to the person whose Personal has the other side.
    private static let deletedTransfer: Set<String> = [GroupWire.createdBy, GroupWire.transfer, syncDeletedField]
    /// A card the person may use. Never its limit.
    private static let cardFields: Set<String> = [
        "name", "last_four_digits", "card_brand", "closing_day", "due_day", "card_color", "created_at", GroupWire.createdBy, syncDeletedField,
    ]
    /// A statement of that card: its dates only, so a purchase falls in the right month. Nothing paid or owed.
    private static let statementFields: Set<String> = [
        "credit_card_uuid", "closing_date", "due_date", "is_dates_overridden", "created_at", GroupWire.createdBy, syncDeletedField,
    ]
    /// What the person's own expense loses. The card and its month stay when the person may use that card.
    private static let ownTransactionDrops: Set<String> = ["statement_payment_uuid", "import_batch_uuid"]
    private static let cardLinks: Set<String> = ["credit_card_uuid", "statement_uuid"]
    private static let groupFields: Set<String> = ["name", "currency", GroupWire.ownerUid, "created_at", syncDeletedField]
    private static let memberFields: Set<String> = [
        GroupWire.uid, "name", GroupWire.role, GroupWire.deviceIds, GroupWire.isRemoved, "joined_at",
        GroupWire.photo, syncDeletedField,
    ]
    private static let ownMemberFields = memberFields.union([
        GroupWire.permissions, GroupWire.publishes, GroupWire.cloudId, GroupWire.access, GroupWire.place,
        GroupWire.notes,
    ])

    static func text(_ value: SyncValue?) -> String? {
        if case .text(let text)? = value, !text.isEmpty { return text }
        return nil
    }

    static func isOn(_ value: SyncValue?) -> Bool { value == .bool(true) || value == .int(1) }

    private static func number(_ value: SyncValue?) -> Int? {
        if case .int(let number)? = value { return Int(number) }
        return nil
    }

    /// Every field stays with its clock; the ones not kept are empty.
    private static func keeping(_ fields: Set<String>, of row: SyncRowState) -> SyncRowState {
        var copy = row
        for (field, value) in row.values where !fields.contains(field) {
            if case .bool = value { copy.values[field] = .bool(false) } else {
                copy.values[field] = field == GroupWire.publishes ? .int(0) : .null
            }
        }
        return copy
    }

    /// A deleted row of the person's own, for a place that holds one whole copy (Google Drive): who made it,
    /// and that it is gone.
    static func tombstone(_ row: SyncRowState) -> SyncRowState { keeping([GroupWire.createdBy, syncDeletedField], of: row) }

    /// The person's own member row, as their part holds it.
    static func ownMemberRow(_ row: SyncRowState) -> SyncRowState { keeping(ownMemberFields, of: row) }

    /// A group expense as the rules see it. Nil for a row that is not one: a card statement, its
    /// payment, a move between wallets, an installment already paid early.
    static func entry(_ id: String, _ row: SyncRowState, visibility: [String: Bool] = [:]) -> FamilyEntry? {
        guard !row.isDeleted, !isOn(row.values["is_credit_card_statement"]), !isOn(row.values["is_statement_payment"]),
              text(row.values["wallet_transfer_uuid"]) == nil, text(row.values["settled_by_transaction_uuid"]) == nil,
              // The first row of a series only makes the others.
              !(isOn(row.values["is_recurring"]) || isOn(row.values["has_installments"]))
                || text(row.values["parent_transaction_uuid"]) != nil,
              let amount = number(row.values["amount"]), let date = number(row.values["date"]) else { return nil }
        return FamilyEntry(
            id: id, title: text(row.values["title"]) ?? "", categoryKey: text(row.values["category"]), amount: amount,
            isIncome: text(row.values["type"])?.lowercased() == "income", authorId: text(row.values[GroupWire.createdBy]) ?? "",
            date: Date(timeIntervalSince1970: TimeInterval(date)), visibility: visibility)
    }

    /// Everything one limited person's part must hold.
    /// - Parameters:
    ///   - rows: the group's rows on the owner's phone, deleted ones too.
    ///   - visibility: per expense, who it is shown to or hidden from (`FamilyEntry.visibility`).
    ///   - view: `FamilyPartView.text`. Keeps its clock in `mirror` while the text is the same.
    static func project(_ rows: [SyncRowKey: SyncRowState], for person: FamilyPerson,
                        visibility: [String: [String: Bool]], view: String,
                        mirror: [SyncRowKey: SyncRowState],
                        newClock: () -> HybridLogicalClock) -> [SyncRowKey: SyncRowState] {
        guard let access = person.access else { return [:] }
        var part: [SyncRowKey: SyncRowState] = [:]
        var usedCategories = Set(access.sharedKeys)

        for (key, row) in rows where key.table == "transactions" {
            let isOwn = text(row.values[GroupWire.createdBy]) == person.id
            let transfer = FamilyText.read(FamilyTransferLink.self, text(row.values[GroupWire.transfer]))
            if row.isDeleted {
                if transfer?.person == person.id { part[key] = keeping(deletedTransfer, of: row) }
                continue
            }
            if isOwn {
                // Their own always, also a template or a move of their own. Never a card statement.
                guard !isOn(row.values["is_credit_card_statement"]), !isOn(row.values["is_statement_payment"]) else { continue }
                let drops = text(row.values["credit_card_uuid"]).map(access.usesCard) == true
                    ? ownTransactionDrops : ownTransactionDrops.union(cardLinks)
                part[key] = keeping(Set(row.values.keys).subtracting(drops), of: row)
            } else {
                guard let entry = entry(key.id, row, visibility: visibility[key.id] ?? [:]),
                      transfer?.person == person.id || FamilyMemberView.sees(entry, person: person, access: access) else { continue }
                part[key] = keeping(othersTransaction, of: row)
            }
            if let category = text(row.values["category"]) { usedCategories.insert(category) }
        }

        for (key, row) in rows where !row.isDeleted {
            switch key.table {
            case GroupWire.groupsTable:
                var group = keeping(groupFields, of: row)
                let sent = mirror[key]
                group.values[GroupWire.partView] = .text(view)
                if sent?.values[GroupWire.partView] == .text(view), let clock = sent?.clocks[GroupWire.partView] {
                    group.clocks[GroupWire.partView] = clock
                } else {
                    group.clocks[GroupWire.partView] = newClock()
                }
                part[key] = group
            case GroupWire.membersTable:
                part[key] = keeping(text(row.values[GroupWire.uid]) == person.id ? ownMemberFields : memberFields, of: row)
            case "categories":
                // A name can say a lot: only the ones they meet, or made.
                guard text(row.values[GroupWire.createdBy]) == person.id
                        || text(row.values["key"]).map(usedCategories.contains) == true else { continue }
                part[key] = row
            case "credit_cards":
                if access.usesCard(key.id) { part[key] = keeping(cardFields, of: row) }
            case "credit_card_statements":
                if text(row.values["credit_card_uuid"]).map(access.usesCard) == true { part[key] = keeping(statementFields, of: row) }
            default:
                break  // no budgets, allocations or wallets
            }
        }
        return part
    }

    struct Changes: Equatable {
        var send: [SyncChange] = []
        var remove: [SyncRowKey] = []
        var isEmpty: Bool { send.isEmpty && remove.isEmpty }
    }

    /// What to send so that the part (`mirror`) becomes `wanted`. A row of the part that the group does not
    /// know stays: it may be the person's own, refused or not read yet, and nothing of theirs is thrown away.
    static func changes(from mirror: [SyncRowKey: SyncRowState], to wanted: [SyncRowKey: SyncRowState],
                        knows: (SyncRowKey) -> Bool) -> Changes {
        var result = Changes()
        for (key, row) in wanted {
            let held = mirror[key]
            let isNews = row.clocks.contains { field, clock in held?.clocks[field].map { $0 < clock } ?? true }
            guard isNews else { continue }
            let whole = merged(held, SyncChange(table: key.table, id: key.id, values: row.values, clocks: row.clocks, schema: 1))
            result.send.append(SyncChange(table: key.table, id: key.id, values: whole.values.filter { whole.clocks[$0.key] != nil },
                                          clocks: whole.clocks, schema: 1))
        }
        // The group and its people first: their phone can judge nothing without them.
        result.send.sort { (rank($0.table), $0.table, $0.id) < (rank($1.table), $1.table, $1.id) }
        result.remove = mirror.keys.filter { wanted[$0] == nil && knows($0) }
            .sorted { ($0.table, $0.id) < ($1.table, $1.id) }
        return result
    }

    private static func rank(_ table: String) -> Int {
        [GroupWire.groupsTable: 0, GroupWire.membersTable: 1][table] ?? 2
    }

    /// The part's own copy of a row after `change`: per field, the newer clock.
    static func merged(_ row: SyncRowState?, _ change: SyncChange) -> SyncRowState {
        var row = row ?? SyncRowState()
        for (field, value) in change.values {
            guard let clock = change.clocks[field] else { continue }
            if let held = row.clocks[field], held >= clock { continue }
            row.values[field] = value
            row.clocks[field] = clock
        }
        return row
    }

    // MARK: - From the part to the group

    private static let ownMemberEdits: Set<String> = [
        "name", GroupWire.deviceIds, GroupWire.photo, GroupWire.isRemoved, GroupWire.publishes,
        GroupWire.notes,
    ]

    /// The person's changes for the group: only their own kind of rows and only newer fields. Everything
    /// that is left is then judged like any member's change (`GroupChangeGuard`).
    static func inbound(_ change: SyncChange, memberRowId: String, local: SyncRowState?, access: FamilyAccess? = nil) -> SyncChange? {
        var allowed: Set<String>?
        func uses(_ card: SyncValue?) -> Bool { text(card).map { access?.usesCard($0) == true } ?? true }
        switch change.table {
        case "transactions":
            // Taking money out of the group is for people who see everything.
            if let link = FamilyText.read(FamilyTransferLink.self, text(change.values[GroupWire.transfer])), link.to != nil,
               change.values[GroupWire.transfer] != local?.values[GroupWire.transfer] { return nil }
            // A card they may not use: the expense comes without it, and the one it had stays.
            if !uses(change.values["credit_card_uuid"]) { allowed = Set(change.values.keys).subtracting(cardLinks) }
        case "categories", DeleteAct.wire: break
        // A month of the card that only this person has bought in so far. Nobody else's statement changes.
        case "credit_card_statements" where local == nil && text(change.values["credit_card_uuid"]) != nil
            && uses(change.values["credit_card_uuid"]): allowed = statementFields
        case GroupWire.membersTable where change.id == memberRowId: allowed = ownMemberEdits
        default: return nil
        }
        let fields = change.values.keys.filter { field in
            guard allowed?.contains(field) ?? true, let clock = change.clocks[field] else { return false }
            return local?.clocks[field].map { $0 < clock } ?? true
        }
        guard !fields.isEmpty else { return nil }
        let keep = Set(fields)
        return SyncChange(table: change.table, id: change.id, values: change.values.filter { keep.contains($0.key) },
                          clocks: change.clocks.filter { keep.contains($0.key) }, schema: change.schema,
                          savedBy: change.savedBy)
    }
}
