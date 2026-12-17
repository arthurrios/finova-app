package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import java.util.UUID

/**
 * The local model of a family group (Nituva 2.0). Port of the pure parts of iOS `FamilyGroup.swift`:
 * no database, no cloud.
 *
 * A group is a sync SPACE, like the personal space: the same tables, the same per-field merge. The
 * difference is that several Nituva logins read and write it. Group rows carry `shared_group_id` =
 * the group id; personal rows have it NULL.
 */

enum class GroupRole(val wire: String) {
    OWNER("owner"),
    MEMBER("member");

    companion object {
        fun of(wire: String?): GroupRole? = entries.firstOrNull { it.wire == wire }
    }
}

data class GroupMember(
    /** The member's Nituva login (Firebase uid). The identity everywhere in groups. */
    val uid: String,
    val name: String,
    val role: GroupRole = GroupRole.MEMBER,
    val permissions: GroupPermissions = GroupPermissions.memberDefault,
    /** Epoch milliseconds (iOS `joinedAt: Date`). */
    val joinedAtMillis: Long = System.currentTimeMillis(),
    /** Removed by the owner, or left. A removed member may do nothing in the group. */
    val isRemoved: Boolean = false,
    /**
     * The sync device ids of this member's phones (the last part of every field clock they make).
     * Every phone uses them to know who made each incoming field change ([GroupChangeGuard]).
     */
    val deviceIds: Set<String> = emptySet(),
    /**
     * The identity the cloud itself stamps on what this member saves: the Google account
     * (`permissionId`) of the member's Drive files, or the CloudKit user record name. A changed app
     * can not fake it. Set when the member row is first saved, and checked when a device id is added.
     */
    val cloudId: String? = null,
) {
    /**
     * iOS `GroupCloudKitService.isViewOnly`: no switch on, Transparent Mode aside. Lives here on
     * Android because there is no CloudKit service.
     */
    val isViewOnly: Boolean get() = permissions.copy(publishesPersonalLedger = false) == GroupPermissions.viewOnly

    companion object {
        /** Name shown for a member who left, was removed or deleted their account. */
        const val FORMER_MEMBER_KEY = "groups.member.former"

        /**
         * The iOS `GroupMember.init`: an owner always gets Full access, whatever [permissions] says.
         * The data class constructor does not do this (Kotlin can not change a constructor value).
         */
        fun create(
            uid: String,
            name: String,
            role: GroupRole = GroupRole.MEMBER,
            permissions: GroupPermissions = GroupPermissions.memberDefault,
            joinedAtMillis: Long = System.currentTimeMillis(),
            isRemoved: Boolean = false,
            deviceIds: Set<String> = emptySet(),
            cloudId: String? = null,
        ) = GroupMember(
            uid, name, role, if (role == GroupRole.OWNER) GroupPermissions.fullAccess else permissions,
            joinedAtMillis, isRemoved, deviceIds, cloudId,
        )
    }
}

data class FamilyGroup(
    val id: String,
    val name: String,
    /**
     * The login that made the group. Fixed for the life of the group: the group data lives in this
     * login's cloud space (Drive folder or iCloud zone).
     */
    val ownerUid: String,
    val currency: String,
    val members: List<GroupMember>,
    /** Epoch milliseconds (iOS `createdAt: Date`). */
    val createdAtMillis: Long,
    /**
     * The owner moved the group to Google Drive (`moved_to` on the group row, `GroupCloudMove`).
     * Only then may the owner change a member's cloud identity ([GroupChangeGuard]).
     */
    val hasMoved: Boolean = false,
) {
    /** The iOS `FamilyGroup.init`: a new group holds its owner as the only member. */
    constructor(
        id: String = UUID.randomUUID().toString().uppercase(),
        name: String,
        ownerUid: String,
        ownerName: String,
        currency: String = "BRL",
        createdAtMillis: Long = System.currentTimeMillis(),
    ) : this(
        id, name, ownerUid, currency,
        listOf(GroupMember.create(ownerUid, ownerName, GroupRole.OWNER, joinedAtMillis = createdAtMillis)),
        createdAtMillis,
    )

    fun isOwner(uid: String?): Boolean = uid == ownerUid

    /** The member row of this login, if it is an active member. */
    fun activeMember(uid: String?): GroupMember? = members.firstOrNull { it.uid == uid && !it.isRemoved }

    val activeMembers: List<GroupMember> get() = members.filter { !it.isRemoved }
}

/** Identity of rows in a group space. */
object GroupIdentity {
    /**
     * A Transparent Mode copy of a personal row. Derived, so publishing the same row twice (or from
     * two devices of the same member) makes one copy, and the copy never has the personal row's uuid.
     */
    fun publishedCopyUuid(groupId: String, personalUuid: String): String =
        DeterministicIdentity.v5("publish|$groupId|$personalUuid")

    /**
     * Built-in categories (`builtin.<key>`) are on every device already. They are never sent in a
     * group space, so the same uuid never lives in two spaces.
     */
    fun isSentInGroupSpace(table: String, uuid: String): Boolean = !(table == "categories" && uuid.startsWith("builtin."))
}

/** What one group sync run changed on this phone (iOS `GroupRunChanges` in `GroupSyncController`). */
data class GroupRunChanges(
    val groupId: String,
    /** The login this run synced for (this phone's user). */
    val account: String = "",
    val changed: Set<SyncRowKey>,
    /** Member uid of the maker of each accepted change, where known. */
    val makers: Map<SyncRowKey, String>,
    /** True for the run that did the group's first full pull on this device (no notices then). */
    val wasFirstPull: Boolean,
    /** Each changed row before the run (a null value = no row yet) and after it. Empty on a first pull. */
    val before: Map<SyncRowKey, SyncRowState?> = emptyMap(),
    val after: Map<SyncRowKey, SyncRowState> = emptyMap(),
)
