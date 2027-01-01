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
)
