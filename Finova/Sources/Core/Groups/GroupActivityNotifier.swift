//
//  GroupActivityNotifier.swift
//  Finova
//
//  Family groups step 5: group activity notices (docs/family-groups-plan.md section 10, plan A).
//  No server and no Notification Service Extension: after a group sync run applies other members'
//  changes, this phone writes a LOCAL notification itself ("Ana added Groceries, R$ 50,00 in Casa").
//
//  - Input: `GroupSyncController.onChanges` (the rows the run wrote, the maker of each, and each
//    row before and after). Refused changes never reach the store, so they never show up here.
//  - No notice for: my own devices (maker = this login), the group's first full pull on this
//    phone, rows whose values did not change (clock-only, or the owner restamping the same value),
//    generated rows (recurring months and installments added from their series, allocation months,
//    statements made per month), a child whose series row changed in the same run (the series
//    notice covers it), the group row and member rows other than joins and leaves.
//  - One change by a person: the full sentence. Several by one person in one run: one summary
//    with the sentences as details. The lock screen gets the detail notices first and the summary
//    last, in one thread, so iOS stacks them with the summary on top. The in-app history keeps only
//    the summary, with the details as a sublist.
//    Several people: one notice each. Joins and leaves: one line each.
//  - Own category `GROUP_ACTIVITY`, thread = group id. Never cancels or reschedules the bill
//    reminders, never asks for notification permission (shows only when already allowed).
//  - Per group, per login switch "Notify me about changes" (default ON), local only.
//

import Foundation
import UserNotifications

/// One local notification to show.
struct GroupActivityNotice: Equatable {
    let groupId: String
    /// The member the notice is about (the maker, or who joined or left).
    let memberUid: String
    let body: String
    /// For a summary: one sentence per change. The lock screen shows each one under the summary
    /// (same thread), and the in-app list shows them as a sublist.
    var details: [String] = []
    /// Row keys ("table|id") the notice is about. The encrypted notice extension removes this
    /// notice when it shows the maker's own notice for the same rows (no duplicate).
    var rows: [String] = []
}

/// Shows notices. A fake in tests.
protocol GroupActivityPosting: AnyObject {
    func post(_ notices: [GroupActivityNotice])
}

/// Posts through `UNUserNotificationCenter`, only when the user already allowed notifications.
final class UserNotificationGroupActivityPoster: GroupActivityPosting {
    func post(_ notices: [GroupActivityNotice]) {
        guard !notices.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            var requests: [UNNotificationRequest] = []
            for notice in notices {
                // Details first (silent), the summary last: iOS puts the newest on top of the stack.
                for sentence in notice.details.prefix(GroupActivityNotifier.maxDetailNotices) {
                    requests.append(Self.request(groupId: notice.groupId, body: sentence, detail: true, details: []))
                }
                requests.append(Self.request(groupId: notice.groupId, body: notice.body, detail: false,
                                             details: notice.details, rows: notice.rows))
            }
            Self.add(requests, to: center)
        }
    }

    private static func request(groupId: String, body: String, detail: Bool, details: [String],
                                rows: [String] = []) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.body = body
        content.sound = detail ? nil : .default
        // A line under a summary goes quietly into the stack: no banner, no screen wake.
        if detail { content.interruptionLevel = .passive }
        content.categoryIdentifier = GroupActivityNotifier.categoryIdentifier
        content.threadIdentifier = groupId
        var info: [String: Any] = [GroupActivityNotifier.groupIdKey: groupId,
                                   "type": GroupActivityNotifier.categoryIdentifier]
        if detail { info[GroupActivityNotifier.detailKey] = true }
        if !details.isEmpty { info[GroupActivityNotifier.detailsKey] = details }
        if !rows.isEmpty { info[GroupActivityNotifier.rowsKey] = rows }
        content.userInfo = info
        return UNNotificationRequest(
            identifier: "\(GroupActivityNotifier.identifierPrefix)\(groupId).\(UUID().uuidString)",
            content: content, trigger: nil)
    }

    /// One after the other, so the order on the lock screen is the order here.
    private static func add(_ requests: [UNNotificationRequest], to center: UNUserNotificationCenter) {
        guard let first = requests.first else { return }
        center.add(first) { error in
            if let error { logWarning("[Groups] Activity notice not shown: \(error)") }
            add(Array(requests.dropFirst()), to: center)
        }
    }
}

