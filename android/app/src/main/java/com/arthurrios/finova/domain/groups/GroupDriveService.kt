package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSeqStore
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRunReport
import com.arthurrios.finova.domain.sync.SyncSession

/*
 * Family groups on Google Drive, at the service level. Port of the iOS `GroupDriveService.swift`
 * (create, invite, join, folder permissions, leave, delete, account deletion) and of the core of
 * `GroupSyncController.run` (one group run).
 *
 * The same rules as iOS: `GroupRules` first, the ownership gate to own, a full pull before the member
 * row on join, and leave/remove/delete take the group off THIS device only (backup first, no
 * tombstones). Only "delete group" deletes in the cloud (the owner trashes the folder).
 * Every function waits for Google: call it off the main thread.
 */

/**
 * The local side of the groups of one device: iOS `GroupSpaceStore` + `GroupLocalStore`. The app uses
 * the Room tables (`RoomGroupLocalSpace`); tests use memory.
 */
interface GroupLocalSpace {
    /** This install's sync device id (8 hex digits). */
    val deviceId: String

    /** A group and its members (removed members too, deleted rows not). Null when the row is missing. */
    fun load(groupId: String): FamilyGroup?
    fun loadMembers(groupId: String): List<GroupMember>
    /** Saves the group row and every member row (local edits: they get clocks and are sent). */
    fun save(group: FamilyGroup, account: String, zoneOwner: String? = null): Boolean
    fun saveMember(member: GroupMember, groupId: String, account: String): Boolean

    /** Where a group of this login syncs. Written at create and join, before its rows exist. */
    fun registerZone(target: GroupZoneTarget, account: String)
    fun zone(groupId: String, account: String): GroupZoneTarget?
    fun registeredZones(account: String): List<GroupZoneTarget>

    /** The sync store of the group's space. */
    fun syncStore(groupId: String, account: String): SyncLocalStore
    /** New clocks (same values) for [fields] of a row, so they are sent again and win. */
    fun restamp(key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator)
    /** The next run reads the group's space from the start. */
    fun forgetPullPosition(groupId: String, account: String)

    /**
     * Removes one group's rows from this device only: no delete clocks, nothing sent. Takes a backup
     * first (throws when it fails). Returns the removed rows.
     */
    fun removeGroupLocally(groupId: String, account: String, backup: (String) -> Boolean, reason: String): Set<SyncRowKey>
    /** Marks deleted (sent) every Transparent Mode copy this login published into the group. */
    fun tombstonePublishedCopies(groupId: String, account: String): Int

    // Fields of encrypted notices (iOS `GroupNoticeData` reads and writes them with plain SQL): a
    // write is a local edit, so the clock triggers stamp it and the next group run sends it.

    /** A text column of the group row ([GroupWire.NOTICE_KEY]). Null for no row or no value. */
    fun groupText(groupId: String, column: String): String?
    /** True when the value changed. */
    fun setGroupText(groupId: String, column: String, value: String?): Boolean
    /** A text column of a member row ([GroupWire.PUSH_TOKENS], [GroupWire.DEVICE_KEYS]). */
    fun memberText(groupId: String, uid: String, column: String): String?
    fun setMemberText(groupId: String, uid: String, column: String, value: String?): Boolean

    /** This phone's own notes (the SyncState table; never synced). */
    fun state(key: String): String?
    fun setState(key: String, value: String?)
    fun stateKeys(prefix: String): List<String>
}

fun GroupLocalSpace.isHydrated(groupId: String, account: String): Boolean = syncStore(groupId, account).firstPullDone

/** The wake-up relay (plan step 7). Until it is ported, [NONE]. */
interface GroupWakeRelaying {
    fun createGroup(groupId: String, joinHash: String) {}
    fun joinGroup(groupId: String, joinSecret: String) {}
    fun leaveGroup(groupId: String) {}
    fun removeMember(groupId: String, uid: String) {}
    fun rotateJoinSecret(groupId: String, joinHash: String) {}
    fun deleteGroup(groupId: String) {}
    fun groupChanged(groupId: String) {}

