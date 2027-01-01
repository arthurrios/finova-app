//
//  FamilyAlerts.swift
//  Finova
//
//  Alerts for a limited person (Arthur, 2027-01-01): the owner picks them per person, and only the kinds
//  that fit what that person may see are offered. Their own phone makes them, from their own part, so an
//  alert can not say more than their screens do. Nothing is sent to their push address.
//

import Foundation

enum FamilyAlert: String, CaseIterable {
    /// Their own limit is nearly used, or used up.
    case limit
    /// The owner gave, changed or took a limit.
    case changes
    /// An allocation they see (whole, or its progress) is nearly used, or used up.
    case allocation
    /// Someone added, edited or deleted something they may see.
    case activity
    /// The balance they see goes below zero.
    case balance
}

extension FamilyAccess {
    /// The kinds that say something this person may see. Someone who sees everything has today's alerts.
    var availableAlerts: [FamilyAlert] {
        guard !seesEverything else { return [] }
        let hasLimit = totalLimit != nil
        let seesAllocation = preset == .partner || shares.values.contains { $0 == .progress || $0 == .full }
        return FamilyAlert.allCases.filter { alert in
            switch alert {
            case .limit, .changes: return hasLimit
            case .allocation: return seesAllocation
            case .activity: return seesIncome || seesOthersExpenses
            case .balance: return seesBalance
            }
        }
    }

    /// What is on before the owner touches it: everything about their own money. News about other people
    /// only for a Partner.
    private var defaultAlerts: [FamilyAlert] {
        preset == .partner ? FamilyAlert.allCases : [.limit, .changes, .allocation]
    }

    var getsAlerts: Bool { alertNames?.isEmpty != true }

    /// The owner turned this kind on, and it still fits what the person sees.
    func gets(_ alert: FamilyAlert) -> Bool { isChosen(alert) && availableAlerts.contains(alert) }

    private func isChosen(_ alert: FamilyAlert) -> Bool { alertNames?.contains(alert.rawValue) ?? defaultAlerts.contains(alert) }

    /// Off: none at all. On again: the usual ones.
    mutating func setAlerts(_ on: Bool) { alertNames = on ? nil : [] }

    mutating func setAlert(_ alert: FamilyAlert, _ on: Bool) {
        alertNames = FamilyAlert.allCases.filter { $0 == alert ? on : isChosen($0) }.map(\.rawValue)
    }
}

/// What the person was last told, so each thing is told once.
struct FamilyAlertState: Equatable, Codable {
    var month = ""
    /// 1: from 80% on. 2: used up, or below zero. Missing: fine.
    var levels: [String: Int] = [:]
    /// By category key; "" is the Child preset's single limit.
    var limits: [String: Int] = [:]
}

enum FamilyAlertNews: Equatable {
    /// `key` nil: the single limit. `left` below zero: over.
    case limit(key: String?, left: Int)
    case allocation(key: String, isFull: Bool)
    case balance
    /// `amount` nil: taken away.
    case changed(key: String?, amount: Int?)
}

enum FamilyAlertRules {
    private static func level(_ used: Int, of limit: Int) -> Int {
        guard used > 0 else { return 0 }
        guard limit > 0, used < limit else { return 2 }
        return Double(used) >= Double(limit) * 0.8 ? 1 : 0
    }

    private static func levels(_ view: FamilyMemberView) -> [String: Int] {
        var result: [String: Int] = [:]
        for limit in view.limits { result["limit:\(limit.key ?? "")"] = level(limit.used, of: limit.limit) }
        for whole in view.whole { result["allocation:\(whole.key ?? "")"] = level(whole.used, of: whole.limit) }
        for progress in view.progress { result["allocation:\(progress.key)"] = level(progress.percent, of: 100) }
        if let forecast = view.forecast, forecast < 0 { result["balance"] = 2 }
        return result.filter { $0.value > 0 }
    }

    private static func limits(_ access: FamilyAccess) -> [String: Int] {
        var result: [String: Int] = [:]
        for key in access.sharedKeys {
            if case .ownLimit(let amount) = access.share(key) { result[key] = amount }
        }
        if let simple = access.simpleLimit { result[""] = simple }
        return result
    }

    /// What is new since `old`, and what to remember. Nothing is news the first time (`old` nil): the
    /// person has just got their part. A kind that is off is remembered too, so turning it on later does
    /// not tell old things.
    static func check(_ access: FamilyAccess, view: FamilyMemberView, month: String,
                      old: FamilyAlertState?) -> (news: [FamilyAlertNews], state: FamilyAlertState) {
        let state = FamilyAlertState(month: month, levels: levels(view), limits: limits(access))
        guard let old else { return ([], state) }
        var news: [FamilyAlertNews] = []
        func key(_ text: String) -> String? { text.isEmpty ? nil : text }

        // The last limit taken away leaves no limit to offer the choice for: say it all the same.
        if access.gets(.changes) || (state.limits.isEmpty && access.getsAlerts) {
            for name in Set(old.limits.keys).union(state.limits.keys).sorted() where old.limits[name] != state.limits[name] {
                news.append(.changed(key: key(name), amount: state.limits[name]))
            }
        }
        let before = old.month == month ? old.levels : [:]
        for (name, level) in state.levels.sorted(by: { $0.key < $1.key }) where level > before[name] ?? 0 {
            let parts = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            switch parts[0] {
            case "limit" where access.gets(.limit):
                guard let limit = view.limits.first(where: { ($0.key ?? "") == parts[1] }) else { continue }
                news.append(.limit(key: limit.key, left: limit.left))
            case "allocation" where access.gets(.allocation):
                news.append(.allocation(key: parts[1], isFull: level == 2))
            case "balance" where access.gets(.balance):
                news.append(.balance)
            default: break
            }
        }
        return (news, state)
    }

