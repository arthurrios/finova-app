//
//  FamilyGroup.swift
//  Finova
//
//  The local model of a family group (Nituva 2.0). Pure values: no database, no cloud.
//
//  A group is a sync SPACE, like the personal space: the same tables, the same per-field merge.
//  The difference is that several Nituva logins read and write it. Group rows carry
//  `shared_group_id` = the group id; personal rows have it NULL.
//

import Foundation

enum GroupRole: String, Codable, Equatable {
    case owner
    case member
}

struct GroupMember: Equatable {
    /// The member's Nituva login (Firebase uid). The identity everywhere in groups.
    let uid: String
    var name: String
    var role: GroupRole
    var permissions: GroupPermissions
    let joinedAt: Date
    /// Removed by the owner, or left. A removed member may do nothing in the group.
    var isRemoved: Bool
    /// The sync device ids of this member's phones (the last part of every field clock they make).
    /// Every phone uses them to know who made each incoming field change (`GroupChangeGuard`).
    var deviceIds: Set<String>
    /// The identity the cloud itself stamps on what this member saves: the CloudKit user record
    /// name, or the Google account of the member's Drive files. A changed app can not fake it.
    /// Set when the member row is first saved, and checked when a device id is added.
    var cloudId: String?

    /// Name shown for a member who left, was removed or deleted their account (Arthur, 2026-12-10:
    /// their group rows stay).
    static let formerMemberKey = "groups.member.former"

    init(uid: String, name: String, role: GroupRole = .member,
         permissions: GroupPermissions = .memberDefault,
         joinedAt: Date = Date(), isRemoved: Bool = false,
         deviceIds: Set<String> = [], cloudId: String? = nil) {
        self.uid = uid
        self.name = name
        self.role = role
        self.permissions = role == .owner ? .fullAccess : permissions
        self.joinedAt = joinedAt
        self.isRemoved = isRemoved
        self.deviceIds = deviceIds
        self.cloudId = cloudId
    }
}

struct FamilyGroup: Equatable {
    let id: String
    var name: String
    /// The login that made the group. Fixed for the life of the group: the group data lives in
    /// this login's cloud space (iCloud zone or Drive folder).
    let ownerUid: String
    var currency: String
    var members: [GroupMember]
    let createdAt: Date
    /// The owner moved the group to Google Drive (`moved_to` on the group row, `GroupCloudMove`).
    /// Only then may the owner change a member's cloud identity (`GroupChangeGuard`).
    var movedToDrive = false

    init(id: String = UUID().uuidString, name: String, ownerUid: String, ownerName: String,
         currency: String = "BRL", createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.ownerUid = ownerUid
        self.currency = currency
        self.createdAt = createdAt
        members = [GroupMember(uid: ownerUid, name: ownerName, role: .owner, joinedAt: createdAt)]
    }

    func isOwner(_ uid: String) -> Bool { uid == ownerUid }

    /// The member row of this login, if it is an active member.
    func activeMember(_ uid: String) -> GroupMember? {
        members.first { $0.uid == uid && !$0.isRemoved }
    }

    var activeMembers: [GroupMember] { members.filter { !$0.isRemoved } }
}

/// Where a sync run reads and writes: the personal space of a login, or one group.
enum SyncSpace: Hashable {
    case personal
    case group(String)

    var groupId: String? {
        if case .group(let id) = self { return id }
        return nil
    }

    /// Suffix for per-space sync state keys (first full pull, pull token). The personal space
    /// keeps the keys it has today (no suffix), so no state of an existing install moves.
    var stateSuffix: String {
        switch self {
        case .personal: return ""
        case .group(let id): return ":group:\(id)"
        }
    }

    /// The CloudKit zone of the space. Record names are unique only inside a zone, so every
    /// lookup uses zone + name.
    var cloudKitZoneName: String {
        switch self {
        case .personal: return SyncCloudRecordFormat.zoneName
        case .group(let id): return "Group-\(id)"
        }
    }

    /// Synced tables of a group space (docs/family-groups-build.md "Tables in a group space").
    /// A group has its own wallets (Arthur, 2026-12-13) and its own custom categories (copies with
    /// the same key, `GroupCategoryCopies`). Settings stay personal.
    static let groupTables: Set<String> = [
        "transactions", "budgets", "budget_allocations", "credit_cards", "credit_card_statements",
        "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations", "categories",
        GroupWire.groupsTable, GroupWire.membersTable, DeleteAct.wire,
    ]

    /// Tables only a group space has. Never in the personal space.
    static let groupOnlyTables: Set<String> = [GroupWire.groupsTable, GroupWire.membersTable]

    /// The synced tables this space reads, writes and sends.
    func includes(table wire: String) -> Bool {
        switch self {
        case .personal: return !Self.groupOnlyTables.contains(wire)
        case .group: return Self.groupTables.contains(wire)
        }
    }

    /// Tag of this space's sent marks (`SyncSent.place`). Personal keeps the bare place name, so
    /// no mark of an existing install moves.
    func sentTag(_ place: SyncPlace) -> String {
        switch self {
        case .personal: return place.rawValue
        case .group(let id): return "\(place.rawValue):group:\(id)"
        }
    }

    /// The space a CloudKit zone belongs to, or nil for a zone that is not ours.
    init?(cloudKitZoneName: String) {
        if cloudKitZoneName == SyncCloudRecordFormat.zoneName {
            self = .personal
        } else if cloudKitZoneName.hasPrefix("Group-"), cloudKitZoneName.count > "Group-".count {
            self = .group(String(cloudKitZoneName.dropFirst("Group-".count)))
        } else {
            return nil
        }
    }
}

/// Identity of rows in a group space.
enum GroupIdentity {
    /// A Transparent Mode copy of a personal row. Derived, so publishing the same row twice (or
    /// from two devices of the same member) makes one copy, and the copy never has the personal
    /// row's uuid: every uuid on a device stays unique across spaces.
    static func publishedCopyUuid(groupId: String, personalUuid: String) -> String {
        DeterministicIdentity.v5("publish|\(groupId)|\(personalUuid)")
    }

    /// Built-in categories (`builtin.<key>`) are on every device already. They are never sent in a
    /// group space, so the same uuid never lives in two spaces.
    static func isSentInGroupSpace(table: String, uuid: String) -> Bool {
        !(table == "categories" && uuid.hasPrefix("builtin."))
    }
}
