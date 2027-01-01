//
//  FamilyDriveParts.swift
//  Finova
//
//  Private family sharing for people who came in through Google Drive (Android, the website), on the owner's
//  phone. Same rules as in iCloud (`FamilyParts`, `FamilyPartService`), another place. The format is in
//  docs/sync-wire-format.md, "A limited person's part in Google Drive"; Android twin: `FamilyDriveParts.kt`.
//
//  A part is a Drive folder of its own, shared only with that person, with a key of its own and two slot
//  files: the owner's and the person's.
//  - The owner's file holds ONE whole copy of everything the person may see, and is replaced as a whole. A
//    row that is hidden later is simply not in the next copy.
//  - The person's file holds their changes, like in any group.
//
//  Only for an iCloud group that is also kept in Drive (`GroupDriveCopy`): its owner has an iPhone. An iPhone
//  can not join a group through Drive yet, so there is no member side here.
//

import CloudKit
import CryptoKit
import Foundation

/// The owner's copy inside a part.
enum FamilyPartCopy {
    /// Names one copy; the newest `at` (milliseconds) counts.
    private static let copyKey = "copy", atKey = "at"
    /// Tells that the content is the same, so nothing is written again.
    private static let digestKey = "digest", viewKey = "view", viewClockKey = "viewClock"

    struct Header {
        let copy: String
        let at: Int64
        let digest: String
        let view: String
        let viewClock: HybridLogicalClock?
    }

    static func header(_ content: DriveSlotContent) -> Header? {
        content.entries.compactMap { entry -> Header? in
            let held = entry.properties
            guard let copy = held[copyKey] else { return nil }
            return Header(copy: copy, at: held[atKey].flatMap(Int64.init) ?? 0, digest: held[digestKey] ?? "",
                          view: held[viewKey] ?? "", viewClock: held[viewClockKey].flatMap(HybridLogicalClock.init(_:)))
        }.max { $0.at < $1.at }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The same rows, values and clocks give the same text. The clock of `part_view` is left out: it may be
    /// new each time.
    static func digest(_ rows: [SyncRowKey: SyncRowState]) -> String {
        hash(DriveSyncCloud.encodeLines(sorted(rows).map { key, row in
            SyncChange(table: key.table, id: key.id, values: row.values, clocks: row.clocks.filter { $0.key != GroupWire.partView }, schema: 1)
        }))
    }

    private static func sorted(_ rows: [SyncRowKey: SyncRowState]) -> [(key: SyncRowKey, value: SyncRowState)] {
        // The group and its people first: a phone can judge nothing without them.
        func rank(_ table: String) -> Int { [GroupWire.groupsTable: 0, GroupWire.membersTable: 1][table] ?? 2 }
        return rows.sorted { (rank($0.key.table), $0.key.table, $0.key.id) < (rank($1.key.table), $1.key.table, $1.key.id) }
    }

    static func content(_ rows: [SyncRowKey: SyncRowState], part: DriveGroupInvite, digest: String, view: String,
                        viewClock: HybridLogicalClock?, at: Int64) throws -> DriveSlotContent {
        let copy = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
        let space = DriveGroupCloud.space(groupId: part.groupId)
        let changes = sorted(rows).map { key, row in
            SyncChange(table: key.table, id: key.id, values: row.values.filter { row.clocks[$0.key] != nil },
                       clocks: row.clocks.filter { row.values[$0.key] != nil }, schema: 1)
        }
        let size = DriveSyncCloud.maxChangesPerFile
        var content = DriveSlotContent()
        for (index, start) in stride(from: 0, to: max(changes.count, 1), by: size).enumerated() {
            let batch = Array(changes[start..<min(start + size, changes.count)])
            var properties = ["space": space, "kind": "changes", "device": copy, "seq": String(index + 1),
                              copyKey: copy, atKey: String(at), digestKey: digest, viewKey: view]
            properties[viewClockKey] = viewClock?.description
            content.entries.append(DriveSlotEntry(
                id: UUID().uuidString.lowercased(),
                name: "\(space).\(copy).changes.\(String(format: "%010d", index + 1)).jsonl", properties: properties,
                data: try GroupDriveCrypto.seal(GroupDrivePacking.pack(DriveSyncCloud.encodeLines(batch)), key: part.key,
                                                epoch: part.epoch, groupId: part.groupId)))
        }
        return content
    }

    /// The rows of the newest copy. Nil: the owner's file has none.
    static func rows(_ content: DriveSlotContent, part: DriveGroupInvite) throws -> [SyncRowKey: SyncRowState]? {
        guard let copy = header(content)?.copy else { return nil }
        var rows: [SyncRowKey: SyncRowState] = [:]
        for entry in content.entries where entry.properties[copyKey] == copy {
            let lines = try GroupDrivePacking.unpack(
                GroupDriveCrypto.open(entry.data, keys: [part.epoch: part.key], groupId: part.groupId))
            for change in try DriveSyncCloud.decodeLines(lines, name: entry.name) {
                let key = SyncRowKey(table: change.table, id: change.id)
                rows[key] = FamilyParts.merged(rows[key], change)
            }
        }
        return rows
    }
}

/// Only the files of the person's own slot.
private final class PersonFiles: DriveAPI {
    private let inner: DriveAPI
    private let person: String
    init(_ inner: DriveAPI, person: String) { self.inner = inner; self.person = person }
    func list(properties: [String: String]) throws -> [DriveFile] { try inner.list(properties: properties).filter { $0.ownerId == person } }
    func download(id: String) throws -> Data { try inner.download(id: id) }
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        try inner.create(name: name, properties: properties, data: data)
    }
    func delete(id: String) throws { try inner.delete(id: id) }
}

