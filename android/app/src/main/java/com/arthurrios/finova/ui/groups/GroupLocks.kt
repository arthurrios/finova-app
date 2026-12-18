package com.arthurrios.finova.ui.groups

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.data.db.GroupWriteDenied
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.ui.theme.FinovaColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Layer 1 of the group permissions on screen (iOS `GroupLockedAction`, docs/family-groups-plan.md
 * 9.3 A): an action a member may not do in the active group stays visible with a lock, and a tap
 * shows the "No access" alert at once ("Ana did not give you access to …"), before any form opens.
 * The personal space never locks. The data layer still refuses at the write (layer 2,
 * [GroupWriteRefusals]), so a stale lock can never let a write through.
 */
object GroupLocks {
    /** True when allowed. Otherwise shows the "No access" alert (the app-root [GroupRefusalDialog]) and returns false. */
    fun ensure(refusal: GroupWriteDenied?): Boolean {
        if (refusal == null) return true
        GroupWriteRefusals.handle(refusal)
        return false
    }

    /**
     * Tap-time check of one stored row (iOS `GroupLockedAction.ensure(table, id:, delete:)`): runs
     * [then] when allowed, else shows the "No access" alert. In the personal space [then] runs at
     * once, as before. [owner] reads the row's space and maker (off the main thread).
     */
    fun ensureRow(
        scope: kotlinx.coroutines.CoroutineScope,
        container: AppContainer,
        kind: com.arthurrios.finova.domain.groups.GroupDataKind,
        delete: Boolean,
        owner: suspend AppContainer.() -> com.arthurrios.finova.data.db.RowOwner?,
        then: () -> Unit,
    ) {
        val space = container.spaceNow()
        if (!space.isGroup) return then()
        scope.launch {
            val refusal = withContext(Dispatchers.IO) {
                runCatching { space.refusalOfRow(container.owner(), kind, delete) }.getOrNull()
            }
            if (ensure(refusal)) then()
        }
    }
}

/** The lock of editing or deleting one stored row of the active space (null owner: not stored, no lock). */
@Composable
fun rememberRowLock(
    kind: com.arthurrios.finova.domain.groups.GroupDataKind,
    delete: Boolean,
    vararg keys: Any?,
    owner: suspend AppContainer.() -> com.arthurrios.finova.data.db.RowOwner?,
): GroupWriteDenied? = rememberGroupLock(kind, delete, *keys) { space -> space.refusalOfRow(owner(), kind, delete) }

/**
 * The refusal the active space gives, worked out off the main thread (the rules read the group from
 * the database). Null while unknown, when allowed, and always in the personal space. Worked out
 * again when the space, a group, or one of [keys] changes.
 */
@Composable
fun rememberGroupLock(vararg keys: Any?, decide: suspend AppContainer.(DataSpace) -> GroupWriteDenied?): GroupWriteDenied? {
    val container = LocalContext.current.appContainer
    val space by container.activeSpace().space.collectAsStateWithLifecycle()
    val changes by container.groups.changes.collectAsStateWithLifecycle()
    val lock by produceState<GroupWriteDenied?>(null, space, changes, *keys) {
        value = if (!space.isGroup) null else withContext(Dispatchers.IO) {
            runCatching { container.decide(space) }.getOrNull()
        }
    }
    return lock
}

/** The lock of [action] in the active space (creating, managing wallets). */
@Composable
fun rememberGroupLock(action: GroupAction): GroupWriteDenied? = rememberGroupLock(action) { it.refusalOf(action) }

/** The lock icon a locked control shows. The control stays enabled: a tap explains. */
@Composable
fun GroupLockIcon(modifier: Modifier = Modifier, size: Dp = 14.dp, tint: Color = androidx.compose.material3.LocalContentColor.current) {
    Icon(Icons.Filled.Lock, contentDescription = stringResource(R.string.groups_denied_title), tint = tint, modifier = modifier.size(size))
}

/** A small lock in the top-right corner of an icon-only control (the + buttons, iOS `setLockBadge`). */
@Composable
fun BoxScope.GroupLockBadge(locked: Boolean) {
    if (locked) GroupLockIcon(Modifier.align(Alignment.TopEnd).offset(x = 6.dp, y = (-6).dp), size = 10.dp, tint = FinovaColors.Gray500)
}

/** [content] with a [GroupLockBadge] when [locked]. */
@Composable
fun LockBadged(locked: Boolean, content: @Composable () -> Unit) {
    Box {
        content()
        GroupLockBadge(locked)
    }
}
