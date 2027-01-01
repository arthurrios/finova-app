package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncCloud
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncPullPage
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue

/**
 * The cloud of one family group as [com.arthurrios.finova.domain.sync.SyncSession] sees it. Port of
 * iOS `GroupGuardedCloud.swift`. Wraps the group's real cloud (the group's Drive folder, a fake in
 * tests) and judges every pulled change with [GroupChangeGuard] BEFORE the session merges it.
 * `SyncSession` is not changed.
 *
 * - Refused fields are dropped from the change. On the owner's phones the local value of a refused
 *   field is put back: the caller restamps it after the run ([restores]), so it is sent again with a
 *   newer clock and every phone ends with the allowed value.
 * - No owner marker: a group space is written by several Nituva logins, so [accountMarker] is
 *   always null and [claim] does nothing. Who may write is decided by the cloud's sharing (who can
 *   reach the folder at all, and View only = reader) and by this guard.
 * - Bootstrap: a device that knows nothing of the group yet has no member list to judge with. It
 *   accepts the `groups` row only when the CLOUD says the space owner saved it (`savedBy`). From
 *   then on the owner's phones are known and every other change is judged as usual.
 * - The whole pull is read before judging (every page), and group rows are judged first, so a member
 *   row that arrives in the same pull as that member's data counts for the data.
 *
 * Android: `myCloudId` / `zoneOwnerCloudId` are the Drive `permissionId`s (iOS: CloudKit user record
 * names). [log] replaces the iOS `logWarning`, so this stays pure.
 */
