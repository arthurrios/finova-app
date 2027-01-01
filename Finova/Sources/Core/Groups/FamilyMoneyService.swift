//
//  FamilyMoneyService.swift
//  Finova
//
//  The database side of `FamilyMoney`: writes both rows of a transfer, asks for money and answers, keeps a
//  row in Personal in step with the group's row, and puts together what an adult shares with the owner.
//  Only local edits: the sync sends them. Posts nothing; the screens call `FamilyMoneyService.tellTheApp`.
//

import Foundation

struct FamilyMoneyService {
    enum Failure: Error, Equatable {
        case notAllowed, notFound, invalidAmount, writeFailed
        /// The group counts in another currency than this phone's Personal.
        case otherCurrency
    }

    enum Direction: Equatable {
        case personalToGroup
        /// To this login's own Personal, or to someone else's.
        case groupTo(String)
    }

    /// One transfer as its group row has it.
    struct Transfer: Equatable {
        let link: FamilyTransferLink
        let amount: Int
        let date: Date
        /// The login that made the group's row.
        let maker: String
    }

    /// A question from a member, for someone who may say yes.
    struct Asked: Equatable {
        let groupId: String
        let uid: String
        let request: FamilyRequest
    }

    enum RequestState: Equatable { case waiting, refused, sent }

    let account: String
    let db: DBHelper
    let space: ActiveSpace

    init(account: String, db: DBHelper = .shared, space: ActiveSpace = .shared) {
        self.account = account
        self.db = db
        self.space = space
    }

    static var current: FamilyMoneyService? { ActiveSpace.shared.currentAccount.map { FamilyMoneyService(account: $0) } }

    /// After a change the person made: every screen reads again, and the groups sync.
    static func tellTheApp() {
        TransactionRepository.invalidateCache()
        let post = {
            NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
            NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        SyncController.shared.requestSync(reason: "family money", delay: 0)
    }

    // MARK: - Who may

    /// The owner, or a Partner who sees everything: the only ones who take money out of the group.
    func mayTake(from groupId: String) -> Bool {
        Self.mayTake(account, from: groupId, db: db) && mayAdd(to: groupId)
    }

    private static func mayTake(_ uid: String, from groupId: String, db: DBHelper) -> Bool {
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db), let member = group.activeMember(uid) else { return false }
        if group.isOwner(uid) { return true }
        if let access = FamilyGroupStore.member(uid, groupId: groupId, db: db)?.access { return access.seesEverything }
        // No choice made yet: today's role.
        var permissions = member.permissions
        permissions.publishesPersonalLedger = GroupPermissions.fullAccess.publishesPersonalLedger
        return permissions == .fullAccess
    }

    func mayAdd(to groupId: String) -> Bool {
        space.isHydrated(groupId, account) && GroupWriteGate.decide(.create(.transactions), groupId: groupId, space: space).isAllowed
    }

    /// The groups this login can move money with, by name.
    var groups: [FamilyGroup] {
        GroupSpaceStore.allGroups(db: db).filter { $0.activeMember(account) != nil && mayAdd(to: $0.id) }
    }

    // MARK: - Moving money

