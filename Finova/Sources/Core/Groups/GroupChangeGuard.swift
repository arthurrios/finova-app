//
//  GroupChangeGuard.swift
//  Finova
//
//  Enforcement layer 2 of family groups (docs/family-groups-plan.md 9.3 A, Arthur 2026-12-10):
//  there is no server, so EVERY phone checks every change that comes into a group space before it
//  merges it. A field change the maker was not allowed to make is not applied; on the owner's
//  phones the caller puts the old value back (`ownerRestores`).
//
//  Who made a field change: every field clock ends with the device id of the phone that made it,
//  and each member row lists that member's device ids. A device id joins a member row only in a
//  save the CLOUD stamped with that member's identity (`saverCloudId`: the CloudKit user record
//  name of the saver, or the Google account that owns the Drive file). A changed app can still
//  fake a device id on data fields, so View only (read-only in the share) is the only hard
//  guarantee; backups and Recently deleted stay the safety net.
//
//  Pure code. Only fields that are NEWER than this phone's copy are judged: a whole CloudKit row
//  brings every field back each time, and old fields are not changes.
//
//  Known limit, on purpose: a member's offline edits that arrive after the member was removed are
//  refused (the member is no longer active). Nothing is lost on the member's own phone.
//

import Foundation

/// Wire names of the group space's own tables (docs/family-groups-plan.md).
enum GroupWire {
    static let groupsTable = "groups"
    static let membersTable = "group_members"

    static let createdBy = "created_by_uid"
    // groups
    static let ownerUid = "owner_uid"
    // group_members
    static let uid = "uid"
    static let role = "role"
    static let permissions = "permissions"
    static let publishes = "publishes"
    static let deviceIds = "device_ids"
    static let cloudId = "cloud_id"
    static let isRemoved = "is_removed"
    // Moving a group from iCloud to Google Drive (`GroupCloudMove`)
    static let movedTo = "moved_to"
    static let moveAccount = "move_account"
    static let movedFor = "moved_for"
    /// Group row: the Drive files of a group that is in iCloud and in Google Drive (`GroupDriveCopy`).
    static let alsoIn = "also_in"
    // End-to-end encrypted group notices (`GroupNoticeData`)
    static let noticeKey = "notice_key"
    static let pushTokens = "push_tokens"
    /// JSON {sync device id: public signing key, base64} of that member's phones (`GroupDeviceKeys`).
    static let deviceKeys = "device_keys"
    /// The member's small profile photo: a JPEG as base64 text (`GroupMemberPhotos`).
    static let photo = "photo"
    // Private family sharing (`FamilyParts`)
    /// Member row: what this person sees and may do (`FamilyAccess`), set by the owner.
    static let access = "access"
    /// Member row: the zone this person's phone must use (`FamilyPlace`), set by the owner's phone.
    static let place = "place"
    /// Group row of a person's part: amounts worked out on the owner's phone (`FamilyPartView`).
    static let partView = "part_view"
    /// Group row: single expenses shown to or hidden from a person. Never in a part.
    static let visibility = "family_visibility"
    /// Member row: money asked for and answers to money sent (`FamilyNotes`), written by the member.
    static let notes = "family_notes"
    /// Member row in a person's own part only: what they let the owner see of their Personal (`FamilyShared`).
    static let share = "family_share"
    /// Transaction: one side of a transfer between a Personal and the group (`FamilyTransferLink`).
    static let transfer = "family_transfer"
    /// Fields that decide where a member's alerts go and which phone may ask for them. The cloud
    /// must prove the save: the member themself or the group's owner (`GroupChangeGuard`).
    static let addressFields: Set<String> = [pushTokens, deviceKeys]

    /// Fields of a member's own row that the member may change themself.
    static let selfEditable: Set<String> = ["name", publishes, deviceIds, moveAccount, movedFor, pushTokens, deviceKeys, photo, notes]

    static func memberRowUuid(groupId: String, uid: String) -> String {
        DeterministicIdentity.v5("groupmember|\(groupId)|\(uid)")
    }

