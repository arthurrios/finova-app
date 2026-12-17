package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson

/**
 * What one member may do in a family group: one switch per kind of data and per action, set per
 * member by the owner. Port of iOS `GroupPermissions.swift`. The owner can always do everything
 * ([GroupRules]).
 *
 * Travels inside the `group_members` row payload as a flat JSON object of
 * `"<kind>.<action>": true/false`. A key that is missing is OFF, so an older app never gives a member
 * more than the owner set, and a new switch starts OFF everywhere.
 */

/** The kinds of group data a switch is about. */
enum class GroupDataKind(val wire: String) {
    TRANSACTIONS("transactions"),
    /** Budgets and allocations. */
    BUDGETS("budgets"),
    /** Credit cards and their statements, paying a statement included. */
    CARDS("cards"),
}

/** "Own" = rows this member made. "All" = everyone's rows, and rows with no known maker. */
enum class GroupDataAction(val wire: String) {
    CREATE("create"),
    EDIT_OWN("editOwn"),
    EDIT_ALL("editAll"),
    DELETE_OWN("deleteOwn"),
    DELETE_ALL("deleteAll"),
}

/** A value, like the iOS struct: [with] returns a changed copy. Empty action sets are dropped, so equality matches iOS. */
class GroupPermissions(
    data: Map<GroupDataKind, Set<GroupDataAction>> = emptyMap(),
    val canInvite: Boolean = false,
    /** Remove other members. Never the owner. */
    val canRemoveMembers: Boolean = false,
    /**
     * Transparent Mode. Set by the member themselves, never by the group owner: it is a decision to
     * publish, not a permission that is granted. Default OFF. ON publishes a COPY of the member's
     * personal rows into the group; personal rows never change.
     */
    val publishesPersonalLedger: Boolean = false,
) {
    val data: Map<GroupDataKind, Set<GroupDataAction>> = data.filterValues { it.isNotEmpty() }

    fun allows(action: GroupDataAction, on: GroupDataKind): Boolean = data[on]?.contains(action) ?: false

    /** iOS `set(_:on:_:)`, as a copy. */
    fun with(action: GroupDataAction, on: GroupDataKind, enabled: Boolean): GroupPermissions {
        val actions = (data[on] ?: emptySet()).let { if (enabled) it + action else it - action }
        val next = data.toMutableMap()
        if (actions.isEmpty()) next.remove(on) else next[on] = actions
        return copy(data = next)
    }

    fun copy(
        data: Map<GroupDataKind, Set<GroupDataAction>> = this.data,
        canInvite: Boolean = this.canInvite,
        canRemoveMembers: Boolean = this.canRemoveMembers,
        publishesPersonalLedger: Boolean = this.publishesPersonalLedger,
    ) = GroupPermissions(data, canInvite, canRemoveMembers, publishesPersonalLedger)

    /** Sorted keys, no spaces: the same bytes as the iOS `JSONEncoder` with `.sortedKeys`. */
    val asJSON: String
        get() {
            val flags = mutableMapOf<String, Boolean>()
            for (kind in GroupDataKind.entries) {
                for (action in GroupDataAction.entries) flags[key(kind, action)] = allows(action, kind)
            }
            flags[INVITE_KEY] = canInvite
            flags[REMOVE_KEY] = canRemoveMembers
            flags[PUBLISH_KEY] = publishesPersonalLedger
            return SyncJson.write(flags)
        }

    override fun equals(other: Any?): Boolean = other is GroupPermissions && other.data == data &&
        other.canInvite == canInvite && other.canRemoveMembers == canRemoveMembers &&
        other.publishesPersonalLedger == publishesPersonalLedger

    override fun hashCode(): Int = listOf(data, canInvite, canRemoveMembers, publishesPersonalLedger).hashCode()

    override fun toString(): String = "GroupPermissions($asJSON)"

    companion object {
        private const val INVITE_KEY = "members.invite"
        private const val REMOVE_KEY = "members.remove"
        private const val PUBLISH_KEY = "publishesPersonalLedger"

        private fun key(kind: GroupDataKind, action: GroupDataAction) = "${kind.wire}.${action.wire}"

        private val allData: Map<GroupDataKind, Set<GroupDataAction>> =
            GroupDataKind.entries.associateWith { GroupDataAction.entries.toSet() }

        val viewOnly = GroupPermissions()

        /** The default for a new member: their own transactions, budgets and allocations. */
        val memberDefault = GroupPermissions(
            mapOf(
                GroupDataKind.TRANSACTIONS to setOf(GroupDataAction.CREATE, GroupDataAction.EDIT_OWN, GroupDataAction.DELETE_OWN),
                GroupDataKind.BUDGETS to setOf(GroupDataAction.CREATE, GroupDataAction.EDIT_OWN, GroupDataAction.DELETE_OWN),
            ),
        )

        val fullAccess = GroupPermissions(allData, canInvite = true, canRemoveMembers = true)

        /**
         * Missing or unreadable keys are OFF. An unreadable object is View only, never more. Like the
         * iOS `[String: Bool]` decode, one value that is not true/false makes the whole object unreadable.
         */
        fun fromJSON(json: String): GroupPermissions {
            val flags: Map<String, Boolean> = runCatching {
                val parsed = SyncJson.parse(json) as Map<*, *>
                parsed.entries.associate { (k, v) -> (k as String) to (v as Boolean) }
            }.getOrDefault(emptyMap())
            var permissions = GroupPermissions()
            for (kind in GroupDataKind.entries) {
                for (action in GroupDataAction.entries) {
                    if (flags[key(kind, action)] == true) permissions = permissions.with(action, kind, true)
                }
            }
            return permissions.copy(
                canInvite = flags[INVITE_KEY] == true,
                canRemoveMembers = flags[REMOVE_KEY] == true,
                publishesPersonalLedger = flags[PUBLISH_KEY] == true,
            )
        }
    }
}
