//
//  FamilyPartService.swift
//  Finova
//
//  Private family sharing in iCloud (rules: `FamilyParts`). `GroupSyncController` calls it inside a
//  group's run, so nothing here runs at the same time as another group run.
//
//  The owner's phone, for each limited person:
//  1. `collect`: takes the person's own changes from their part into the group, judged like any
//     member's change.
//  2. `fill`: makes the part (zone, share, only this person), and sends what changed in it.
//  3. Once it holds everything, says so on the person's member row (`FamilyPlace`).
//  4. Once the person's phone took the part, takes them out of the group's own share.
//  A person who sees everything again goes back the same way. Their part stays a day more, so each of
//  their phones finds the way back, and is then deleted.
//
//  The person's phone (`movePlace`): takes the share the owner's phone wrote down, checks that it holds
//  the group, drops its whole copy of the group and reads the part from the start. So nothing that is
//  not in the part stays in Nituva on that phone.
//

import CloudKit
import Foundation

/// The cloud side of `collect`: notes what the part holds, and lets only the person's own changes by.
final class FamilyPartInbox: SyncCloud {
    private let inner: SyncCloud
    private let zone: String
    private let memberRowId: String
    private let access: FamilyAccess?
    private let store: SyncLocalStore
    private let db: DBHelper
    /// Google Drive: the owner's file says what the part holds, so only the person's own row is noted
    /// (what they share, `FamilyMoneyService.sharedWithMe`).
    private let notesOnlyMember: Bool

    init(inner: SyncCloud, zone: String, memberRowId: String, access: FamilyAccess?, store: SyncLocalStore, db: DBHelper,
         notesOnlyMember: Bool = false) {
        self.inner = inner
        self.zone = zone
        self.memberRowId = memberRowId
        self.access = access
        self.store = store
        self.db = db
        self.notesOnlyMember = notesOnlyMember
    }

    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws {}  // `fill` sends

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let page = try inner.pull(after: token, limit: limit)
        // Before the pull position is saved: an app that stops here reads the same page again.
        let noted = notesOnlyMember ? page.changes.filter { $0.table == GroupWire.membersTable && $0.id == memberRowId } : page.changes
        try FamilyPartMirror.note(noted, removed: page.removed, zone: zone, db: db)
        let mine = page.changes.compactMap { change in
            FamilyParts.inbound(change, memberRowId: memberRowId,
                                local: store.row(SyncRowKey(table: change.table, id: change.id)), access: access)
        }
        return SyncPullPage(changes: mine, nextToken: page.nextToken, hasMore: page.hasMore)
    }
}

/// Rows this phone already has in hand, merged like a download.
private final class FixedPage: SyncCloud {
    private let page: SyncPullPage
    init(_ page: SyncPullPage) { self.page = page }
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws {}
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { page }
}

final class FamilyPartService {
    private let db: DBHelper
    private let backend: GroupCloudBackend
    private let cloud: (GroupZoneTarget) -> GroupZoneCloud
    private let cloudIdentity: () -> String?
    private let backup: (String) -> Bool
    /// The group's months as the owner sees them (`FamilyLedgerReader`), by month (`FamilyPartView.monthKey`).
    private let ledgers: (_ groupId: String, _ account: String, _ withBalance: Bool) -> [String: FamilyLedger]
    private static let batch = 100
    /// How long a part stays after the person got the whole group back. Deleted at once, it took the group
    /// off a phone that had not read where to go (Arthur, 2027-01-01). Tests shorten it.
    static var partStays: TimeInterval = 24 * 3600
    /// Rows sent to a part, and how many there are (the full sync screen after Save).
    var onSend: ((_ sent: Int, _ total: Int) -> Void)?