    static func decodeDeviceIds(_ value: SyncValue?) -> Set<String> {
        guard case .text(let json)? = value,
              let ids = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return [] }
        return Set(ids)
    }

    static func encodeDeviceIds(_ ids: Set<String>) -> SyncValue {
        let data = (try? JSONEncoder().encode(ids.sorted())) ?? Data("[]".utf8)
        return .text(String(data: data, encoding: .utf8) ?? "[]")
    }

    /// The kind of data a synced table holds, for the permission switches. Nil = no switch covers
    /// it: only the owner may change it.
    static func kind(forTable table: String) -> GroupDataKind? {
        switch table {
        case "transactions", "wallet_entries", "categories": return .transactions
        case "budgets", "budget_allocations", "currency_budgets", "currency_budget_allocations": return .budgets
        case "credit_cards", "credit_card_statements": return .cards
        default: return nil
        }
    }
}

enum GroupChangeRefusal: Equatable {
    case unknownDevice
    case notAllowed(GroupDenial)
    /// `created_by_uid` must name the maker on a new row and never changes after.
    case makerMismatch
    /// The field is fixed after the row exists (owner, role, cloud identity, member uid).
    case fixedField
    /// A device id was added in a save the cloud did not stamp with that member's identity.
    case unverifiedDevice
}

struct GroupChangeVerdict: Equatable {
    /// The change with only the fields that may be merged. Nil when nothing is left.
    let accepted: SyncChange?
    let refused: [String: GroupChangeRefusal]

    var isClean: Bool { refused.isEmpty }
}

enum GroupChangeGuard {

    /// Checks one inbound change of a group space.
    /// - Parameters:
    ///   - local: this phone's copy of the row, nil when it has none.
    ///   - saverCloudId: the identity the cloud stamped on this save, when the transport has it.
    ///   - savedByZoneOwner: the cloud stamped this save with the group owner's identity.
    static func check(_ change: SyncChange, local: SyncRowState?, group: FamilyGroup,
                      saverCloudId: String?, savedByZoneOwner: Bool = false) -> GroupChangeVerdict {
        let newer = change.values.keys.filter { field in
            guard let clock = change.clocks[field] else { return false }
            guard let mine = local?.clocks[field] else { return true }
            return clock > mine
        }
        guard !newer.isEmpty else { return GroupChangeVerdict(accepted: change, refused: [:]) }

        let owners = deviceOwners(group)
        let isNewRow = local.map { $0.values.isEmpty } ?? true
        var refused: [String: GroupChangeRefusal] = [:]

        // Member rows: a member may register a new phone in their own row. The phone is not known
        // yet, so the cloud's stamp must prove the save came from that member.
        if change.table == GroupWire.membersTable {
            refused = checkMemberRow(change, newer: Set(newer), local: local, isNewRow: isNewRow,
                                     group: group, owners: owners, saverCloudId: saverCloudId,
                                     savedByZoneOwner: savedByZoneOwner)
        } else {
            for field in newer {
                guard let device = change.clocks[field]?.device, let author = owners[device] else {
                    refused[field] = .unknownDevice
                    continue
                }
                if let refusal = checkDataField(field, change: change, local: local, isNewRow: isNewRow,
                                                author: author, group: group, owners: owners) {
                    refused[field] = refusal
                }
            }
            // A new row stands or falls with its maker field: without it no field is kept.
            if isNewRow, let makerRefusal = refused[GroupWire.createdBy] {
                for field in newer where refused[field] == nil { refused[field] = makerRefusal }
            }
        }
        return verdict(change, refused: refused)
    }

    /// On the owner's phones a refused field is put back: the caller keeps its local value and
    /// sends it again with a new clock, so every phone ends with the allowed value.
    static func ownerRestores(me: String, group: FamilyGroup) -> Bool {
        group.isOwner(me)
    }

    // MARK: - Data rows

