package com.arthurrios.finova.domain.groups

/**
 * Who may do what in a family group. Port of iOS `GroupRules.swift`: the one function that screens,
 * the data layer and automatic passes ask.
 *
 * Group data belongs to the GROUP, not to the member who made it. The owner can do everything. Every
 * other member has their own switches ([GroupPermissions]).
 *
 * Safety rules kept from the old groups code (they came from real data loss):
 * - Hydration: before this device finished a verified full pull of the group space, it deletes
 *   nothing there, generates nothing and repairs nothing. It may add rows the user typed.
 * - Delete is allowed by permission only: "own" for rows this login made, "all" for everyone else's.
 *   A row with no known maker is never "own".
 * - Automatic passes (duplicate cleanup, repairs) need the "delete all" switch for the kind.
 */
sealed interface GroupAction {
    data class Create(val kind: GroupDataKind) : GroupAction
    data class Edit(val kind: GroupDataKind, val createdBy: String?) : GroupAction
    data class Delete(val kind: GroupDataKind, val createdBy: String?) : GroupAction
    /** Duplicate cleanup, generated-row repair, any pass the user did not tap. */
    data class AutomaticPass(val kind: GroupDataKind) : GroupAction
    /** Recurring months, installments, statements made by the app. */
    data object GenerateRows : GroupAction
    data object Invite : GroupAction
    data class RemoveMember(val uid: String) : GroupAction
    data object Rename : GroupAction
    data object DeleteGroup : GroupAction
    /** The owner moves the group to the other cloud (iCloud or Google Drive). */
    data object MoveCloud : GroupAction
    /** Creating, renaming, archiving or deleting a group wallet, and correcting its balance. */
    data object ManageWallets : GroupAction
    data object Leave : GroupAction
    /** Transparent Mode of one member. Only that member may change it. */
    data class SetPublishesPersonalLedger(val memberUid: String) : GroupAction
    data class EditPermissions(val memberUid: String) : GroupAction
}

enum class GroupDenial {
    NOT_A_MEMBER,
    /** The group space's first full pull is not done on this device yet. */
    NOT_HYDRATED,
    /** The owner did not give this member the switch. */
    NO_PERMISSION,
    ONLY_OWNER,
    /** The owner can not leave: the group lives in the owner's cloud space. Delete it instead. */
    OWNER_CAN_NOT_LEAVE,
    CANNOT_REMOVE_OWNER,
}

sealed interface GroupDecision {
    data object Allowed : GroupDecision
    data class Denied(val denial: GroupDenial) : GroupDecision

    val isAllowed: Boolean get() = this == Allowed
}

object GroupRules {
    private fun denied(denial: GroupDenial) = GroupDecision.Denied(denial)

    fun decide(action: GroupAction, me: String, group: FamilyGroup, hydrated: Boolean): GroupDecision {
        val member = group.activeMember(me) ?: return denied(GroupDenial.NOT_A_MEMBER)
        val isOwner = group.isOwner(me)
        val can = member.permissions

        fun dataSwitch(kind: GroupDataKind, own: GroupDataAction, all: GroupDataAction, createdBy: String?): GroupDecision {
            if (isOwner) return GroupDecision.Allowed
            val mine = createdBy != null && createdBy == me
            val ok = can.allows(all, kind) || (mine && can.allows(own, kind))
            return if (ok) GroupDecision.Allowed else denied(GroupDenial.NO_PERMISSION)
        }

        fun ownerOr(ok: Boolean, denial: GroupDenial = GroupDenial.NO_PERMISSION) =
            if (isOwner || ok) GroupDecision.Allowed else denied(denial)

        return when (action) {
            is GroupAction.Create -> ownerOr(can.allows(GroupDataAction.CREATE, action.kind))

            is GroupAction.Edit ->
                dataSwitch(action.kind, GroupDataAction.EDIT_OWN, GroupDataAction.EDIT_ALL, action.createdBy)

            is GroupAction.Delete ->
                if (!hydrated) denied(GroupDenial.NOT_HYDRATED)
                else dataSwitch(action.kind, GroupDataAction.DELETE_OWN, GroupDataAction.DELETE_ALL, action.createdBy)

            is GroupAction.AutomaticPass ->
                if (!hydrated) denied(GroupDenial.NOT_HYDRATED)
                else ownerOr(can.allows(GroupDataAction.DELETE_ALL, action.kind))

            GroupAction.GenerateRows -> if (hydrated) GroupDecision.Allowed else denied(GroupDenial.NOT_HYDRATED)

            GroupAction.Invite -> ownerOr(can.canInvite)

            is GroupAction.RemoveMember -> when {
                group.isOwner(action.uid) ->
                    denied(if (isOwner) GroupDenial.OWNER_CAN_NOT_LEAVE else GroupDenial.CANNOT_REMOVE_OWNER)
                action.uid == me -> denied(GroupDenial.NO_PERMISSION) // leaving is `Leave`
                else -> ownerOr(can.canRemoveMembers)
            }

            GroupAction.ManageWallets ->
                if (!hydrated) denied(GroupDenial.NOT_HYDRATED) else ownerOr(false, GroupDenial.ONLY_OWNER)

            GroupAction.Rename, GroupAction.DeleteGroup -> ownerOr(false, GroupDenial.ONLY_OWNER)

            GroupAction.MoveCloud -> when {
                !isOwner -> denied(GroupDenial.ONLY_OWNER)
                hydrated -> GroupDecision.Allowed
                else -> denied(GroupDenial.NOT_HYDRATED)
            }

            is GroupAction.EditPermissions -> when {
                !isOwner -> denied(GroupDenial.ONLY_OWNER)
                action.memberUid == me -> denied(GroupDenial.NO_PERMISSION)
                else -> GroupDecision.Allowed
            }

            GroupAction.Leave -> if (isOwner) denied(GroupDenial.OWNER_CAN_NOT_LEAVE) else GroupDecision.Allowed

            is GroupAction.SetPublishesPersonalLedger ->
                if (action.memberUid == me) GroupDecision.Allowed else denied(GroupDenial.NO_PERMISSION)
        }
    }
}