    init(db: DBHelper, backend: GroupCloudBackend, cloud: @escaping (GroupZoneTarget) -> GroupZoneCloud,
         cloudIdentity: @escaping () -> String?, backup: @escaping (String) -> Bool,
         ledgers: @escaping (String, String, Bool) -> [String: FamilyLedger]) {
        self.db = db
        self.backend = backend
        self.cloud = cloud
        self.cloudIdentity = cloudIdentity
        self.backup = backup
        self.ledgers = ledgers
    }

    private func part(_ groupId: String, _ uid: String) -> GroupZoneTarget {
        .part(groupId: groupId, zoneName: FamilyParts.zoneName(groupId: groupId, uid: uid))
    }

    /// The person's part exists: the owner's phone once pointed their phone at it.
    private func usesPart(_ member: FamilyGroupStore.Member, _ groupId: String) -> Bool {
        member.place?.zone == FamilyParts.zoneName(groupId: groupId, uid: member.uid)
    }

    private func store(_ target: GroupZoneTarget, account: String) -> DatabaseSyncStore {
        GroupSpaceStore.syncStore(db: db, account: account, groupId: target.groupId, variant: target.storeVariant,
                                  // Reading a new part for the first time changes nothing here: no backup for it.
                                  backup: { [backup] in $0 == "pre-first-sync" || backup($0) })
    }

    // MARK: - The owner's phone: what people changed

    /// Every part's changes, into the group on this phone. The group's run then sends them on.
    func collect(groupId: String, account: String) -> [GroupRunChanges] {
        FamilyGroupStore.members(groupId: groupId, db: db)
            .filter { $0.uid != account && !$0.isOnDrive && !$0.isRemoved && ($0.isLimited || usesPart($0, groupId)) }
            .compactMap { member in
                do { return try collect(member, groupId: groupId, account: account) } catch {
                    logWarning("[Family] \(groupId.prefix(8)) part of \(member.uid.prefix(6)) not read: \(error)")
                    return nil
                }
            }
    }

    private func collect(_ member: FamilyGroupStore.Member, groupId: String, account: String) throws -> GroupRunChanges? {
        let target = part(groupId, member.uid)
        guard usesPart(member, groupId) else { return nil }  // not made yet
        let store = store(target, account: account)
        let zone = cloud(target)
        zone.beginRun()
        let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
        if let local = store.currentLocalClock() { clock.observe(local) }
        let inbox = FamilyPartInbox(inner: zone, zone: target.zoneID.zoneName,
                                    memberRowId: GroupWire.memberRowUuid(groupId: groupId, uid: member.uid), access: member.access, store: store, db: db)
        let guarded = GroupGuardedCloud(inner: inbox, groupId: groupId, me: account, myCloudId: cloudIdentity(),
                                        zoneOwnerCloudId: target.cloudOwner, store: store, clock: clock,
                                        loadGroup: { [db] in GroupSpaceStore.load(groupId: groupId, db: db) })
        var options = SyncRunOptions()
        options.pullOnly = true
        var report = try SyncSession(store: store, cloud: guarded, clock: clock).run(options)
        if zone.zoneWasDeleted {
            zone.clearFlags()
            FamilyPartMirror.forget(zone: target.zoneID.zoneName, db: db)
            return nil
        }
        if guarded.needsRepull {
            // A phone of the person became known in this pull: judge its changes again.
            db.runStatement("DELETE FROM SyncState WHERE key = ?;", [Self.tokenKey(target, account: account)])
            report.changed.formUnion(try SyncSession(store: store, cloud: guarded, clock: clock).run(options).changed)
        }
        for (key, fields) in guarded.restores { GroupLocalStore.restamp(key, fields: fields, clock: clock, db: db) }
        // The owner vouches for the person's phones, so everyone else's phones know who wrote their rows.
        for key in guarded.endorsements { GroupLocalStore.restamp(key, fields: [GroupWire.deviceIds], clock: clock, db: db) }
        guard !report.changed.isEmpty else { return nil }
        var changes = GroupRunChanges(groupId: groupId, account: account, changed: report.changed,
                                      makers: guarded.makers.filter { report.changed.contains($0.key) }, wasFirstPull: false)
        changes.before = guarded.before.filter { report.changed.contains($0.key) }
        for key in report.changed { changes.after[key] = store.row(key) }
        return changes
    }

