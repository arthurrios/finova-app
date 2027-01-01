package com.arthurrios.finova.data.db

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey

/**
 * Family group tables (2.0, Room version 12). Same names and columns as the iOS `FamilyGroups` and
 * `FamilyGroupMembers` tables (`DBHelper.createFamilyGroupTables`), without `user_id` (one database
 * per account here). One row per group and one per member, synced only in the group's own space
 * (wire `groups` / `group_members`). `shared_group_id` is the group id on both, so the group
 * space's row filter works as on every other group table. Times are epoch seconds, as on iOS.
 */
@Entity(tableName = "FamilyGroups")
data class FamilyGroupEntity(
    @PrimaryKey val uuid: String,
    val name: String? = null,
    val currency: String? = null,
    @ColumnInfo(name = "owner_uid") val ownerUid: String? = null,
    @ColumnInfo(name = "created_at") val createdAt: Long? = null,
    @ColumnInfo(name = "is_deleted", defaultValue = "0") val isDeleted: Boolean = false,
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Where the group lives: the CloudKit zone owner, or `drive|<folderId>|<owner>` (iOS `GroupZoneTarget`). Local only. */
    @ColumnInfo(name = "ck_zone_owner") val ckZoneOwner: String? = null,
    /** The owner's adjusted balance of the group, in cents. */
    @ColumnInfo(name = "balance_offset") val balanceOffset: Long? = null,
    /** The Drive invite after an iCloud → Drive move (iOS `GroupCloudMove`). */
    @ColumnInfo(name = "moved_to") val movedTo: String? = null,
    /** The group's notice key: 32 random bytes, base64. Owner only (`GroupNoticeData.ensureNoticeKey`). */
    @ColumnInfo(name = "notice_key") val noticeKey: String? = null,
    /** Only in a limited person's own space: what the owner's phone worked out for them (`FamilyPartView` JSON). */
    @ColumnInfo(name = "part_view") val partView: String? = null,
    /** The owner's "who sees this" choices, JSON. Never in a limited person's space. */
    @ColumnInfo(name = "family_visibility") val familyVisibility: String? = null,
    /** An iCloud group that is also kept in Google Drive: the Drive place, never the key. */
    @ColumnInfo(name = "also_in") val alsoIn: String? = null,
)

@Entity(tableName = "FamilyGroupMembers", indices = [Index(value = ["shared_group_id"], name = "idx_family_group_members_group")])
data class FamilyGroupMemberEntity(
    /** `GroupWire.memberRowUuid(groupId, uid)`. */
    @PrimaryKey val uuid: String,
    val uid: String? = null,
    val name: String? = null,
    /** owner / member. */
    val role: String? = null,
    /** `GroupPermissions` as JSON. */
    val permissions: String? = null,
    /** Transparent Mode: the member publishes copies of their personal rows. iOS sends it as a number. */
    @ColumnInfo(defaultValue = "0") val publishes: Long = 0,
    /** JSON list of the member's sync device ids. */
    @ColumnInfo(name = "device_ids") val deviceIds: String? = null,
    /** The member's cloud id (Drive: `about.user.permissionId`). */
    @ColumnInfo(name = "cloud_id") val cloudId: String? = null,
    @ColumnInfo(name = "is_removed", defaultValue = "0") val isRemoved: Boolean = false,
    @ColumnInfo(name = "joined_at") val joinedAt: Long? = null,
    @ColumnInfo(name = "is_deleted", defaultValue = "0") val isDeleted: Boolean = false,
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    @ColumnInfo(name = "move_account") val moveAccount: String? = null,
    @ColumnInfo(name = "moved_for") val movedFor: String? = null,
    /** JSON `{sync device id: push address}`, written by the member (`GroupNoticeData.setMyToken`). */
    @ColumnInfo(name = "push_tokens") val pushTokens: String? = null,
    /** JSON of each phone's public signing key, raw 64 bytes base64 (`GroupDeviceKeys`). */
    @ColumnInfo(name = "device_keys") val deviceKeys: String? = null,
    /** The member's small profile photo, JPEG as base64 (version 15, `GroupMemberPhotos`). */
    val photo: String? = null,
    /** What this person sees and may do (`FamilyAccess` JSON). Null: everything, as before. */
    val access: String? = null,
    /** This person's own space (`FamilyPlace` JSON). */
    val place: String? = null,
    /** Money asked for and answers to waiting transfers (`FamilyNotes` JSON), written by the member. */
    @ColumnInfo(name = "family_notes") val familyNotes: String? = null,
    /** What an adult with their own money shows the owner, JSON. */
    @ColumnInfo(name = "family_share") val familyShare: String? = null,
)