    private static func checkDataField(_ field: String, change: SyncChange, local: SyncRowState?,
                                       isNewRow: Bool, author: String, group: FamilyGroup,
                                       owners: [String: String]) -> GroupChangeRefusal? {
        let localMaker = text(local?.values[GroupWire.createdBy])

        if change.table == GroupWire.groupsTable {
            // Group name, currency: owner only. The owner never changes.
            if field == GroupWire.ownerUid {
                guard isNewRow, text(change.values[field]) == group.ownerUid, author == group.ownerUid
                else { return .fixedField }
                return nil
            }
            return group.isOwner(author) ? nil : .notAllowed(.onlyOwner)
        }

        // "I deleted N rows" notes: any active member writes their own, nobody changes another's.
        if change.table == DeleteAct.wire {
            let maker = isNewRow ? text(change.values[GroupWire.createdBy]) : localMaker
            guard maker == author, group.activeMember(author) != nil else { return .makerMismatch }
            return nil
        }

        guard let kind = GroupWire.kind(forTable: change.table) else {
            return group.isOwner(author) ? nil : .notAllowed(.onlyOwner)
        }

        if field == GroupWire.createdBy {
            guard isNewRow, text(change.values[field]) == author else { return .makerMismatch }
            return nil
        }

        let action: GroupAction
        if isNewRow {
            // The whole new row stands or falls with its maker field.
            guard let maker = text(change.values[GroupWire.createdBy]) else { return .makerMismatch }
            if maker == author {
                action = .create(kind)
            } else {
                // CloudKit keeps one merged record per row. A phone that was offline can get the
                // maker's new row and another member's later edit in one pull. That field is the other
                // member's edit of the maker's row, if the maker field is signed by the maker.
                guard let makerDevice = change.clocks[GroupWire.createdBy]?.device, owners[makerDevice] == maker
                else { return .makerMismatch }
                action = field == syncDeletedField ? .delete(kind, createdBy: maker) : .edit(kind, createdBy: maker)
            }
        } else if field == syncDeletedField {
            // Delete and bring back both need the delete switch.
            action = .delete(kind, createdBy: localMaker)
        } else {
            action = .edit(kind, createdBy: localMaker)
        }
        // The maker's own hydration is not known here; it is checked on the maker's phone.
        let decision = GroupRules.decide(action, me: author, in: group, hydrated: true)
        if case .denied(let denial) = decision { return .notAllowed(denial) }
        return nil
    }

    // MARK: - Member rows

