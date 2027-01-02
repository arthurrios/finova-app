package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSeqStore
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncRunReport
import com.arthurrios.finova.domain.sync.SyncRunStatus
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
    /** The store of the older folder of a group that moves ([GroupMoveBridges]), with its own marks. */
    fun bridgeStore(groupId: String, account: String): SyncLocalStore
    /**
     * From now on the group syncs with [target]: every field counts as "not sent" there and the first
     * pull is still to do. [keepOlder] (the owner): the older folder keeps its marks for the bridge.
     */
    fun movePlace(target: GroupZoneTarget, account: String, keepOlder: Boolean)
    fun forgetBridge(groupId: String, account: String)
    /**
     * The group's rows as the inbox of one limited person's part ([FamilyDriveParts.collect]): its own read
     * position ([part]), and what it writes still has to be sent to the group.
     */
    fun partStore(groupId: String, account: String, part: String): SyncLocalStore
    /** The read position of a part starts over, or the part is gone. */
    fun forgetPart(groupId: String, account: String, part: String)
    /** Every row of the group here, deleted ones too. */
    fun allRows(groupId: String, account: String): Map<SyncRowKey, SyncRowState>
    /** Takes rows off this phone only: no delete clocks, nothing sent. */
    fun removeRows(keys: Collection<SyncRowKey>, groupId: String)
    /** New clocks (same values) for [fields] of a row, so they are sent again and win. */
    fun restamp(key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator)
    /** The next run reads the group's space from the start. */
    fun forgetPullPosition(groupId: String, account: String, bridge: Boolean = false)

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
    /** Members are still on their way from the last move. */
    class StillMoving : DriveGroupException("The group is still moving. Wait until every member moved.")
    class NoKey : DriveGroupException("The group key is missing on this phone. Open the invite link again.")
}

/** One group to leave or delete after the account is deleted (iOS `GroupExit`). */
data class GroupExit(val groupId: String, val target: GroupZoneTarget, val deletes: Boolean, val cloudUser: String)

/** The family steps of one group run. */
interface FamilyRunSteps {
    /** Changes of limited people, already in the group on this phone. */
    fun before(target: GroupZoneTarget, account: String): List<GroupRunChanges> = emptyList()
    /** After the download. [changed]: the rows it wrote. */
    fun after(target: GroupZoneTarget, account: String, hasNews: Boolean, changed: Set<SyncRowKey>): Result = Result()
    fun hasNextPlace(target: GroupZoneTarget, account: String): Boolean = false

    /** [wrote]: rows changed here that the run must send. [hidden]: rows that left this phone. */
    class Result(val wrote: Boolean = false, val hidden: Set<SyncRowKey> = emptySet())

    companion object {
        val NONE = object : FamilyRunSteps {}
    }
}

