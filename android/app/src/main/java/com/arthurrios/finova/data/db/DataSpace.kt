package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDataKind
import com.arthurrios.finova.domain.groups.GroupDecision
import com.arthurrios.finova.domain.groups.GroupDenial

/**
 * The space a data call reads and writes (iOS `LedgerScope` + `GroupWriteGate`): the personal space
 * ([groupId] null) or one family group. Every DAO read takes [groupId]; every DAO write takes the
 * whole space, so a write can never land in the wrong space.
 *
 * Personal: reads are `shared_group_id IS NULL` (as before), writes are not checked and not
 * stamped, so nothing changes for people who have no group.
 *
 * A group: new rows get `shared_group_id` and `created_by_uid` (this login); every write asks
 * [rules] first (`GroupRules`: View only, own/all switches, hydration), and a row of another space
 * is never written.
 */
class DataSpace(
    val groupId: String?,
    /** The signed-in login: `created_by_uid` of new group rows. */
    val uid: String?,
    private val rules: ((GroupAction) -> GroupDecision)? = null,
) {
    val isGroup: Boolean get() = groupId != null

    fun decide(action: GroupAction): GroupDecision {
        if (groupId == null) return GroupDecision.Allowed
        return rules?.invoke(action) ?: GroupDecision.Denied(GroupDenial.NOT_A_MEMBER)
    }

    fun allows(action: GroupAction): Boolean = decide(action).isAllowed

    /**
     * The refusal [action] would meet here, or null when allowed (personal: always null). Never
     * throws: the screens use it to lock a control before any form opens (iOS `GroupLockedAction`,
     * layer 1). [require] throws the same refusal at the write (layer 2).
     */
    fun refusalOf(action: GroupAction): GroupWriteDenied? {
        val groupId = groupId ?: return null
        val decision = decide(action)
        return if (decision is GroupDecision.Denied) GroupWriteDenied(action, decision.denial, groupId) else null
    }

    /** Throws [GroupWriteDenied] when the space's rules refuse [action]. Personal: never. */
    fun require(action: GroupAction) {
        refusalOf(action)?.let { throw it }
    }

    /** A new row of [kind]: the rules allow it. */
    fun requireCreate(kind: GroupDataKind) = require(GroupAction.Create(kind))

    /**
     * Editing or deleting a stored row whose space is [owner]. A row of another space is refused
     * (it is never moved or changed from here); in a group the own/all switches decide.
     */
    fun requireRow(owner: RowOwner?, kind: GroupDataKind, delete: Boolean) {
        refusalOfRow(owner, kind, delete)?.let { throw it }
    }

    /** The refusal editing or deleting a stored row would meet, or null when allowed. Never throws. */
    fun refusalOfRow(owner: RowOwner?, kind: GroupDataKind, delete: Boolean): GroupWriteDenied? {
        owner ?: return null // not stored: the write changes nothing
        val action = if (delete) GroupAction.Delete(kind, owner.createdBy) else GroupAction.Edit(kind, owner.createdBy)
        if (owner.groupId != groupId) return GroupWriteDenied(action, GroupDenial.NOT_A_MEMBER, owner.groupId ?: groupId ?: "")
        if (groupId == null) return null
        return refusalOf(action)
    }

    /** `created_by_uid` for a new row: this login in a group, the row's own value when personal. */
    fun creator(current: String?): String? = if (groupId != null) uid else current

    /** The same space, seen by [action] checks only: `true` when generated rows may be made here. */
    val mayGenerateRows: Boolean get() = allows(GroupAction.GenerateRows)

    override fun toString() = if (groupId == null) "personal" else "group ${groupId.take(8)}"

    companion object {
        /** Background work (reminders, sync repairs, seeding) and every build without groups. */
        val PERSONAL = DataSpace(null, null)
    }
}

/** A stored row's space and maker. */
data class RowOwner(val groupId: String?, val createdBy: String?)

/** A write a family group's rules refuse (iOS `GroupWriteDenied`). Nothing was written. */
class GroupWriteDenied(
    val action: GroupAction,
    val denial: GroupDenial,
    val groupId: String,
) : RuntimeException("Group write refused: $action ($denial)")
