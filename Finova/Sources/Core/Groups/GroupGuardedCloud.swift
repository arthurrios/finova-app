//
//  GroupGuardedCloud.swift
//  Finova
//
//  The cloud of one family group as `SyncSession` sees it (docs/family-groups-build.md rule 5).
//  Wraps the group's real cloud (CloudKit zone `Group-<id>`, a fake in tests) and judges every
//  pulled change with `GroupChangeGuard` BEFORE the session merges it. `SyncSession` is not changed.
//
//  - Refused fields are dropped from the change. On the owner's phones the local value of a refused
//    field is put back: the caller restamps it after the run (`restores`), so it is sent again with a
//    newer clock and every phone ends with the allowed value.
//  - No owner marker. `SyncSession` compares `accountMarker()` with the store's account, but a group
//    zone is written by several Nituva logins, so a per-account marker would lock every member but
//    one out. Who may write is decided by the CloudKit share (who can reach the zone at all, and
//    View only = read-only) and by this guard (what each member may change). So `accountMarker` is
//    always nil and `claim` does nothing: the zone is made by `GroupCloudKitService.createGroup`.
//  - Bootstrap: a device that knows nothing of the group yet (just joined, or a new phone of the
//    owner) has no member list to judge with. It accepts the `groups` row and the owner's member row
//    only when the CLOUD says the zone owner saved them (`savedBy` = the zone owner's user record
//    name). From then on the owner's phones are known and every other change is judged as usual.
//    Data rows from a phone of no known member are never accepted.
//  - The whole pull is read before judging (every page), and group rows are judged first, so a
//    member row that arrives in the same pull as that member's data counts for the data.
//

import CloudKit
import Foundation

final class GroupGuardedCloud: SyncCloud {
    let inner: SyncCloud
    let groupId: String
    /// This login (Firebase uid).
    let me: String
    /// This login's CloudKit user record name (the `cloud_id` of its member row).
    let myCloudId: String?
    /// The user record name of the zone's owner: `CKCurrentUserDefaultName` when this login owns it.
    let zoneOwnerCloudId: String?
    private let store: SyncLocalStore
    private let loadGroup: () -> FamilyGroup?
    private let clock: HybridLogicalClockGenerator?

    /// A limited person's phone reading their own part (`FamilyParts`): only they and the group's owner can
    /// write there, and the owner's phone already judged the rest, so every change is taken.
    var trustsSpace = false
    /// Called with the rows taken out of the part, before the pull position is saved.
    var onRemoved: (([SyncRowKey]) throws -> Void)?

    /// Refused fields per row, for logs and tests.
    private(set) var refusals: [SyncRowKey: [String: GroupChangeRefusal]] = [:]
    /// Owner's phones: fields to restamp with a new clock after the run, so the allowed value wins.
    private(set) var restores: [SyncRowKey: Set<String>] = [:]
    /// Owner's phones: member rows whose `device_ids` a member changed. The owner restamps the field
    /// (same value) so a phone that joins later sees the owner vouch for those devices.
    private(set) var endorsements: Set<SyncRowKey> = []
    /// The member who made each accepted change (newest field), for group activity notices.
    private(set) var makers: [SyncRowKey: String] = [:]
    /// This phone's copy of each accepted row before this controller run first touched it (nil =
    /// no row yet), so activity notices can tell an add from an edit or a delete.
    private(set) var before: [SyncRowKey: SyncRowState?] = [:]
    /// Something was refused because its phone was not known yet, and new phones became known in
    /// the same pull. The caller re-reads the zone from the start so those changes are judged again.
    private(set) var needsRepull = false
    /// Everything this phone sent in this controller run (encrypted notices, `GroupNoticeOutgoing`).
    private(set) var sent: [SyncChange] = []
    /// For each sent row, the fields that were new to the cloud (read just before the push: a push
    /// carries the whole row). `GroupNoticeOutgoing` tells added, edited and deleted from them.
    private(set) var sentFields: [SyncRowKey: Set<String>] = [:]

    init(inner: SyncCloud, groupId: String, me: String, myCloudId: String?, zoneOwnerCloudId: String?,
         store: SyncLocalStore, clock: HybridLogicalClockGenerator? = nil,
         loadGroup: @escaping () -> FamilyGroup?) {
        self.inner = inner
        self.groupId = groupId
        self.me = me
        self.myCloudId = myCloudId
        self.zoneOwnerCloudId = zoneOwnerCloudId
        self.store = store
        self.clock = clock
        self.loadGroup = loadGroup
    }

