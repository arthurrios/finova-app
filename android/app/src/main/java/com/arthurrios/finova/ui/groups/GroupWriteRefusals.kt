package com.arthurrios.finova.ui.groups

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.db.GroupWriteDenied
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.withContext

/**
 * The last line of the group permissions: a write a family group's rules refuse throws
 * [GroupWriteDenied] in the data layer (nothing was written). A screen that did not catch it would
 * crash the app; this catches it instead and shows the iOS lock message ("Only the owner can…").
 */
object GroupWriteRefusals {
    private val _refused = MutableSharedFlow<GroupWriteDenied>(extraBufferCapacity = 4)
    val refused: SharedFlow<GroupWriteDenied> = _refused

    /** The refusal in [error] or its causes, if any. */
    fun refusal(error: Throwable): GroupWriteDenied? =
        generateSequence(error) { it.cause }.take(8).filterIsInstance<GroupWriteDenied>().firstOrNull()

    /** True when [error] was a refusal: it is shown, not thrown on. */
    fun handle(error: Throwable): Boolean {
        val refusal = refusal(error) ?: return false
        _refused.tryEmit(refusal)
        return true
    }

    /** Once, at app start: a refusal no screen caught is shown instead of crashing the app. */
    fun install() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            if (!handle(error)) previous?.uncaughtException(thread, error)
        }
    }
}

/** Shows each refused group write with the iOS lock sentence. Put once at the app's root. */
@Composable
fun GroupRefusalDialog() {
    val container = LocalContext.current.appContainer
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    LaunchedEffect(Unit) {
        GroupWriteRefusals.refused.collect { refusal ->
            val owner = withContext(Dispatchers.IO) {
                runCatching { container.groups.local(container.currentUid()).load(refusal.groupId)?.let(GroupText::ownerName) }.getOrNull()
            }
            message.value = lockMessage(GroupText.denied(refusal.denial, refusal.action, owner))
        }
    }
    GroupMessageDialog(message)
}
