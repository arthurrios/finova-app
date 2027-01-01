package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson

/**
 * The family settings on the group's own rows, and this phone's notes about them (port of iOS
 * `FamilyGroupStore`). Writes are local edits: the sync sends them.
 */
class FamilySettings(private val local: GroupLocalSpace) {
    data class Member(
        val uid: String,
        val cloudId: String?,
        /** Null: the owner never chose, and today's role counts (or the text can not be read). */
        val access: FamilyAccess?,
        val place: FamilyPlace?,
        val isRemoved: Boolean,
        /** True when this person sees only a part. A text this version can not read counts too. */
        val isLimited: Boolean,
    )

    fun members(groupId: String): List<Member> = local.loadMembers(groupId).map { member ->
        val text = text(GroupWire.ACCESS, member.uid, groupId)
        Member(
            member.uid, member.cloudId, FamilyAccess.read(text), FamilyPlace.read(text(GroupWire.PLACE, member.uid, groupId)),
            member.isRemoved, FamilyAccess.isLimited(text),
        )
    }

    fun member(uid: String, groupId: String): Member? = members(groupId).firstOrNull { it.uid == uid }

    /** True when this login sees only its part of the group. The owner always sees everything, whatever a row says. */
    fun isLimited(uid: String, groupId: String): Boolean =
        FamilyAccess.isLimited(text(GroupWire.ACCESS, uid, groupId)) && local.load(groupId)?.isOwner(uid) == false

    /** Saves what a person may see, and today's switches that say the same ([FamilyAccess.permissions]). */
    fun save(access: FamilyAccess, uid: String, groupId: String, account: String): Boolean {
        val member = local.load(groupId)?.activeMember(uid) ?: return false
        val permissions = access.permissions.copy(publishesPersonalLedger = member.permissions.publishesPersonalLedger)
        if (!local.saveMember(member.copy(permissions = permissions), groupId, account)) return false
        setText(GroupWire.ACCESS, access.text, uid, groupId)
        return text(GroupWire.ACCESS, uid, groupId) == access.text
    }

    fun setPlace(place: FamilyPlace, uid: String, groupId: String): Boolean = setText(GroupWire.PLACE, place.text, uid, groupId)
    fun clearPlace(uid: String, groupId: String) { local.setMemberText(groupId, uid, GroupWire.PLACE, null) }

    /**
     * No push from the group to a limited person: it says what they may not see. Their own phone makes
     * their alerts ([FamilyAlertRules]).
     */
    fun clearAddresses(uid: String, groupId: String): Boolean {
        val held = text(GroupWire.PUSH_TOKENS, uid, groupId)
        return !held.isNullOrEmpty() && held != "{}" && local.setMemberText(groupId, uid, GroupWire.PUSH_TOKENS, null)
    }

    /** One text column of a member's row. */
    fun text(column: String, uid: String, groupId: String): String? = local.memberText(groupId, uid, column)

    /** Writes only a real change: the same text again must not make the sync send the row. True when it changed. */
    fun setText(column: String, text: String, uid: String, groupId: String): Boolean = local.setMemberText(groupId, uid, column, text)

    fun notes(uid: String, groupId: String): FamilyNotes = FamilyNotes.read(text(GroupWire.NOTES, uid, groupId))

    // Single expenses

    fun visibility(groupId: String): Map<String, Map<String, Boolean>> = readObject(local.groupText(groupId, GroupWire.VISIBILITY)) { m ->
        m.entries.associate { (id, people) -> id as String to (people as Map<*, *>).entries.associate { (uid, shown) -> uid as String to shown as Boolean } }
    } ?: emptyMap()

    /** [shown] null: this expense follows its allocation again. */
    fun setVisibility(shown: Boolean?, transaction: String, uid: String, groupId: String): Boolean {
        val all = visibility(groupId).toMutableMap()
        val people = all[transaction].orEmpty().let { if (shown == null) it - uid else it + (uid to shown) }
        if (people.isEmpty()) all.remove(transaction) else all[transaction] = people
        return local.setGroupText(groupId, GroupWire.VISIBILITY, SyncJson.write(all))
    }

    /** What the owner's phone worked out, on a limited person's phone. Null until it was sent. */
    fun partViewText(groupId: String): String? = local.groupText(groupId, GroupWire.PART_VIEW)

    // This phone's notes

    private fun closedKey(uid: String, groupId: String) = "$CLOSED$groupId:$uid"
    private fun backKey(uid: String, groupId: String) = "$BACK$groupId:$uid"

    /** The person uses their part, and can no longer open the group's own files. */
    fun isClosed(uid: String, groupId: String): Boolean = local.state(closedKey(uid, groupId)) != null
    fun setClosed(closed: Boolean, uid: String, groupId: String) = local.setState(closedKey(uid, groupId), if (closed) "1" else null)

    /** When the person got the whole group back (milliseconds), while their part still stays. */
    fun back(uid: String, groupId: String): Long? = local.state(backKey(uid, groupId))?.toLongOrNull()
    fun setBack(millis: Long?, uid: String, groupId: String) = local.setState(backKey(uid, groupId), millis?.toString())

    /** The day every part was last brought up to date with nothing left to do. Null: do it again. */
    fun filledDay(groupId: String): String? = local.state(FILLED + groupId)
    fun setFilledDay(day: String?, groupId: String) = local.setState(FILLED + groupId, day)

    companion object {
        const val CLOSED = "family_closed:"
        const val FILLED = "family_filled:"
        const val BACK = "family_back:"

        /** The owner, or a person who sees everything: the only ones who take money out of the group. */
        fun mayTake(uid: String, groupId: String, local: GroupLocalSpace): Boolean {
            val group = local.load(groupId) ?: return false
            val member = group.activeMember(uid) ?: return false
            if (group.isOwner(uid)) return true
            val text = local.memberText(groupId, uid, GroupWire.ACCESS)
            if (!text.isNullOrEmpty()) return !FamilyAccess.isLimited(text)
            // No choice made yet: today's role.
            val full = GroupPermissions.fullAccess
            return member.permissions.copy(publishesPersonalLedger = full.publishesPersonalLedger) == full
        }
    }
}