class GroupGuardedCloud(
    val inner: SyncCloud,
    val groupId: String,
    /** This login (Firebase uid). */
    val me: String,
    /** This login's cloud identity (the `cloud_id` of its member row). */
    val myCloudId: String?,
    /** The cloud identity of the space's owner ([CURRENT_USER] when this login owns it). */
    val zoneOwnerCloudId: String?,
    private val store: SyncLocalStore,
    private val clock: HybridLogicalClockGenerator? = null,
    private val log: (String) -> Unit = {},
    /**
     * A limited person's phone reading their own part: only they and the owner can write there, and the
     * owner's phone already judged the rest, so every change is taken.
     */
    private val trustsSpace: Boolean = false,
    /** False for a limited person's own files: nothing in them is history, all of it is judged by today's rules. */
    private val takesHistory: Boolean = true,
    /** The group only moved to another place: its rows are here already, so this is no first download. */
    private val hasRows: Boolean = false,
    /** Called when [needsRepull] is set, before the session saves anything. */
    private val onNeedsRepull: () -> Unit = {},
    private val loadGroup: () -> FamilyGroup?,
) : SyncCloud {

    /** Refused fields per row, for logs and tests. */
    val refusals = mutableMapOf<SyncRowKey, MutableMap<String, GroupChangeRefusal>>()
    /** Owner's phones: fields to restamp with a new clock after the run, so the allowed value wins. */
    val restores = mutableMapOf<SyncRowKey, MutableSet<String>>()
    /**
     * Owner's phones: member rows whose `device_ids` a member changed. The owner restamps the field
     * (same value) so a phone that joins later sees the owner vouch for those devices.
     */
    val endorsements = mutableSetOf<SyncRowKey>()
    /** The member who made each accepted change (newest field), for group activity notices. */
    val makers = mutableMapOf<SyncRowKey, String>()
    /**
     * This phone's copy of each accepted row before this run first touched it (a null value = no row
     * yet), so activity notices can tell an add from an edit or a delete.
     */
    val before = mutableMapOf<SyncRowKey, SyncRowState?>()
    /**
     * Something was refused because its phone was not known yet, and new phones became known in the
     * same pull, or someone who was removed is a member again (their older rows were refused in an earlier
     * pull). The caller re-reads the space from the start so those changes are judged again.
     */
    var needsRepull = false
        private set
    /** Everything this phone sent in this run (encrypted notices, `GroupNoticeOutgoing`). */
    val sent = mutableListOf<SyncChange>()
    /** For each sent row, the fields that were new to the cloud (read just before the push). */
    val sentFields = mutableMapOf<SyncRowKey, MutableSet<String>>()

    // ---- SyncCloud -------------------------------------------------------------------------------

    override fun accountMarker(): String? = null
    override fun claim(account: String) {}

    override fun push(changes: List<SyncChange>, device: String) {
        val viewOnly = !trustsSpace && loadGroup()?.activeMember(me)?.isViewOnly ?: false
        val outgoing = if (viewOnly) withoutOwnAddress(changes, groupId, me, device) else changes
        for (change in outgoing) {
            val key = SyncRowKey(change.table, change.id)
            store.unsentFields(key)?.let { sentFields.getOrPut(key) { mutableSetOf() } += it }
        }
        if (outgoing.isNotEmpty()) inner.push(outgoing, device)
        sent += outgoing
    }

    override fun pull(after: String?, limit: Int): SyncPullPage {
        val all = mutableListOf<SyncChange>()
        var next = after
        var page: SyncPullPage
        do {
            page = inner.pull(next, limit)
            all += page.changes
            next = page.nextToken
        } while (page.hasMore)
        return SyncPullPage(judge(all, fromStart = after == null), page.nextToken, hasMore = false)
    }

    // ---- Judging ---------------------------------------------------------------------------------

    /** [CURRENT_USER] means "this login" in cloud answers. */
    fun normalize(cloudId: String?): String? = if (cloudId == CURRENT_USER) myCloudId else cloudId

    private val ownerProof: String? get() = normalize(zoneOwnerCloudId)

    private fun savedByZoneOwner(change: SyncChange): Boolean {
        val proof = ownerProof ?: return false
        val saver = normalize(change.savedBy) ?: return false
        return proof == saver
    }

    /** Group rows first (the group, then the owner's member row, then other members), then data. */
    private fun order(changes: List<SyncChange>, ownerUid: String?): List<SyncChange> {
        fun rank(change: SyncChange): Int = when (change.table) {
            GroupWire.GROUPS_TABLE -> 0
            GroupWire.MEMBERS_TABLE -> {
                val uid = text(change.values[GroupWire.UID])
                if (ownerUid != null && uid == ownerUid) 1 else 2
            }
            else -> 3
        }
        return changes.sortedBy(::rank) // stable: equal ranks keep their order
    }

    /** See [GroupHistory], as this phone knows the members now. */
    private fun history(group: FamilyGroup, working: Map<SyncRowKey, SyncRowState>, isFirst: Boolean) = GroupHistory(
        group.members.filter { it.isRemoved || isFirst }.mapNotNull { member ->
            val key = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, member.uid))
            val clocks = (working[key] ?: store.row(key))?.clocks.orEmpty()
            // Only what the guard judges by: `access` says what a person sees, and changing that makes nothing right.
            val until = clocks[if (member.isRemoved) GroupWire.IS_REMOVED else GroupWire.PERMISSIONS]
            until?.let { member.uid to it }
        }.toMap(),
    )

    private fun judge(changes: List<SyncChange>, fromStart: Boolean): List<SyncChange> {
        var group = loadGroup()
        val outBefore = group?.members.orEmpty().filter { it.isRemoved }.map { it.uid }
        val devicesBefore = group?.let { GroupChangeGuard.deviceOwners(it).keys.toSet() } ?: emptySet()
        val working = mutableMapOf<SyncRowKey, SyncRowState>()
        val accepted = mutableListOf<SyncChange>()
        var refusedUnknown = false
        val back = mutableMapOf<SyncRowKey, Set<String>>()
        // Read once, when the group's own rows are done: they come first ([order]).
        var past: GroupHistory? = null

        val ownerUid = group?.ownerUid ?: changes.firstOrNull {
            it.table == GroupWire.GROUPS_TABLE && it.id == groupId
        }?.let { text(it.values[GroupWire.OWNER_UID]) }

        for (change in order(changes, ownerUid)) {
            change.clocks.values.forEach { clock?.observe(it) }
            val key = SyncRowKey(change.table, change.id)
            val local = working[key] ?: store.row(key)

            val known = group
            val verdict: GroupChangeVerdict = if (trustsSpace) {
                if (known == null) group = bootstrap(change)
                GroupChangeVerdict(change, emptyMap())
            } else if (known != null) {
                // The first download, and in a later read from the start the rows this phone never had.
                val isFirst = !store.firstPullDone && !hasRows
                val isHistory = takesHistory && change.table != GroupWire.GROUPS_TABLE && change.table != GroupWire.MEMBERS_TABLE &&
                    (isFirst || fromStart && store.row(key) == null)
                if (isHistory && past == null) past = history(known, working, isFirst)
                check(change, local, known, past.takeIf { isHistory })
            } else {
                val started = bootstrap(change)
                if (started != null) {
                    group = started
                    GroupChangeVerdict(change, emptyMap())
                } else {
                    GroupChangeVerdict(null, change.values.keys.associateWith { GroupChangeRefusal.UnknownDevice })
                }
            }

            if (verdict.refused.isNotEmpty()) {
                refusals.getOrPut(key) { mutableMapOf() } += verdict.refused
                if (verdict.refused.values.any {
                        it == GroupChangeRefusal.UnknownDevice || it == GroupChangeRefusal.UnverifiedDevice
                    }
                ) refusedUnknown = true
                val current = group
                if (current != null && GroupChangeGuard.ownerRestores(me, current) && local != null) {
                    back[key] = back[key].orEmpty() + verdict.refused.keys.filter { local.values[it] != null }
                }
                log("[Groups] ${groupId.take(8)}: refused ${change.table}.${change.id.take(8)} fields ${verdict.refused.keys.sorted()}")
            }
            val ok = verdict.accepted ?: continue
            accepted += ok
            if (!before.containsKey(key)) before[key] = local

            // Keep the working copy and the group model up to date for the changes after this one.
            val values = (local?.values ?: emptyMap()).toMutableMap()
            val clocks = (local?.clocks ?: emptyMap()).toMutableMap()
            val newClocks = mutableListOf<HybridLogicalClock>()
            for ((field, value) in ok.values) {
                val fieldClock = ok.clocks[field] ?: continue
                val mine = clocks[field]
                if (mine != null && mine >= fieldClock) continue
                values[field] = value
                clocks[field] = fieldClock
                newClocks += fieldClock
            }
            val row = SyncRowState(values, clocks)
            working[key] = row
            val prior = group
            if (prior != null) {
                val owners = GroupChangeGuard.deviceOwners(prior)
                // The maker is who wrote the fields that are new on this phone. The record also
                // carries this phone's own later fields (two people edited one row), and those must
                // not hide the other person's change (test row 22, 2026-12-14).
                newClocks.maxOrNull()?.let { newest -> owners[newest.device]?.let { makers[key] = it } }
                val after = apply(row, change.table, prior)
                group = after
                // A member (or a new phone of theirs) changed a device list: the owner vouches for it.
                val devicesClock = ok.clocks[GroupWire.DEVICE_IDS]
                if (change.table == GroupWire.MEMBERS_TABLE && devicesClock != null &&
                    (local?.clocks?.get(GroupWire.DEVICE_IDS)?.let { it < devicesClock } ?: true) &&
                    GroupChangeGuard.ownerRestores(me, after) &&
                    owners[devicesClock.device] != after.ownerUid
                ) endorsements += key
            }
        }

        val devicesAfter = group?.let { GroupChangeGuard.deviceOwners(it).keys.toSet() } ?: emptySet()
        val someoneIsBack = !trustsSpace && outBefore.any { group?.activeMember(it) != null }
        if (someoneIsBack || refusedUnknown && (devicesAfter - devicesBefore).isNotEmpty()) {
            // Judged again in the next read. Putting this phone's value back now would undo, for everyone,
            // a good change of a phone that was only not known yet (a group's move, 2026-12-31).
            needsRepull = true
            onNeedsRepull()
        } else {
            for ((key, fields) in back) if (fields.isNotEmpty()) restores.getOrPut(key) { mutableSetOf() } += fields
        }
        return accepted
    }

    /**
     * The first changes of a group this device does not know: only the space owner's own `groups`
     * row, proven by the cloud's `savedBy`.
     */
    private fun bootstrap(change: SyncChange): FamilyGroup? {
        if (change.table != GroupWire.GROUPS_TABLE || change.id != groupId || !savedByZoneOwner(change)) return null
        val owner = text(change.values[GroupWire.OWNER_UID]) ?: return null
        return FamilyGroup(
            id = groupId, name = text(change.values["name"]) ?: "", ownerUid = owner,
            currency = text(change.values["currency"]) ?: "BRL", members = emptyList(),
            createdAtMillis = System.currentTimeMillis(),
        )
    }

    private fun check(change: SyncChange, local: SyncRowState?, group: FamilyGroup, history: GroupHistory?): GroupChangeVerdict {
        val saver = normalize(change.savedBy)
        val isNewMemberRow = change.table == GroupWire.MEMBERS_TABLE && (local?.values?.isEmpty() ?: true)

        // The owner's own member row while bootstrapping: the owner model is still empty.
        if (isNewMemberRow && (group.activeMember(group.ownerUid)?.deviceIds?.isEmpty() ?: true)) {
            val uid = text(change.values[GroupWire.UID])
            if (uid == group.ownerUid && change.values[GroupWire.ROLE] == SyncValue.Text(GroupRole.OWNER.wire) &&
                savedByZoneOwner(change)
            ) return GroupChangeVerdict(change, emptyMap())
        }

        val first = GroupChangeGuard.check(change, local, group, saver, savedByZoneOwner(change), history)
        if (!isNewMemberRow || first.isClean) return first

        // A member row this phone has not seen, last saved by someone else than the member (the owner
        // changed their switches, say). The member's own fields are trusted only through the row's
        // device list, and only when the owner vouched for that list (owner-authored `device_ids`):
        // then the joiner rules apply as if the member had saved it.
        val owners = GroupChangeGuard.deviceOwners(group)
        val devicesClock = change.clocks[GroupWire.DEVICE_IDS] ?: return first
        if (owners[devicesClock.device]?.let(group::isOwner) != true) return first
        val rowCloudId = text(change.values[GroupWire.CLOUD_ID]) ?: return first
        val rowDevices = GroupWire.decodeDeviceIds(change.values[GroupWire.DEVICE_IDS])
        val second = GroupChangeGuard.check(change, local, group, rowCloudId)
        val refused = first.refused.toMutableMap()
        for (field in first.refused.keys) {
            if (field in GroupWire.ADDRESS_FIELDS) continue
            val device = change.clocks[field]?.device
            if (device == null || device !in rowDevices) continue
            if (second.refused[field] == null) {
                refused.remove(field)
            } else if (field == GroupWire.IS_REMOVED && change.values[field] == SyncValue.Bool(true)) {
                refused.remove(field) // leaving is always allowed
            }
        }
        if (refused.isEmpty()) return GroupChangeVerdict(change, emptyMap())
        val values = change.values.filterKeys { it !in refused }
        val clocks = change.clocks.filterKeys { it !in refused }
        return GroupChangeVerdict(
            if (values.isEmpty()) null else SyncChange(change.table, change.id, values, clocks, change.schema, change.savedBy),
            refused,
        )
    }

    companion object {
        /**
         * iOS `CKCurrentUserDefaultName`: CloudKit's name for "this login". Kept so a transport may
         * answer with it; Drive answers with real `permissionId`s.
         */
        const val CURRENT_USER = "__defaultOwner__"

        /**
         * A View only member can not write to the group: a change of this member's own row that
         * carries a push address or a photo this phone wrote is dropped, not sent. Drive sends a whole row, and a
         * reader can write no file, so the whole change goes. The address reaches the owner through
         * the relay instead.
         */
        fun withoutOwnAddress(changes: List<SyncChange>, groupId: String, me: String, device: String): List<SyncChange> {
            val myRow = GroupWire.memberRowUuid(groupId, me)
            return changes.filter { change ->
                !(change.table == GroupWire.MEMBERS_TABLE && change.id == myRow && listOf(GroupWire.PUSH_TOKENS, GroupWire.PHOTO).any { field ->
                    val value = change.values[field]
                    value != null && value != SyncValue.Null && change.clocks[field]?.device == device
                })
            }
        }

        /** Folds an accepted group or member row into the model the next changes are judged with. */
        internal fun apply(row: SyncRowState, table: String, group: FamilyGroup): FamilyGroup = when (table) {
            GroupWire.GROUPS_TABLE -> {
                var next = group
                text(row.values["name"])?.let { next = next.copy(name = it) }
                text(row.values["currency"])?.let { next = next.copy(currency = it) }
                if (!text(row.values[GroupWire.MOVED_TO]).isNullOrEmpty()) next = next.copy(hasMoved = true)
                next
            }
            GroupWire.MEMBERS_TABLE -> {
                val uid = text(row.values[GroupWire.UID])
                if (uid == null) {
                    group
                } else {
                    val publishes = row.values[GroupWire.PUBLISHES] == SyncValue.Bool(true) ||
                        row.values[GroupWire.PUBLISHES] == SyncValue.Int(1)
                    val permissions = GroupPermissions.fromJSON(text(row.values[GroupWire.PERMISSIONS]) ?: "{}")
                        .copy(publishesPersonalLedger = publishes)
                    val role = GroupRole.of(text(row.values[GroupWire.ROLE]) ?: "") ?: GroupRole.MEMBER
                    var member = GroupMember.create(
                        uid = uid, name = text(row.values["name"]) ?: "", role = role, permissions = permissions,
                        isRemoved = row.values[GroupWire.IS_REMOVED] == SyncValue.Bool(true) || row.isDeleted,
                        deviceIds = GroupWire.decodeDeviceIds(row.values[GroupWire.DEVICE_IDS]),
                        cloudId = text(row.values[GroupWire.CLOUD_ID]),
                    )
                    // Same as iOS: the role drops to member, the Full access `create` gave stays.
                    if (role == GroupRole.OWNER && uid != group.ownerUid) member = member.copy(role = GroupRole.MEMBER)
                    val index = group.members.indexOfFirst { it.uid == uid }
                    group.copy(members = if (index >= 0) group.members.toMutableList().also { it[index] = member } else group.members + member)
                }
            }
            else -> group
        }

        internal fun text(value: SyncValue?): String? = (value as? SyncValue.Text)?.value
    }
}
