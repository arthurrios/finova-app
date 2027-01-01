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
//  2026-12-14: for transactions a local log (`GroupChangeLog`) now gives every change with its old
//  and new values; when it has lines for a row they replace the clock-derived changes.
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

    /// One field of one change, from the local log (`GroupChangeLog`). Stored text values.
    struct ValueChange: Equatable {
        let field: String
        let old: String?
        let new: String?
    }

    struct Change: Equatable {
        let who: Person
        /// Wire field names, in a fixed order (see `GroupRowHistory.fieldOrder`).
        let fields: [String]
        let at: Date
        /// Old and new values when the local log has them (empty for a change known only by its clock).
        var values: [ValueChange] = []
    }

    /// The member in `created_by_uid`. Nil for an old row with no maker.
    let addedBy: Person?
    /// When the row was made (its oldest clock). Nil when the phone has no clock for it.
    let addedAt: Date?
    /// Newest first. Only changes after the row was made.
    let changes: [Change]
    /// The first value the log knows for a field (the old value of its first change), e.g. the
    /// amount when the row was added. Empty when the log has nothing.
    var firstValues: [String: String?] = [:]
    /// The group the row is in (its members' photos).
    var groupId: String? = nil

    /// Fields the app keeps by itself: never shown as a change by a person.
    static let bookkeepingFields: Set<String> = [
        GroupWire.createdBy, "budget_month_date", "unadjusted_date", "statement_uuid",
        "parent_transaction_uuid", "settled_by_transaction_uuid", "cancelled_by_transaction_uuid",
        "statement_payment_uuid", "series_period", "repeat_rule", "import_batch_uuid", "created_at",
        "parent_allocation_uuid", "month_date",
    ]

    /// Order fields are listed in inside one change.
    static let fieldOrder = ["title", "name", "amount", "allocated_amount", "credit_limit",
                             "closing_day", "due_day", "date", "category", "category_key", "type", "credit_card_uuid",
                             "is_recurring", "has_installments", "total_installments", syncDeletedField]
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
        // Clock view only: a yes/no flag that is "no" today is left out. Old edit forms wrote 0 over
        // NULL on every save, which stamped the flag without a real change.
        if table == GroupChangeLog.table, let flags = db.queryRows(
            "SELECT IFNULL(is_recurring, 0) AS r, IFNULL(has_installments, 0) AS h FROM \(localTable) WHERE uuid = ? LIMIT 1;",
            [uuid]).first {
            if (flags["r"] as? Int) == 0 { clocks["is_recurring"] = nil }
            if (flags["h"] as? Int) == 0 { clocks["has_installments"] = nil; clocks["total_installments"] = nil }
        }
        var history = build(createdBy: row["created_by_uid"] as? String, clocks: clocks, group: group, me: me)
        history.groupId = groupId
        guard table == GroupChangeLog.table else { return history }
        let lines = GroupChangeLog.lines(uuid: uuid, db: db)
        guard !lines.isEmpty else { return history }
        return withLog(history, lines: lines, group: group, me: me)
    }

    /// The log replaces the clock-derived changes: every change, with its values. Lines of one
    /// person within a few seconds are one change (one save can run more than one UPDATE).
    static func withLog(_ history: GroupRowHistory, lines: [GroupChangeLog.Line], group: FamilyGroup,
                        me: String?) -> GroupRowHistory {
        var phones: [String: GroupMember] = [:]
        for member in group.members { for device in member.deviceIds { phones[device] = member } }
        func person(_ line: GroupChangeLog.Line) -> GroupRowHistory.Person {
            let member = line.whoUid.flatMap { uid in group.members.first { $0.uid == uid } }
                ?? line.device.flatMap { phones[$0] }
            guard let member else {
                return GroupRowHistory.Person(uid: line.whoUid, name: "groups.history.someone".localized,
                                              isMe: line.whoUid != nil && line.whoUid == me, isFormer: false)
            }
            return GroupRowHistory.Person(uid: member.uid, name: name(member), isMe: member.uid == me,
                                          isFormer: member.isRemoved)
        }
        var groups: [(who: GroupRowHistory.Person, start: Int64, last: Int64, values: [GroupRowHistory.ValueChange])] = []
        for line in lines {
            let who = person(line)
            let value = GroupRowHistory.ValueChange(field: line.field, old: line.old, new: line.new)
            if var current = groups.last, current.who == who, line.atMillis - current.last <= 3_000 {
                // The same field twice in one change: keep the first old value and the last new one.
                if let index = current.values.firstIndex(where: { $0.field == line.field }) {
                    current.values[index] = GroupRowHistory.ValueChange(field: line.field, old: current.values[index].old,
                                                                        new: line.new)
                } else {
                    current.values.append(value)
                }
                current.last = line.atMillis
                groups[groups.count - 1] = current
            } else {
                groups.append((who, line.atMillis, line.atMillis, [value]))
            }
        }
        let changes = groups.reversed().compactMap { entry -> GroupRowHistory.Change? in
            let values = entry.values.filter { $0.old != $0.new }
            guard !values.isEmpty else { return nil }
            let fields = ordered(Set(values.map(\.field)))
            let sorted = fields.compactMap { field in values.first { $0.field == field } }
            return GroupRowHistory.Change(who: entry.who, fields: fields,
                                          at: Date(timeIntervalSince1970: TimeInterval(entry.start) / 1000),
                                          values: sorted)
        }
        var first: [String: String?] = [:]
        for line in lines where first[line.field] == nil { first[line.field] = .some(line.old) }
        var result = GroupRowHistory(addedBy: history.addedBy, addedAt: history.addedAt, changes: changes)
        result.firstValues = first
        result.groupId = history.groupId
        return result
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
            case "amount", "amount_minor", "allocated_amount", "fx_amount", "original_amount": word = "groups.history.field.amount".localized
            case "credit_limit": word = "groups.history.field.limit".localized
            case "closing_day", "due_day": word = "groups.history.field.cardDays".localized
            case "date": word = "groups.history.field.date".localized
            case "category", "category_key": word = "groups.history.field.category".localized
            case "type", "kind": word = "groups.history.field.type".localized
            case "credit_card_uuid": word = "groups.history.field.card".localized
            case "is_recurring": word = "groups.history.field.repeat".localized
            case "has_installments", "total_installments": word = "groups.history.field.installments".localized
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
