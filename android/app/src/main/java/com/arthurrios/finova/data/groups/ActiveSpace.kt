package com.arthurrios.finova.data.groups

import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDecision
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * The space the app shows and writes to (port of iOS `ActiveSpace`): the personal space, or one
 * family group this login is an active member of. One per signed-in login.
 *
 * - The pick is kept per login, so the app opens where the user left it.
 * - A group that is gone (deleted, left, this login removed) falls back to personal at the next
 *   [recheck], so the app never shows a space nobody can leave.
 * - Sign-out calls [reset]: the next login (the same one or another) starts in the personal space.
 */
class ActiveSpace(
    private val account: String,
    private val store: Store,
    private val isActiveMember: (groupId: String) -> Boolean,
    /** The rules of one group for this login (`GroupRules` with the group and its hydration). */
    private val rules: (groupId: String) -> (GroupAction) -> GroupDecision,
) {
    /** Where the pick is kept (SharedPreferences in the app, a map in tests). */
    interface Store {
        fun get(key: String): String?
        fun set(key: String, value: String?)
    }

    private val key = KEY_PREFIX + account
    private val laterKey = LATER_PREFIX + account
    private val _space = MutableStateFlow(resolve())

    /** The active space; screens that read data are rebuilt when it changes. */
    val space: StateFlow<DataSpace> = _space.asStateFlow()

    fun current(): DataSpace = _space.value

    val groupId: String? get() = _space.value.groupId

    /** Switches to [groupId] (null = personal). A group this login is not an active member of is refused. */
    fun switchTo(groupId: String?): Boolean {
        if (groupId != null && !isActiveMember(groupId)) return false
        store.set(key, groupId)
        store.set(laterKey, null)
        publish(groupId)
        return true
    }

    /** A group this login came back to (`GroupMemberOut`): it opens by itself when the owner's phone says so ([openWaiting]). */
    fun openLater(groupId: String) = store.set(laterKey, groupId)

    /**
     * Opens the group from [openLater] if this login is in it now. Only the dashboard calls this, with nothing open
     * on it: a personal entry that is half typed must never be saved in a group, where others see it.
     */
    fun openWaiting(): Boolean = store.get(laterKey)?.let(::switchTo) ?: false

    /** A group changed (pulled, left, deleted, this login removed): fall back to personal if it is gone. */
    fun recheck() {
        val picked = store.get(key) ?: return
        if (!isActiveMember(picked)) {
            store.set(key, null)
            publish(null)
        }
    }

    /** Sign-out: forget the pick, back to personal. */
    fun reset() {
        store.set(key, null)
        store.set(laterKey, null)
        publish(null)
    }

    private fun resolve(): DataSpace {
        val picked = store.get(key)?.takeIf(isActiveMember)
        return space(picked)
    }

    private fun publish(groupId: String?) {
        if (_space.value.groupId != groupId) _space.value = space(groupId)
    }

    private fun space(groupId: String?): DataSpace =
        if (groupId == null) DataSpace(null, account) else DataSpace(groupId, account, rules(groupId))

    companion object {
        const val KEY_PREFIX = "activeSpace_"
        private const val LATER_PREFIX = "activeSpaceLater_"
    }
}