final class FamilyDriveParts {
    private let db: DBHelper
    private let google: DriveGroupBackend
    private let keys: GroupKeyStore
    private let ledgers: (_ groupId: String, _ account: String, _ withBalance: Bool) -> [String: FamilyLedger]
    /// The group has a new key: new invites open it, so the relay must know it.
    private let onNewKey: (_ groupId: String, _ chain: GroupKeyChain) -> Void
    private let now: () -> Date

    /// The part stays a day after the person is back, so each of their phones finds the way.
    private static let partStays: TimeInterval = 24 * 3600
    /// Much longer when no phone of theirs came back yet.
    private static let partWaits: TimeInterval = 30 * 24 * 3600
    /// Another of the owner's phones may have written this moment.
    private static let recent: Int64 = 10 * 60_000

    init(db: DBHelper, google: DriveGroupBackend, keys: GroupKeyStore,
         ledgers: @escaping (String, String, Bool) -> [String: FamilyLedger],
         onNewKey: @escaping (String, GroupKeyChain) -> Void, now: @escaping () -> Date = Date.init) {
        self.db = db
        self.google = google
        self.keys = keys
        self.ledgers = ledgers
        self.onNewKey = onNewKey
        self.now = now
    }

    // MARK: - Notes on this phone

    private static let partPrefix = "family_drive_part:"
    private static let filledPrefix = "family_drive_filled:"
    private static let readPrefix = "family_drive_read:"

    private static func partKey(_ groupId: String, _ uid: String) -> String { "\(partPrefix)\(groupId):\(uid)" }