    companion object {
        val NONE = object : GroupWakeRelaying {}
    }
}

/** The relay of encrypted group notices: a deleted group's entry goes (iOS `GroupNoticeSending.deleteOwner`). */
fun interface GroupNoticeOwnerDelete {
    fun deleteOwner(groupId: String)

    companion object {
        val NONE = GroupNoticeOwnerDelete {}
    }
}

sealed class GroupServiceException(message: String) : Exception(message) {
    class UnknownGroup : GroupServiceException("This group is not on this phone")
    class NotAllowed(val denial: GroupDenial) : GroupServiceException("Not allowed: $denial")
    class CannotOwnGroups : GroupServiceException("This plan can not own groups")
    class BackupFailed : GroupServiceException("The backup before the change failed")
    class WriteFailed(what: String) : GroupServiceException("Could not save $what")
    /** Account deletion: this phone's Google account is not the one the plan was made with. */
    class OtherCloudAccount : GroupServiceException("Another Google account is connected")
}

sealed class DriveGroupException(message: String) : Exception(message) {
    /** Google says this account can not see the folder: the owner has not shared it with it yet. */
    class FolderNotReachable : DriveGroupException("This Google account can not open the group's folder yet")
    /** The folder's owner is not the one the invite names: a forged or wrong link. */
    class WrongOwner : DriveGroupException("The invite does not match the group's folder")
    class NoKey : DriveGroupException("The group key is missing on this phone. Open the invite link again.")
}

/** One group to leave or delete after the account is deleted (iOS `GroupExit`). */
data class GroupExit(val groupId: String, val target: GroupZoneTarget, val deletes: Boolean, val cloudUser: String)

/**
 * One group run on Drive: pull (judged by [GroupGuardedCloud]), merge, send, then the follow-ups.
 * Port of the core of iOS `GroupSyncController.run`. Not here yet: notices, push addresses and
 * category copies (plan steps 7 and 8).
 */
