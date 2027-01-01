package com.arthurrios.finova.ui.groups

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.foundation.Image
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
import com.arthurrios.finova.domain.groups.DriveSlotException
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

/** The round photo of a member, or their initials. */
@Composable
fun GroupAvatar(initials: String, faded: Boolean, photo: ImageBitmap? = null, size: Dp = 36.dp) {
    val round = Modifier.size(size).clip(CircleShape)
    if (photo != null && !faded) {
        Image(photo, contentDescription = null, contentScale = ContentScale.Crop, modifier = round)
        return
    }
    // Over the row's own colour, so a small badge on an icon is not see-through.
    Box(
        contentAlignment = Alignment.Center,
        modifier = round.background(FinovaColors.Gray100)
            .background(if (faded) FinovaColors.Gray300 else FinovaColors.MainMagenta.copy(alpha = 0.16f)),
    ) {
        val style = if (size < 30.dp) FinovaType.TextSMBold.copy(fontSize = (size.value * 0.42f).sp, lineHeight = (size.value * 0.5f).sp) else FinovaType.TextSMBold
        Text(initials, style = style, color = if (faded) FinovaColors.Gray500 else FinovaColors.AccentText, maxLines = 1)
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

/** Before Google's file list: what to do there. Google has no "select all". */
@Composable
fun PickFilesDialog(missing: Int, all: Int, onStop: () -> Unit, onContinue: () -> Unit) {
    AlertDialog(
        onDismissRequest = onStop,
        title = { Text(if (missing == all) stringResource(R.string.groups_files_title) else stringResource(R.string.groups_files_missingTitle, missing)) },
        text = { Text(stringResource(R.string.groups_files_message, missing)) },
        confirmButton = { TextButton(onClick = onContinue) { Text(stringResource(R.string.groups_files_continue)) } },
        dismissButton = { TextButton(onClick = onStop) { Text(stringResource(android.R.string.cancel)) } },
    )
}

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
    /** The explanation before Google's file list; the screen shows it and calls [pickNow] or [stopPick]. */
    private val pickAsk: MutableState<PickAsk?>,
    private val askPickSheet: (IntentSenderRequest) -> Unit,
) {
    internal var waiting: (() -> Unit)? = null

    /** The group's files to choose: [missing] of [all]. */
    data class PickAsk(val place: String, val missing: List<String>, val all: Int, val retry: () -> Unit, val stopped: () -> Unit)
    private var picking: PickAsk? = null

    /** The person must choose the group's files: explain, show Google's list, then run the action again. */
    private suspend fun askForFiles(place: String, retry: () -> Unit, stopped: () -> Unit) {
        val files = withContext(Dispatchers.IO) { auth.groupBackend()?.filesToPick(place) }.orEmpty()
        if (files.isEmpty()) { fail(DriveSlotException.NotAllPicked(place)); stopped(); return }
        pickAsk.value = PickAsk(place, files, files.size, retry, stopped)
    }

    fun stopPick() { pickAsk.value?.stopped?.invoke(); pickAsk.value = null }

    fun pickNow() {
        val ask = pickAsk.value ?: return
        pickAsk.value = null
        val host = activity ?: return ask.stopped()
        picking = ask
        scope.launch {
            runCatching { auth.pick(host, ask.missing) }
                .onSuccess { step ->
                    when (step) {
                        is GoogleDriveAuth.Pick.Done -> picked(Result.success(step.picked))
                        is GoogleDriveAuth.Pick.NeedsSheet -> askPickSheet(IntentSenderRequest.Builder(step.sender).build())
                    }
                }
                .onFailure { picked(Result.failure(it)) }
        }
    }

    /** Google's answer. Null: the person closed the list. */
    internal fun picked(answer: Result<Set<String>>?) {
        val ask = picking ?: return
        picking = null
        val ids = (answer ?: return ask.stopped()).getOrElse { fail(it); return ask.stopped() }
        val left = ask.missing.filter { it !in ids }
        when {
            // Two fast taps can lose one: the list comes back with the files still missing.
            left.isNotEmpty() && left.size < ask.missing.size -> pickAsk.value = ask.copy(missing = left)
            left.isNotEmpty() -> { fail(DriveSlotException.NotAllPicked(ask.place)); ask.stopped() }
            else -> scope.launch {
                runCatching { withContext(Dispatchers.IO) { auth.groupBackend()?.notePicked(ask.place) } }
                    .onSuccess { ask.retry() }
                    .onFailure { fail(it); ask.stopped() }
            }
        }
    }

    private fun fail(error: Throwable) {
        android.util.Log.w("NituvaGroups", "The group's files were not chosen", error)
        message.value = errorMessage(GroupErrors.message(error))
    }

    fun run(ownerName: String? = null, stopped: () -> Unit = {}, work: suspend () -> Unit) {
        if (busy.value) return
        lateinit var go: () -> Unit
        go = {
            busy.value = true
            scope.launch {
                try {
                    withContext(Dispatchers.IO) { work() }
                } catch (e: DriveSlotException.NotAllPicked) {
                    runCatching { askForFiles(e.place, go, stopped) }.onFailure { fail(it); stopped() }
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
    val pickSheet = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        work?.picked(if (result.resultCode == Activity.RESULT_OK) runCatching { auth.finishPick(result.data) } else null)
    }
    val pickAsk = remember { mutableStateOf<GroupWork.PickAsk?>(null) }
    pickAsk.value?.let { ask -> PickFilesDialog(ask.missing.size, ask.all, onStop = { work?.stopPick() }, onContinue = { work?.pickNow() }) }
    return remember(auth, scope) {
        GroupWork(scope, auth, context as? Activity, { sheet.launch(it) }, busy, message, pickAsk, { pickSheet.launch(it) }).also { work = it }
    }
}