/** [FamilyRunSteps] of the app: the parts, and the other side of each transfer. */
class FamilyRun(
    private val parts: FamilyDriveParts,
    /** What this login lets the owner see of their Personal, as it is now. */
    private val refreshShared: (groupId: String) -> Unit = {},
    /** The other side of each transfer with someone's Personal. True when it changed the group. */
    private val settle: (groupId: String) -> Boolean = { false },
    /** Alerts about money that waits, and a limited person's own ([FamilyAlertRules]). */
    private val tell: (groupId: String) -> Unit = {},
) : FamilyRunSteps {
    override fun before(target: GroupZoneTarget, account: String): List<GroupRunChanges> {
        refreshShared(target.groupId)
        return parts.collect(target, account)
    }

    override fun after(target: GroupZoneTarget, account: String, hasNews: Boolean, changed: Set<SyncRowKey>): FamilyRunSteps.Result {
        val hidden = if (target.isPart) parts.dropHidden(target, account) else emptySet()
        var wrote = settle(target.groupId)
        wrote = parts.noteWhereIAm(target, account) || wrote
        wrote = parts.fill(target, account, hasNews || wrote) || wrote
        runCatching { tell(target.groupId) }
        return FamilyRunSteps.Result(wrote, hidden)
    }

    override fun hasNextPlace(target: GroupZoneTarget, account: String): Boolean = parts.next(target, account) != null
}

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
    /** Private family sharing and money between Personal and the group. */
    private val family: FamilyRunSteps = FamilyRunSteps.NONE,
    /** The small file the website reads the group with. */
    private val webAccess: GroupWebAccess? = null,
) {
    companion object {
        /** One group run or move at a time: the screens and the background work have their own runner. */
        private val lock = Any()
        fun <T> exclusive(work: () -> T): T = synchronized(lock) { work() }
    }

    /** [bridge]: the older folder of a group that moved, kept in step by the owner's phone. */
    fun run(target: GroupZoneTarget, account: String, bridge: Boolean = false): SyncRunReport = synchronized(lock) {
        val current = local.zone(target.groupId, account)
        // The person left the group while this run waited: its rows must not come back.
        if (!bridge && current == null) return SyncRunReport()
        // The group moved while this run waited: the list it came from is old.
        if (!bridge && current != target && current?.isSlots == true && target.isOlderDrive) return SyncRunReport()
        val google = backend() ?: throw DriveSyncException("Google Drive is not connected", 401)
        val groupId = target.groupId
        val store = if (bridge) local.bridgeStore(groupId, account) else local.syncStore(groupId, account)
        // What limited people changed in their own parts comes first, so this run sends it on.
        val wasReady = !bridge && store.firstPullDone
        val fromParts = if (wasReady) family.before(target, account) else emptyList()
        for (changes in fromParts) {
            onApplied(changes.changed)
            runCatching { onChanged(changes) }.onFailure { log("Changes not logged: $it") }
        }
        // This login's photo goes before the first pull and send: after them it waited for a whole slow run.
        // Not on a phone that reads the group from the start: a photo from another phone may be on its way.
        if (wasReady && store.pullToken != null) runCatching { notices.beforeRun(target, account) }.onFailure { log("Photo not written: $it") }
        val zone = DriveGroupCloud(target, google, keys, local.deviceId, seqStore(target, account), log)
        zone.beginRun()
        val clock = HybridLogicalClockGenerator(local.deviceId)
        val guarded = GroupGuardedCloud(
            inner = zone, groupId = groupId, me = account, myCloudId = google.myPermissionId(),
            zoneOwnerCloudId = target.cloudOwner, store = store, clock = clock, log = log, trustsSpace = target.isPart,
            takesHistory = !bridge, hasRows = GroupCopying.isOn(local, groupId, account),
            onNeedsRepull = { if (!bridge) GroupReread.start(groupId, account, local) },
            loadGroup = { local.load(groupId) },
        )
        // The app stopped before it had read the group again: from the start now.
        if (!bridge && store.firstPullDone && GroupReread.owesFormer(groupId, account, local)) GroupReread.start(groupId, account, local)
        val rereads = !bridge && GroupReread.isOwed(groupId, account, local)
        if (rereads) local.forgetPullPosition(groupId, account)
        val wasFirstPull = !store.firstPullDone
        val report = SyncSession(store, guarded, clock, onApplied = onApplied).run()

        if (zone.zoneWasDeleted) {
            zone.clearFlags()
            if (bridge) {
                // Only the older folder is gone: the group lives in its new files.
                GroupMoveBridges(local, account).end(groupId)
                return report
            }
            // The owner gave this login another place: the group waits here until the person opened its files.
            if (family.hasNextPlace(target, account)) return report
            webAccess?.remove(groupId, account)
            // This device only, backup first. Like iOS `removeGone`: a failure is logged, the rows stay.
            runCatching { local.removeGroupLocally(groupId, account, backup, "gone") }
                .onSuccess { onRemoved(groupId, it) }
                .onFailure { log("Could not remove gone group ${groupId.take(8)}: $it") }
            return report
        }
        if (!bridge) local.registerZone(target, account)
        if (!bridge && store.firstPullDone && report.status == SyncRunStatus.Ok) GroupReread.noteFormer(groupId, account, local)
        if (rereads && !guarded.needsRepull && report.status == SyncRunStatus.Ok) GroupReread.end(groupId, account, local)

        // Owner's phones: send back refused values, vouch for members' device lists.
        var restamped = false
        val putBack = guarded.restores.mapValues { it.value.toSet() }
        for ((key, fields) in putBack) { local.restamp(key, fields, clock); restamped = true }
        for (key in guarded.endorsements) { local.restamp(key, setOf(GroupWire.DEVICE_IDS), clock); restamped = true }
        // This phone in this login's member row (a second phone of a member, or of the owner).
        if (store.firstPullDone) {
            val me = local.load(groupId)?.activeMember(account)
            if (me != null && local.deviceId !in me.deviceIds) {
                restamped = local.saveMember(me.copy(deviceIds = me.deviceIds + local.deviceId), groupId, account) || restamped
            }
        }
        // A member's phone already syncs with the place the group moved to: say so, or the owner's phone
        // keeps the older folder in step for ever. A View only member can not write it.
        if (store.firstPullDone && !bridge && !target.ownedHere && target.isSlots) {
            val moves = GroupMoveRows(local)
            if (moves.newFiles(groupId) != null && local.load(groupId)?.activeMember(account)?.isViewOnly == false) {
                restamped = moves.setMoved(account, groupId) || restamped
            }
        }
        // An owner's new phone may not have the group's notice key yet: it must not make another one.
        if (store.firstPullDone && !bridge && !target.isPart && !(target.ownedHere && guarded.needsRepull)) {
            restamped = runCatching { notices.prepare(target, account) }
                .onFailure { log("Notice data not written: $it") }.getOrDefault(false) || restamped
        }
        // Someone who was out of the group took a new invite. Before the parts: a limited person gets theirs again.
        if (store.firstPullDone && !bridge && target.ownedHere) {
            val rows = (report.changed + guarded.refusals.keys).filter { it.table == GroupWire.MEMBERS_TABLE }.map { it.id }.toSet()
            val back = runCatching {
                local.load(groupId)?.let { group ->
                    GroupMemberOut.takeBack(rows, group, account, local) { google.permissions(target.driveFolderId.orEmpty()).map { it.id }.toSet() }
                }
            }.onFailure { log("A person's return waits: $it") }.getOrNull().orEmpty()
            if (back.isNotEmpty()) { restamped = true; onApplied(back) }
        }
        if (store.firstPullDone && !bridge) {
            val hasNews = fromParts.isNotEmpty() || restamped || report.changed.isNotEmpty() || report.pushedChanges > 0
            val step = runCatching { family.after(target, account, hasNews, report.changed) }
                .onFailure { log("[Family] steps wait: $it") }.getOrNull()
            restamped = step?.wrote == true || restamped
            if (step != null && step.hidden.isNotEmpty()) { onApplied(step.hidden); report.changed += step.hidden }
        }
        if (store.firstPullDone && !bridge) webAccess?.publish(target, account, google.myPermissionId())
        if (guarded.needsRepull) local.forgetPullPosition(groupId, account, bridge)
        if (restamped || guarded.needsRepull) {
            val second = SyncSession(store, guarded, clock, onApplied = onApplied).run()
            if (!bridge && guarded.needsRepull && second.status == SyncRunStatus.Ok) GroupReread.end(groupId, account, local)
            report.changed += second.changed
            report.pushedChanges += second.pushedChanges
            report.pulledChanges += second.pulledChanges
            // Refused in the second read: put back now, sent with the next sync.
            for ((key, fields) in guarded.restores) {
                val more = fields - putBack[key].orEmpty()
                if (more.isNotEmpty()) local.restamp(key, more, clock)
            }
        }
        // Also when someone was marked removed without Google (no internet then).
        if (target.ownedHere && (report.changed.any { it.table == GroupWire.MEMBERS_TABLE } || !bridge && GroupMemberOut.isOwed(groupId, local))) {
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
        if (bridge || target.isPart) {
            if (target.isPart && store.firstPullDone) GroupCopying.end(local, groupId, account)
            return report
        }
        if (GroupCopying.isOn(local, groupId, account)) {
            if (store.firstPullDone) GroupCopying.end(local, groupId, account)
            return report
        }
        // One alert for the whole run (both sessions), never one per change.
        runCatching { notices.afterRun(target, account, madeHere(guarded), guarded.sentFields.mapValues { it.value.toSet() }, store) }
            .onFailure { log("Notice not sent: $it") }
        report
    }

    /** What this phone changed itself, not what it carried across from the older folder of a moved group. */
    private fun madeHere(guarded: GroupGuardedCloud) = guarded.sent.filter { change ->
        change.clocks.values.any { it.device == local.deviceId }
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
    /** One run of the older folder of a group that moved ([GroupDriveRunner.run] with `bridge`). */
    private val runBridge: (GroupZoneTarget, String) -> SyncRunReport = { _, _ -> SyncRunReport() },
    /** Limited people's own parts. Null: this phone has none (tests without them). */
    private val parts: FamilyDriveParts? = null,
    private val webAccess: GroupWebAccess? = null,
) {
    private val moves = GroupMoveRows(local)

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
        // A person removed while offline must be out first, or the new invite would look like the old access.
        if (target.ownedHere && GroupMemberOut.isOwed(groupId, local)) applyFolderPermissions(groupId, account)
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
     * A second phone of a member only adds its id. A person who was in the group before waits for the
     * owner's phone ([GroupMemberOut]): until then they are not an active member here.
     */
    fun join(invite: DriveGroupInvite, account: String, memberName: String): SyncRunReport {
        val backend = backend()
        val owner = reachableOwner(invite.folderId, backend)
        if (owner != invite.ownerCloudId) throw DriveGroupException.WrongOwner()
        val cloudId = backend.myPermissionId()

        val mine = owner == cloudId
        val target = GroupZoneTarget.drive(invite.groupId, invite.folderId, if (mine) null else owner)
        val older = local.zone(invite.groupId, account)
        // A limited person's own part, or the way back from it: nothing of the other place stays here.
        if (parts != null && older != null && older != target && older.isSlots && target.isSlots && (older.isPart || target.isPart) && !mine) {
            var report = SyncRunReport()
            if (GroupDriveRunner.exclusive { parts.move(older, invite, account) { report = runGroup(it, account) } }) changed()
            return report
        }
        var chain = keys.load(invite.groupId) ?: GroupKeyChain(invite.key, invite.epoch)
        if (chain.keys[invite.epoch] == null) chain = chain.adding(invite.key, invite.epoch)
        keys.save(chain, invite.groupId)

        when {
            older == null || older == target -> local.registerZone(target, account)
            // An old invite of a group that moved: this phone has the new files already.
            older.isSlots && target.isOlderDrive -> return runGroup(older, account)
            older.isOlderDrive && target.isSlots -> GroupDriveRunner.exclusive {
                if (mine) GroupMoveBridges(local, account).register(older)
                local.movePlace(target, account, keepOlder = mine)
            }
            else -> local.registerZone(target, account)
        }
        val pulled = runGroup(target, account)
        local.registerZone(target, account) // the groups row exists now

        val existing = local.loadMembers(invite.groupId).firstOrNull { it.uid == account }
        val member = existing ?: GroupMember.create(uid = account, name = memberName, cloudId = cloudId)
        if (existing == null || local.deviceId !in member.deviceIds || member.isRemoved) {
            if (!local.saveMember(member.copy(deviceIds = member.deviceIds + local.deviceId), invite.groupId, account)) {
                throw GroupServiceException.WriteFailed("own member row")
            }
            if (member.isRemoved) GroupMemberOut.knock(invite.groupId, account, account, local)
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
        val listed = backend.groupFolders()
        val older = listed.filter { DriveSlotPlace.parse(it.folderId) == null }.map { it.groupId }.toSet()
        for (folder in listed) {
            // A group that moved has two places. The older one first: its note leads to the new files,
            // and new files without that note may be half made.
            if (folder.groupId in older && DriveSlotPlace.parse(folder.folderId) != null) continue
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
        if (moves.memberStep(groupId, account) != null) {
            finishMemberMove(groupId, account, mayAsk = true)
            return
        }
        // The owner gave this person their own part, or the whole group back.
        nextPlace(groupId, account)?.let { invite ->
            followPlace(groupId, invite, account)
            return
        }
        val target = target(groupId, account)
        val folder = target.driveFolderId ?: throw GroupServiceException.UnknownGroup()
        if (backend().filesToPick(folder).isNotEmpty()) throw DriveSlotException.NotAllPicked(folder)
        backend().notePicked(folder)
        runGroup(target, account)
        changed()
    }

    // Older Drive folder → slot files (`GroupDriveMove.kt`)

    /** The owner's phone may update this group: it still lives in an older Drive folder. */
    fun canUpdateSharing(groupId: String, account: String): Boolean =
        local.zone(groupId, account)?.let { it.isOlderDrive && it.ownedHere } == true && local.load(groupId)?.isOwner(account) == true

    /** The owner: members with the new files, and all members. Null when no move is on. */
    fun moveProgress(groupId: String, account: String): Pair<Int, Int>? {
        GroupMoveBridges(local, account).bridge(groupId) ?: return null
        val active = local.load(groupId)?.activeMembers ?: return null
        return active.count { moves.isMoved(it.uid, groupId) } to active.size
    }

    /**
     * The owner: copy a group of an older Drive folder to new slot files and open them to the members.
     * Nothing is deleted. Safe to tap again.
     */
    fun moveToSlotFiles(groupId: String, account: String): Unit = GroupDriveRunner.exclusive {
        val older = target(groupId, account)
        if (!older.isOlderDrive) return@exclusive // already moved on this phone
        if (!older.ownedHere) throw GroupServiceException.NotAllowed(GroupDenial.ONLY_OWNER)
        decide(GroupAction.MoveCloud, account, group(groupId))
        if (GroupMoveBridges(local, account).bridge(groupId) != null) throw DriveGroupException.StillMoving()
        if (keys.load(groupId)?.currentKey == null) throw DriveGroupException.NoKey()
        val backend = backend()
        if (!backup("pre-group-move")) throw GroupServiceException.BackupFailed()

        runGroup(older, account) // the newest copy, before anything changes
        moves.newFiles(groupId)?.let { started -> finishOwnerMove(older, started, account); return@exclusive }
        // Read after that run: it may have brought a new name, a new member or a new key.
        val group = group(groupId)
        val chain = keys.load(groupId)
        val key = chain?.currentKey ?: throw DriveGroupException.NoKey()
        val cloudId = backend.myPermissionId()
        val place = backend.createFolder("Nituva – ${group.name}", groupId)
        try {
            // Before the note goes out: a member who reads it can choose the files at once.
            openSlotFiles(place, older, account)
            val invite = DriveGroupInvite(
                groupId, backend.currentPlace(place), cloudId, chain.current, key, group.name, group.activeMember(account)?.name ?: "",
            )
            if (!moves.setMovedTo(invite, groupId)) throw GroupServiceException.WriteFailed("moved_to $groupId")
            finishOwnerMove(older, invite, account)
        } catch (e: Exception) {
            // No phone knows the new files yet: they go. Else the next sync goes on from here.
            if (moves.newFiles(groupId) == null) runCatching { backend.trashFolder(place) }
            throw e
        }
    }

    /**
     * The owner's phones, once the group row names the new files: tell the members through the older
     * folder, then sync with the new files and keep the older folder in step. Also how a stopped move
     * goes on, and how the owner's other phones follow.
     */
    private fun finishOwnerMove(older: GroupZoneTarget, invite: DriveGroupInvite, account: String) {
        val groupId = older.groupId
        moves.setMoved(account, groupId)
        runGroup(older, account)
        val slots = GroupZoneTarget.drive(groupId, invite.folderId, null)
        GroupMoveBridges(local, account).register(older)
        local.movePlace(slots, account, keepOlder = true)
        // The copy; a failure only waits for the next sync.
        runCatching { runGroup(slots, account) }.onFailure { log("First copy of ${groupId.take(8)} to its new files waits: $it") }
        log("${groupId.take(8)} moved to its new Drive files; the older folder is kept in step")
        changed()
    }

    /**
     * The owner's phone, at the move and on each sync until all moved: everyone who can open the older
     * folder gets the new files; a removed member loses the older folder too. One member's failure does
     * not stop the others.
     */
    private fun openSlotFiles(place: String, older: GroupZoneTarget, account: String) {
        val folder = older.driveFolderId ?: return
        val group = group(older.groupId)
        if (!group.isOwner(account) || !older.ownedHere) return
        val backend = backend()
        val bridges = GroupMoveBridges(local, account)
        val people = backend.permissions(folder).associateBy { it.id }
        for (member in group.members) {
            if (member.uid == group.ownerUid) continue
            val id = member.cloudId ?: continue
            val person = people[id]?.takeIf { it.role != "owner" } ?: continue
            runCatching {
                if (member.isRemoved) {
                    backend.removePermission(folder, id)
                } else if (person.email != null && bridges.sharedWith(group.id, member.uid) != id) {
                    backend.share(place, person.email, if (member.isViewOnly) DriveShareRole.READER else DriveShareRole.WRITER)
                    bridges.noteShared(group.id, member.uid, id)
                }
            }.onFailure { log("New files of ${group.id.take(8)} not open to a member yet: $it") }
        }
    }

    /** The older folders of a group that moved to slot files (they stay in the owner's Drive). */
    private fun olderFolders(groupId: String): List<String> {
        if (local.load(groupId)?.hasMoved != true) return emptyList()
        return runCatching { backend().groupFolders() }.getOrDefault(emptyList())
            .filter { it.groupId == groupId && DriveSlotPlace.parse(it.folderId) == null }.map { it.folderId }
    }

    /**
     * A member's phone: join the new files. False while they are not shared or not chosen yet. Only the
     * screen ([mayAsk]) lets [DriveSlotException.NotAllPicked] through, to show Google's list.
     */
    fun finishMemberMove(groupId: String, account: String, mayAsk: Boolean = false): Boolean {
        val invite = moves.memberStep(groupId, account) ?: return false
        if (!mayAsk) {
            try {
                if (backend().folderOwner(invite.folderId) == null) return false
            } catch (e: DriveSlotException.NotAllPicked) {
                return false
            } catch (e: DriveSyncException) {
                if (e.code == 403 || e.code == 404) return false else throw e
            }
        }
        join(invite, account, group(groupId).activeMember(account)?.name ?: "")
        log("${groupId.take(8)}: this phone now syncs the group with its new Drive files")
        return true
    }

    /** This member's phone must choose the new files of a group that moved. */
    fun mustChooseNewFiles(groupId: String, account: String): Boolean =
        moves.memberStep(groupId, account) != null || nextPlace(groupId, account) != null

    /** The place of a new part that this phone did not move to yet. */
    fun nextFiles(groupId: String, account: String): String? = nextPlace(groupId, account)?.folderId

    private fun nextPlace(groupId: String, account: String): DriveGroupInvite? = local.zone(groupId, account)?.let { parts?.next(it, account) }

    private fun followPlace(groupId: String, invite: DriveGroupInvite, account: String): Boolean = GroupDriveRunner.exclusive {
        val current = local.zone(groupId, account) ?: return@exclusive false
        val moved = parts?.move(current, invite, account) { runGroup(it, account) } == true
        if (moved) changed()
        moved
    }

    /** A person's phone: what a stopped move took along goes back, then the owner's new place for this login. */
    private fun placeStep(target: GroupZoneTarget, account: String, onMustChoose: (FamilyGroup, String) -> Unit) {
        val parts = parts ?: return
        if (local.zone(target.groupId, account) != target || target.ownedHere) return
        if (parts.putBack(target, account)) runGroup(target, account)
        val invite = parts.next(target, account) ?: return
        try {
            followPlace(target.groupId, invite, account)
        } catch (e: DriveSlotException.NotAllPicked) {
            val group = local.load(target.groupId) ?: return
            onMustChoose(group, "place-${DriveSlotPlace.folderId(invite.folderId)}")
        }
    }

    /**
     * One sync of every Drive group: the older folders of moved groups, the groups, then the next step
     * of each move. One group's failure does not stop the others.
     */
    fun syncAll(account: String, onMustChoose: (FamilyGroup, String) -> Unit = { _, _ -> }, failed: (GroupZoneTarget, Throwable) -> Unit = { _, _ -> }) {
        val bridges = GroupMoveBridges(local, account)
        for (older in bridges.all()) {
            runCatching {
                runBridge(older, account)
                local.zone(older.groupId, account)?.driveFolderId?.let { openSlotFiles(it, older, account) }
            }.onFailure { failed(older, it) }
        }
        for (target in local.registeredZones(account).filter { it.isDrive }) {
            runCatching { runGroup(target, account) }.onFailure { failed(target, it) }
            runCatching { moveStep(target, account, onMustChoose) }.onFailure { failed(target, it) }
            runCatching { placeStep(target, account, onMustChoose) }.onFailure { failed(target, it) }
        }
        // After the runs: a member's "moved" note may have just come in.
        for (older in bridges.all()) if (moves.everyoneMoved(older.groupId)) {
            bridges.end(older.groupId)
            log("${older.groupId.take(8)}: every member moved, the older folder is not synced any more")
        }
    }

    private fun moveStep(target: GroupZoneTarget, account: String, onMustChoose: (FamilyGroup, String) -> Unit) {
        val groupId = target.groupId
        if (!target.isOlderDrive || local.zone(groupId, account) != target) return
        if (target.ownedHere) {
            // Another phone of the owner moved the group, or the move stopped half way.
            val invite = moves.newFiles(groupId) ?: return
            GroupDriveRunner.exclusive { if (local.zone(groupId, account) == target) finishOwnerMove(target, invite, account) }
        } else if (moves.memberStep(groupId, account) != null && !finishMemberMove(groupId, account)) {
            val group = local.load(groupId) ?: return
            onMustChoose(group, moves.moveTag(groupId) ?: return)
        }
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
        GroupMemberOut.forgetReturned(group, local)
        val backend = backend()
        val byId = backend.permissions(folder).associateBy { it.id }
        val removed = mutableListOf<GroupMember>()
        val idsOut = GroupMemberOut.idsOut(group.members)
        for (member in group.members) {
            if (member.uid == group.ownerUid) continue
            val cloudId = member.cloudId ?: continue
            val permission = byId[cloudId] ?: continue
            if (permission.role == "owner") continue
            if (member.isRemoved) {
                // An active member uses the same Google account.
                if (cloudId !in idsOut) continue
                // Was out, and has the folder again: invited again. The run opens the group when they join.
                if (GroupMemberOut.isOut(cloudId, groupId, local)) continue
                // Once per Google account: the second time there is nothing to remove.
                if (removed.none { it.cloudId == cloudId }) backend.removePermission(folder, cloudId)
                removed += member
                continue
            }
            val wanted = if (member.isViewOnly) DriveShareRole.READER else DriveShareRole.WRITER
            if (permission.role != wanted.wire) backend.setRole(folder, cloudId, wanted)
        }
        GroupMemberOut.note(group, local)
        if (removed.isEmpty()) return
        val older = olderFolders(groupId)
        for (place in older) for (id in removed.mapNotNull { it.cloudId }) {
            runCatching { backend.removePermission(place, id) }.onFailure { log("Older folder still open to a removed member: $it") }
        }
        val chain = DriveGroupCloud.rotateKey(target, backend, keys)
        for (place in older) {
            // Members who did not move yet read the new key there.
            runCatching { DriveGroupCloud.writeKeyFile(chain, groupId, place, backend) }.onFailure { log("New key not in the older folder: $it") }
        }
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

    /** After the owner changed what people see: who may write, then the rows and each person's part. Throws when not sent. */
    fun syncGroup(groupId: String, account: String) {
        applyFolderPermissions(groupId, account)
        runGroup(target(groupId, account), account)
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
        GroupMemberOut.forgetReturned(group, local)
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
     * access, then removes the group from this device (backup first, no tombstones). No other run may
     * start in between: it would write the rows again after they went.
     */
    fun leave(groupId: String, account: String): Unit = GroupDriveRunner.exclusive {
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
            val me = backend.myPermissionId()
            val older = olderFolders(groupId)
            backend.removePermission(folder, me)
            for (place in older + parts?.leftPlaces(target, account).orEmpty()) runCatching { backend.removePermission(place, me) }
            parts?.forgetLeftPlaces(groupId)
        }
        relay.leaveGroup(groupId)
        webAccess?.remove(groupId, account)
        local.removeGroupLocally(groupId, account, { true }, "leave")
        keys.remove(groupId)
        changed()
    }

    /**
     * Owner only: deletes the group for everyone (the folder goes to the owner's Drive trash).
     * Members' phones see the folder go and remove the group locally.
     */
    fun deleteGroup(groupId: String, account: String): Unit = GroupDriveRunner.exclusive {
        val target = target(groupId, account)
        decide(GroupAction.DeleteGroup, account, group(groupId))
        val folder = target.driveFolderId
        if (!target.ownedHere || folder == null) throw GroupServiceException.NotAllowed(GroupDenial.ONLY_OWNER)
        if (!backup("pre-group-delete")) throw GroupServiceException.BackupFailed()
        val older = olderFolders(groupId) + parts?.partPlaces(groupId).orEmpty()
        backend().trashFolder(folder)
        for (place in older) runCatching { backend().trashFolder(place) }
        relay.deleteGroup(groupId)
        notices.deleteOwner(groupId)
        webAccess?.remove(groupId, account)
        local.removeGroupLocally(groupId, account, { true }, "delete")
        parts?.forgetParts(groupId)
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
    fun finish(exit: GroupExit, account: String): Unit = GroupDriveRunner.exclusive {
        // First, before any cloud step can fail (offline).
        if (exit.deletes) notices.deleteOwner(exit.groupId)
        val backend = backend()
        if (backend.myPermissionId() != exit.cloudUser) throw GroupServiceException.OtherCloudAccount()
        val target = exit.target
        val held = local.zone(exit.groupId, account) != null
        if (exit.deletes) {
            val older = olderFolders(exit.groupId) + parts?.partPlaces(exit.groupId).orEmpty()
            target.driveFolderId?.let(backend::trashFolder)
            for (place in older) runCatching { backend.trashFolder(place) }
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
            val older = olderFolders(exit.groupId)
            if (!target.ownedHere && folder != null) backend.removePermission(folder, exit.cloudUser)
            for (place in older) runCatching { backend.removePermission(place, exit.cloudUser) }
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
