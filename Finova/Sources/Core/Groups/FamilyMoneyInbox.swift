//
//  FamilyMoneyInbox.swift
//  Finova
//
//  What waits for this login's answer: money the group sent, someone who asks for money, and the owner who
//  asks to see an adult's own money. The group's screen lists it, the dashboard opens it once, and
//  `FamilyMoneyAlerts` tells it once on this phone.
//

import Foundation

enum FamilyMoneyItem: Equatable {
    case incoming(FamilyMoneyService.Transfer)
    case asked(FamilyMoneyService.Asked)
    /// `time`: `FamilyAccess.askedToSee`.
    case askedToSee(groupId: String, time: Int)

    var id: String {
        switch self {
        case .incoming(let transfer): return transfer.link.id
        case .asked(let asked): return asked.request.id
        case .askedToSee(let groupId, let time): return "see:\(groupId):\(time)"
        }
    }

    var groupId: String {
        switch self {
        case .incoming(let transfer): return transfer.link.groupId
        case .asked(let asked): return asked.groupId
        case .askedToSee(let groupId, _): return groupId
        }
    }
}

extension FamilyMoneyService {
    func waiting(groupId: String) -> [FamilyMoneyItem] {
        var items = incoming(groupId: groupId).map(FamilyMoneyItem.incoming) + asked(groupId: groupId).map(FamilyMoneyItem.asked)
        if mayShare(groupId: groupId), let time = FamilyGroupStore.member(account, groupId: groupId, db: db)?.access?.askedToSee {
            let held = shared(groupId: groupId)
            if held.level == .nothing, held.answered != time { items.append(.askedToSee(groupId: groupId, time: time)) }
        }
        return items
    }

    /// In every group of this login.
    var allWaiting: [FamilyMoneyItem] {
        GroupSpaceStore.allGroups(db: db).filter { $0.activeMember(account) != nil }.flatMap { waiting(groupId: $0.id) }
    }

    /// The live transfers between the group and this person, newest first.
    func moved(with uid: String, groupId: String) -> [Transfer] {
        liveTransfers(groupId: groupId).filter { $0.link.person == uid }.sorted { $0.date > $1.date }
    }

    /// The next item the dashboard opens by itself: each one only once on this phone.
    func takeUnseen(defaults: UserDefaults = .standard) -> FamilyMoneyItem? {
        let key = "family_money_seen:\(account)"
        var seen = defaults.stringArray(forKey: key) ?? []
        guard let item = allWaiting.first(where: { !seen.contains($0.id) }) else { return nil }
        seen.append(item.id)
        defaults.set(Array(seen.suffix(200)), forKey: key)
        return item
    }
}

enum FamilyMoneyAlerts {
    private static let lock = NSLock()

    /// What is new since the last time. A question of this person's that got a no is news only when this
    /// phone already knew the group.
    static func notices(groupId: String, account: String, db: DBHelper) -> [GroupActivityNotice] {
        lock.lock()
        defer { lock.unlock() }
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db), group.activeMember(account) != nil else { return [] }
        let service = FamilyMoneyService(account: account, db: db)
        let waiting = service.waiting(groupId: groupId)
        let refused = service.requests(groupId: groupId).filter { $0.state == .refused }.map(\.request)
        let key = "family_money_alerts:\(groupId):\(account)"
        let held = db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String
        let old = FamilyText.read([String].self, held)
        let now = (waiting.map(\.id) + refused.map { "no:\($0.id)" }).sorted()
        guard now != old else { return [] }
        // Not remembered: not told, or it would be told again and again.
        guard let text = FamilyText.write(now),
              db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [key, text]) else { return [] }
        // The owner turned this person's alerts off. The app still shows what waits.
        if !group.isOwner(account), FamilyGroupStore.member(account, groupId: groupId, db: db)?.access?.getsAlerts == false { return [] }

        func name(_ uid: String) -> String { group.members.first { $0.uid == uid }.map(GroupText.displayName) ?? "" }
        func money(_ amount: Int) -> String { amount.currencyString(in: group.currency) }
        func notice(_ uid: String, _ text: String, rows: [String] = []) -> GroupActivityNotice {
            GroupActivityNotice(groupId: groupId, memberUid: uid, body: "\(group.name): \(text)", rows: rows,
                                groupName: group.name, headline: text)
        }
        let told = Set(old ?? [])
        var result = waiting.filter { !told.contains($0.id) }.map { item -> GroupActivityNotice in
            switch item {
            case .incoming(let transfer):
                return notice(transfer.maker, "family.money.alert.incoming".localized(name(transfer.maker), money(transfer.amount)),
                              rows: ["transactions|\(transfer.link.groupRow)"])
            case .asked(let asked):
                return notice(asked.uid, "family.money.alert.asked".localized(name(asked.uid), money(asked.request.amount)))
            case .askedToSee:
                return notice(group.ownerUid, "family.money.alert.see".localized(name(group.ownerUid)))
            }
        }
        if old != nil {
            result += refused.filter { !told.contains("no:\($0.id)") }.map {
                notice(group.ownerUid, "family.money.alert.refused".localized(money($0.amount)))
            }
        }
        return result
    }
}

// MARK: - A shared card

/// One person's purchases on a card of the group, month by month. Never the whole bill.
struct FamilyCardUse: Equatable {
    struct Purchase: Equatable {
        let id: Int
        let title: String
        let categoryKey: String
        let isIncome: Bool
        let amount: Int
        let date: Date
        /// Set on an installment.
        var number: Int?
        var of: Int?
    }

    struct Month: Equatable {
        let anchor: Int
        let purchases: [Purchase]
        /// A refund takes off.
        var total: Int { purchases.reduce(0) { $0 + ($1.isIncome ? -$1.amount : $1.amount) } }
    }

    let current: Month
    /// Only months with a purchase.
    let next: [Month]

    static func make(_ rows: [Transaction], cardId: Int, person: String, today: Date = Date()) -> FamilyCardUse {
        let mine = rows.filter { row in
            row.creditCardId == cardId && row.createdByUid == person && row.isCreditCardStatement != true
                // The first row of a series only says how it repeats.
                && !((row.isRecurring == true || row.hasInstallments == true) && row.parentTransactionId == nil && row.amount == 0)
        }
        func month(_ anchor: Int) -> Month {
            Month(anchor: anchor, purchases: mine.filter { $0.budgetMonthDate == anchor }.sorted { $0.dateTimestamp > $1.dateTimestamp }
                .compactMap { row in
                    row.id.map {
                        Purchase(id: $0, title: row.title, categoryKey: row.category.key, isIncome: row.type == .income, amount: row.amount,
                                 date: row.date, number: row.totalInstallments == nil ? nil : row.installmentNumber, of: row.totalInstallments)
                    }
                })
        }
        let now = today.monthAnchor
        return FamilyCardUse(current: month(now), next: Set(mine.map(\.budgetMonthDate)).filter { $0 > now }.sorted().prefix(12).map(month))
    }
}