class GroupDriveRunner(
    private val local: GroupLocalSpace,
    private val backend: () -> DriveGroupBackend?,
    private val keys: GroupKeyStore,
    private val seqStore: (GroupZoneTarget, String) -> DriveSeqStore?,
    private val backup: (String) -> Boolean,
    private val log: (String) -> Unit = {},
    /** The owner's member rows changed: make the folder match (`GroupDriveService.applyFolderPermissions`). */
    var onMembersChanged: (groupId: String, account: String) -> Unit = { _, _ -> },
    /** This phone sent changes (the wake-up relay tells the others). */
    var onSent: (groupId: String) -> Unit = {},
    /** The group left this phone because its folder is gone. */
    var onRemoved: (groupId: String, rows: Set<SyncRowKey>) -> Unit = { _, _ -> },
    /** The rows a run wrote: the same follow-ups as a local edit (notifications, caches). */
    var onApplied: (Set<SyncRowKey>) -> Unit = {},
    /** Encrypted notices: keys, push addresses, and the alert for what this phone sent. */
    var notices: GroupNoticeSteps = GroupNoticeSteps.NONE,
    /** The rows this run changed on this phone, before and after it (the change log). */
    private val onChanged: (GroupRunChanges) -> Unit = {},
) {
    private val lock = Any()

    fun run(target: GroupZoneTarget, account: String): SyncRunReport = synchronized(lock) {
        val google = backend() ?: throw DriveSyncException("Google Drive is not connected", 401)
        val groupId = target.groupId
        val store = local.syncStore(groupId, account)
        val zone = DriveGroupCloud(target, google, keys, local.deviceId, seqStore(target, account), log)
        zone.beginRun()
        val clock = HybridLogicalClockGenerator(local.deviceId)
        val guarded = GroupGuardedCloud(
            inner = zone, groupId = groupId, me = account, myCloudId = google.myPermissionId(),
            zoneOwnerCloudId = target.cloudOwner, store = store, clock = clock, log = log,
            loadGroup = { local.load(groupId) },
        )
        val wasFirstPull = !store.firstPullDone
        val report = SyncSession(store, guarded, clock, onApplied = onApplied).run()

        if (zone.zoneWasDeleted) {
            zone.clearFlags()
            // This device only, backup first. Like iOS `removeGone`: a failure is logged, the rows stay.
            runCatching { local.removeGroupLocally(groupId, account, backup, "gone") }
                .onSuccess { onRemoved(groupId, it) }
                .onFailure { log("Could not remove gone group ${groupId.take(8)}: $it") }
            return report
        }
        local.registerZone(target, account)

        // Owner's phones: send back refused values, vouch for members' device lists.
        var restamped = false
        for ((key, fields) in guarded.restores) { local.restamp(key, fields, clock); restamped = true }
        for (key in guarded.endorsements) { local.restamp(key, setOf(GroupWire.DEVICE_IDS), clock); restamped = true }
        // This phone in this login's member row (a second phone of a member, or of the owner).
        if (store.firstPullDone) {
            val me = local.load(groupId)?.activeMember(account)
            if (me != null && local.deviceId !in me.deviceIds) {
                restamped = local.saveMember(me.copy(deviceIds = me.deviceIds + local.deviceId), groupId, account) || restamped
            }
        }
        if (store.firstPullDone) {
            restamped = runCatching { notices.prepare(target, account) }
                .onFailure { log("Notice data not written: $it") }.getOrDefault(false) || restamped
        }
        if (guarded.needsRepull) local.forgetPullPosition(groupId, account)
        if (restamped || guarded.needsRepull) {
            val second = SyncSession(store, guarded, clock, onApplied = onApplied).run()
            report.changed += second.changed
            report.pushedChanges += second.pushedChanges
            report.pulledChanges += second.pulledChanges
        }
        if (target.ownedHere && report.changed.any { it.table == GroupWire.MEMBERS_TABLE }) {
            runCatching { onMembersChanged(groupId, account) }.onFailure { log("Folder access not updated: $it") }
        }
        if (report.changed.isNotEmpty()) {
            runCatching {
                onChanged(
                    GroupRunChanges(
                        groupId, account, report.changed.toSet(), guarded.makers.filterKeys { it in report.changed }, wasFirstPull,
                        before = guarded.before.filterKeys { it in report.changed },
                        after = report.changed.mapNotNull { key -> store.row(key)?.let { key to it } }.toMap(),
                    ),
                )
            }.onFailure { log("Changes not logged: $it") }
        }
        if (report.pushedChanges > 0) onSent(groupId)
        // One alert for the whole run (both sessions), never one per change.
        runCatching { notices.afterRun(target, account, guarded.sent.toList(), guarded.sentFields.mapValues { it.value.toSet() }, store) }
            .onFailure { log("Notice not sent: $it") }
        report
    }
}