    static func tokenKey(_ target: GroupZoneTarget, account: String) -> String {
        "sync_pull_token@\(target.place.rawValue)\(target.storeVariant)\(SyncSpace.group(target.groupId).stateSuffix):\(account)"
    }

    // MARK: - The owner's phone: what people get

    /// Brings every part up to date. True when the group's own rows changed and must be sent.
    /// `hasNews`: this run brought or sent something. Without news a part is only looked at once a day
    /// (the balance of the day), or while a person's phone is still moving.
    func fill(_ main: GroupZoneTarget, account: String, hasNews: Bool, today: Date = Date()) -> Bool {
        let groupId = main.groupId
        let day = String(Int(Calendar.current.startOfDay(for: today).timeIntervalSince1970))
        // People who came in through Google Drive have their part there (`FamilyDriveParts`).
        let members = FamilyGroupStore.members(groupId: groupId, db: db).filter { $0.uid != account && !$0.isOnDrive }
        guard members.contains(where: { $0.isLimited || $0.place != nil }) else { return false }
        guard hasNews || FamilyGroupStore.filledDay(groupId: groupId, db: db) != day else { return false }
        FamilyGroupStore.setFilledDay(nil, groupId: groupId, db: db)
        var changed = false, isDone = true
        var shared: (rows: [SyncRowKey: SyncRowState], ledgers: [String: FamilyLedger])?
        let withBalance = members.contains { $0.isLimited && $0.access?.seesBalance == true }
        for member in members {
            do {
                if member.isRemoved {
                    guard member.place != nil else { continue }
                    try deletePart(member, groupId: groupId, account: account)
                    FamilyGroupStore.clearPlace(uid: member.uid, groupId: groupId, db: db)
                    changed = true
                } else if member.isLimited {
                    let data = shared ?? (store(main, account: account).allRows(), ledgers(groupId, account, withBalance))
                    shared = data
                    changed = try fill(member, main: main, rows: data.rows, ledgers: data.ledgers, account: account) || changed
                } else if usesPart(member, groupId) || member.place != nil && FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db) {
                    changed = try bringBack(member, main: main, account: account, today: today) || changed
                }
            } catch {
                isDone = false
                logWarning("[Family] \(groupId.prefix(8)) part of \(member.uid.prefix(6)) waits: \(error)")
            }
        }
        // A phone that did not take its new place yet: look again in the next run.
        let waits = FamilyGroupStore.members(groupId: groupId, db: db).contains { member in
            guard member.uid != account, !member.isOnDrive, !member.isRemoved, member.cloudId != nil else { return false }
            return member.isLimited != FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db)
        }
        if isDone, !waits { FamilyGroupStore.setFilledDay(day, groupId: groupId, db: db) }
        return changed
    }

    private func person(_ member: FamilyGroupStore.Member) -> FamilyPerson {
        FamilyPerson(id: member.uid, name: "", email: "", hasJoined: true, access: member.access)
    }

    private func fill(_ member: FamilyGroupStore.Member, main: GroupZoneTarget, rows: [SyncRowKey: SyncRowState],
                      ledgers: [String: FamilyLedger], account: String) throws -> Bool {
        let groupId = main.groupId, target = part(groupId, member.uid), zoneName = target.zoneID.zoneName
        // Their iCloud identity, from when they joined. Without it nobody can be let in.
        guard let cloudId = member.cloudId else { return false }
        let isNew = !usesPart(member, groupId)
        // Another of the owner's phones made this part: read it once before writing to it.
        guard isNew || store(target, account: account).firstPullDone else { return false }
        var changed = FamilyGroupStore.clearAddresses(uid: member.uid, groupId: groupId, db: db)
        var url: URL?
        if isNew {
            try backend.createZone(target.zoneID)
            url = try backend.groupShareURL(zoneID: target.zoneID, title: GroupSpaceStore.load(groupId: groupId, db: db)?.name ?? "")
        }
        var amounts = FamilyPartView.make(for: person(member), ledgers: ledgers)
        let asked = Set((FamilyGroupStore.notes(of: member.uid, groupId: groupId, db: db).requests ?? []).map(\.id))
        let refused = asked.intersection(FamilyMoneyService.refused(groupId: groupId, db: db))
        if !refused.isEmpty { amounts.refused = refused.sorted() }
        let view = amounts.text
        try send(member, target: target, rows: rows, view: view, account: account)
        if isNew, let url {
            // Only now: the part is whole when their phone looks at it.
            try backend.addShareParticipant(userRecordName: cloudId, readOnly: false, zoneID: target.zoneID)
            if FamilyGroupStore.setPlace(FamilyPlace(zone: zoneName, url: url.absoluteString), uid: member.uid, groupId: groupId, db: db) {
                changed = true
                FamilyGroupStore.setBack(nil, uid: member.uid, groupId: groupId, db: db)
                if FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db) {
                    if try backend.hasAccepted(userRecordName: cloudId, zoneID: main.zoneID) {
                        // Their phone may be back in the group already: it moves again before the group closes.
                        FamilyGroupStore.setClosed(false, uid: member.uid, groupId: groupId, db: db)
                    } else {
                        // Limited again before they were back in the group: the open invite to it goes.
                        try backend.removeShareParticipant(userRecordName: cloudId, zoneID: main.zoneID)
                    }
                }
                try sendOwnRow(member.uid, target: target, account: account)
            }
        } else if !FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db),
                  try backend.hasAccepted(userRecordName: cloudId, zoneID: target.zoneID) {
            try backend.removeShareParticipant(userRecordName: cloudId, zoneID: main.zoneID)
            FamilyGroupStore.setClosed(true, uid: member.uid, groupId: groupId, db: db)
            // Their copy of the notice key stops working too.
            GroupNoticeData.rotateIfMemberLeft(groupId: groupId, db: db)
            logInfo("[Family] \(groupId.prefix(8)) \(member.uid.prefix(6)) now has only their part")
            changed = true
        }
        return changed
    }

    private func send(_ member: FamilyGroupStore.Member, target: GroupZoneTarget, rows: [SyncRowKey: SyncRowState],
                      view: String, account: String) throws {
        let zoneName = target.zoneID.zoneName
        let store = store(target, account: account)
        let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
        if let local = store.currentLocalClock() { clock.observe(local) }
        let mirror = FamilyPartMirror.load(zone: zoneName, db: db)
        for state in mirror.values { for held in state.clocks.values { clock.observe(held) } }
        let wanted = FamilyParts.project(rows, for: person(member),
                                         visibility: FamilyGroupStore.visibility(groupId: target.groupId, db: db), view: view,
                                         mirror: mirror, newClock: clock.next)
        let changes = FamilyParts.changes(from: mirror, to: wanted) { rows[$0] != nil || store.row($0) != nil }
        try apply(changes, target: target)
    }

    /// The person's own member row alone: where their phone must go.
    private func sendOwnRow(_ uid: String, target: GroupZoneTarget, account: String) throws {
        let key = SyncRowKey(table: GroupWire.membersTable, id: GroupWire.memberRowUuid(groupId: target.groupId, uid: uid))
        guard let row = store(target, account: account).row(key),
              let member = FamilyGroupStore.member(uid, groupId: target.groupId, db: db) else { return }
        let mirror = FamilyPartMirror.load(zone: target.zoneID.zoneName, db: db)
        let wanted = FamilyParts.project([key: row], for: person(member), visibility: [:], view: "", mirror: mirror) {
            HybridLogicalClock(millis: 0, counter: 0, device: "")  // no group row here, so never used
        }
        try apply(FamilyParts.Changes(send: FamilyParts.changes(from: mirror, to: wanted, knows: { _ in false }).send), target: target)
    }

    private func apply(_ changes: FamilyParts.Changes, target: GroupZoneTarget) throws {
        guard !changes.isEmpty else { return }
        let zone = cloud(target), zoneName = target.zoneID.zoneName
        // Hidden rows leave first: a stop half way must not keep them there.
        for start in stride(from: 0, to: changes.remove.count, by: Self.batch) {
            let keys = Array(changes.remove[start..<min(start + Self.batch, changes.remove.count)])
            try zone.removeRows(keys)
            try FamilyPartMirror.note([], removed: keys, zone: zoneName, db: db)
        }
        for start in stride(from: 0, to: changes.send.count, by: Self.batch) {
            let rows = Array(changes.send[start..<min(start + Self.batch, changes.send.count)])
            try zone.push(rows, from: db.syncDeviceId)
            try FamilyPartMirror.note(rows, removed: [], zone: zoneName, db: db)
            onSend?(start + rows.count, changes.send.count)
        }
        logInfo("[Family] \(target.groupId.prefix(8)) part: sent \(changes.send.count), took out \(changes.remove.count)")
    }

    /// The person sees everything again: back into the group's share, then their part goes.
    private func bringBack(_ member: FamilyGroupStore.Member, main: GroupZoneTarget, account: String, today: Date) throws -> Bool {
        guard let cloudId = member.cloudId else { return false }
        let groupId = main.groupId
        if usesPart(member, groupId) {
            let readOnly = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(member.uid).map(GroupCloudKitService.isViewOnly) ?? true
            let url = try backend.groupShareURL(zoneID: main.zoneID, title: "")
            try backend.addShareParticipant(userRecordName: cloudId, readOnly: readOnly, zoneID: main.zoneID)
            let changed = FamilyGroupStore.setPlace(FamilyPlace(zone: main.zoneID.zoneName, url: url.absoluteString),
                                                    uid: member.uid, groupId: groupId, db: db)
            try sendOwnRow(member.uid, target: part(groupId, member.uid), account: account)
            if !FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db),
               try !backend.hasAccepted(userRecordName: cloudId, zoneID: part(groupId, member.uid).zoneID) {
                // No phone of theirs ever took the part: they never left the group.
                try deletePart(member, groupId: groupId, account: account)
            } else {
                // A phone of theirs may be in the part: it stays until they had time to come back.
                FamilyGroupStore.setClosed(true, uid: member.uid, groupId: groupId, db: db)
                FamilyGroupStore.setBack(today, uid: member.uid, groupId: groupId, db: db)
            }
            return changed
        }
        // Their last changes in the part, before it goes.
        let accepted = try backend.hasAccepted(userRecordName: cloudId, zoneID: main.zoneID)
        let more = try collectLeftover(member, groupId: groupId, account: account) != nil
        // No date: an older build gave the group back.
        guard let back = FamilyGroupStore.back(uid: member.uid, groupId: groupId, db: db) else {
            FamilyGroupStore.setBack(today, uid: member.uid, groupId: groupId, db: db)
            return more
        }
        if accepted, today.timeIntervalSince(back) >= Self.partStays { try deletePart(member, groupId: groupId, account: account) }
        return more
    }

    private func collectLeftover(_ member: FamilyGroupStore.Member, groupId: String, account: String) throws -> GroupRunChanges? {
        let asBefore = FamilyGroupStore.Member(
            uid: member.uid, cloudId: member.cloudId, access: member.access,
            place: FamilyPlace(zone: FamilyParts.zoneName(groupId: groupId, uid: member.uid), url: ""), isRemoved: false)
        return try collect(asBefore, groupId: groupId, account: account)
    }

    private func deletePart(_ member: FamilyGroupStore.Member, groupId: String, account: String) throws {
        let target = part(groupId, member.uid)
        try backend.deleteZone(target.zoneID)
        FamilyPartMirror.forget(zone: target.zoneID.zoneName, db: db)
        FamilyGroupStore.setClosed(false, uid: member.uid, groupId: groupId, db: db)
        FamilyGroupStore.setBack(nil, uid: member.uid, groupId: groupId, db: db)
        Self.forgetReading(target, account: account, db: db)
        logInfo("[Family] \(groupId.prefix(8)) part of \(member.uid.prefix(6)) deleted")
    }

    /// This phone never read the part: its marks go.
    static func forgetReading(_ target: GroupZoneTarget, account: String, db: DBHelper) {
        let suffix = "\(target.place.rawValue)\(target.storeVariant)\(SyncSpace.group(target.groupId).stateSuffix):\(account)"
        for name in ["pull_token", "first_pull_done"] { db.runStatement("DELETE FROM SyncState WHERE key = ?;", ["sync_\(name)@\(suffix)"]) }
        db.runStatement("DELETE FROM SyncSent WHERE place = ?;",
                        [SyncSpace.group(target.groupId).sentTag(target.place) + target.storeVariant])
    }

    // MARK: - A person's phone

    /// Where the owner's phone says this login's phone must sync the group, when that is not where it
    /// syncs now and everything it changed is sent. Takes the share. Nil: stay.
    /// `leavesUnsent`: the current place is gone, so nothing can be sent there; `movePlace` takes it along.
    func nextPlace(_ current: GroupZoneTarget, account: String, leavesUnsent: Bool = false) throws -> GroupZoneTarget? {
        let groupId = current.groupId
        guard !current.ownedHere, !current.isDrive,
              let place = FamilyGroupStore.member(account, groupId: groupId, db: db)?.place,
              place.zone != current.zoneID.zoneName, let url = URL(string: place.url) else { return nil }
        guard leavesUnsent || GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, variant: current.storeVariant)
            .dirtyChanges().isEmpty else { return nil }
        let zoneID: CKRecordZone.ID
        do { zoneID = try backend.acceptShare(url: url) } catch let error as CKError where error.isNotAParticipantYet { return nil }
        guard zoneID.zoneName == place.zone, let next = GroupZoneTarget(zoneID: zoneID), next.groupId == groupId else {
            throw GroupServiceError.notAGroupShare
        }
        return next
    }

    /// Drops this phone's whole copy of the group and uses `next` instead. Only when `next` holds the group
    /// and this login in it; false otherwise, and nothing changed.
    /// What this phone did not send, and its person's own rows that never reached the group, go along.
    func movePlace(from old: GroupZoneTarget, to next: GroupZoneTarget, look: GroupZoneCloud, account: String,
                   run: (GroupZoneTarget, SyncPullPage) throws -> Void) throws -> Bool {
        let groupId = next.groupId
        // Looks first: nothing leaves this phone before the new place is here.
        let page = try look.pull(after: nil, limit: 500)
        let myRow = GroupWire.memberRowUuid(groupId: groupId, uid: account)
        guard page.hasMore || (page.changes.contains { $0.table == GroupWire.groupsTable && $0.id == groupId }
                               && page.changes.contains { $0.table == GroupWire.membersTable && $0.id == myRow }) else { return false }
        // On disk before anything goes: an app that stops in the middle puts it back later.
        try keep(unsent(old, next: next, account: account), groupId: groupId, account: account)
        // No backup: it would keep a copy of what this person may no longer see.
        let gone = try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db,
                                                          backup: { _ in true }, reason: "family-place",
                                                          keepsRecordsOf: next.zoneID.zoneName)
        GroupChangeLog.forget(gone, db: db)
        GroupLocalStore.registerZone(next, account: account, db: db)
        try run(next, page)
        if try putBack(next, account: account) { try run(next, SyncPullPage(changes: [], nextToken: "", hasMore: false)) }
        return true
    }

    private struct Unsent: Codable {
        let table: String
        let id: String
        let payload: String
        let clocks: String
        /// The fields no cloud has yet. Empty: the row was sent to the old place, and may never have left it.
        let fields: Set<String>

        init(_ change: SyncChange, fields: Set<String>) {
            table = change.table
            id = change.id
            payload = SyncCloudRecordFormat.encodePayload(change.values)
            clocks = SyncCloudRecordFormat.encodeClocks(change.clocks)
            self.fields = fields
        }

        var key: SyncRowKey { SyncRowKey(table: table, id: id) }
        var change: SyncChange? {
            SyncCloudRecordFormat.decode(payload: payload, clocks: clocks).map {
                SyncChange(table: table, id: id, values: $0.values, clocks: $0.clocks, schema: 1)
            }
        }
    }

    private static func unsentKey(_ groupId: String, _ account: String) -> String { "family_unsent:\(account):\(groupId)" }

    private func keep(_ rows: [Unsent], groupId: String, account: String) throws {
        // Rows of a move that stopped are still there: both.
        let all = kept(groupId: groupId, account: account).filter { old in !rows.contains { $0.key == old.key } } + rows
        guard !all.isEmpty else { return }
        guard let text = String(data: try JSONEncoder().encode(all), encoding: .utf8),
              db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [Self.unsentKey(groupId, account), text]) else {
            throw SyncStoreError.writeFailed("unsent rows of a move")
        }
    }

    private func kept(groupId: String, account: String) -> [Unsent] {
        (db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [Self.unsentKey(groupId, account)]).first?["value"] as? String)
            .flatMap { try? JSONDecoder().decode([Unsent].self, from: Data($0.utf8)) } ?? []
    }

    private func unsent(_ old: GroupZoneTarget, next: GroupZoneTarget, account: String) -> [Unsent] {
        let store = store(old, account: account)
        let dirty = store.dirtyChanges()
        var all = dirty.map { change in
            Unsent(change, fields: Set(db.queryRows(
                "SELECT field FROM SyncFieldState WHERE tbl = ? AND uuid = ? AND dirty = 1;", [change.table, change.id])
                .compactMap { $0["field"] as? String }))
        }
        // Back to the whole group: a row of theirs that is not there was lost with the part.
        guard old.isPart, !next.isPart else { return all }
        let known = Set(dirty.map { SyncRowKey(table: $0.table, id: $0.id) })
        all += store.allRows().filter { key, row in
            !known.contains(key) && key.table == "transactions" && row.values["created_by_uid"] == .text(account)
        }.map { key, row in
            Unsent(SyncChange(table: key.table, id: key.id, values: row.values, clocks: row.clocks, schema: 1), fields: [])
        }
        return all
    }

    /// What a move took along, back into the group once it is here. True when something must be sent.
    func putBack(_ target: GroupZoneTarget, account: String) throws -> Bool {
        let held = kept(groupId: target.groupId, account: account)
        guard !held.isEmpty else { return false }
        let store = store(target, account: account)
        guard store.firstPullDone, let token = store.pullToken else { return false }
        let missing = Set(held.map(\.key).filter { store.row($0) == nil })
        let wanted = held.filter { !$0.fields.isEmpty || missing.contains($0.key) }
        if !wanted.isEmpty {
            let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
            if let local = store.currentLocalClock() { clock.observe(local) }
            var options = SyncRunOptions()
            options.pullOnly = true
            let page = SyncPullPage(changes: wanted.compactMap(\.change), nextToken: token, hasMore: false)
            _ = try SyncSession(store: store, cloud: FixedPage(page), clock: clock).run(options)
            for item in wanted {
                let fields = missing.contains(item.key) ? item.change.map { Set($0.values.keys) } ?? [] : item.fields
                GroupLocalStore.restamp(item.key, fields: fields, clock: clock, db: db)
            }
            logInfo("[Family] \(target.groupId.prefix(8)) took \(wanted.count) unsent rows along")
        }
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [Self.unsentKey(target.groupId, account)])
        return !wanted.isEmpty
    }
}