    // MARK: - SyncCloud

    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}

    func push(_ changes: [SyncChange], from device: String) throws {
        let viewOnly = loadGroup()?.activeMember(me).map(GroupCloudKitService.isViewOnly) ?? false
        let outgoing = viewOnly ? Self.withoutOwnAddress(changes, groupId: groupId, me: me, device: device) : changes
        for change in outgoing {
            let key = SyncRowKey(table: change.table, id: change.id)
            if let fields = store.unsentFields(key) { sentFields[key, default: []].formUnion(fields) }
        }
        if !outgoing.isEmpty { try inner.push(outgoing, from: device) }
        sent.append(contentsOf: outgoing)
    }

    /// A View only member can not write to the group: a change of this member's own row that
    /// carries a push address written before the phone knew (Google or iCloud made it read-only
    /// first) is dropped, not sent. Drive sends a whole row, and a reader can write no file, so the
    /// whole change goes. The address reaches the owner through the relay instead
    /// (`GroupNoticeData.acceptAddress`).
    static func withoutOwnAddress(_ changes: [SyncChange], groupId: String, me: String, device: String) -> [SyncChange] {
        let myRow = GroupWire.memberRowUuid(groupId: groupId, uid: me)
        return changes.filter { change in
            guard change.table == GroupWire.membersTable, change.id == myRow,
                  [GroupWire.pushTokens, GroupWire.photo].contains(where: { field in
                      guard let value = change.values[field], value != .null else { return false }
                      return change.clocks[field]?.device == device
                  }) else { return true }
            return false  // this phone wrote an address or a photo: a read-only phone can not send it
        }
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        var all: [SyncChange] = []
        var removed = Set<SyncRowKey>()
        var next = token
        var page: SyncPullPage
        repeat {
            page = try inner.pull(after: next, limit: limit)
            all.append(contentsOf: page.changes)
            removed.subtract(page.changes.map { SyncRowKey(table: $0.table, id: $0.id) })
            removed.formUnion(page.removed)
            next = page.nextToken
        } while page.hasMore
        if !removed.isEmpty, let onRemoved {
            try onRemoved(Array(removed))
            all.removeAll { removed.contains(SyncRowKey(table: $0.table, id: $0.id)) }
        }
        return SyncPullPage(changes: judge(all), nextToken: page.nextToken, hasMore: false)
    }

    // MARK: - Judging

    /// `CKCurrentUserDefaultName` means "this login" in CloudKit answers.
    func normalize(_ cloudId: String?) -> String? {
        cloudId == CKCurrentUserDefaultName ? myCloudId : cloudId
    }

    private var ownerProof: String? { normalize(zoneOwnerCloudId) }

    private func savedByZoneOwner(_ change: SyncChange) -> Bool {
        guard let proof = ownerProof, let saver = normalize(change.savedBy) else { return false }
        return proof == saver
    }

    /// Group rows first (the group, then the owner's member row, then other members), then data.
    private func order(_ changes: [SyncChange], ownerUid: String?) -> [SyncChange] {
        func rank(_ change: SyncChange) -> Int {
            switch change.table {
            case GroupWire.groupsTable: return 0
            case GroupWire.membersTable:
                let uid = Self.text(change.values[GroupWire.uid])
                return ownerUid != nil && uid == ownerUid ? 1 : 2
            default: return 3
            }
        }
        return changes.enumerated().sorted {
            let (a, b) = (rank($0.element), rank($1.element))
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }

    private func judge(_ changes: [SyncChange]) -> [SyncChange] {
        var group = loadGroup()
        let devicesBefore = group.map { Set(GroupChangeGuard.deviceOwners($0).keys) } ?? []
        var working: [SyncRowKey: SyncRowState] = [:]
        var accepted: [SyncChange] = []
        var refusedUnknown = false
        var putBack: [SyncRowKey: Set<String>] = [:]

        let ownerUid = group?.ownerUid ?? changes.first {
            $0.table == GroupWire.groupsTable && $0.id == groupId
        }.flatMap { Self.text($0.values[GroupWire.ownerUid]) }

        for change in order(changes, ownerUid: ownerUid) {
            for inbound in change.clocks.values { clock?.observe(inbound) }
            let key = SyncRowKey(table: change.table, id: change.id)
            let local = working[key] ?? store.row(key)

            var verdict: GroupChangeVerdict
            if trustsSpace, group != nil {
                verdict = GroupChangeVerdict(accepted: change, refused: [:])
            } else if let known = group {
                verdict = check(change, local: local, group: known)
            } else if let started = bootstrap(change) {
                group = started
                verdict = GroupChangeVerdict(accepted: change, refused: [:])
            } else {
                verdict = GroupChangeVerdict(
                    accepted: nil,
                    refused: Dictionary(uniqueKeysWithValues: change.values.keys.map { ($0, .unknownDevice) }))
            }

            if !verdict.refused.isEmpty {
                refusals[key, default: [:]].merge(verdict.refused) { $1 }
                if verdict.refused.values.contains(where: { $0 == .unknownDevice || $0 == .unverifiedDevice }) {
                    refusedUnknown = true
                }
                if let known = group, GroupChangeGuard.ownerRestores(me: me, group: known), let local {
                    putBack[key, default: []].formUnion(verdict.refused.keys.filter { local.values[$0] != nil })
                }
                logWarning("[Groups] \(groupId.prefix(8)): refused \(change.table).\(change.id.prefix(8)) fields \(verdict.refused.keys.sorted())")
            }
            guard let ok = verdict.accepted else { continue }
            accepted.append(ok)
            if !before.keys.contains(key) { before[key] = .some(local) }

            // Keep the working copy and the group model up to date for the changes after this one.
            var row = local ?? SyncRowState()
            var newClocks: [HybridLogicalClock] = []
            for (field, value) in ok.values {
                guard let fieldClock = ok.clocks[field] else { continue }
                if let mine = row.clocks[field], mine >= fieldClock { continue }
                row.values[field] = value
                row.clocks[field] = fieldClock
                newClocks.append(fieldClock)
            }
            working[key] = row
            if var known = group {
                let owners = GroupChangeGuard.deviceOwners(known)
                // The maker is who wrote the fields that are new on this phone. The record also
                // carries this phone's own later fields (two people edited one row), and those must
                // not hide the other person's change (test row 22, 2026-12-14).
                if let newest = newClocks.max(), let maker = owners[newest.device] { makers[key] = maker }
                Self.apply(row, table: change.table, id: change.id, to: &known)
                group = known
                // A member (or a new phone of theirs) changed a device list: the owner vouches for it.
                if change.table == GroupWire.membersTable, let devicesClock = ok.clocks[GroupWire.deviceIds],
                   local?.clocks[GroupWire.deviceIds].map({ $0 < devicesClock }) ?? true,
                   GroupChangeGuard.ownerRestores(me: me, group: known),
                   owners[devicesClock.device] != known.ownerUid {
                    endorsements.insert(key)
                }
            }
        }

        let devicesAfter = group.map { Set(GroupChangeGuard.deviceOwners($0).keys) } ?? []
        if refusedUnknown, !devicesAfter.subtracting(devicesBefore).isEmpty {
            // Judged again in the next read. Putting this phone's value back now would undo, for
            // everyone, a good change of a phone that was only not known yet (a group's move).
            needsRepull = true
        } else {
            for (key, fields) in putBack where !fields.isEmpty { restores[key, default: []].formUnion(fields) }
        }
        return accepted
    }

    /// The first changes of a group this device does not know: only the zone owner's own `groups`
    /// row and member row, proven by the cloud's `savedBy`.
    private func bootstrap(_ change: SyncChange) -> FamilyGroup? {
        guard change.table == GroupWire.groupsTable, change.id == groupId, savedByZoneOwner(change),
              let owner = Self.text(change.values[GroupWire.ownerUid]) else { return nil }
        var row = SyncRowState(values: change.values, clocks: change.clocks)
        row.values[GroupWire.ownerUid] = .text(owner)
        var group = FamilyGroup(id: groupId, name: Self.text(row.values["name"]) ?? "", ownerUid: owner,
                                ownerName: "", currency: Self.text(row.values["currency"]) ?? "BRL")
        group.members = []
        return group
    }

    private func check(_ change: SyncChange, local: SyncRowState?, group: FamilyGroup) -> GroupChangeVerdict {
        let saver = normalize(change.savedBy)
        let isNewMemberRow = change.table == GroupWire.membersTable && (local.map { $0.values.isEmpty } ?? true)

        // The owner's own member row while bootstrapping: the owner model is still empty.
        if isNewMemberRow, group.activeMember(group.ownerUid)?.deviceIds.isEmpty ?? true {
            let uid = Self.text(change.values[GroupWire.uid])
            if uid == group.ownerUid, change.values[GroupWire.role] == .text(GroupRole.owner.rawValue),
               savedByZoneOwner(change) {
                return GroupChangeVerdict(accepted: change, refused: [:])
            }
        }

        let first = GroupChangeGuard.check(change, local: local, group: group, saverCloudId: saver,
                                           savedByZoneOwner: savedByZoneOwner(change))
        guard isNewMemberRow, !first.isClean else { return first }

        // A member row this phone has not seen, last saved by someone else than the member (the
        // owner changed their switches, say). The member's own fields are trusted only through the
        // row's device list, and only when the owner vouched for that list (owner-authored
        // `device_ids`): then the joiner rules apply as if the member had saved it.
        let owners = GroupChangeGuard.deviceOwners(group)
        guard let devicesClock = change.clocks[GroupWire.deviceIds],
              owners[devicesClock.device].map(group.isOwner) == true,
              let rowCloudId = Self.text(change.values[GroupWire.cloudId]) else { return first }
        let rowDevices = GroupWire.decodeDeviceIds(change.values[GroupWire.deviceIds])
        let second = GroupChangeGuard.check(change, local: local, group: group, saverCloudId: rowCloudId)
        var refused = first.refused
        for field in first.refused.keys where !GroupWire.addressFields.contains(field) {
            guard let device = change.clocks[field]?.device, rowDevices.contains(device) else { continue }
            if second.refused[field] == nil {
                refused[field] = nil
            } else if field == GroupWire.isRemoved, change.values[field] == .bool(true) {
                refused[field] = nil  // leaving is always allowed
            }
        }
        guard !refused.isEmpty else { return GroupChangeVerdict(accepted: change, refused: [:]) }
        let values = change.values.filter { refused[$0.key] == nil }
        let clocks = change.clocks.filter { refused[$0.key] == nil }
        return GroupChangeVerdict(
            accepted: values.isEmpty ? nil : SyncChange(table: change.table, id: change.id, values: values,
                                                        clocks: clocks, schema: change.schema, savedBy: change.savedBy),
            refused: refused)
    }

    /// Folds an accepted group or member row into the model the next changes are judged with.
    private static func apply(_ row: SyncRowState, table: String, id: String, to group: inout FamilyGroup) {
        switch table {
        case GroupWire.groupsTable:
            if let name = text(row.values["name"]) { group.name = name }
            if let currency = text(row.values["currency"]) { group.currency = currency }
            if let movedTo = text(row.values[GroupWire.movedTo]), !movedTo.isEmpty { group.hasMoved = true }
        case GroupWire.membersTable:
            guard let uid = text(row.values[GroupWire.uid]) else { return }
            var permissions = GroupPermissions.fromJSON(text(row.values[GroupWire.permissions]) ?? "{}")
            permissions.publishesPersonalLedger = row.values[GroupWire.publishes] == .bool(true)
                || row.values[GroupWire.publishes] == .int(1)
            let role = GroupRole(rawValue: text(row.values[GroupWire.role]) ?? "") ?? .member
            var member = GroupMember(
                uid: uid, name: text(row.values["name"]) ?? "", role: role,
                permissions: permissions,
                isRemoved: row.values[GroupWire.isRemoved] == .bool(true) || row.isDeleted,
                deviceIds: GroupWire.decodeDeviceIds(row.values[GroupWire.deviceIds]),
                cloudId: text(row.values[GroupWire.cloudId]))
            if role == .owner, uid != group.ownerUid { member.role = .member }
            if let index = group.members.firstIndex(where: { $0.uid == uid }) {
                group.members[index] = member
            } else {
                group.members.append(member)
            }
        default:
            break
        }
    }

    static func text(_ value: SyncValue?) -> String? {
        if case .text(let s)? = value { return s }
        return nil
    }
}
