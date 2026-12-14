//
//  GroupRowHistory.swift
//  Finova
//
//  "Who added this, and who changed what" for one row of a family group (plan item 5).
//
//  Design (docs/family-groups-build.md "Who added and change history"): DERIVED, nothing stored.
//  Every synced field already carries a clock `<ms>-<counter>-<device>`, and every member row lists
//  that member's device ids. So for each field this phone knows WHEN it last changed and on WHICH
//  phone, and the phone names the member. One edit stamps all the fields it changed with one
//  clock, so fields with the same clock are one change.
//
//  Why derived and not a stored log: no new table, no new cloud data, nothing to keep in step
//  between phones, and every phone shows the same thing (the clocks are the merged state). The
//  cost: only the LAST change of each field shows (an older change to the same field is
//  overwritten by the newer clock), and no old values. Written down as a known limit.
//
//  Pure read. Personal rows have no history here (nil).
//

import Foundation

struct GroupRowHistory: Equatable {

    struct Person: Equatable {
        /// Nil when the phone that made the change is not a known member phone.
        let uid: String?
        let name: String
        let isMe: Bool
        let isFormer: Bool
    }

    struct Change: Equatable {
        let who: Person
        /// Wire field names, in a fixed order (see `GroupRowHistory.fieldOrder`).
        let fields: [String]
        let at: Date
    }

    /// The member in `created_by_uid`. Nil for an old row with no maker.
    let addedBy: Person?
    /// When the row was made (its oldest clock). Nil when the phone has no clock for it.
    let addedAt: Date?
    /// Newest first. Only changes after the row was made.
    let changes: [Change]

    /// Fields the app keeps by itself: never shown as a change by a person.
    static let bookkeepingFields: Set<String> = [
        GroupWire.createdBy, "budget_month_date", "unadjusted_date", "statement_uuid",
        "parent_transaction_uuid", "settled_by_transaction_uuid", "cancelled_by_transaction_uuid",
        "statement_payment_uuid", "series_period", "import_batch_uuid", "created_at",
    ]

    /// Order fields are listed in inside one change.
    static let fieldOrder = ["title", "name", "amount", "date", "category", "type", "credit_card_uuid",
                             "is_recurring", "has_installments", syncDeletedField]
}

enum GroupRowHistoryReader {

    /// The history of one row, or nil when it is not a group row on this phone.
    /// - Parameters:
    ///   - table: the wire name (`transactions`, `wallet_entries`, ...).
    ///   - localTable: the local table (`Transactions`, `WalletEntries`, ...).
    static func load(table: String, localTable: String, uuid: String, me: String?,
                     db: DBHelper) -> GroupRowHistory? {
        guard let row = db.queryRows(
            "SELECT shared_group_id, created_by_uid FROM \(localTable) WHERE uuid = ? AND shared_group_id IS NOT NULL LIMIT 1;",
            [uuid]).first, let groupId = row["shared_group_id"] as? String,
              let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return nil }

        var clocks: [String: HybridLogicalClock] = [:]
        for clockRow in db.queryRows("SELECT field, clock FROM SyncFieldState WHERE tbl = ? AND uuid = ?;", [table, uuid]) {
            guard let field = clockRow["field"] as? String, let text = clockRow["clock"] as? String,
                  let clock = HybridLogicalClock(text) else { continue }
            clocks[field] = clock
        }
        return build(createdBy: row["created_by_uid"] as? String, clocks: clocks, group: group, me: me)
    }

    /// The pure part: from a row's maker and field clocks.
    static func build(createdBy: String?, clocks: [String: HybridLogicalClock], group: FamilyGroup,
                      me: String?) -> GroupRowHistory {
        // Every phone a member ever used, removed members too: their rows keep their name.
        var phones: [String: GroupMember] = [:]
        for member in group.members {
            for device in member.deviceIds { phones[device] = member }
        }
        func person(_ member: GroupMember) -> GroupRowHistory.Person {
            GroupRowHistory.Person(uid: member.uid, name: name(member), isMe: member.uid == me,
                                   isFormer: member.isRemoved)
        }
        func person(device: String) -> GroupRowHistory.Person {
            if let member = phones[device] { return person(member) }
            return GroupRowHistory.Person(uid: nil, name: "groups.history.someone".localized, isMe: false,
                                          isFormer: false)
        }

        let addedBy: GroupRowHistory.Person? = createdBy.map { uid in
            if let member = group.members.first(where: { $0.uid == uid }) { return person(member) }
            return GroupRowHistory.Person(uid: uid, name: "groups.member.former".localized, isMe: uid == me,
                                          isFormer: true)
        }
        // The row was made at its oldest clock: the `*` clock on the maker's phone, every field's
        // clock on the others (a new row arrives with one clock on each field).
        let made = clocks[SyncFieldClocks.allFieldsMarker] ?? clocks.values.min()

        // Later clocks are changes. One edit = one clock for all its fields.
        var byClock: [HybridLogicalClock: Set<String>] = [:]
        for (field, clock) in clocks where field != SyncFieldClocks.allFieldsMarker {
            guard let made, clock > made, !GroupRowHistory.bookkeepingFields.contains(field) else { continue }
            byClock[clock, default: []].insert(field)
        }
        let changes = byClock.keys.sorted(by: >).map { clock in
            GroupRowHistory.Change(who: person(device: clock.device), fields: ordered(byClock[clock] ?? []),
                                   at: Date(timeIntervalSince1970: TimeInterval(clock.millis) / 1000))
        }
        return GroupRowHistory(addedBy: addedBy,
                               addedAt: made.map { Date(timeIntervalSince1970: TimeInterval($0.millis) / 1000) },
                               changes: changes)
    }

    /// The sentence for one change: "Ana changed the amount, the date". A row on screen is live, so
    /// a change of its delete mark means it was brought back.
    static func sentence(_ change: GroupRowHistory.Change, who: String) -> String {
        let text = fieldsText(change.fields)
        if text.isEmpty { return "groups.history.restored".localized(who) }
        return "groups.history.changed".localized(who, text)
    }

    /// The words for the fields of one change: "the amount, the date". Unknown fields read as
    /// "other details", once. The delete mark is left out (see `sentence`).
    static func fieldsText(_ fields: [String]) -> String {
        var words: [String] = []
        for field in fields where field != syncDeletedField {
            let word: String
            switch field {
            case "title", "name": word = "groups.history.field.title".localized
            case "amount", "amount_minor", "fx_amount", "original_amount": word = "groups.history.field.amount".localized
            case "date": word = "groups.history.field.date".localized
            case "category": word = "groups.history.field.category".localized
            case "type", "kind": word = "groups.history.field.type".localized
            case "credit_card_uuid": word = "groups.history.field.card".localized
            case "is_recurring", "has_installments", "total_installments": word = "groups.history.field.repeat".localized
            default: word = "groups.history.field.details".localized
            }
            if !words.contains(word) { words.append(word) }
        }
        return words.joined(separator: ", ")
    }

    private static func ordered(_ fields: Set<String>) -> [String] {
        let order = GroupRowHistory.fieldOrder
        return fields.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? order.count, ib = order.firstIndex(of: b) ?? order.count
            return ia == ib ? a < b : ia < ib
        }
    }

    private static func name(_ member: GroupMember) -> String {
        if member.name == GroupMember.formerMemberKey || member.name.isEmpty { return "groups.member.former".localized }
        return member.name
    }
}