    private static func state(_ key: String, db: DBHelper) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String
    }

    private func state(_ key: String) -> String? { Self.state(key, db: db) }

    private func setState(_ key: String, _ value: String?) {
        if let value {
            db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [key, value])
        } else {
            db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key])
        }
    }

    static func forgetAll(groupId: String, db: DBHelper) {
        let parts = "\(partPrefix)\(groupId):"
        db.runStatement("DELETE FROM SyncState WHERE substr(key, 1, ?) = ?;", [parts.count, parts])
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [filledPrefix + groupId])
    }

    private static func isPart(_ place: FamilyPlace?, _ groupId: String, _ uid: String) -> Bool {
        place?.zone == FamilyParts.zoneName(groupId: groupId, uid: uid)
    }

    /// The person's part, as their row says it, or as this phone kept it while they come back.
    private static func part(_ member: FamilyGroupStore.Member, groupId: String, db: DBHelper) -> DriveGroupInvite? {
        let text = isPart(member.place, groupId, member.uid) ? member.place?.url : state(partKey(groupId, member.uid), db: db)
        guard let invite = text.flatMap(URL.init(string:)).flatMap(DriveGroupInvite.init(url:)),
              DriveSlotPlace(text: invite.folderId)?.isPart == true else { return nil }
        return invite
    }

    /// The group is deleted for everyone, or leaves Drive: its parts too. Read before the group leaves this phone.
    static func places(groupId: String, db: DBHelper) -> [String] {
        FamilyGroupStore.members(groupId: groupId, db: db).compactMap { part($0, groupId: groupId, db: db)?.folderId }
    }

    /// Limited people of iCloud are `FamilyPartService`'s.
    private func members(_ groupId: String, _ account: String) -> [FamilyGroupStore.Member] {
        FamilyGroupStore.members(groupId: groupId, db: db).filter { $0.uid != account && $0.isOnDrive }
    }

    private func target(_ part: DriveGroupInvite) -> GroupZoneTarget {
        .drive(groupId: part.groupId, folderId: part.folderId, ownerCloudId: nil)
    }

    private func store(_ target: GroupZoneTarget, account: String) -> DatabaseSyncStore {
        GroupSpaceStore.syncStore(db: db, account: account, groupId: target.groupId, place: .drive, variant: target.storeVariant,
                                  backup: { _ in true })  // reading a part changes nothing by itself
    }

    private func clock(_ store: DatabaseSyncStore) -> HybridLogicalClockGenerator {
        let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
        if let local = store.currentLocalClock() { clock.observe(local) }
        return clock
    }

    // MARK: - What people changed

    /// Every part's changes, into the group on this phone. The group's runs then send them on.
    func collect(_ main: GroupZoneTarget, account: String) -> [GroupRunChanges] {
        guard main.isSlots else { return [] }
        return members(main.groupId, account).filter { !$0.isRemoved }.compactMap { member in
            guard let part = Self.part(member, groupId: main.groupId, db: db) else { return nil }
            do { return try collect(member, part: part, account: account) } catch {
                logWarning("[Family] \(main.groupId.prefix(8)) Drive part of \(member.uid.prefix(6)) not read: \(error)")
                return nil
            }
        }
    }

    private func collect(_ member: FamilyGroupStore.Member, part: DriveGroupInvite, account: String) throws -> GroupRunChanges? {
        guard let cloudId = member.cloudId else { return nil }
        let groupId = part.groupId, target = target(part)
        let readKey = Self.readPrefix + DriveSlotPlace.folderId(part.folderId)
        guard let slot = try google.slotStore(part.folderId).slots().first(where: { $0.person == cloudId }),
              slot.lastWriter == cloudId, state(readKey) != slot.revision else { return nil }  // nothing of theirs, or read
        let store = store(target, account: account)
        let clock = clock(store)
        let files = SealedDriveFolder(inner: PersonFiles(google.files(in: part.folderId), person: cloudId), groupId: groupId, packs: true) {
            GroupKeyChain(key: part.key, epoch: part.epoch)
        }
        let inbox = FamilyPartInbox(
            inner: DriveSyncCloud(api: files, space: DriveGroupCloud.space(groupId: groupId), device: db.syncDeviceId),
            zone: FamilyParts.zoneName(groupId: groupId, uid: member.uid), memberRowId: GroupWire.memberRowUuid(groupId: groupId, uid: member.uid),
            access: member.access, store: store, db: db, notesOnlyMember: true)
        let guarded = GroupGuardedCloud(inner: inbox, groupId: groupId, me: account, myCloudId: try google.myPermissionId(),
                                        zoneOwnerCloudId: CKCurrentUserDefaultName, store: store, clock: clock,
                                        loadGroup: { [db] in GroupSpaceStore.load(groupId: groupId, db: db) })
        var options = SyncRunOptions()
        options.pullOnly = true
        var report = try SyncSession(store: store, cloud: guarded, clock: clock).run(options)
        if guarded.needsRepull {
            // A phone of the person became known in this pull: judge its changes again.
            db.runStatement("DELETE FROM SyncState WHERE key = ?;", [FamilyPartService.tokenKey(target, account: account)])
            report.changed.formUnion(try SyncSession(store: store, cloud: guarded, clock: clock).run(options).changed)
        }
        for (key, fields) in guarded.restores { GroupLocalStore.restamp(key, fields: fields, clock: clock, db: db) }
        // The owner vouches for the person's phones, so everyone else's phones know who wrote their rows.
        for key in guarded.endorsements { GroupLocalStore.restamp(key, fields: [GroupWire.deviceIds], clock: clock, db: db) }
        setState(readKey, slot.revision)
        guard !report.changed.isEmpty else { return nil }
        var changes = GroupRunChanges(groupId: groupId, account: account, changed: report.changed,
                                      makers: guarded.makers.filter { report.changed.contains($0.key) }, wasFirstPull: false)
        changes.before = guarded.before.filter { report.changed.contains($0.key) }
        for key in report.changed { changes.after[key] = store.row(key) }
        return changes
    }

    // MARK: - What people get

    /// Brings every part up to date. True when the group's own rows changed and must be sent. `hasNews`: this
    /// pass brought or sent something. Without news a part is only looked at once a day (the balance of the
    /// day), or while a person's phone is still moving.
    func fill(_ main: GroupZoneTarget, account: String, hasNews: Bool) -> Bool {
        let groupId = main.groupId
        guard main.isSlots, main.ownedHere else { return false }
        let members = members(groupId, account)
        guard members.contains(where: { $0.isLimited || Self.part($0, groupId: groupId, db: db) != nil }) else { return false }
        let day = String(Int(Calendar.current.startOfDay(for: now()).timeIntervalSince1970)), filledKey = Self.filledPrefix + groupId
        guard hasNews || state(filledKey) != day else { return false }
        setState(filledKey, nil)
        var changed = false, isDone = true
        var shared: (rows: [SyncRowKey: SyncRowState], ledgers: [String: FamilyLedger])?
        for member in members {
            do {
                if member.isRemoved {
                    changed = try removePart(member, groupId: groupId, account: account) || changed
                } else if member.isLimited {
                    let withBalance = members.contains { $0.isLimited && $0.access?.seesBalance == true }
                    let data = shared ?? (store(main, account: account).allRows(), ledgers(groupId, account, withBalance))
                    shared = data
                    changed = try fill(member, main: main, ledgers: data.ledgers, account: account) || changed
                } else {
                    changed = try bringBack(member, main: main, account: account) || changed
                }
            } catch {
                isDone = false
                logWarning("[Family] \(groupId.prefix(8)) Drive part of \(member.uid.prefix(6)) waits: \(error)")
            }
        }
        // A phone that did not take its new place yet: look again in the next pass.
        let waits = self.members(groupId, account).contains { member in
            guard !member.isRemoved, member.cloudId != nil else { return false }
            return member.isLimited ? !FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db)
                : Self.part(member, groupId: groupId, db: db) != nil
        }
        if isDone, !waits { setState(filledKey, day) }
        return changed
    }

    private func email(in place: String, of cloudId: String) throws -> String? {
        try google.permissions(folderId: place).first { $0.id == cloudId }?.email
    }

    /// Nil: Google does not tell the address the group was shared with.
    private func makePart(_ member: FamilyGroupStore.Member, main: GroupZoneTarget) throws -> DriveGroupInvite? {
        let groupId = main.groupId
        guard let group = GroupSpaceStore.load(groupId: groupId, db: db), let mainPlace = main.driveFolderId,
              let cloudId = member.cloudId, let email = try email(in: mainPlace, of: cloudId) else { return nil }
        let place = try google.createPart(name: "Nituva – \(group.name)", groupId: groupId)
        do { try google.share(folderId: place, email: email, role: .writer) } catch {
            try? google.trashFolder(place)
            throw error
        }
        let part = DriveGroupInvite(groupId: groupId, folderId: place, ownerCloudId: try google.myPermissionId(), epoch: 0,
                                    key: GroupDriveCrypto.newKey(), groupName: group.name,
                                    ownerName: group.activeMember(group.ownerUid)?.name ?? "")
        setState(Self.partKey(groupId, member.uid), part.url.absoluteString)
        return part
    }

    private func fill(_ member: FamilyGroupStore.Member, main: GroupZoneTarget, ledgers: [String: FamilyLedger], account: String) throws -> Bool {
        let groupId = main.groupId
        guard let cloudId = member.cloudId else { return false }
        let isNew = !Self.isPart(member.place, groupId, member.uid)
        guard let part = try Self.part(member, groupId: groupId, db: db) ?? makePart(member, main: main) else {
            logWarning("[Family] \(member.uid.prefix(6)) has no Google address here: no part yet")
            return false
        }
        // Kept here too: the row says another place while they come back.
        if state(Self.partKey(groupId, member.uid)) != part.url.absoluteString { setState(Self.partKey(groupId, member.uid), part.url.absoluteString) }
        var changed = FamilyGroupStore.clearAddresses(uid: member.uid, groupId: groupId, db: db)
        // On the row first, so the copy says it too. The group gets it after this, when the part is whole.
        if isNew {
            let place = FamilyPlace(zone: FamilyParts.zoneName(groupId: groupId, uid: member.uid), url: part.url.absoluteString)
            changed = FamilyGroupStore.setPlace(place, uid: member.uid, groupId: groupId, db: db) || changed
        }
        do { try writeCopy(member, part: part, main: main, ledgers: ledgers, account: account) } catch {
            if isNew {
                if let before = member.place { FamilyGroupStore.setPlace(before, uid: member.uid, groupId: groupId, db: db) } else {
                    FamilyGroupStore.clearPlace(uid: member.uid, groupId: groupId, db: db)
                }
            }
            throw error
        }
        if isNew {
            FamilyGroupStore.setBack(nil, uid: member.uid, groupId: groupId, db: db)
            FamilyGroupStore.setClosed(false, uid: member.uid, groupId: groupId, db: db)
        } else if !FamilyGroupStore.isClosed(uid: member.uid, groupId: groupId, db: db), let mainPlace = main.driveFolderId,
                  FamilyGroupStore.notes(of: member.uid, groupId: groupId, db: db).at == DriveSlotPlace.folderId(part.folderId) {
            // Their phone reads the part now.
            try google.removePermission(folderId: mainPlace, permissionId: cloudId)
            onNewKey(groupId, try DriveGroupCloud.rotateKey(target: main, backend: google, keys: keys))
            FamilyGroupStore.setClosed(true, uid: member.uid, groupId: groupId, db: db)
            // Their copy of the notice key stops working too.
            GroupNoticeData.rotateIfMemberLeft(groupId: groupId, db: db)
            logInfo("[Family] \(groupId.prefix(8)) \(member.uid.prefix(6)) now has only their part in Drive")
            changed = true
        }
        return changed
    }

    private struct Held {
        let files: DriveSlotStore
        let slot: DriveSlot
        let content: DriveSlotContent
        var header: FamilyPartCopy.Header? { FamilyPartCopy.header(content) }
    }

    private func held(_ part: DriveGroupInvite) throws -> Held {
        let files = try google.slotStore(part.folderId), me = try google.myPermissionId()
        guard let slot = try files.slots().first(where: { $0.person == me }) else { throw DriveSlotError.noSlot }
        return Held(files: files, slot: slot, content: try DriveSlotContent.decode(files.read(slot: slot.id, revision: slot.revision), slot: slot.id))
    }

    private func writeCopy(_ member: FamilyGroupStore.Member, part: DriveGroupInvite, main: GroupZoneTarget,
                           ledgers: [String: FamilyLedger], account: String) throws {
        let groupId = part.groupId
        let person = FamilyPerson(id: member.uid, name: "", email: "", hasJoined: true, access: member.access)
        var amounts = FamilyPartView.make(for: person, ledgers: ledgers)
        let asked = Set((FamilyGroupStore.notes(of: member.uid, groupId: groupId, db: db).requests ?? []).map(\.id))
        let refused = asked.intersection(FamilyMoneyService.refused(groupId: groupId, db: db))
        if !refused.isEmpty { amounts.refused = refused.sorted() }
        let view = amounts.text, viewHash = FamilyPartCopy.hash(Data(view.utf8))

        let mainStore = store(main, account: account)
        let rows = mainStore.allRows()  // read again: this person's own row just got its place
        let clock = clock(mainStore)
        let held = try held(part), header = held.header
        if let last = header?.viewClock { clock.observe(last) }
        let viewClock = header.flatMap { $0.view == viewHash ? $0.viewClock : nil } ?? clock.next()
        var wanted = FamilyParts.project(rows, for: person, visibility: FamilyGroupStore.visibility(groupId: groupId, db: db),
                                         view: view, mirror: [:], newClock: { viewClock })
        // Their own rows deleted by someone else: a whole copy has no other way to say it.
        for (key, row) in rows where row.isDeleted && wanted[key] == nil && key.table != GroupWire.membersTable
            && FamilyParts.text(row.values[GroupWire.createdBy]) == member.uid {
            wanted[key] = FamilyParts.tombstone(row)
        }
        let digest = FamilyPartCopy.digest(wanted)
        guard header?.digest != digest else { return }
        if let header, (0..<Self.recent).contains(millis() - header.at), header.view == viewHash,
           let theirs = try FamilyPartCopy.rows(held.content, part: part), Set(theirs.keys) == Set(wanted.keys) {
            // Another of the owner's phones wrote a moment ago, and this one has nothing newer: leave it.
            let hasNews = wanted.contains { key, row in
                row.clocks.contains { field, at in field != GroupWire.partView && (theirs[key]?.clocks[field].map { $0 < at } ?? true) }
            }
            if !hasNews { return }
        }
        try put(wanted, part: part, held: held, digest: digest, view: viewHash, viewClock: viewClock)
        logInfo("[Family] \(groupId.prefix(8)) Drive part of \(member.uid.prefix(6)): \(wanted.count) rows")
    }

    private func millis() -> Int64 { Int64(now().timeIntervalSince1970 * 1000) }

    private func put(_ rows: [SyncRowKey: SyncRowState], part: DriveGroupInvite, held: Held, digest: String, view: String,
                     viewClock: HybridLogicalClock?) throws {
        let at = max(millis(), (held.header?.at ?? 0) + 1)
        _ = try held.files.write(slot: held.slot.id, data: FamilyPartCopy.content(
            rows, part: part, digest: digest, view: view, viewClock: viewClock, at: at).encoded())
    }

    /// The person sees everything again: back into the group's own folder, then their part goes.
    private func bringBack(_ member: FamilyGroupStore.Member, main: GroupZoneTarget, account: String) throws -> Bool {
        let groupId = main.groupId
        guard let cloudId = member.cloudId, let part = Self.part(member, groupId: groupId, db: db), let mainPlace = main.driveFolderId,
              let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return false }
        if Self.isPart(member.place, groupId, member.uid) {
            if try !google.permissions(folderId: mainPlace).contains(where: { $0.id == cloudId }) {
                guard let email = try email(in: part.folderId, of: cloudId) else { return false }
                let readOnly = group.activeMember(member.uid).map(GroupCloudKitService.isViewOnly) ?? true
                try google.share(folderId: mainPlace, email: email, role: readOnly ? .reader : .writer)
            }
            guard let chain = keys.load(groupId: groupId), let key = chain.currentKey else { throw DriveGroupError.noKey }
            let invite = DriveGroupInvite(groupId: groupId, folderId: try google.currentPlace(mainPlace), ownerCloudId: try google.myPermissionId(),
                                          epoch: chain.current, key: key, groupName: group.name,
                                          ownerName: group.activeMember(group.ownerUid)?.name ?? "")
            setState(Self.partKey(groupId, member.uid), part.url.absoluteString)
            let changed = FamilyGroupStore.setPlace(FamilyPlace(zone: "Group-\(groupId)", url: invite.url.absoluteString),
                                                    uid: member.uid, groupId: groupId, db: db)
            do {
                // Only their own row in the copy changes: where to go.
                let held = try held(part)
                let key = SyncRowKey(table: GroupWire.membersTable, id: GroupWire.memberRowUuid(groupId: groupId, uid: member.uid))
                if var rows = try FamilyPartCopy.rows(held.content, part: part), let mine = store(main, account: account).row(key) {
                    rows[key] = FamilyParts.ownMemberRow(mine)
                    try put(rows, part: part, held: held, digest: "", view: held.header?.view ?? "", viewClock: held.header?.viewClock)
                }
            } catch {
                if let before = member.place { FamilyGroupStore.setPlace(before, uid: member.uid, groupId: groupId, db: db) }
                throw error
            }
            FamilyGroupStore.setClosed(false, uid: member.uid, groupId: groupId, db: db)
            FamilyGroupStore.setBack(now(), uid: member.uid, groupId: groupId, db: db)
            return changed
        }
        guard let back = FamilyGroupStore.back(uid: member.uid, groupId: groupId, db: db) else {
            FamilyGroupStore.setBack(now(), uid: member.uid, groupId: groupId, db: db)
            return false
        }
        let isHere = FamilyGroupStore.notes(of: member.uid, groupId: groupId, db: db).at == DriveSlotPlace.folderId(mainPlace)
        if now().timeIntervalSince(back) >= (isHere ? Self.partStays : Self.partWaits) {
            _ = try removePart(member, groupId: groupId, account: account)
        }
        return false
    }

    /// True when the person's row changed.
    private func removePart(_ member: FamilyGroupStore.Member, groupId: String, account: String) throws -> Bool {
        guard let part = Self.part(member, groupId: groupId, db: db) else { return false }
        try google.trashFolder(part.folderId)
        FamilyPartMirror.forget(zone: FamilyParts.zoneName(groupId: groupId, uid: member.uid), db: db)
        FamilyPartService.forgetReading(target(part), account: account, db: db)
        setState(Self.readPrefix + DriveSlotPlace.folderId(part.folderId), nil)
        setState(Self.partKey(groupId, member.uid), nil)
        FamilyGroupStore.setClosed(false, uid: member.uid, groupId: groupId, db: db)
        FamilyGroupStore.setBack(nil, uid: member.uid, groupId: groupId, db: db)
        logInfo("[Family] \(groupId.prefix(8)) Drive part of \(member.uid.prefix(6)) deleted")
        guard Self.isPart(member.place, groupId, member.uid) else { return false }
        FamilyGroupStore.clearPlace(uid: member.uid, groupId: groupId, db: db)
        return true
    }
}
