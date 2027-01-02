package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncRowKey

/**
 * People who left a group, or were removed, and come back with a new invite (port of iOS `GroupMemberOut`).
 *
 * Their member row stays, marked removed, so the group still shows who added what. The owner's phone notes
 * when such a person is really out of the group's Drive folder. Found there again later, they can only have
 * been invited again: the owner's phone makes them a member again. Without the note they are only not out
 * yet, and are taken out. Nobody else may open the group for them: [GroupChangeGuard] refuses a removed
 * person's own "not removed".
 */
object GroupMemberOut {
    // The same key as iOS. Only on this phone, never synced.
    private fun key(cloudId: String, groupId: String) = "group_member_out@drive:$groupId:$cloudId"

    fun isOut(cloudId: String, groupId: String, local: GroupLocalSpace): Boolean = local.state(key(cloudId, groupId)) != null

    /**
     * The Google accounts that may not open the folder: the removed people's, without one that an active member
     * uses too (two logins with one Google account). Google gives access to the account, not to the login.
     */
    fun idsOut(members: List<GroupMember>): Set<String> =
        members.filter { it.isRemoved }.mapNotNull { it.cloudId }.toSet() - members.filter { !it.isRemoved }.mapNotNull { it.cloudId }.toSet()

    /** Every removed person of the group is out of the folder now. */
    fun note(group: FamilyGroup, local: GroupLocalSpace) {
        for (id in idsOut(group.members)) if (!isOut(id, group.id, local)) local.setState(key(id, group.id), "1")
    }

    /**
     * The website, or another phone of the owner, can let someone back in: this phone's note is old then. Kept,
     * the next removal here would take them for a person invited again, and leave the folder open to them.
     */
    fun forgetReturned(group: FamilyGroup, local: GroupLocalSpace) {
        for (id in group.members.filter { !it.isRemoved }.mapNotNull { it.cloudId }) if (isOut(id, group.id, local)) local.setState(key(id, group.id), null)
    }

    /** A removed person who was never seen out: the folder must be looked at. */
    fun isOwed(groupId: String, local: GroupLocalSpace): Boolean =
        idsOut(local.loadMembers(groupId)).any { !isOut(it, groupId, local) }

    /**
     * The person's phone sends its own member row once more, with nothing changed. The others refuse it (they
     * do not know a removed person's phone), and the owner's phone then looks if they were invited again.
     */
    fun knock(groupId: String, uid: String, account: String, local: GroupLocalSpace) {
        val row = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, uid))
        val clock = HybridLogicalClockGenerator(local.deviceId)
        local.allRows(groupId, account)[row]?.clocks?.values?.forEach(clock::observe)
        local.restamp(row, setOf("joined_at"), clock)
    }

    /**
     * Owner's phone: of the member rows [rows] (their ids), who is marked removed, was out, and is in again.
     * Only "removed" changes: role, limits and name stay. Returns the rows it changed.
     */
    fun takeBack(rows: Set<String>, group: FamilyGroup, account: String, local: GroupLocalSpace, peopleIn: () -> Set<String>): Set<SyncRowKey> {
        if (rows.isEmpty() || !group.isOwner(account)) return emptySet()
        val here by lazy(peopleIn)
        return group.members.filter { it.isRemoved && GroupWire.memberRowUuid(group.id, it.uid) in rows }.mapNotNull { member ->
            val cloudId = member.cloudId?.takeIf { isOut(it, group.id, local) && it in here } ?: return@mapNotNull null
            if (!local.saveMember(member.copy(isRemoved = false), group.id, account)) throw GroupServiceException.WriteFailed("member ${member.uid}")
            local.setState(key(cloudId, group.id), null)
            SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(group.id, member.uid))
        }.toSet()
    }
}