    private static func checkMemberRow(_ change: SyncChange, newer: Set<String>, local: SyncRowState?,
                                       isNewRow: Bool, group: FamilyGroup, owners: [String: String],
                                       saverCloudId: String?, savedByZoneOwner: Bool) -> [String: GroupChangeRefusal] {
        var refused: [String: GroupChangeRefusal] = [:]
        let rowUid = text(change.values[GroupWire.uid]) ?? text(local?.values[GroupWire.uid])
        let rowCloudId = text(local?.values[GroupWire.cloudId]) ?? (isNewRow ? text(change.values[GroupWire.cloudId]) : nil)
        // The cloud proves who saved this row. A new row sets the cloud id to that proof.
        let savedByRowMember = saverCloudId != nil && saverCloudId == rowCloudId

        for field in newer {
            let author = change.clocks[field].flatMap { owners[$0.device] }

            if isNewRow {
                if GroupWire.addressFields.contains(field), !(savedByRowMember || savedByZoneOwner) {
                    refused[field] = .unverifiedDevice
                    continue
                }
                refused[field] = newMemberRowRefusal(field, change: change, rowUid: rowUid,
                                                     author: author, group: group,
                                                     savedByRowMember: savedByRowMember)
                continue
            }

            if field == GroupWire.deviceIds {
                // A new phone of the member adds itself: its id is not known yet, so the cloud's
                // stamp must prove the save is the member's, and it may only add.
                // A known phone of the member, or the owner (a lost phone), may change the list.
                let before = GroupWire.decodeDeviceIds(local?.values[field])
                let after = GroupWire.decodeDeviceIds(change.values[field])
                // The owner's row names their iCloud identity also in the group's Drive copy
                // (`GroupDriveCopy`): there Google's stamp of the files' owner proves it.
                let savedByOwner = savedByZoneOwner && rowUid == group.ownerUid
                let newPhone = (savedByRowMember || savedByOwner) && before.isSubset(of: after)
                let knownPhone = author != nil && (author == rowUid || group.isOwner(author!))
                if !newPhone && !knownPhone {
                    refused[field] = author == nil ? .unverifiedDevice : .notAllowed(.noPermission)
                }
                continue
            }

            // Where alerts go: a phone's device id can be faked on a field clock, so the cloud's own
            // stamp must show the member themself or the owner saved it (a member's changed app
            // can not move another member's alerts, threat model in `GroupDeviceKeys`).
            if GroupWire.addressFields.contains(field), !(savedByRowMember || savedByZoneOwner) {
                refused[field] = .unverifiedDevice
                continue
            }
            guard let author else { refused[field] = .unknownDevice; continue }
            if [GroupWire.uid, GroupWire.role].contains(field) {
                refused[field] = .fixedField
            } else if field == GroupWire.cloudId {
                // The member's cloud identity is fixed, except that the owner sets each member's
                // Google account once the group row says it moved to Google Drive (`GroupCloudMove`).
                if !group.isOwner(author) || !group.hasMoved { refused[field] = .fixedField }
            } else if group.isOwner(author) {
                if field == GroupWire.isRemoved, rowUid == group.ownerUid { refused[field] = .notAllowed(.ownerCanNotLeave) }
            } else if field == GroupWire.isRemoved {
                let removing = change.values[field] == .bool(true)
                let action: GroupAction = rowUid == author ? .leave : .removeMember(uid: rowUid ?? "")
                if !removing || !GroupRules.decide(action, me: author, in: group, hydrated: true).isAllowed {
                    refused[field] = .notAllowed(.noPermission)
                }
            } else if !(rowUid == author && GroupWire.selfEditable.contains(field)) {
                // Permissions are the owner's; anything else on another member's row too.
                refused[field] = .notAllowed(.onlyOwner)
            }
        }
        return refused
    }

    /// A new member row is a member joining. The cloud must prove the saver is that member, the
    /// role is member, and the permissions are the default (the owner sets them after).
    /// The owner may also write member rows (the owner's own row at creation, for example).
    private static func newMemberRowRefusal(_ field: String, change: SyncChange, rowUid: String?,
                                            author: String?, group: FamilyGroup,
                                            savedByRowMember: Bool) -> GroupChangeRefusal? {
        if let author, group.isOwner(author) { return nil }
        guard savedByRowMember, rowUid != nil else { return .unverifiedDevice }
        if rowUid == group.ownerUid { return .fixedField }
        switch field {
        case GroupWire.role:
            return change.values[field] == .text(GroupRole.member.rawValue) ? nil : .fixedField
        case GroupWire.permissions:
            guard let json = text(change.values[field]) else { return .notAllowed(.onlyOwner) }
            return GroupPermissions.fromJSON(json) == .memberDefault ? nil : .notAllowed(.onlyOwner)
        case GroupWire.isRemoved:
            return change.values[field] == .bool(false) ? nil : .notAllowed(.noPermission)
        default:
            return nil
        }
    }

    // MARK: - Helpers

    /// Device id → member uid, for active members only.
    static func deviceOwners(_ group: FamilyGroup) -> [String: String] {
        var owners: [String: String] = [:]
        for member in group.activeMembers {
            for device in member.deviceIds { owners[device] = member.uid }
        }
        return owners
    }

    private static func verdict(_ change: SyncChange, refused: [String: GroupChangeRefusal]) -> GroupChangeVerdict {
        guard !refused.isEmpty else { return GroupChangeVerdict(accepted: change, refused: [:]) }
        let values = change.values.filter { refused[$0.key] == nil }
        let clocks = change.clocks.filter { refused[$0.key] == nil }
        let accepted = values.isEmpty ? nil
            : SyncChange(table: change.table, id: change.id, values: values, clocks: clocks, schema: change.schema)
        return GroupChangeVerdict(accepted: accepted, refused: refused)
    }

    private static func text(_ value: SyncValue?) -> String? {
        if case .text(let s)? = value { return s }
        return nil
    }
}
