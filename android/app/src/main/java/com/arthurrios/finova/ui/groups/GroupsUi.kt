package com.arthurrios.finova.ui.groups

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.sync.GoogleDriveAuth
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A [Text] as a string; [Text] arguments are resolved too ("The group owner", action phrases). */
@Composable
fun text(value: Text): String {
    val args = value.args.map { if (it is Text) text(it) else it }.toTypedArray()
    return stringResource(value.id, *args)
}

/** A rounded card on the grey page, like the iOS inset-grouped sections. */
@Composable
fun GroupCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .padding(vertical = Spacing.S2),
        content = content,
    )
}

@Composable
fun GroupSectionTitle(value: String) {
    Text(value.uppercase(), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S4))
}

@Composable
fun GroupFooter(value: String) {
    Text(value, style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S4))
}

/** The round initials of a member. */
@Composable
fun GroupAvatar(initials: String, faded: Boolean) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(36.dp).clip(CircleShape)
            .background(if (faded) FinovaColors.Gray300 else FinovaColors.MainMagenta.copy(alpha = 0.16f)),
    ) {
        Text(initials, style = FinovaType.TextSMBold, color = if (faded) FinovaColors.Gray500 else FinovaColors.AccentText)
    }
}

/** One message dialog: an error ("Something went wrong") or a lock ("No access"). */
data class GroupMessage(val title: Text, val body: Text)

@Composable
fun GroupMessageDialog(message: MutableState<GroupMessage?>) {
    val shown = message.value ?: return
    AlertDialog(
        onDismissRequest = { message.value = null },
        title = { Text(text(shown.title)) },
        text = { Text(text(shown.body)) },
        confirmButton = { TextButton(onClick = { message.value = null }) { Text(stringResource(android.R.string.ok)) } },
    )
}

fun lockMessage(body: Text) = GroupMessage(Text(R.string.groups_denied_title), body)
/** Create group with no Family plan while Family is not on sale (Remote Config). */
fun familyNotOnSaleMessage() = GroupMessage(Text(R.string.groups_create_notOnSale_title), Text(R.string.groups_create_notOnSale_body))
fun errorMessage(body: Text) = GroupMessage(Text(R.string.groups_error_title), body)

/**
 * Group work off the main thread, with the group Drive access asked first (iOS
 * `DriveRESTClient.connectGroups`): Google's sheet shows only the first time, or after the access was
 * taken back. A failure shows the iOS error sentence.
 */
class GroupWork(
    private val scope: CoroutineScope,
    private val auth: GoogleDriveAuth,
    private val activity: Activity?,
    private val askSheet: (IntentSenderRequest) -> Unit,
    private val busy: MutableState<Boolean>,
    private val message: MutableState<GroupMessage?>,
) {
    internal var waiting: (() -> Unit)? = null

    fun run(ownerName: String? = null, work: suspend () -> Unit) {
        if (busy.value) return
        val go = {
            busy.value = true
            scope.launch {
                try {
                    withContext(Dispatchers.IO) { work() }
                } catch (e: Exception) {
                    android.util.Log.w("NituvaGroups", "Group screen action failed", e)
                    message.value = errorMessage(GroupErrors.message(e, ownerName))
                } finally {
                    busy.value = false
                }
            }
            Unit
        }
        if (auth.isConnected) { go(); return }
        val host = activity ?: return
        scope.launch {
            runCatching { auth.connect(host) }
                .onSuccess { step ->
                    when (step) {
                        is GoogleDriveAuth.Step.Connected -> go()
                        is GoogleDriveAuth.Step.NeedsSheet -> { waiting = go; askSheet(IntentSenderRequest.Builder(step.sender).build()) }
                    }
                }
                .onFailure { message.value = errorMessage(Text(R.string.groups_error_driveAccess)) }
        }
    }
}

@Composable
fun rememberGroupWork(busy: MutableState<Boolean>, message: MutableState<GroupMessage?>): GroupWork {
    val context = LocalContext.current
    val auth = context.appContainer.groups.auth
    val scope = rememberCoroutineScope()
    var work: GroupWork? by remember { mutableStateOf(null) }
    val sheet = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val waiting = work?.waiting
        work?.waiting = null
        if (result.resultCode != Activity.RESULT_OK) return@rememberLauncherForActivityResult // closed: their choice
        runCatching { auth.finishConnect(result.data) }
            .onSuccess { waiting?.invoke() }
            .onFailure { message.value = errorMessage(Text(R.string.groups_error_driveAccess)) }
    }
    return remember(auth, scope) {
        GroupWork(scope, auth, context as? Activity, { sheet.launch(it) }, busy, message).also { work = it }
    }
}
