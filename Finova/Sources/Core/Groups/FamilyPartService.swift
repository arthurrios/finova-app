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
//  A person who sees everything again goes back the same way, and their part is deleted.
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
    private let store: SyncLocalStore
    private let db: DBHelper

    init(inner: SyncCloud, zone: String, memberRowId: String, store: SyncLocalStore, db: DBHelper) {
        self.inner = inner
        self.zone = zone
        self.memberRowId = memberRowId
        self.store = store
        self.db = db
    }

    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws {}  // `fill` sends

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let page = try inner.pull(after: token, limit: limit)
        // Before the pull position is saved: an app that stops here reads the same page again.
        try FamilyPartMirror.note(page.changes, removed: page.removed, zone: zone, db: db)
        let mine = page.changes.compactMap { change in
            FamilyParts.inbound(change, memberRowId: memberRowId,
                                local: store.row(SyncRowKey(table: change.table, id: change.id)))
        }
        return SyncPullPage(changes: mine, nextToken: page.nextToken, hasMore: page.hasMore)
    }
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
            .filter { $0.uid != account && !$0.isRemoved && ($0.isLimited || usesPart($0, groupId)) }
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
                                    memberRowId: GroupWire.memberRowUuid(groupId: groupId, uid: member.uid), store: store, db: db)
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
        let members = FamilyGroupStore.members(groupId: groupId, db: db).filter { $0.uid != account }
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
                    changed = try bringBack(member, main: main, account: account) || changed
                }
            } catch {
                isDone = false
                logWarning("[Family] \(groupId.prefix(8)) part of \(member.uid.prefix(6)) waits: \(error)")
            }
        }
        // A phone that did not take its new place yet: look again in the next run.
        let waits = FamilyGroupStore.members(groupId: groupId, db: db).contains { member in
            guard member.uid != account, !member.isRemoved, member.cloudId != nil else { return false }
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
        let view = FamilyPartView.make(for: person(member), ledgers: ledgers).text
        try send(member, target: target, rows: rows, view: view, account: account)
        if isNew, let url {
            // Only now: the part is whole when their phone looks at it.
            try backend.addShareParticipant(userRecordName: cloudId, readOnly: false, zoneID: target.zoneID)
            if FamilyGroupStore.setPlace(FamilyPlace(zone: zoneName, url: url.absoluteString), uid: member.uid, groupId: groupId, db: db) {
                changed = true
                // Limited again before they were back in the group: the open invite to it goes.
                if FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db) {
                    try backend.removeShareParticipant(userRecordName: cloudId, zoneID: main.zoneID)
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
        }
        logInfo("[Family] \(target.groupId.prefix(8)) part: sent \(changes.send.count), took out \(changes.remove.count)")
    }

    /// The person sees everything again: back into the group's share, then their part goes.
    private func bringBack(_ member: FamilyGroupStore.Member, main: GroupZoneTarget, account: String) throws -> Bool {
        guard let cloudId = member.cloudId else { return false }
        let groupId = main.groupId
        if usesPart(member, groupId) {
            let readOnly = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(member.uid).map(GroupCloudKitService.isViewOnly) ?? true
            let url = try backend.groupShareURL(zoneID: main.zoneID, title: "")
            try backend.addShareParticipant(userRecordName: cloudId, readOnly: readOnly, zoneID: main.zoneID)
            let changed = FamilyGroupStore.setPlace(FamilyPlace(zone: main.zoneID.zoneName, url: url.absoluteString),
                                                    uid: member.uid, groupId: groupId, db: db)
            try sendOwnRow(member.uid, target: part(groupId, member.uid), account: account)
            // Never left the group's own share: they are already there.
            if !FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db) {
                try deletePart(member, groupId: groupId, account: account)
            }
            return changed
        }
        // Their last changes in the part, before it goes.
        let accepted = try backend.hasAccepted(userRecordName: cloudId, zoneID: main.zoneID)
        let more = try collectLeftover(member, groupId: groupId, account: account) != nil
        if accepted { try deletePart(member, groupId: groupId, account: account) }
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
        let suffix = "\(target.place.rawValue)\(target.storeVariant)\(SyncSpace.group(groupId).stateSuffix):\(account)"
        for name in ["pull_token", "first_pull_done"] { db.runStatement("DELETE FROM SyncState WHERE key = ?;", ["sync_\(name)@\(suffix)"]) }
        db.runStatement("DELETE FROM SyncSent WHERE place = ?;",
                        [SyncSpace.group(groupId).sentTag(target.place) + target.storeVariant])
        logInfo("[Family] \(groupId.prefix(8)) part of \(member.uid.prefix(6)) deleted")
    }

    // MARK: - A person's phone

    /// Where the owner's phone says this login's phone must sync the group, when that is not where it
    /// syncs now and everything it changed is sent. Takes the share. Nil: stay.
    func nextPlace(_ current: GroupZoneTarget, account: String) throws -> GroupZoneTarget? {
        let groupId = current.groupId
        guard !current.ownedHere, !current.isDrive,
              let place = FamilyGroupStore.member(account, groupId: groupId, db: db)?.place,
              place.zone != current.zoneID.zoneName, let url = URL(string: place.url) else { return nil }
        guard GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, variant: current.storeVariant)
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
    func movePlace(to next: GroupZoneTarget, account: String, run: (GroupZoneTarget) throws -> Void) throws -> Bool {
        let groupId = next.groupId
        // Looks first. A cloud of its own: this read must not move the pull position of the real one.
        let page = try cloud(next).pull(after: nil, limit: 500)
        let myRow = GroupWire.memberRowUuid(groupId: groupId, uid: account)
        guard page.hasMore || (page.changes.contains { $0.table == GroupWire.groupsTable && $0.id == groupId }
                               && page.changes.contains { $0.table == GroupWire.membersTable && $0.id == myRow }) else { return false }
        // No backup: it would keep a copy of what this person may no longer see.
        let gone = try GroupLocalStore.removeGroupLocally(groupId: groupId, account: account, db: db,
                                                          backup: { _ in true }, reason: "family-place")
        GroupChangeLog.forget(gone, db: db)
        GroupLocalStore.registerZone(next, account: account, db: db)
        try run(next)
        return true
    }
}