    /// The rows of a sync run an activity alert may tell. Until their phone has moved to its part it still
    /// holds the whole group, so every row is judged here too. An old expense that was only shown to them
    /// now is not news.
    static func visible(_ run: GroupRunChanges, access: FamilyAccess, visibility: [String: [String: Bool]], now: Date) -> GroupRunChanges {
        let person = FamilyPerson(id: run.account, name: "", email: "", access: access)
        let keep = run.changed.filter { key in
            if key.table == GroupWire.membersTable { return true }
            guard key.table == "transactions" else { return false }
            let before = run.before[key] ?? nil
            guard let row = [run.after[key], before].compactMap({ $0 }).first(where: { !$0.isDeleted }),
                  let entry = FamilyParts.entry(key.id, row, visibility: visibility[key.id] ?? [:]),
                  FamilyMemberView.sees(entry, person: person, access: access) else { return false }
            guard before == nil, let time = GroupActivityNotifier.editTime(before: nil, after: run.after[key]) else { return true }
            return now.timeIntervalSince1970 - TimeInterval(time) < 2 * 24 * 3600
        }
        var trimmed = GroupRunChanges(groupId: run.groupId, account: run.account, changed: keep,
                                      makers: run.makers.filter { keep.contains($0.key) }, wasFirstPull: run.wasFirstPull)
        trimmed.before = run.before.filter { keep.contains($0.key) }
        trimmed.after = run.after.filter { keep.contains($0.key) }
        return trimmed
    }
}

/// Reads a limited person's part and tells what is new, on their own phone.
enum FamilyAlertCheck {
    private static let lock = NSLock()

    private static func key(_ groupId: String, _ uid: String) -> String { "family_alerts:\(groupId):\(uid)" }

    static func notices(groupId: String, account: String, db: DBHelper, now: Date = Date()) -> [GroupActivityNotice] {
        lock.lock()
        defer { lock.unlock() }
        let key = key(groupId, account)
        let held = db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String
        guard let space = FamilySpace.load(groupId: groupId, uid: account, db: db), let access = space.person.access else {
            // Sees everything again: a later limit starts afresh.
            if held != nil { db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key]) }
            return []
        }
        guard space.hasArrived, let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return [] }
        let old = held.flatMap { try? JSONDecoder().decode(FamilyAlertState.self, from: Data($0.utf8)) }
        let (news, state) = FamilyAlertRules.check(access, view: space.view(now), month: FamilyPartView.monthKey(now), old: old)
        if state != old, let data = try? JSONEncoder().encode(state) {
            // Not remembered: not told, or it would be told again and again.
            guard db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);",
                                  [key, String(decoding: data, as: UTF8.self)]) else { return [] }
        }
        return lines(news, group: group).map { text in
            GroupActivityNotice(groupId: groupId, memberUid: group.ownerUid, body: "\(group.name): \(text)",
                                groupName: group.name, headline: text)
        }
    }

    private static func lines(_ news: [FamilyAlertNews], group: FamilyGroup) -> [String] {
        func name(_ key: String) -> String { TransactionCategory(key: key).displayName }
        func money(_ amount: Int) -> String { amount.currencyString(in: group.currency) }
        let owner = group.members.first { group.isOwner($0.uid) }.map(GroupText.displayName) ?? ""
        let changes = news.filter { if case .changed = $0 { return true } else { return false } }
        var result: [String] = []
        if changes.count > 1 { result.append("family.alert.changed.many".localized(owner, "\(changes.count)")) }
        for item in news {
            switch item {
            case .changed(let key, let amount):
                guard changes.count == 1 else { continue }
                switch (key, amount) {
                case (let key?, let amount?): result.append("family.alert.changed".localized(owner, name(key), money(amount)))
                case (let key?, nil): result.append("family.alert.removed".localized(owner, name(key)))
                case (nil, let amount?): result.append("family.alert.changed.month".localized(owner, money(amount)))
                case (nil, nil): result.append("family.alert.removed.month".localized(owner))
                }
            case .limit(let key, let left):
                switch (key, left) {
                case (let key?, 1...): result.append("family.alert.left".localized(money(left), name(key)))
                case (let key?, 0): result.append("family.alert.used".localized(name(key)))
                case (let key?, _): result.append("family.alert.over".localized(money(-left), name(key)))
                case (nil, 1...): result.append("family.alert.left.month".localized(money(left)))
                case (nil, 0): result.append("family.alert.used.month".localized)
                case (nil, _): result.append("family.alert.over.month".localized(money(-left)))
                }
            case .allocation(let key, let isFull):
                result.append((isFull ? "family.alert.allocation.full" : "family.alert.allocation.near").localized(name(key)))
            case .balance: result.append("family.alert.balance".localized)
            }
        }
        return result
    }
}