final class GroupActivityNotifier {
    static let categoryIdentifier = "GROUP_ACTIVITY"
    /// userInfo key of the group id (a tap opens that group).
    static let groupIdKey = "groupId"
    static let identifierPrefix = "group-activity."
    /// userInfo: this notice is one line under a summary (not kept in the in-app history).
    static let detailKey = "groupDetail"
    /// userInfo: the summary's lines, for the in-app sublist.
    static let detailsKey = "groupDetails"
    /// userInfo: the row keys of a notice (`GroupActivityNotice.rows`).
    static let rowsKey = "groupRows"
    /// At most this many line notices on the lock screen per summary; the in-app sublist has all.
    static let maxDetailNotices = 10

    static let shared = GroupActivityNotifier()

    private let db: DBHelper
    private let poster: GroupActivityPosting
    private let defaults: UserDefaults
    /// Row keys the encrypted notice extension already showed (`GroupNoticeShared`).
    private let shownRows: () -> Set<String>

    init(db: DBHelper = .shared, poster: GroupActivityPosting = UserNotificationGroupActivityPoster(),
         defaults: UserDefaults = .standard,
         shownRows: @escaping () -> Set<String> = { GroupNoticeShared.shownRows(file: GroupNoticeShared.defaultFile) }) {
        self.db = db
        self.poster = poster
        self.defaults = defaults
        self.shownRows = shownRows
    }

    // MARK: - Switch (per group, per login, local only)

    private static func enabledKey(groupId: String, account: String) -> String {
        "groups.activity.enabled:\(account):\(groupId)"
    }

    private static var currentAccount: String { UIDUserDefaultsManager.shared.currentUserUID ?? "" }

