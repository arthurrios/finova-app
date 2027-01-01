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
//  - One change by a person: the full sentence. Several by one person in one run (2026-12-17,
//    "stacked alert"): ONE alert, the group name as the title and three lines: who and how many
//    ("Arthur made 32 changes"), the counts by kind ("30 deleted · 2 edited") and up to three
//    examples ("To BTG Internacional ×28 · Netflix, R$ 28.90 · Uber, R$ 32.10 · and 2 more").
//    Things are counted, not rows: a series is one, the same title and amount on several rows is
//    one example "Title ×N". The in-app list keeps the summary and the counts, with a sublist
//    grouped by kind (`details`).
//    Several people: one notice each. Joins and leaves: one line each.
//  - Edit time: each notice carries the newest field clock of its rows (`time`). Shown older than
//    an hour: line 1 says when ("(yesterday, 10:04 PM)"). Older than 7 days: no phone alert, only
//    the in-app list, under its real date.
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
    /// One change: its sentence. Several: the summary with the group ("Ana made 2 changes in Casa"),
    /// the in-app row's first line.
    let body: String
    /// Several changes: the in-app sublist, each thing once, grouped by kind.
    var details: [GroupNoticeLine] = []
    /// Row keys ("table|id") the notice is about. The encrypted notice extension removes this
    /// notice when it shows the maker's own notice for the same rows (no duplicate).
    var rows: [String] = []
    /// Several changes: the alert title (the group name) ...
    var groupName: String? = nil
    /// ... line 1 ("Ana made 2 changes") ...
    var headline: String? = nil
    /// ... and the lines under it: the counts by kind and the examples.
    var stack: [String] = []
    /// When the change was made (the newest field clock of its rows), Unix seconds.
    var time: Int? = nil

    /// The box form (also what the local alert shows, so both read the same).
    func content(id: String, rows: [String]) -> GroupNoticeContent {
        GroupNoticeContent(g: groupId, id: id, b: body, d: headline == nil ? [] : stack, r: rows, t: time,
                           n: headline == nil ? nil : groupName, w: headline, e: details.isEmpty ? nil : details)
    }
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
            let now = Date()
            let requests = notices.map { notice in
                UNNotificationRequest(
                    identifier: "\(GroupActivityNotifier.identifierPrefix)\(notice.groupId).\(UUID().uuidString)",
                    content: Self.content(for: notice, now: now), trigger: nil)
            }
            Self.add(requests, to: center)
        }
    }

    /// The alert of one notice: one change, its sentence; several, the group name over three lines.
    /// Line 1 gets the edit time when the change is over an hour old. The userInfo carries what the
    /// in-app list keeps (`NotificationHistoryManager.entry`).
    static func content(for notice: GroupActivityNotice, now: Date, calendar: Calendar = .current,
                        locale: Locale = .current) -> UNMutableNotificationContent {
        let box = notice.content(id: "", rows: notice.rows)
        let shown = box.shown(suffix: GroupNoticeTime.suffix(notice.time, now: now, calendar: calendar, locale: locale))
        let content = UNMutableNotificationContent()
        content.title = shown.title
        content.body = shown.body
        content.sound = .default
        content.categoryIdentifier = GroupActivityNotifier.categoryIdentifier
        content.threadIdentifier = notice.groupId
        content.userInfo = GroupActivityNotifier.userInfo(box)
        return content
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
    /// userInfo: this notice is one line under a summary (not kept in the in-app history). Older
    /// builds posted those; still read for notifications they left in the notification center.
    static let detailKey = "groupDetail"
    /// userInfo: an older summary's lines, for the in-app sublist.
    static let detailsKey = "groupDetails"
    /// userInfo: the row keys of a notice (`GroupActivityNotice.rows`).
    static let rowsKey = "groupRows"
    /// userInfo of a stacked notice: the in-app row's first line (the summary with the group) ...
    static let headlineKey = "groupHeadline"
    /// ... the lines under it (counts, examples) ...
    static let stackKey = "groupStack"
    /// ... the grouped sublist (`GroupNoticeLine.plist`) ...
    static let linesKey = "groupLines"
    /// ... and when the change was made (Unix seconds), the in-app date.
    static let timeKey = "groupTime"
    /// Most lines per kind in the in-app sublist; then "and N more".
    static let maxLinesPerKind = 20

    /// What a group alert carries for the app (`GroupNoticeContent.alertUserInfo`).
    static func userInfo(_ box: GroupNoticeContent) -> [String: Any] { box.alertUserInfo }

    static let shared = GroupActivityNotifier()

    private let db: DBHelper
    private let poster: GroupActivityPosting
    private let defaults: UserDefaults
    /// Row keys the encrypted notice extension already showed (`GroupNoticeShared`).
    private let shownRows: () -> Set<String>
    /// Notices too old for a phone alert go only to the in-app list (`NotificationHistoryManager`).
    private let keepInList: ([GroupActivityNotice]) -> Void
    private let now: () -> Date

    init(db: DBHelper = .shared, poster: GroupActivityPosting = UserNotificationGroupActivityPoster(),
         defaults: UserDefaults = .standard,
         shownRows: @escaping () -> Set<String> = { GroupNoticeShared.shownRows(file: GroupNoticeShared.defaultFile) },
         keepInList: @escaping ([GroupActivityNotice]) -> Void = GroupActivityNotifier.keepInHistory,
         now: @escaping () -> Date = Date.init) {
        self.db = db
        self.poster = poster
        self.defaults = defaults
        self.shownRows = shownRows
        self.keepInList = keepInList
        self.now = now
    }

    /// The in-app list only, under the change's own date.
    static func keepInHistory(_ notices: [GroupActivityNotice]) {
        DispatchQueue.main.async {
            for notice in notices {
                let content = UserNotificationGroupActivityPoster.content(for: notice, now: Date())
                NotificationHistoryManager.shared.addGroupNotice(
                    content, id: "\(identifierPrefix)\(notice.groupId).\(UUID().uuidString)")
            }
        }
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
        // A limited person: what their own part says, then only the news they may see.
        checkFamily(groupId: run.groupId, account: run.account)
        let money = tellMoney(groupId: run.groupId, account: run.account)
        guard !run.wasFirstPull, !run.changed.isEmpty,
              Self.isEnabled(groupId: run.groupId, account: run.account, defaults: defaults),
              let group = GroupSpaceStore.load(groupId: run.groupId, db: db) else { return }
        var run = Self.withoutShown(run, shown: shownRows().union(money))
        if let me = FamilyGroupStore.member(run.account, groupId: run.groupId, db: db), me.isLimited, !group.isOwner(run.account),
           let access = me.access {
            guard access.gets(.activity) else { return }
            run = FamilyAlertRules.visible(run, access: access, visibility: FamilyGroupStore.visibility(groupId: run.groupId, db: db), now: now())
        }
        guard !run.changed.isEmpty else { return }
        var notices = Self.notices(for: run, group: group, lookup: Self.lookup(db))
        guard !notices.isEmpty else { return }
        // Each notice carries only its maker's rows: the extension removes it when that maker's box
        // shares a row with it (`GroupNoticeShared.localNoticeIsCovered`).
        for index in notices.indices {
            let own = run.changed.filter { run.makers[$0] == notices[index].memberUid }
            notices[index].rows = (own.isEmpty ? Array(run.changed) : Array(own)).map { "\($0.table)|\($0.id)" }.sorted()
        }
        // Older than 7 days (a phone that was off, a late pull): only the in-app list.
        let stale = notices.filter { GroupNoticeTime.isStale($0.time, now: now()) }
        let fresh = notices.filter { !GroupNoticeTime.isStale($0.time, now: now()) }
        logInfo("[Groups] \(run.groupId.prefix(8)): \(fresh.count) activity notice(s), \(stale.count) list only")
        if !stale.isEmpty { keepInList(stale) }
        if !fresh.isEmpty { poster.post(fresh) }
    }

    /// Limits, allocations and balance of a limited person (`FamilyAlerts`). After a sync run, and after an
    /// expense of their own. With "Member alerts" off it still remembers, and tells nothing.
    func checkFamily(groupId: String, account: String) {
        let notices = FamilyAlertCheck.notices(groupId: groupId, account: account, db: db, now: now())
        guard !notices.isEmpty, Self.isEnabled(groupId: groupId, account: account, defaults: defaults) else { return }
        poster.post(notices)
    }

    /// Money that waits for this login (`FamilyMoneyInbox`). Returns the rows these alerts already told.
    private func tellMoney(groupId: String, account: String) -> Set<String> {
        let notices = FamilyMoneyAlerts.notices(groupId: groupId, account: account, db: db)
        guard !notices.isEmpty, Self.isEnabled(groupId: groupId, account: account, defaults: defaults) else { return [] }
        poster.post(notices)
        return Set(notices.flatMap(\.rows))
    }

    /// The run without the rows the maker's encrypted notice already showed on this phone.
    /// A transaction left over from a series whose other rows the box told (its first row, a month
    /// sent in the maker's next push) goes too: the series was told once (Arthur 2026-12-18 08:19:
    /// a lone "edited Investimento" next to the series alert).
    static func withoutShown(_ run: GroupRunChanges, shown: Set<String>) -> GroupRunChanges {
        guard !shown.isEmpty else { return run }
        func links(_ key: SyncRowKey) -> Set<String> {
            guard key.table == "transactions" else { return [] }
            var found: Set<String> = [key.id]
            for state in [run.after[key], run.before[key] ?? nil] {
                if let parent = text(state?.values["parent_transaction_uuid"]) { found.insert(parent) }
            }
            return found
        }
        let shownSeries = run.changed.filter { shown.contains("\($0.table)|\($0.id)") }
            .reduce(into: Set<String>()) { $0.formUnion(links($1)) }
        let keep = run.changed.filter {
            !shown.contains("\($0.table)|\($0.id)") && links($0).isDisjoint(with: shownSeries)
        }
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

    enum Kind {
        case added, edited, deleted

        /// `GroupNoticeLine.k`.
        var code: String {
            switch self {
            case .added: return "a"
            case .edited: return "e"
            case .deleted: return "d"
            }
        }
    }

    /// The words of the stacked lines: the app's string catalog and money format. Tests pass one
    /// language.
    struct Words {
        var text: (String) -> String
        var money: (_ minor: Int, _ currency: String) -> String

        static let app = Words(text: { NSLocalizedString($0, comment: "") },
                               money: { $0.currencyString(in: $1) })

        func callAsFunction(_ key: String, _ args: String...) -> String {
            String(format: text(key), locale: Locale.current, arguments: args.map { $0 as CVarArg })
        }
    }

    /// One data change worth telling (one thing: a row, or a whole series), already worded.
    private struct Item {
        let maker: String
        let sentence: String
        let kind: Kind
        /// The example name ("Netflix", "Chargeblast (repeating, 12 months)").
        let label: String
        /// Absolute amount in minor units, when the thing has one.
        var amount: Int? = nil
        var currency: String = ""
        /// Rows with the same label and amount make one example "Label ×N" (not a series).
        var groupable: Bool = false
        /// The transaction row a tap opens ("transactions|<uuid>").
        var row: String? = nil
        /// When it was made (Unix seconds).
        var time: Int? = nil
    }

    private struct SeriesRow {
        let kind: Kind
        let row: SyncRowState
        let isHead: Bool
        let orphanTitle: String?
        let key: String
        let time: Int?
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

    /// The kind of a whole series change, or nil when the app made it (months added with no first row).
    private static func seriesKind(_ rows: [SeriesRow]) -> Kind? {
        let head = rows.first(where: \.isHead)
        if head == nil, rows.allSatisfy({ $0.kind == .added }) { return nil }
        return head?.kind ?? (rows.allSatisfy { $0.kind == .deleted } ? .deleted : .edited)
    }

    private static func isInstallments(_ rows: [SeriesRow]) -> Bool {
        let row = (rows.first(where: \.isHead) ?? rows[0]).row
        return yes(row.values["has_installments"])
            || row.values["installment_number"].flatMap(int) != nil
            || rows.contains { $0.row.values["installment_number"].flatMap(int) != nil }
    }

    /// One sentence for all rows of one series that one person changed in this run.
    private static func seriesSentence(_ rows: [SeriesRow], maker: String, group: FamilyGroup) -> String? {
        guard let kind = seriesKind(rows) else { return nil }
        let row = (rows.first(where: \.isHead) ?? rows[0]).row
        let who = name(maker, group)
        let title = baseTitle(row).isEmpty ? "groups.activity.aTransaction".localized : baseTitle(row)
        if isInstallments(rows) {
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

    /// The example name of a series: "Chargeblast (repeating, 12 months)", "TV (10 installments)".
    private static func seriesLabel(_ rows: [SeriesRow], words: Words) -> String {
        let row = (rows.first(where: \.isHead) ?? rows[0]).row
        let title = baseTitle(row).isEmpty ? words("groups.activity.aTransaction") : baseTitle(row)
        if isInstallments(rows) {
            let count = int(row.values["total_installments"]) ?? rows.filter { !$0.isHead }.count
            return count > 1 ? words("groups.activity.example.installments", title, String(count)) : title
        }
        return rows.count > 1 ? words("groups.activity.example.recurring", title, String(rows.count))
            : words("groups.activity.example.recurring.one", title)
    }

    /// Reads one row on this phone, for a name a notice needs: (table, column, value).
    typealias RowLookup = (_ table: String, _ column: String, _ value: String) -> [String: Any]?

    /// Wallet and card names by uuid, custom category names by key.
    static func lookup(_ db: DBHelper) -> RowLookup {
        { table, column, value in
            let allowed = (["Wallets", "CreditCards", "Categories"].contains(table) && ["uuid", "key"].contains(column))
                || (table == "WalletEntries" && column == "transfer_uuid")
                || (table == "Transactions" && column == "wallet_transfer_uuid")
            guard allowed else { return nil }
            return db.queryRows("SELECT * FROM \(table) WHERE \(column) = ? LIMIT 1;", [value]).first
        }
    }

    /// When a row was changed: its newest field clock, Unix seconds.
    static func editTime(before: SyncRowState?, after: SyncRowState?) -> Int? {
        let clocks = (after?.clocks.isEmpty == false ? after?.clocks : before?.clocks) ?? [:]
        guard let newest = clocks.values.map(\.millis).max() else { return nil }
        return Int(newest / 1000)
    }

    /// The notices for one run. The group model gives the people's names; `lookup` gives the names
    /// of wallets, cards and categories; `words` the stacked lines' language (the app's by default).
    static func notices(for run: GroupRunChanges, group: FamilyGroup,
                        lookup: RowLookup = { _, _, _ in nil }, words: Words = .app) -> [GroupActivityNotice] {
        guard !run.wasFirstPull else { return [] }
        let changedIds = Dictionary(grouping: run.changed, by: \.table).mapValues { Set($0.map(\.id)) }
        var items: [Item?] = []
        var lines: [GroupActivityNotice] = []
        // A repeating or installment transaction is many rows (one per month or installment). It is
        // told as ONE change: the rows of one series by one person collect here, in run order.
        var seriesSlot: [String: Int] = [:]
        var seriesRows: [String: [SeriesRow]] = [:]
        var loose: [Loose] = []
        var allocSlot: [String: Int] = [:]
        var allocRows: [String: [(kind: Kind, row: SyncRowState, before: SyncRowState?, time: Int?)]] = [:]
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
                if var line = membershipLine(maker: maker, before: before, after: after, run: run, group: group) {
                    line.time = editTime(before: before, after: after)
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
            if kind == .edited, onlyBookkeeping(before: before, after: after) { continue }
            if key.table == "transactions", kind == .edited, onlyAmountChanged(before: before, after: after),
               isSplitLeg(row, lookup: lookup) { continue }
            let time = editTime(before: before, after: after)
            if key.table == "transactions", let series = seriesKey(id: key.id, row: row) {
                let slot = maker + "|" + series.key
                if seriesSlot[slot] == nil { seriesSlot[slot] = items.count; items.append(nil) }
                seriesRows[slot, default: []].append(SeriesRow(kind: kind, row: row, isHead: series.isHead,
                                                               orphanTitle: series.orphanTitle,
                                                               key: "\(key.table)|\(key.id)", time: time))
                continue
            }
            // A month with no link in the same run as its series' first row (older builds): part of
            // that series, not a thing of its own.
            if key.table == "transactions", headTitles.contains(maker + "|" + baseTitle(row)) {
                if kind != .added {
                    loose.append(Loose(maker: maker, title: baseTitle(row),
                                       row: SeriesRow(kind: kind, row: row, isHead: false, orphanTitle: nil,
                                                      key: "\(key.table)|\(key.id)", time: time)))
                }
                continue
            }
            if isGenerated(table: key.table, id: key.id, row: row, kind: kind, changedIds: changedIds, lookup: lookup) { continue }
            // The months of a repeating budget line changed "from here on" (their first row not in
            // the run): one thing, like a transaction series.
            if ["budget_allocations", "currency_budget_allocations"].contains(key.table),
               let parent = text(row.values["parent_allocation_uuid"]) ?? repeatRule(before, after)?.group,
               parent != key.id {
                let slot = "\(maker)|\(key.table)|\(parent)"
                if allocSlot[slot] == nil { allocSlot[slot] = items.count; items.append(nil) }
                allocRows[slot, default: []].append((kind, row, before, time))
                continue
            }
            guard let sentence = sentence(table: key.table, kind: kind, row: row, before: before, maker: maker,
                                          group: group, lookup: lookup) else { continue }
            var item = example(table: key.table, row: row, maker: maker, sentence: sentence, kind: kind,
                               group: group, lookup: lookup, words: words)
            item.time = time
            if key.table == "transactions" { item.row = "\(key.table)|\(key.id)" }
            items.append(item)
        }

        mergeLooseSeries(slots: &seriesSlot, rows: &seriesRows, loose: loose)

        for (slot, index) in allocSlot {
            guard let rows = allocRows[slot], !rows.isEmpty else { continue }
            let parts = slot.split(separator: "|").map(String.init)
            let maker = parts[0], table = parts[1]
            let kind: Kind = rows.allSatisfy { $0.kind == .deleted } ? .deleted
                : rows.allSatisfy { $0.kind == .added } ? .added : .edited
            let first = rows.first { $0.kind == kind } ?? rows[0]
            guard let sentence = sentence(table: table, kind: kind, row: first.row, before: first.before, maker: maker,
                                          group: group, lookup: lookup) else { continue }
            var one = example(table: table, row: first.row, maker: maker, sentence: sentence, kind: kind,
                              group: group, lookup: lookup, words: words)
            if rows.count > 1 {
                one = Item(maker: maker, sentence: sentence, kind: kind,
                           label: words("groups.activity.example.recurring", one.label, String(rows.count)),
                           amount: one.amount, currency: one.currency)
            }
            one.groupable = true
            one.time = rows.compactMap(\.time).max()
            items[index] = one
        }

        // Installments with no link to their first row (older builds) are covered by a first row of
        // the same title in this run.
        for (slot, index) in seriesSlot {
            let rows = seriesRows[slot] ?? []
            let maker = String(slot.split(separator: "|").first ?? "")
            if let orphan = rows.first?.orphanTitle, !rows.contains(where: \.isHead),
               headTitles.contains(maker + "|" + orphan) { continue }
            guard let kind = seriesKind(rows),
                  let sentence = seriesSentence(rows, maker: maker, group: group) else { continue }
            let head = rows.first(where: \.isHead) ?? rows[0]
            // In a list a series reads like any other item: its name, then one month's amount.
            items[index] = Item(maker: maker, sentence: sentence, kind: kind, label: seriesLabel(rows, words: words),
                                amount: int(head.row.values["amount"]).map(abs), currency: group.currency,
                                groupable: true, row: head.key, time: rows.compactMap(\.time).max())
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
            if made.count == 1 {
                notices.append(GroupActivityNotice(groupId: run.groupId, memberUid: maker, body: made[0].sentence,
                                                   time: made[0].time))
            } else {
                notices.append(stacked(made, maker: maker, run: run, group: group, words: words))
            }
        }
        return notices + lines
    }

    /// A transaction row with no series link that belongs to a series in the same run (by title).
    private struct Loose {
        let maker: String
        let title: String
        let row: SeriesRow
    }

    /// A series is ONE thing, also when its rows lost their link (Arthur 2026-12-18): a slot made of
    /// one row that is its own first row, or of unlinked installments, joins the linked series of the
    /// same person and title in this run, else the other such slots of that title. Linked series of
    /// the same title stay apart (two "Gym" series are two things, shown "×2").
    private static func mergeLooseSeries(slots: inout [String: Int], rows: inout [String: [SeriesRow]], loose: [Loose]) {
        func maker(_ slot: String) -> String { String(slot.split(separator: "|", maxSplits: 1).first ?? "") }
        func title(_ slot: String) -> String {
            guard let list = rows[slot], let first = list.first else { return "" }
            return baseTitle((list.first(where: \.isHead) ?? first).row)
        }
        func isLoose(_ slot: String) -> Bool {
            guard let list = rows[slot] else { return false }
            let key = slot.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            return key.hasPrefix("orphan:") || (list.count == 1 && list[0].isHead)
        }
        let ordered = slots.sorted { $0.value < $1.value }.map(\.key)
        var target: [String: String] = [:]
        for slot in ordered where !isLoose(slot) && target[maker(slot) + "|" + title(slot)] == nil {
            target[maker(slot) + "|" + title(slot)] = slot
        }
        for slot in ordered where isLoose(slot) {
            let id = maker(slot) + "|" + title(slot)
            guard let keep = target[id] else { target[id] = slot; continue }
            guard keep != slot else { continue }
            rows[keep, default: []] += rows.removeValue(forKey: slot) ?? []
            slots.removeValue(forKey: slot)
        }
        for item in loose {
            guard let keep = target[item.maker + "|" + item.title] else { continue }
            rows[keep, default: []].append(item.row)
        }
    }

    // MARK: - Stacked alert

    /// Things with the same kind, label and amount, told once ("To BTG Internacional ×28").
    private struct Cluster {
        var items: [Item]
        let first: Int
        var count: Int { items.count }
        var time: Int { items.compactMap(\.time).max() ?? 0 }
        var kind: Kind { items[0].kind }
    }

    /// Newest first; the same time keeps run order.
    private static func clusters(_ items: [Item]) -> [Cluster] {
        var found: [Cluster] = []
        var index: [String: Int] = [:]
        for (position, item) in items.enumerated() {
            guard item.groupable else {
                found.append(Cluster(items: [item], first: position))
                continue
            }
            let key = "\(item.kind)|\(item.label)|\(item.amount ?? -1)|\(item.currency)"
            if let at = index[key] {
                found[at].items.append(item)
            } else {
                index[key] = found.count
                found.append(Cluster(items: [item], first: position))
            }
        }
        return found.sorted { $0.time != $1.time ? $0.time > $1.time : $0.first < $1.first }
    }

    /// "Netflix, R$ 28.90", "To BTG Internacional ×28" (an example), or with the total of the rows
    /// (`sum`, the in-app sublist): "To BTG Internacional ×28, R$ 2,802.93".
    private static func text(of cluster: Cluster, sum: Bool, words: Words) -> String {
        let first = cluster.items[0]
        let amount = first.amount.map { words.money($0 * (sum ? cluster.count : 1), first.currency) }
        if cluster.count > 1 {
            let label = "\(first.label) ×\(cluster.count)"
            return sum ? (amount.map { "\(label), \($0)" } ?? label) : label
        }
        return amount.map { "\(first.label), \($0)" } ?? first.label
    }

    /// The counts line and the sublist: deleted, edited, added. The approved design reads
    /// "30 deleted · 2 edited" (its rule text said added · edited · deleted; the worked example and
    /// the sublist put deleted first, so both follow that).
    private static let kindOrder: [Kind] = [.deleted, .edited, .added]

    private static func countKey(_ kind: Kind, one: Bool) -> String {
        let base: String
        switch kind {
        case .added: base = "groups.activity.count.added"
        case .edited: base = "groups.activity.count.edited"
        case .deleted: base = "groups.activity.count.deleted"
        }
        return one ? base + ".one" : base
    }

    private static func headerKey(_ kind: Kind) -> String {
        switch kind {
        case .added: return "groups.activity.header.added"
        case .edited: return "groups.activity.header.edited"
        case .deleted: return "groups.activity.header.deleted"
        }
    }

    /// Several things by one person: the summary (in-app line 1), the alert's three lines and the
    /// in-app sublist grouped by kind.
    private static func stacked(_ made: [Item], maker: String, run: GroupRunChanges, group: FamilyGroup,
                                words: Words) -> GroupActivityNotice {
        let who = name(maker, group)
        let total = made.count
        let counts = kindOrder.compactMap { kind -> String? in
            let n = made.filter { $0.kind == kind }.count
            return n == 0 ? nil : words(countKey(kind, one: n == 1), String(n))
        }.joined(separator: " · ")

        let all = clusters(made)
        let shown = all.prefix(3)
        var examples = shown.map { text(of: $0, sum: false, words: words) }
        let more = total - shown.reduce(0) { $0 + $1.count }
        if more > 0 { examples.append(words("groups.activity.more", String(more))) }

        // The sublist: deleted, edited, added; each kind with its count, at most 20 lines.
        var details: [GroupNoticeLine] = []
        for kind in kindOrder {
            let ofKind = all.filter { $0.kind == kind }
            guard !ofKind.isEmpty else { continue }
            let things = ofKind.reduce(0) { $0 + $1.count }
            details.append(GroupNoticeLine(k: "h", x: words(headerKey(kind), String(things))))
            for cluster in ofKind.prefix(maxLinesPerKind) {
                details.append(GroupNoticeLine(k: kind.code, x: text(of: cluster, sum: true, words: words),
                                               r: kind == .deleted ? nil : cluster.items[0].row))
            }
            let rest = ofKind.dropFirst(maxLinesPerKind).reduce(0) { $0 + $1.count }
            if rest > 0 { details.append(GroupNoticeLine(k: kind.code, x: words("groups.activity.more", String(rest)))) }
        }

        return GroupActivityNotice(
            groupId: run.groupId, memberUid: maker,
            body: words("groups.activity.summary", who, String(total), group.name),
            details: details, groupName: group.name,
            headline: words("groups.activity.stack.made", who, String(total)),
            stack: [counts, examples.joined(separator: " · ")],
            time: made.compactMap(\.time).max())
    }

    /// The example of one changed row: its name and amount.
    private static func example(table: String, row: SyncRowState, maker: String, sentence: String, kind: Kind,
                                group: FamilyGroup, lookup: RowLookup, words: Words) -> Item {
        func named(_ value: SyncValue?, fallback: String) -> String {
            text(value).flatMap { $0.isEmpty ? nil : $0 } ?? words(fallback)
        }
        func planCurrency(_ row: SyncRowState, _ group: FamilyGroup) -> String {
            Self.planCurrency(row, group, lookup: lookup)
        }
        switch table {
        case "transactions":
            return Item(maker: maker, sentence: sentence, kind: kind,
                        label: named(row.values["title"], fallback: "groups.activity.aTransaction"),
                        amount: abs(int(row.values["amount"]) ?? 0), currency: group.currency, groupable: true)
        case "wallet_entries":
            let wallet = lookup("Wallets", "uuid", text(row.values["wallet_uuid"]) ?? "")
            let fallback: String
            switch text(row.values["kind"]) {
            case "income": fallback = "groups.activity.anIncome"
            case "adjustment": fallback = "groups.activity.aCorrection"
            case "transfer_out": fallback = "groups.activity.aTransfer"
            default: fallback = "groups.activity.anExpense"
            }
            return Item(maker: maker, sentence: sentence, kind: kind, label: named(row.values["title"], fallback: fallback),
                        amount: abs(int(row.values["amount_minor"]) ?? 0),
                        currency: (wallet?["currency"] as? String) ?? group.currency, groupable: true)
        case "credit_cards":
            return Item(maker: maker, sentence: sentence, kind: kind, label: named(row.values["name"], fallback: "groups.activity.aCard"))
        case "wallets":
            return Item(maker: maker, sentence: sentence, kind: kind, label: named(row.values["name"], fallback: "groups.activity.aWallet"))
        case "credit_card_statements":
            let card = text(row.values["credit_card_uuid"]).flatMap { lookup("CreditCards", "uuid", $0)?["name"] as? String }
                .flatMap { $0.isEmpty ? nil : $0 } ?? words("groups.activity.aCard")
            return Item(maker: maker, sentence: sentence, kind: kind, label: words("groups.activity.example.statement", card))
        case "budgets", "currency_budgets":
            let currency = table == "budgets" ? group.currency : planCurrency(row, group)
            return Item(maker: maker, sentence: sentence, kind: kind,
                        label: words("groups.activity.example.budget", monthName(int(row.values["month_date"]))),
                        amount: kind == .deleted ? nil : (int(row.values["amount"]) ?? 0), currency: currency)
        case "budget_allocations", "currency_budget_allocations":
            let currency = table == "budget_allocations" ? group.currency : planCurrency(row, group)
            let key = text(row.values["category_key"])
            let custom = key.flatMap { lookup("Categories", "key", $0)?["name"] as? String }.flatMap { $0.isEmpty ? nil : $0 }
            let label = custom ?? key.flatMap { TransactionCategory(key: $0).builtIn?.localizedName }
                ?? words("groups.activity.aCategory")
            return Item(maker: maker, sentence: sentence, kind: kind, label: label,
                        amount: kind == .deleted ? nil : abs(int(row.values["allocated_amount"]) ?? 0), currency: currency)
        default:
            return Item(maker: maker, sentence: sentence, kind: kind, label: sentence)
        }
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
        // A final value typed by hand is an edit, also when it replaces an earlier typed one.
        if after.values["fx_is_received"] == .bool(true) { return false }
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

    /// Fields the app keeps by itself (`GroupRowHistory.bookkeepingFields`): links, slots, the
    /// statement a row sits on.
    static let bookkeepingFields: Set<String> = GroupRowHistory.bookkeepingFields

    /// Only bookkeeping fields changed: the app's own follow-up (a relink, a series repair, a
    /// statement move), never a person's edit (Arthur 2026-12-18: 12 "edited" months a minute after
    /// his edit).
    static func onlyBookkeeping(before: SyncRowState?, after: SyncRowState?) -> Bool {
        guard let before, let after else { return false }
        let fields = Set(before.values.keys).union(after.values.keys)
        let changed = fields.filter { before.values[$0] != after.values[$0] }
        return !changed.isEmpty && changed.isSubset(of: bookkeepingFields)
    }

    /// A main-ledger leg of a split part. The person sees and edits the income; its parts follow it.
    static func isSplitLeg(_ row: SyncRowState, lookup: RowLookup) -> Bool {
        guard let transfer = text(row.values["wallet_transfer_uuid"]),
              let entry = lookup("WalletEntries", "transfer_uuid", transfer) else { return false }
        return entry["split_of_tx_uuid"].flatMap { $0 as? String }.map { !$0.isEmpty } == true
            || entry["split_of_tx_id"].flatMap { $0 as? Int } != nil
    }

    /// An allocation's repeat. A row that left its repeat (it was deleted) had it before.
    private static func repeatRule(_ before: SyncRowState?, _ after: SyncRowState?) -> RepeatRule? {
        RepeatRule(text: text(after?.values["repeat_rule"]) ?? text(before?.values["repeat_rule"]))
    }

    /// Rows the app makes by itself from another row. Their maker did not do anything new.
    private static func isGenerated(table: String, id: String, row: SyncRowState, kind: Kind,
                                    changedIds: [String: Set<String>], lookup: RowLookup) -> Bool {
        // The total of a person's own view (`view:<uuid>`) says nothing to the others.
        if let plan = text(row.values["currency"]), BudgetKey.viewUuid(plan) != nil { return true }
        switch table {
        case "transactions":
            // Recurring months and installments hang off their series row.
            guard let parent = text(row.values["parent_transaction_uuid"]) else { return false }
            return kind == .added || changedIds["transactions"]?.contains(parent) == true
        case "budget_allocations", "currency_budget_allocations":
            // Later months of a repeat are added as they come near; a new repeat brings its first one.
            if kind == .added, let rule = repeatRule(nil, row) {
                guard let first = rule.occurrences(from: rule.from, through: rule.from + 40_000).first else { return false }
                let uuid = DeterministicIdentity.allocationRepeat(group: rule.group, month: first.day / 100)
                return changedIds[table]?.contains(uuid) != true
            }
            guard table == "budget_allocations", let parent = text(row.values["parent_allocation_uuid"]) else { return false }
            return kind == .added || changedIds["budget_allocations"]?.contains(parent) == true
        case "credit_card_statements":
            // Made and removed per month with the card; only a change to one (paid, dates) is news.
            return kind != .edited
        case "wallet_entries":
            // A transfer's main side is a transaction, already told. Repeats and installments hang off
            // their first entry.
            // Between two wallets there is no main side: the sender's entry tells it, once.
            if let transfer = text(row.values["transfer_uuid"]) {
                return text(row.values["kind"]) != WalletEntryKind.transferOut.rawValue
                    || lookup("Transactions", "wallet_transfer_uuid", transfer) != nil
            }
            guard let series = text(row.values["series_uuid"]), series != id else { return false }
            return kind == .added || changedIds["wallet_entries"]?.contains(series) == true
        default:
            return false
        }
    }

    /// The money a wallet budget is in: its key is a currency, one wallet, or every account.
    private static func planCurrency(_ row: SyncRowState, _ group: FamilyGroup, lookup: RowLookup) -> String {
        guard let key = text(row.values["currency"]), key != BudgetKey.total else { return group.currency }
        guard let wallet = BudgetKey.walletUuid(key) else { return key }
        return lookup("Wallets", "uuid", wallet)?["currency"] as? String ?? group.currency
    }

    private static func sentence(table: String, kind: Kind, row: SyncRowState, before: SyncRowState?,
                                 maker: String, group: FamilyGroup, lookup: RowLookup) -> String? {
        let who = name(maker, group)
        func named(_ table: String, _ uuid: SyncValue?, fallback: String) -> String {
            guard let uuid = text(uuid), let name = lookup(table, "uuid", uuid)?["name"] as? String,
                  !name.isEmpty else { return fallback.localized }
            return name
        }
        func planCurrency(_ row: SyncRowState, _ group: FamilyGroup) -> String {
            Self.planCurrency(row, group, lookup: lookup)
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
            let currency = table == "budget_allocations" ? group.currency : planCurrency(row, group)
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
            case "transfer_out": fallback = "groups.activity.aTransfer"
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
            let currency = planCurrency(row, group)
            let month = monthName(int(row.values["month_date"]))
            // Whose budget: a currency's, one wallet's, or the one for every account.
            let plan = text(row.values["currency"]) ?? currency
            let owner = plan == BudgetKey.total ? "budgetsTab.all".localized
                : BudgetKey.walletUuid(plan).map { named("Wallets", .text($0), fallback: "groups.activity.aWallet") } ?? currency
            if kind == .deleted { return "groups.activity.currencyBudget.deleted".localized(who, owner, month, group.name) }
            let amount = (int(row.values["amount"]) ?? 0).currencyString(in: currency)
            return "groups.activity.currencyBudget.set".localized(who, owner, month, amount, group.name)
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