    /// Writes the group's row and, when the money leaves or reaches this login's own Personal, that row too.
    /// Someone else's Personal waits for their yes.
    @discardableResult
    func move(_ direction: Direction, groupId: String, amount: Int, date: Date, note: String?,
              request: String? = nil) throws -> FamilyTransferLink {
        guard amount > 0 else { throw Failure.invalidAmount }
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db) else { throw Failure.notFound }
        guard mayAdd(to: groupId) else { throw Failure.notAllowed }
        var link = FamilyTransferLink(id: UUID().uuidString, groupId: groupId, note: Self.clean(note), request: request)
        switch direction {
        case .personalToGroup: link.from = account
        case .groupTo(let uid):
            guard mayTake(from: groupId), group.activeMember(uid) != nil else { throw Failure.notAllowed }
            link.to = uid
        }
        guard link.person != account || group.currency.uppercased() == AppConfig.currencyCode.uppercased() else { throw Failure.otherCurrency }
        try db.inTransaction {
            try insert(link, amount: amount, date: date, inGroup: true, group: group)
            if link.person == account { try insert(link, amount: amount, date: date, inGroup: false, group: group) }
        }
        return link
    }

    /// Money the group sent this login goes into Personal, or back.
    func answer(_ transfer: Transfer, add: Bool) throws {
        guard transfer.link.to == account, let group = GroupSpaceStore.load(groupId: transfer.link.groupId, db: db) else { throw Failure.notFound }
        guard !add || group.currency.uppercased() == AppConfig.currencyCode.uppercased() else { throw Failure.otherCurrency }
        try db.inTransaction {
            if add { try insert(transfer.link, amount: transfer.amount, date: transfer.date, inGroup: false, group: group) }
            try changeNotes(groupId: group.id) { $0.answers = ($0.answers ?? [:]).merging([transfer.link.id: add ? .added : .returned]) { $1 } }
        }
    }

    /// Changes a transfer on its group row; the row in this phone's Personal follows at once.
    func change(_ link: FamilyTransferLink, amount: Int, date: Date, note: String?) throws {
        guard amount > 0 else { throw Failure.invalidAmount }
        guard mayChange(link) else { throw Failure.notAllowed }
        var link = link
        link.note = Self.clean(note)
        try db.inTransaction {
            try update(link.groupRow, link: link, amount: amount, date: date)
            if isLive(link.personalRow) { try update(link.personalRow, link: link, amount: amount, date: date) }
        }
    }

    func mayChange(_ link: FamilyTransferLink) -> Bool {
        guard let row = row(link.groupRow), !row.isDeleted, row.group == link.groupId else { return false }
        return GroupWriteGate.decide(.edit(.transactions, createdBy: row.maker), groupId: link.groupId, space: space).isAllowed
    }

    private static func clean(_ note: String?) -> String? {
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return note.isEmpty ? nil : String(note.prefix(120))
    }

    // MARK: - Asking

    /// A limited person asks for money. The owner and the Partners see it.
    @discardableResult
    func ask(groupId: String, amount: Int, date: Date, note: String?) throws -> FamilyRequest {
        guard amount > 0 else { throw Failure.invalidAmount }
        let request = FamilyRequest(id: UUID().uuidString, amount: amount, date: Int(date.timeIntervalSince1970), note: Self.clean(note))
        let old = Date().addingTimeInterval(-60 * 24 * 3600).timeIntervalSince1970
        let states = Dictionary(requests(groupId: groupId).map { ($0.request.id, $0.state) }) { first, _ in first }
        try changeNotes(groupId: groupId) { notes in
            // Settled questions are kept two months, then go.
            notes.requests = (notes.requests ?? []).filter { states[$0.id] == .waiting || Double($0.date) > old } + [request]
        }
        return request
    }

    func cancel(_ request: FamilyRequest, groupId: String) throws {
        try changeNotes(groupId: groupId) { $0.requests?.removeAll { $0.id == request.id } }
    }

    /// This login's own questions, newest first.
    func requests(groupId: String) -> [(request: FamilyRequest, state: RequestState)] {
        let refused = refusedRequests(groupId: groupId).union(FamilyGroupStore.partView(groupId: groupId, db: db).refused ?? [])
        let sent = answeredRequests(groupId: groupId)
        return (notes(of: account, groupId: groupId).requests ?? []).sorted { $0.date > $1.date }.map {
            ($0, sent.contains($0.id) ? .sent : refused.contains($0.id) ? .refused : .waiting)
        }
    }

    /// What others ask, for someone who may say yes.
    func asked(groupId: String) -> [Asked] {
        guard Self.mayTake(account, from: groupId, db: db), let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return [] }
        let done = refusedRequests(groupId: groupId).union(answeredRequests(groupId: groupId))
        return group.activeMembers.filter { $0.uid != account }.flatMap { member in
            (notes(of: member.uid, groupId: groupId).requests ?? []).filter { !done.contains($0.id) }
                .map { Asked(groupId: groupId, uid: member.uid, request: $0) }
        }.sorted { $0.request.date < $1.request.date }
    }

    func approve(_ asked: Asked) throws {
        try move(.groupTo(asked.uid), groupId: asked.groupId, amount: asked.request.amount,
                 date: Date(timeIntervalSince1970: TimeInterval(asked.request.date)), note: asked.request.note, request: asked.request.id)
    }

    func refuse(_ asked: Asked) throws {
        guard mayTake(from: asked.groupId) else { throw Failure.notAllowed }
        try changeNotes(groupId: asked.groupId) { $0.refused = Array(Set($0.refused ?? []).union([asked.request.id])).sorted() }
    }

    /// Only a no from someone who may decide counts.
    private func refusedRequests(groupId: String) -> Set<String> {
        Self.refused(groupId: groupId, db: db)
    }

    static func refused(groupId: String, db: DBHelper) -> Set<String> {
        Set(FamilyGroupStore.members(groupId: groupId, db: db).filter { mayTake($0.uid, from: groupId, db: db) }
            .flatMap { FamilyGroupStore.notes(of: $0.uid, groupId: groupId, db: db).refused ?? [] })
    }

    /// Asked and sent, also when the money came back later: the question is not open again.
    private func answeredRequests(groupId: String) -> Set<String> {
        Set(links(groupId: groupId, live: false).compactMap(\.link.request))
    }

    // MARK: - What waits for this login

    /// Money the group sent this login, not in Personal yet and not sent back.
    func incoming(groupId: String) -> [Transfer] {
        let answers = notes(of: account, groupId: groupId).answers ?? [:]
        return links(groupId: groupId, live: true).filter { transfer in
            transfer.link.to == account && answers[transfer.link.id] == nil && row(transfer.link.personalRow) == nil
                // A limited person can not send money to themselves.
                && Self.mayTake(transfer.maker, from: groupId, db: db, trusting: transfer.maker != account)
        }
    }

    /// On a limited person's phone the sender may have left, or their settings are not in the part: the
    /// owner's phone already checked the row.
    private static func mayTake(_ uid: String, from groupId: String, db: DBHelper, trusting: Bool) -> Bool {
        trusting || mayTake(uid, from: groupId, db: db)
    }

    /// The other side of a transfer, by either of its rows.
    func link(ofTransaction id: Int) -> FamilyTransferLink? {
        let text = db.queryRows("SELECT family_transfer AS v FROM Transactions WHERE id = ?;", [id]).first?["v"] as? String
        return FamilyText.read(FamilyTransferLink.self, text)
    }

    /// Sent to someone who has not said yes or no.
    func isWaiting(_ link: FamilyTransferLink) -> Bool {
        guard let to = link.to, to != account || !isLive(link.personalRow) else { return false }
        return FamilyGroupStore.notes(of: to, groupId: link.groupId, db: db).answers?[link.id] == nil
            && row(link.groupRow).map { $0.maker != to } == true
    }

    // MARK: - Keeping both rows in step

    /// The rows to delete together with `ids`. Deleting money that came from the group gives it back, when
    /// this login may not delete the group's row. Throws before anything is written.
    func alsoDelete(_ ids: [Int]) throws -> [Int] {
        var more: [Int] = []
        for id in ids {
            guard let link = link(ofTransaction: id),
                  let uuid = db.queryRows("SELECT uuid FROM Transactions WHERE id = ?;", [id]).first?["uuid"] as? String else { continue }
            let other = uuid == link.groupRow ? link.personalRow : link.groupRow
            guard let partner = row(other), !partner.isDeleted else { continue }
            if partner.group == nil {
                more.append(partner.id)
            } else if GroupWriteGate.decideRow(.transactions, id: partner.id, delete: true, space: space).isAllowed {
                more.append(partner.id)
            } else if link.to == account {
                try changeNotes(groupId: link.groupId) { $0.answers = ($0.answers ?? [:]).merging([link.id: .returned]) { $1 } }
            } else {
                throw Failure.notAllowed
            }
        }
        return more.filter { !ids.contains($0) }
    }

    /// After a group run, on any phone. The row in this login's Personal follows the group's row, and money
    /// someone sent back leaves the group. Returns true when a row of the GROUP changed.
    /// A group row that is only missing (another place, a group that went away) changes nothing.
    func settle(groupId: String) -> Bool {
        var changed = false
        for transfer in links(groupId: groupId, live: true) where transfer.link.person == account {
            guard let mine = row(transfer.link.personalRow), !mine.isDeleted,
                  mine.amount != transfer.amount || mine.date != Int(transfer.date.timeIntervalSince1970) || mine.link != transfer.link else { continue }
            try? update(transfer.link.personalRow, link: transfer.link, amount: transfer.amount, date: transfer.date)
        }
        let gone = deletedLinks(groupId: groupId).filter { $0.person == account && isLive($0.personalRow) }
        delete(gone.map(\.personalRow))

        // Called only after the group's first full read, whatever space is on screen.
        if Self.mayTake(account, from: groupId, db: db), let group = GroupSpaceStore.load(groupId: groupId, db: db) {
            let returned = Set(FamilyGroupStore.members(groupId: groupId, db: db).flatMap { member in
                (FamilyGroupStore.notes(of: member.uid, groupId: groupId, db: db).answers ?? [:])
                    .filter { $0.value == .returned }.map { "\(member.uid)|\($0.key)" }
            })
            let rows = links(groupId: groupId, live: true).filter { transfer in
                transfer.link.to.map { returned.contains("\($0)|\(transfer.link.id)") } == true
                    && GroupRules.decide(.delete(.transactions, createdBy: transfer.maker), me: account, in: group, hydrated: true).isAllowed
            }
            delete(rows.map(\.link.groupRow))
            changed = !rows.isEmpty
        }
        return changed
    }

    private func delete(_ uuids: [String]) {
        guard !uuids.isEmpty else { return }
        DeleteAct.run(account: account, db: db) {
            for uuid in uuids {
                db.runStatement("UPDATE Transactions SET is_deleted = 1, updated_at = ? WHERE uuid = ? AND IFNULL(is_deleted, 0) = 0;",
                                [Int(Date().timeIntervalSince1970), uuid])
            }
        }
        TransactionRepository.invalidateCache()
    }

    // MARK: - Rows

    private struct Row {
        let id: Int
        let group: String?
        let maker: String?
        let amount: Int
        let date: Int
        let isDeleted: Bool
        let link: FamilyTransferLink?
    }

    private func row(_ uuid: String) -> Row? {
        db.queryRows("""
            SELECT id, shared_group_id, created_by_uid, amount, date, is_deleted, family_transfer FROM Transactions WHERE uuid = ?;
            """, [uuid]).first.flatMap { row in
            (row["id"] as? Int).map {
                Row(id: $0, group: row["shared_group_id"] as? String, maker: row["created_by_uid"] as? String,
                    amount: row["amount"] as? Int ?? 0, date: row["date"] as? Int ?? 0, isDeleted: (row["is_deleted"] as? Int ?? 0) != 0,
                    link: FamilyText.read(FamilyTransferLink.self, row["family_transfer"] as? String))
            }
        }
    }

    private func isLive(_ uuid: String) -> Bool { row(uuid)?.isDeleted == false }

    /// The group rows that are one side of a transfer. A row whose link does not name it is ignored.
    private func links(groupId: String, live: Bool) -> [Transfer] {
        db.queryRows("""
            SELECT uuid, amount, date, created_by_uid, family_transfer FROM Transactions
             WHERE shared_group_id = ? AND family_transfer IS NOT NULL \(live ? "AND IFNULL(is_deleted, 0) = 0" : "") ORDER BY date, uuid;
            """, [groupId]).compactMap { row in
            guard let link = FamilyText.read(FamilyTransferLink.self, row["family_transfer"] as? String), link.groupId == groupId,
                  link.groupRow == row["uuid"] as? String, let amount = row["amount"] as? Int, let date = row["date"] as? Int else { return nil }
            return Transfer(link: link, amount: amount, date: Date(timeIntervalSince1970: TimeInterval(date)), maker: row["created_by_uid"] as? String ?? "")
        }
    }

    func liveTransfers(groupId: String) -> [Transfer] { links(groupId: groupId, live: true) }

    /// The transfer as it is now. From Personal when the group's row is not on this phone.
    func transfer(_ link: FamilyTransferLink) -> Transfer? {
        [link.groupRow, link.personalRow].lazy.compactMap { self.row($0) }.first { !$0.isDeleted }.map {
            Transfer(link: $0.link ?? link, amount: $0.amount, date: Date(timeIntervalSince1970: TimeInterval($0.date)), maker: $0.maker ?? "")
        }
    }

    private func deletedLinks(groupId: String) -> [FamilyTransferLink] {
        db.queryRows("""
            SELECT uuid, family_transfer FROM Transactions WHERE shared_group_id = ? AND family_transfer IS NOT NULL AND is_deleted = 1;
            """, [groupId]).compactMap { row in
            FamilyText.read(FamilyTransferLink.self, row["family_transfer"] as? String).flatMap { $0.groupRow == row["uuid"] as? String ? $0 : nil }
        }
    }

    private func insert(_ link: FamilyTransferLink, amount: Int, date: Date, inGroup: Bool, group: FamilyGroup) throws {
        let uuid = inGroup ? link.groupRow : link.personalRow
        guard row(uuid) == nil else { return }  // another phone of this login did it
        // In the group the money comes from, or goes to, a person. In Personal, the group.
        let other = inGroup ? link.person.flatMap { uid in group.members.first { $0.uid == uid } }.map(GroupText.displayName) ?? "" : group.name
        let isIncome = (link.to != nil) != inGroup
        let seconds = Int(date.timeIntervalSince1970), now = Int(Date().timeIntervalSince1970)
        guard let text = FamilyText.write(link), db.runStatement("""
            INSERT INTO Transactions (uuid, title, category, type, amount, date, budget_month_date, user_id, created_by_uid,
                                      shared_group_id, ck_modified_at, updated_at, business_day_rule, unadjusted_date, series_period,
                                      family_transfer)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, [uuid, (isIncome ? "family.transfer.fromTitle" : "family.transfer.toTitle").localized(other),
                  TransactionCategory.transfer.key, isIncome ? "income" : "expense", amount, seconds, date.monthAnchor, account, account,
                  inGroup ? group.id : nil, now, now, BusinessDayRule.exact.rawValue, seconds, date.monthAnchor, text])
        else { throw Failure.writeFailed }
    }

    private func update(_ uuid: String, link: FamilyTransferLink, amount: Int, date: Date) throws {
        let seconds = Int(date.timeIntervalSince1970)
        guard let text = FamilyText.write(link), db.runStatement("""
            UPDATE Transactions SET amount = ?, date = ?, budget_month_date = ?, unadjusted_date = ?, series_period = ?, family_transfer = ?,
                   updated_at = ? WHERE uuid = ?;
            """, [amount, seconds, date.monthAnchor, seconds, date.monthAnchor, text, Int(Date().timeIntervalSince1970), uuid])
        else { throw Failure.writeFailed }
        TransactionRepository.invalidateCache()
    }

    // MARK: - Notes

    private func notes(of uid: String, groupId: String) -> FamilyNotes { FamilyGroupStore.notes(of: uid, groupId: groupId, db: db) }

    private func changeNotes(groupId: String, _ change: (inout FamilyNotes) -> Void) throws {
        var notes = notes(of: account, groupId: groupId)
        change(&notes)
        guard FamilyGroupStore.setNotes(notes, uid: account, groupId: groupId, db: db) else { throw Failure.writeFailed }
    }

    // MARK: - What an adult shares

    /// The person's own choice, as their phone has it.
    func shared(groupId: String) -> FamilyShared {
        FamilyText.read(FamilyShared.self, FamilyGroupStore.text(GroupWire.share, uid: account, groupId: groupId, db: db)) ?? FamilyShared()
    }

    /// Only from inside this person's own part, where nobody but the owner reads it.
    func mayShare(groupId: String) -> Bool {
        guard FamilyGroupStore.member(account, groupId: groupId, db: db)?.access?.preset == .independent,
              let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else { return false }
        return zone.isPart
    }

    func share(_ level: FamilyShared.Level, groupId: String) throws {
        guard mayShare(groupId: groupId) || level == .nothing else { throw Failure.notAllowed }
        let asked = FamilyGroupStore.member(account, groupId: groupId, db: db)?.access?.askedToSee
        guard write(FamilyShared(level: level, answered: asked), groupId: groupId) else { throw Failure.writeFailed }
    }

    /// Brings what the person shares up to date. Called before each of their group runs.
    func refreshShared(groupId: String, today: Date = Date()) {
        let held = shared(groupId: groupId)
        guard held.level != .nothing else { return }
        // No longer in their own part, or no longer an Independent: nothing of theirs may travel.
        guard mayShare(groupId: groupId) else { return _ = write(FamilyShared(answered: held.answered), groupId: groupId) }
        _ = write(FamilyShared(level: held.level, answered: held.answered), groupId: groupId, today: today)
    }

    private func write(_ shared: FamilyShared, groupId: String, today: Date = Date()) -> Bool {
        var shared = shared
        if shared.level != .nothing {
            shared.currency = AppConfig.currencyCode
            shared.months = FamilyLedgerReader.personal(account: account, withEntries: shared.level == .everything, db: db, today: today)
        }
        guard let text = FamilyText.write(shared) else { return false }
        return FamilyGroupStore.setText(GroupWire.share, text, uid: account, groupId: groupId, db: db)
    }

    /// On the owner's phone: who shares what, read from their parts. Nothing of it is in the group's rows.
    func sharedWithMe(groupId: String) -> [(person: GroupMember, shared: FamilyShared)] {
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db), group.isOwner(account) else { return [] }
        return FamilyGroupStore.members(groupId: groupId, db: db).compactMap { member in
            guard !member.isRemoved, member.access?.preset == .independent, let person = group.activeMember(member.uid) else { return nil }
            let row = FamilyPartMirror.load(zone: FamilyParts.zoneName(groupId: groupId, uid: member.uid), db: db)[
                SyncRowKey(table: GroupWire.membersTable, id: GroupWire.memberRowUuid(groupId: groupId, uid: member.uid))]
            guard let shared = FamilyText.read(FamilyShared.self, FamilyParts.text(row?.values[GroupWire.share])), shared.level != .nothing else { return nil }
            return (person, shared)
        }
    }

    /// The owner asks to see an adult's own money. They may say no, and only the first look is a question.
    func askToSee(_ uid: String, groupId: String) throws {
        guard GroupSpaceStore.load(groupId: groupId, db: db)?.isOwner(account) == true,
              var access = FamilyGroupStore.member(uid, groupId: groupId, db: db)?.access, access.preset == .independent else { throw Failure.notAllowed }
        access.askedToSee = Int(Date().timeIntervalSince1970)
        guard FamilyGroupStore.save(access, uid: uid, groupId: groupId, db: db) else { throw Failure.writeFailed }
    }
}