class GroupDriveService(
    private val local: GroupLocalSpace,
    private val backendProvider: () -> DriveGroupBackend?,
    val keys: GroupKeyStore,
    private val runGroup: (GroupZoneTarget, String) -> SyncRunReport,
    private val backup: (String) -> Boolean,
    /** The plan lets this login own groups (iOS `GroupOwnershipGate.canOwnGroup`). */
    private val canOwnGroups: () -> Boolean,
    private val relay: GroupWakeRelaying = GroupWakeRelaying.NONE,
    private val notices: GroupNoticeOwnerDelete = GroupNoticeOwnerDelete.NONE,
    private val log: (String) -> Unit = {},
    /** The screens reload (iOS `.familyGroupsChanged`). */
    private val changed: () -> Unit = {},
) {
    fun backend(): DriveGroupBackend = backendProvider() ?: throw DriveSyncException("Google Drive is not connected", 401)

    /**
     * The owner of the group's files. A member can open them only after choosing them once in Google's
     * list: until then this throws [DriveSlotException.NotAllPicked], and the screen shows that list and
     * runs the action again. Google answers 403 (or no owner) when they are not shared yet.
     */
    private fun reachableOwner(folderId: String, backend: DriveGroupBackend): String {
        val owner = try {
            backend.folderOwner(folderId)
        } catch (e: DriveSyncException) {
            if (e.code == 403) null else throw e
        }
        return owner ?: throw DriveGroupException.FolderNotReachable()
    }

    private fun target(groupId: String, account: String): GroupZoneTarget {
        val target = local.zone(groupId, account)
        if (target == null || !target.isDrive) throw GroupServiceException.UnknownGroup()
        return target
    }

    fun group(groupId: String): FamilyGroup = local.load(groupId) ?: throw GroupServiceException.UnknownGroup()

    private fun decide(action: GroupAction, account: String, group: FamilyGroup) {
        val decision = GroupRules.decide(action, account, group, local.isHydrated(group.id, account))
        if (decision is GroupDecision.Denied) throw GroupServiceException.NotAllowed(decision.denial)
    }

    private fun joinHash(key: ByteArray) = GroupDriveCrypto.joinHash(GroupDriveCrypto.joinSecret(key))

    // Create

    /**
     * Makes a group owned by this login in its Google Drive: the folder, the group key, the groups
     * row and the owner's member row (`cloud_id` = this Google account), then the first send.
     */
    fun createGroup(name: String, currency: String, account: String, ownerName: String): FamilyGroup {
        if (!canOwnGroups()) throw GroupServiceException.CannotOwnGroups()
        val backend = backend()
        val cloudId = backend.myPermissionId()
        val made = FamilyGroup(name = name, ownerUid = account, ownerName = ownerName, currency = currency)
        val group = made.copy(members = listOf(made.members[0].copy(deviceIds = setOf(local.deviceId), cloudId = cloudId)))

        val folder = backend.createFolder("Nituva – $name", group.id)
        val chain = GroupKeyChain(GroupDriveCrypto.newKey())
        keys.save(chain, group.id)
        val target = GroupZoneTarget.drive(group.id, folder, null)

        if (!local.save(group, account, target.zoneOwner)) throw GroupServiceException.WriteFailed("group ${group.id}")
        local.registerZone(target, account)
        chain.currentKey?.let { relay.createGroup(group.id, joinHash(it)) }
        runCatching { runGroup(target, account) }.onFailure { log("First Drive send of ${group.id.take(8)} waits: $it") }
        changed()
        return group
    }

    // Invite

    /**
     * Gives [email] (the member's Google account) access to the folder, and returns the invite link
     * with the group key. The owner sends the link by WhatsApp, Messages or e-mail.
     */
    fun invite(groupId: String, email: String, account: String): DriveGroupInvite {
        val target = target(groupId, account)
        decide(GroupAction.Invite, account, group(groupId))
        val folder = target.driveFolderId ?: throw GroupServiceException.UnknownGroup()
        val trimmed = email.trim()
        if (trimmed.isNotEmpty()) backend().share(folder, trimmed, DriveShareRole.WRITER)
        return inviteLink(groupId, account)
    }

    /** The invite link with the newest key (no new access is given). */
    fun inviteLink(groupId: String, account: String): DriveGroupInvite {
        val target = target(groupId, account)
        val group = group(groupId)
        val folder = target.driveFolderId ?: throw GroupServiceException.UnknownGroup()
        val chain = keys.load(groupId)
        val key = chain?.currentKey ?: throw DriveGroupException.NoKey()
        val owner = if (target.ownedHere) backend().myPermissionId() else target.cloudOwner
        return DriveGroupInvite(groupId, backend().currentPlace(folder), owner, chain.current, key, group.name, group.activeMember(group.ownerUid)?.name ?: "")
    }

    // Join

    /**
     * Joins from an invite link: Google must show the folder to this account, and its owner must be
     * the one the link names. Then a full pull, then this login's member row (`cloud_id` = this
     * Google account: the join proof other phones check against Google's owner stamp), then a send.
     * A second phone of a member only adds its id.
     */
    fun join(invite: DriveGroupInvite, account: String, memberName: String): SyncRunReport {
        val backend = backend()
        val owner = reachableOwner(invite.folderId, backend)
        if (owner != invite.ownerCloudId) throw DriveGroupException.WrongOwner()
        val cloudId = backend.myPermissionId()

        var chain = keys.load(invite.groupId) ?: GroupKeyChain(invite.key, invite.epoch)
        if (chain.keys[invite.epoch] == null) chain = chain.adding(invite.key, invite.epoch)
        keys.save(chain, invite.groupId)

        val mine = owner == cloudId
        val target = GroupZoneTarget.drive(invite.groupId, invite.folderId, if (mine) null else owner)
        local.registerZone(target, account)
        val pulled = runGroup(target, account)
        local.registerZone(target, account) // the groups row exists now

        val existing = local.loadMembers(invite.groupId).firstOrNull { it.uid == account }
        val member = existing ?: GroupMember.create(uid = account, name = memberName, cloudId = cloudId)
        if (existing == null || local.deviceId !in member.deviceIds) {
            if (!local.saveMember(member.copy(deviceIds = member.deviceIds + local.deviceId), invite.groupId, account)) {
                throw GroupServiceException.WriteFailed("own member row")
            }
            runCatching { runGroup(target, account) }.onFailure { log("Member row send waits: $it") }
        }
        keys.load(invite.groupId)?.currentKey?.let { relay.joinGroup(invite.groupId, GroupDriveCrypto.joinSecret(it)) }
        changed()
        return pulled
    }

    /**
     * Drive groups this app can see that this phone does not hold yet (a second phone of the same
     * person). Needs the key; without it the group waits for the invite link.
     */
    fun adoptListedFolders(account: String): List<GroupZoneTarget> {
        val backend = backend()
        val me = backend.myPermissionId()
        val known = local.registeredZones(account).map { it.groupId }.toSet()
        val added = mutableListOf<GroupZoneTarget>()
        for (folder in backend.groupFolders()) {
            if (folder.groupId in known || keys.load(folder.groupId) == null) continue
            val owner = folder.ownerId ?: continue
            val target = GroupZoneTarget.drive(folder.groupId, folder.folderId, if (owner == me) null else owner)
            local.registerZone(target, account)
            added += target
        }
        return added
    }

    /** The row "Choose the group's files": asks for the files still closed, or syncs when none is. */
    fun chooseFiles(groupId: String, account: String) {
        val target = target(groupId, account)
        val folder = target.driveFolderId ?: throw GroupServiceException.UnknownGroup()
        if (backend().filesToPick(folder).isNotEmpty()) throw DriveSlotException.NotAllPicked(folder)
        backend().notePicked(folder)
        runGroup(target, account)
        changed()
    }

    // Permissions on the folder (layer 3)

    /**
     * Owner only: makes the folder match the member rows. View only = reader, others writer; removed
     * members lose access. When someone lost access, the group key changes, so the files from now on
     * are closed to them even if they kept a copy of the key.
     */
    fun applyFolderPermissions(groupId: String, account: String) {
        val target = target(groupId, account)
        val group = group(groupId)
        val folder = target.driveFolderId
        if (!group.isOwner(account) || !target.ownedHere || folder == null) {
            throw GroupServiceException.NotAllowed(GroupDenial.ONLY_OWNER)
        }
        val backend = backend()
        val byId = backend.permissions(folder).associateBy { it.id }
        val removed = mutableListOf<GroupMember>()
        for (member in group.members) {
            if (member.uid == group.ownerUid) continue
            val cloudId = member.cloudId ?: continue
            val permission = byId[cloudId] ?: continue
            if (permission.role == "owner") continue
            if (member.isRemoved) {
                backend.removePermission(folder, cloudId)
                removed += member
                continue
            }
            val wanted = if (member.isViewOnly) DriveShareRole.READER else DriveShareRole.WRITER
            if (permission.role != wanted.wire) backend.setRole(folder, cloudId, wanted)
        }
        if (removed.isEmpty()) return
        val chain = DriveGroupCloud.rotateKey(target, backend, keys)
        for (member in removed) relay.removeMember(groupId, member.uid)
        chain.currentKey?.let { relay.rotateJoinSecret(groupId, joinHash(it)) }
    }

    /**
     * Owner (or a member with the switch): new permissions for a member. The member's Transparent
     * Mode switch is kept. The folder follows at once (View only = reader), then the run sends it.
     */
    fun updatePermissions(groupId: String, memberUid: String, permissions: GroupPermissions, account: String) {
        val group = group(groupId)
        decide(GroupAction.EditPermissions(memberUid), account, group)
        val member = group.members.firstOrNull { it.uid == memberUid } ?: throw GroupServiceException.UnknownGroup()
        val next = member.copy(permissions = permissions.copy(publishesPersonalLedger = member.permissions.publishesPersonalLedger))
        if (!local.saveMember(next, groupId, account)) throw GroupServiceException.WriteFailed("member $memberUid")
        applyFolderPermissions(groupId, account)
        runCatching { runGroup(target(groupId, account), account) }.onFailure { log("Permissions not sent yet: $it") }
        changed()
    }

    /**
     * Removes a member (owner, or a member with the remove switch). Their rows stay in the group.
     * The owner's phone also takes away their folder access and changes the key; for a member who
     * removes someone, the owner's phone does that on its next run.
     */
    fun removeMember(groupId: String, memberUid: String, account: String) {
        val group = group(groupId)
        decide(GroupAction.RemoveMember(memberUid), account, group)
        val member = group.members.firstOrNull { it.uid == memberUid } ?: throw GroupServiceException.UnknownGroup()
        if (!local.saveMember(member.copy(isRemoved = true), groupId, account)) throw GroupServiceException.WriteFailed("member $memberUid")
        if (group.isOwner(account)) applyFolderPermissions(groupId, account)
        runCatching { runGroup(target(groupId, account), account) }.onFailure { log("Removal not sent yet: $it") }
        changed()
    }

    /** Owner only: a new name (trimmed, at most 40 letters, like iOS). Sent by the run. */
    fun rename(groupId: String, newName: String, account: String) {
        val trimmed = newName.trim()
        val group = group(groupId)
        if (trimmed.isEmpty()) return
        decide(GroupAction.Rename, account, group)
        if (!local.save(group.copy(name = trimmed.take(MAX_NAME_LENGTH)), account)) throw GroupServiceException.WriteFailed("group $groupId")
        runCatching { runGroup(target(groupId, account), account) }.onFailure { log("Rename not sent yet: $it") }
        changed()
    }

    // Leave and delete

    /**
     * A member leaves: marks their member row removed (sent if Google answers), gives up the folder
     * access, then removes the group from this device (backup first, no tombstones).
     */
    fun leave(groupId: String, account: String) {
        val target = target(groupId, account)
        val group = group(groupId)
        decide(GroupAction.Leave, account, group)
        if (!backup("pre-group-leave")) throw GroupServiceException.BackupFailed()
        val me = group.members.firstOrNull { it.uid == account }
        if (me != null && !me.isRemoved) {
            local.saveMember(me.copy(isRemoved = true), groupId, account)
            runCatching { runGroup(target, account) }.onFailure { log("Leave note not sent: $it") }
        }
        val folder = target.driveFolderId
        if (folder != null && !target.ownedHere) {
            val backend = backend()
            backend.removePermission(folder, backend.myPermissionId())
        }
        relay.leaveGroup(groupId)
        local.removeGroupLocally(groupId, account, { true }, "leave")
        keys.remove(groupId)
        changed()
    }

    /**
     * Owner only: deletes the group for everyone (the folder goes to the owner's Drive trash).
     * Members' phones see the folder go and remove the group locally.
     */
    fun deleteGroup(groupId: String, account: String) {
        val target = target(groupId, account)
        decide(GroupAction.DeleteGroup, account, group(groupId))
        val folder = target.driveFolderId
        if (!target.ownedHere || folder == null) throw GroupServiceException.NotAllowed(GroupDenial.ONLY_OWNER)
        if (!backup("pre-group-delete")) throw GroupServiceException.BackupFailed()
        backend().trashFolder(folder)
        relay.deleteGroup(groupId)
        notices.deleteOwner(groupId)
        local.removeGroupLocally(groupId, account, { true }, "delete")
        keys.remove(groupId)
        changed()
    }

    // Account deletion

    /**
     * Runs BEFORE the Nituva account is deleted (iOS `prepareForAccountDeletion`, Drive part): it
     * changes nothing, it only decides per group what [finish] does once the account is gone. An
     * owned group is deleted for everyone; a joined one is left. Throws when Google can not be
     * reached: the account deletion waits.
     */
    fun accountExits(account: String): List<GroupExit> {
        val zones = local.registeredZones(account).filter { it.isDrive }
        if (zones.isEmpty()) return emptyList()
        val cloudUser = cloudUser()
        return zones.mapNotNull { target ->
            val group = local.load(target.groupId)
            val owns = group?.isOwner(account) == true
            val joined = !target.ownedHere && group != null
            if (owns || joined) GroupExit(target.groupId, target, deletes = owns && target.ownedHere, cloudUser = cloudUser) else null
        }
    }

    /** Owned groups with other members, by name: the account-delete warning (iOS `AccountDeletionGroupWarning`). */
    fun ownedGroupsWithOtherMembers(account: String): List<Pair<String, Int>> =
        local.registeredZones(account).mapNotNull { target ->
            val group = local.load(target.groupId)?.takeIf { it.isOwner(account) } ?: return@mapNotNull null
            val others = group.activeMembers.count { it.uid != account }
            if (others > 0) group.name to others else null
        }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.first })

    /** This Google account's id, the `cloudUser` of an account-delete plan for Drive groups. */
    fun cloudUser(): String = backend().myPermissionId()

    /**
     * After the account is gone: an owned Drive group is trashed; a joined one is left (member row
     * marked "Former member", Transparent copies tombstoned, folder access given up).
     */
    fun finish(exit: GroupExit, account: String) {
        // First, before any cloud step can fail (offline).
        if (exit.deletes) notices.deleteOwner(exit.groupId)
        val backend = backend()
        if (backend.myPermissionId() != exit.cloudUser) throw GroupServiceException.OtherCloudAccount()
        val target = exit.target
        val held = local.zone(exit.groupId, account) != null
        if (exit.deletes) {
            target.driveFolderId?.let(backend::trashFolder)
            relay.deleteGroup(exit.groupId)
        } else {
            if (held && local.load(exit.groupId) != null) {
                runGroup(target, account)
                local.tombstonePublishedCopies(exit.groupId, account)
                val me = local.load(exit.groupId)?.members?.firstOrNull { it.uid == account }
                if (me != null) {
                    local.saveMember(
                        me.copy(
                            isRemoved = true, name = GroupMember.FORMER_MEMBER_KEY,
                            permissions = me.permissions.copy(publishesPersonalLedger = false),
                        ),
                        exit.groupId, account,
                    )
                }
                runGroup(target, account)
            }
            val folder = target.driveFolderId
            if (!target.ownedHere && folder != null) backend.removePermission(folder, exit.cloudUser)
            relay.leaveGroup(exit.groupId)
        }
        if (local.zone(exit.groupId, account) != null) {
            local.removeGroupLocally(exit.groupId, account, backup, "account-deletion")
        }
        keys.remove(exit.groupId)
    }

    companion object {
        const val MAX_NAME_LENGTH = 40
    }
}