    /// "Notify me about changes" for this group. Default ON.
    static func isEnabled(groupId: String, account: String? = nil, defaults: UserDefaults = .standard) -> Bool {
        let key = enabledKey(groupId: groupId, account: account ?? currentAccount)
        return defaults.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, groupId: String, account: String? = nil, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey(groupId: groupId, account: account ?? currentAccount))
    }

    // MARK: - Run

    /// Called after each group sync run that changed rows (any thread).
    func handle(_ run: GroupRunChanges) {
        guard !run.wasFirstPull, !run.changed.isEmpty,
              Self.isEnabled(groupId: run.groupId, account: run.account, defaults: defaults),
              let group = GroupSpaceStore.load(groupId: run.groupId, db: db) else { return }
        let run = Self.withoutShown(run, shown: shownRows())
        guard !run.changed.isEmpty else { return }
        var notices = Self.notices(for: run, group: group, lookup: Self.lookup(db))
        guard !notices.isEmpty else { return }
        let rows = run.changed.map { "\($0.table)|\($0.id)" }.sorted()
        for index in notices.indices { notices[index].rows = rows }
        logInfo("[Groups] \(run.groupId.prefix(8)): \(notices.count) activity notice(s)")
        poster.post(notices)
    }

    /// The run without the rows the maker's encrypted notice already showed on this phone.
    static func withoutShown(_ run: GroupRunChanges, shown: Set<String>) -> GroupRunChanges {
        guard !shown.isEmpty else { return run }
        let keep = run.changed.filter { !shown.contains("\($0.table)|\($0.id)") }
        guard keep.count != run.changed.count else { return run }
        var trimmed = GroupRunChanges(groupId: run.groupId, account: run.account, changed: keep,
                                      makers: run.makers.filter { keep.contains($0.key) }, wasFirstPull: run.wasFirstPull)
        trimmed.before = run.before.filter { keep.contains($0.key) }
        trimmed.after = run.after.filter { keep.contains($0.key) }
        return trimmed
    }

    /// The group left this phone: the owner deleted it (also with their account) or removed this
    /// login. One notice, with the same per-group switch.
    func groupGone(groupId: String, name: String, ownerUid: String, account: String) {
        guard Self.isEnabled(groupId: groupId, account: account, defaults: defaults) else { return }
        poster.post([GroupActivityNotice(groupId: groupId, memberUid: ownerUid,
                                         body: "groups.activity.group.gone".localized(name))])
    }

    /// Owner's phone: a member's phone asks for group alerts and waits for the code check
    /// (`GroupNoticeData.AddressRequest`). Always shown: it is a safety step, not group news.
    func postAddressRequest(groupId: String, memberUid: String) {
        let name = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(memberUid).map(GroupText.displayName) ?? ""
        poster.post([GroupActivityNotice(groupId: groupId, memberUid: memberUid,
                                         body: "groups.alerts.request.notice".localized(name))])
    }

    // MARK: - Text

    enum Kind { case added, edited, deleted }

    /// One data change worth telling, already worded.
    private struct Item {
        let maker: String
        let sentence: String
    }

    private struct SeriesRow {
        let kind: Kind
        let row: SyncRowState
        let isHead: Bool
        let orphanTitle: String?
    }

    /// The series a transaction row belongs to, or nil for a plain one-time transaction.
    /// A row's own uuid as its parent marks the first row of a repeating series.
    private static func seriesKey(id: String, row: SyncRowState) -> (key: String, isHead: Bool, orphanTitle: String?)? {
        let parent = text(row.values["parent_transaction_uuid"])
        if let parent, parent != id { return (parent, false, nil) }
        if yes(row.values["is_recurring"]) || yes(row.values["has_installments"]) { return (id, true, nil) }
        // An installment with no link (older builds pushed the link later). A repeating month with no
        // link looks like a one-time row; `notices` matches it to its first row by title.
        if row.values["installment_number"].flatMap(int) != nil {
            let title = baseTitle(row)
            return ("orphan:" + title, false, title)
        }
        return nil
    }

    private static func baseTitle(_ row: SyncRowState) -> String {
        let title = text(row.values["title"]) ?? ""
        return title.hasSuffix(" - Installment Parent") ? String(title.dropLast(" - Installment Parent".count)) : title
    }

    /// One sentence for all rows of one series that one person changed in this run.
    private static func seriesSentence(_ rows: [SeriesRow], maker: String, group: FamilyGroup) -> String? {
        let head = rows.first(where: \.isHead)
        // Months or installments added with no first row in the run: the app made them (a new month).
        if head == nil, rows.allSatisfy({ $0.kind == .added }) { return nil }
        let kind: Kind = head?.kind ?? (rows.allSatisfy { $0.kind == .deleted } ? .deleted : .edited)
        let row = (head ?? rows[0]).row
        let who = name(maker, group)
        let title = baseTitle(row).isEmpty ? "groups.activity.aTransaction".localized : baseTitle(row)
        let isInstallments = yes(row.values["has_installments"])
            || row.values["installment_number"].flatMap(int) != nil
            || rows.contains { $0.row.values["installment_number"].flatMap(int) != nil }
        if isInstallments {
            switch kind {
            case .added:
                let total = abs(int(row.values["original_amount"]) ?? int(row.values["amount"]) ?? 0)
                let count = int(row.values["total_installments"]) ?? rows.filter { !$0.isHead }.count
                return "groups.activity.installments.added".localized(
                    who, title, total.currencyString(in: group.currency), String(count), group.name)
            case .edited: return "groups.activity.installments.edited".localized(who, title, group.name)
            case .deleted: return "groups.activity.installments.deleted".localized(who, title, group.name)
            }
        }
        switch kind {
        case .added:
            let amount = abs(int(row.values["amount"]) ?? 0).currencyString(in: group.currency)
            return "groups.activity.recurring.added".localized(who, title, amount, group.name)
        case .edited: return "groups.activity.recurring.edited".localized(who, title, group.name)
        case .deleted: return "groups.activity.recurring.deleted".localized(who, title, group.name)
        }
    }

    /// Reads one row on this phone, for a name a notice needs: (table, column, value).
    typealias RowLookup = (_ table: String, _ column: String, _ value: String) -> [String: Any]?

    /// Wallet and card names by uuid, custom category names by key.
    static func lookup(_ db: DBHelper) -> RowLookup {
        { table, column, value in
            let allowed = (["Wallets", "CreditCards", "Categories"].contains(table) && ["uuid", "key"].contains(column))
                || (table == "WalletEntries" && column == "transfer_uuid")
            guard allowed else { return nil }
            return db.queryRows("SELECT * FROM \(table) WHERE \(column) = ? LIMIT 1;", [value]).first
        }
    }

    /// The notices for one run. The group model gives the people's names; `lookup` gives the names
    /// of wallets, cards and categories.
    static func notices(for run: GroupRunChanges, group: FamilyGroup,
                        lookup: RowLookup = { _, _, _ in nil }) -> [GroupActivityNotice] {
        guard !run.wasFirstPull else { return [] }
        let changedIds = Dictionary(grouping: run.changed, by: \.table).mapValues { Set($0.map(\.id)) }
        var items: [Item?] = []
        var lines: [GroupActivityNotice] = []
        // A repeating or installment transaction is many rows (one per month or installment). It is
        // told as ONE change: the rows of one series by one person collect here, in run order.
        var seriesSlot: [String: Int] = [:]
        var seriesRows: [String: [SeriesRow]] = [:]
        // "maker|title" of each first row of a series in this run.
        let headTitles: Set<String> = Set(run.changed.compactMap { key in
            guard key.table == "transactions", let maker = run.makers[key],
                  let row = run.after[key] ?? (run.before[key] ?? nil),
                  seriesKey(id: key.id, row: row)?.isHead == true else { return nil }
            return maker + "|" + baseTitle(row)
        })

        for key in run.changed.sorted(by: { ($0.table, $0.id) < ($1.table, $1.id) }) {
            guard let maker = run.makers[key], maker != run.account else { continue }
            let before = run.before[key] ?? nil
            let after = run.after[key]
            if before?.values == after?.values { continue }  // nothing a person would see changed

            if key.table == GroupWire.membersTable {
                if let line = membershipLine(maker: maker, before: before, after: after, run: run, group: group) {
                    lines.append(line)
                }
                continue
            }
            guard let kind = kind(before: before, after: after) else { continue }
            let row = after ?? before ?? SyncRowState()
            // The app's own follow-up writes are not news: a foreign row moved to a new rate, and
            // the legs of a split that follow their income (Arthur 2026-12-17: 69 "Julia edited"
            // lines for his own rows, each phone repricing them under its own name).
            if key.table == "transactions", kind == .edited, onlyRateMoved(before: before, after: after) { continue }
            if key.table == "transactions", kind == .edited, onlyAmountChanged(before: before, after: after),
               isSplitLeg(row, lookup: lookup) { continue }
            if key.table == "transactions", let series = seriesKey(id: key.id, row: row) {
                let slot = maker + "|" + series.key
                if seriesSlot[slot] == nil { seriesSlot[slot] = items.count; items.append(nil) }
                seriesRows[slot, default: []].append(SeriesRow(kind: kind, row: row, isHead: series.isHead,
                                                               orphanTitle: series.orphanTitle))
                continue
            }
            // A new month added with its series' first row, but without the link (older builds).
            if key.table == "transactions", kind == .added, headTitles.contains(maker + "|" + baseTitle(row)) { continue }
            if isGenerated(table: key.table, id: key.id, row: row, kind: kind, changedIds: changedIds) { continue }
            guard let sentence = sentence(table: key.table, kind: kind, row: row, before: before, maker: maker,
                                          group: group, lookup: lookup) else { continue }
            items.append(Item(maker: maker, sentence: sentence))
        }

        // Installments with no link to their first row (older builds) are covered by a first row of
        // the same title in this run.
        for (slot, index) in seriesSlot {
            let rows = seriesRows[slot] ?? []
            let maker = String(slot.split(separator: "|").first ?? "")
            if let orphan = rows.first?.orphanTitle, headTitles.contains(maker + "|" + orphan) { continue }
            guard let sentence = seriesSentence(rows, maker: maker, group: group) else { continue }
            items[index] = Item(maker: maker, sentence: sentence)
        }

        var notices: [GroupActivityNotice] = []
        var order: [String] = []
        var byMaker: [String: [Item]] = [:]
        for case let item? in items {
            if byMaker[item.maker] == nil { order.append(item.maker) }
            byMaker[item.maker, default: []].append(item)
        }
        for maker in order {
            let made = byMaker[maker] ?? []
            let body = made.count == 1
                ? made[0].sentence
                : "groups.activity.summary".localized(name(maker, group), String(made.count), group.name)
            notices.append(GroupActivityNotice(groupId: run.groupId, memberUid: maker, body: body,
                                               details: made.count == 1 ? [] : made.map(\.sentence)))
        }
        return notices + lines
    }

    static func kind(before: SyncRowState?, after: SyncRowState?) -> Kind? {
        let wasAlive = before.map { !$0.values.isEmpty && !$0.isDeleted } ?? false
        let isAlive = after.map { !$0.values.isEmpty && !$0.isDeleted } ?? false
        switch (wasAlive, isAlive) {
        case (false, true): return .added
        case (true, true): return .edited
        case (true, false): return .deleted
        case (false, false): return nil
        }
    }

    /// The fields the rate pass writes on a foreign row (`ForeignCurrencyService.refresh`): the
    /// converted amount and the rate. What the person typed (`fx_amount`, `fx_currency`) is not here.
    static let rateFields: Set<String> = ["amount", "fx_rate_micros", "fx_rate_date", "fx_locked_at", "fx_rate_source"]

    /// A foreign row where only the conversion changed: the app moved it to a newer rate or locked
    /// it on payday. Nobody edited it.
    static func onlyRateMoved(before: SyncRowState?, after: SyncRowState?) -> Bool {
        guard let before, let after, text(after.values["fx_currency"]) != nil else { return false }
        let fields = Set(before.values.keys).union(after.values.keys)
        let changed = fields.filter { before.values[$0] != after.values[$0] }
        return !changed.isEmpty && changed.isSubset(of: rateFields)
    }

    /// Only the amount changed (a split leg re-priced with its income). An added or deleted part is
    /// still news.
    static func onlyAmountChanged(before: SyncRowState?, after: SyncRowState?) -> Bool {
        guard let before, let after else { return false }
        let fields = Set(before.values.keys).union(after.values.keys)
        let changed = fields.filter { before.values[$0] != after.values[$0] }
        return changed == ["amount"]
    }

    /// A main-ledger leg of a split part. The person sees and edits the income; its parts follow it.
    static func isSplitLeg(_ row: SyncRowState, lookup: RowLookup) -> Bool {
        guard let transfer = text(row.values["wallet_transfer_uuid"]),
              let entry = lookup("WalletEntries", "transfer_uuid", transfer) else { return false }
        return entry["split_of_tx_uuid"].flatMap { $0 as? String }.map { !$0.isEmpty } == true
            || entry["split_of_tx_id"].flatMap { $0 as? Int } != nil
    }

    /// Rows the app makes by itself from another row. Their maker did not do anything new.
    private static func isGenerated(table: String, id: String, row: SyncRowState, kind: Kind,
                                    changedIds: [String: Set<String>]) -> Bool {
        switch table {
        case "transactions":
            // Recurring months and installments hang off their series row.
            guard let parent = text(row.values["parent_transaction_uuid"]) else { return false }
            return kind == .added || changedIds["transactions"]?.contains(parent) == true
        case "budget_allocations":
            guard let parent = text(row.values["parent_allocation_uuid"]) else { return false }
            return kind == .added || changedIds["budget_allocations"]?.contains(parent) == true
        case "credit_card_statements":
            // Made and removed per month with the card; only a change to one (paid, dates) is news.
            return kind != .edited
        case "wallet_entries":
            // A transfer's main side is a transaction, already told. Repeats and installments hang off
            // their first entry.
            if text(row.values["transfer_uuid"]) != nil { return true }
            guard let series = text(row.values["series_uuid"]), series != id else { return false }
            return kind == .added || changedIds["wallet_entries"]?.contains(series) == true
        default:
            return false
        }
    }

    private static func sentence(table: String, kind: Kind, row: SyncRowState, before: SyncRowState?,
                                 maker: String, group: FamilyGroup, lookup: RowLookup) -> String? {
        let who = name(maker, group)
        func named(_ table: String, _ uuid: SyncValue?, fallback: String) -> String {
            guard let uuid = text(uuid), let name = lookup(table, "uuid", uuid)?["name"] as? String,
                  !name.isEmpty else { return fallback.localized }
            return name
        }
        func category(_ key: SyncValue?) -> String {
            guard let key = text(key) else { return "groups.activity.aCategory".localized }
            let category = TransactionCategory(key: key)
            if let custom = lookup("Categories", "key", key)?["name"] as? String, !custom.isEmpty { return custom }
            return category.builtIn?.localizedName ?? "groups.activity.aCategory".localized
        }
        switch table {
        case "transactions":
            let title = text(row.values["title"]).flatMap { $0.isEmpty ? nil : $0 }
                ?? "groups.activity.aTransaction".localized
            let amount = abs(int(row.values["amount"]) ?? 0).currencyString(in: group.currency)
            let key: String
            switch kind {
            case .added: key = "groups.activity.transaction.added"
            case .edited: key = "groups.activity.transaction.edited"
            case .deleted: key = "groups.activity.transaction.deleted"
            }
            return key.localized(who, title, amount, group.name)
        case "credit_cards":
            let card = text(row.values["name"]).flatMap { $0.isEmpty ? nil : $0 } ?? "groups.activity.aCard".localized
            let key: String
            switch kind {
            case .added: key = "groups.activity.card.added"
            case .edited: key = "groups.activity.card.edited"
            case .deleted: key = "groups.activity.card.deleted"
            }
            return key.localized(who, card, group.name)
        case "budgets":
            let month = monthName(int(row.values["month_date"]))
            if kind == .deleted { return "groups.activity.budget.deleted".localized(who, month, group.name) }
            let amount = (int(row.values["amount"]) ?? 0).currencyString(in: group.currency)
            return "groups.activity.budget.set".localized(who, month, amount, group.name)
        case "budget_allocations", "currency_budget_allocations":
            let currency = table == "budget_allocations" ? group.currency : (text(row.values["currency"]) ?? group.currency)
            let name = category(row.values["category_key"])
            if kind == .deleted { return "groups.activity.allocation.deleted".localized(who, name, group.name) }
            let amount = abs(int(row.values["allocated_amount"]) ?? 0).currencyString(in: currency)
            return "groups.activity.allocation.set".localized(who, name, amount, group.name)
        case "credit_card_statements":
            let card = named("CreditCards", row.values["credit_card_uuid"], fallback: "groups.activity.aCard")
            let paidNow = yes(row.values["is_paid"]) && !yes(before?.values["is_paid"])
            return (paidNow ? "groups.activity.statement.paid" : "groups.activity.statement.edited")
                .localized(who, card, group.name)
        case "wallets":
            let wallet = text(row.values["name"]).flatMap { $0.isEmpty ? nil : $0 } ?? "groups.activity.aWallet".localized
            let key: String
            switch kind {
            case .added: key = "groups.activity.wallet.added"
            case .edited: key = "groups.activity.wallet.edited"
            case .deleted: key = "groups.activity.wallet.deleted"
            }
            return key.localized(who, wallet, group.name)
        case "wallet_entries":
            let wallet = lookup("Wallets", "uuid", text(row.values["wallet_uuid"]) ?? "")
            let walletName = (wallet?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "groups.activity.aWallet".localized
            let currency = (wallet?["currency"] as? String) ?? group.currency
            let fallback: String
            switch text(row.values["kind"]) {
            case "income": fallback = "groups.activity.anIncome"
            case "adjustment": fallback = "groups.activity.aCorrection"
            default: fallback = "groups.activity.anExpense"
            }
            let title = text(row.values["title"]).flatMap { $0.isEmpty ? nil : $0 } ?? fallback.localized
            let amount = abs(int(row.values["amount_minor"]) ?? 0).currencyString(in: currency)
            let key: String
            switch kind {
            case .added: key = "groups.activity.entry.added"
            case .edited: key = "groups.activity.entry.edited"
            case .deleted: key = "groups.activity.entry.deleted"
            }
            return key.localized(who, title, amount, walletName, group.name)
        case "currency_budgets":
            let currency = text(row.values["currency"]) ?? group.currency
            let month = monthName(int(row.values["month_date"]))
            if kind == .deleted { return "groups.activity.currencyBudget.deleted".localized(who, currency, month, group.name) }
            let amount = (int(row.values["amount"]) ?? 0).currencyString(in: currency)
            return "groups.activity.currencyBudget.set".localized(who, currency, month, amount, group.name)
        default:
            return nil
        }
    }

    /// "Bruno joined Casa", "Bruno left Casa", "Bruno was removed from Casa". Never about me.
    private static func membershipLine(maker: String, before: SyncRowState?, after: SyncRowState?,
                                       run: GroupRunChanges, group: FamilyGroup) -> GroupActivityNotice? {
        guard let uid = text(after?.values[GroupWire.uid]) ?? text(before?.values[GroupWire.uid]),
              uid != run.account else { return nil }
        func active(_ row: SyncRowState?) -> Bool {
            guard let row, !row.values.isEmpty, !row.isDeleted else { return false }
            return !yes(row.values[GroupWire.isRemoved])
        }
        let member = text(after?.values["name"]).flatMap { $0.isEmpty ? nil : $0 } ?? name(uid, group)
        let key: String
        switch (active(before), active(after)) {
        case (false, true): key = "groups.activity.member.joined"
        case (true, false): key = maker == uid ? "groups.activity.member.left" : "groups.activity.member.removed"
        default: return nil
        }
        return GroupActivityNotice(groupId: run.groupId, memberUid: uid, body: key.localized(member, group.name))
    }

    // MARK: - Helpers

    private static func name(_ uid: String, _ group: FamilyGroup) -> String {
        if let member = group.members.first(where: { $0.uid == uid }), !member.name.isEmpty { return member.name }
        return "groups.activity.someone".localized
    }

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter
    }()

    /// The month of a month anchor, read the way the derived uuids read it (zone-independent).
    private static func monthName(_ anchor: Int?) -> String {
        guard let anchor else { return "" }
        let key = DeterministicIdentity.monthKey(anchor)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: key / 100, month: key % 100, day: 15)) else { return "" }
        return monthFormatter.string(from: date)
    }

    private static func text(_ value: SyncValue?) -> String? {
        if case .text(let s)? = value { return s }
        return nil
    }

    private static func int(_ value: SyncValue?) -> Int? {
        if case .int(let i)? = value { return Int(i) }
        return nil
    }

    private static func yes(_ value: SyncValue?) -> Bool {
        switch value {
        case .bool(let b)?: return b
        case .int(let i)?: return i != 0
        default: return false
        }
    }
}
