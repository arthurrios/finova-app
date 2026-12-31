package com.arthurrios.finova.domain.groups

import java.security.MessageDigest

/*
 * A group of an older Drive folder moves to slot files (iOS `GroupCloudMove.swift`, "Google Drive →
 * Google Drive"). An older folder opens only with whole-Drive access; slot files are chosen once in
 * Google's list.
 *
 * 1. The owner taps "Update the group's sharing". Backup, a last sync of the older folder, new slot
 *    files, opened at once to every member of the older folder. The group row gets the new place
 *    (`moved_to`, an invite) and is sent through the older folder.
 * 2. The owner's phone syncs with the new files and keeps the older folder in step (the "bridge").
 * 3. A member sees a notice, chooses the files, and joins them. Their row says so (`moved_for`).
 * 4. When every active member moved, the bridge stops. Nothing is deleted.
 *
 * An older app version does not know the new files: it keeps the older folder, and the owner's phone
 * carries the changes across.
 */

/** The move fields of the group's own rows (iOS `GroupMoveStore`). */
internal class GroupMoveRows(private val local: GroupLocalSpace) {
    private fun text(groupId: String) = local.groupText(groupId, GroupWire.MOVED_TO)?.takeIf { it.isNotEmpty() }

    /** The slot files the owner moved (or is moving) the group to. */
    fun newFiles(groupId: String): DriveGroupInvite? =
        text(groupId)?.let(DriveGroupInvite::parse)?.takeIf { DriveSlotPlace.parse(it.folderId) != null }

    fun setMovedTo(invite: DriveGroupInvite, groupId: String): Boolean = local.setGroupText(groupId, GroupWire.MOVED_TO, invite.url)

    /** Names one move: a short hash of `moved_to` (the same text as iOS). */
    fun moveTag(groupId: String): String? = text(groupId)?.let {
        MessageDigest.getInstance("SHA-256").digest(it.toByteArray(Charsets.UTF_8)).take(6).joinToString("") { b -> "%02x".format(b) }
    }

    fun isMoved(uid: String, groupId: String): Boolean {
        val tag = moveTag(groupId) ?: return false
        return local.memberText(groupId, uid, GroupWire.MOVED_FOR) == tag
    }

    fun setMoved(uid: String, groupId: String): Boolean =
        moveTag(groupId)?.let { local.setMemberText(groupId, uid, GroupWire.MOVED_FOR, it) } ?: false

    fun everyoneMoved(groupId: String): Boolean {
        val active = local.loadMembers(groupId).filter { !it.isRemoved }
        return active.isNotEmpty() && active.all { isMoved(it.uid, groupId) }
    }

    /** This member's phone still syncs with the older folder of a group that moved: where to go. */
    fun memberStep(groupId: String, account: String): DriveGroupInvite? {
        val zone = local.zone(groupId, account) ?: return null
        if (!zone.isOlderDrive || zone.ownedHere || local.load(groupId)?.activeMember(account) == null) return null
        return newFiles(groupId)
    }
}

/** The owner's older folder of a group that moved, kept in step until all moved (this phone's notes). */
internal class GroupMoveBridges(private val local: GroupLocalSpace, private val account: String) {
    private val prefix = "group_moved_from:$account:"
    private fun sharedKey(groupId: String, uid: String) = "group_move_shared:$account:$groupId:$uid"

    fun all(): List<GroupZoneTarget> = local.stateKeys(prefix).mapNotNull { key ->
        local.state(key)?.let { GroupZoneTarget(key.removePrefix(prefix), it) }
    }

    fun bridge(groupId: String): GroupZoneTarget? = local.state(prefix + groupId)?.let { GroupZoneTarget(groupId, it) }

    fun register(older: GroupZoneTarget) = local.setState(prefix + older.groupId, older.zoneOwner)

    fun end(groupId: String) {
        local.setState(prefix + groupId, null)
        local.stateKeys(sharedKey(groupId, "")).forEach { local.setState(it, null) }
        local.forgetBridge(groupId, account)
    }

    /** The new files are open to this member's Google account (its id). */
    fun sharedWith(groupId: String, uid: String): String? = local.state(sharedKey(groupId, uid))
    fun noteShared(groupId: String, uid: String, id: String) = local.setState(sharedKey(groupId, uid), id)
}

/** While a group is copied to a new place, the copy is not news: no alerts until one run is done. */
internal object GroupCopying {
    private fun key(groupId: String, account: String) = "group_copying:$account:$groupId"
    fun start(local: GroupLocalSpace, groupId: String, account: String) = local.setState(key(groupId, account), "1")
    fun isOn(local: GroupLocalSpace, groupId: String, account: String) = local.state(key(groupId, account)) != null
    fun end(local: GroupLocalSpace, groupId: String, account: String) = local.setState(key(groupId, account), null)
}
