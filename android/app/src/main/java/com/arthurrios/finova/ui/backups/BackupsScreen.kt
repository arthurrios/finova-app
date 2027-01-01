package com.arthurrios.finova.ui.backups

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddCircleOutline
import androidx.compose.material.icons.outlined.FileUpload
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import androidx.core.content.FileProvider
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.backup.BackupError
import com.arthurrios.finova.data.backup.BackupException
import com.arthurrios.finova.data.backup.BackupInfo
import com.arthurrios.finova.data.backup.BackupNaming
import com.arthurrios.finova.data.backup.RestoreOutcome
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Settings → Backups. Port of the iOS BackupsViewController. */
@Composable
fun BackupsScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val container = context.appContainer
    val scope = rememberCoroutineScope()
    var backups by remember { mutableStateOf<List<BackupInfo>?>(null) }
    var pending by remember { mutableStateOf(false) }
    var pendingName by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<BackupInfo?>(null) }
    var confirmRestore by remember { mutableStateOf<BackupInfo?>(null) }
    var confirmDelete by remember { mutableStateOf<List<BackupInfo>>(emptyList()) }
    // Names picked while choosing several backups to delete. Null when not choosing.
    var picked by remember { mutableStateOf<Set<String>?>(null) }
    var message by remember { mutableStateOf<Pair<String?, String>?>(null) }

    fun reload() = scope.launch {
        val service = container.backupService()
        backups = withContext(Dispatchers.IO) { service.list() }
        pending = service.hasPendingRestore
        pendingName = service.pendingRestoreName
    }

    fun run(work: suspend () -> Unit) = scope.launch {
        busy = true
        try { work() } finally { busy = false; reload() }
    }

    LaunchedEffect(Unit) { reload() }

    val savedTitle = stringResource(R.string.backups_done_title)
    val failedText = stringResource(R.string.backups_failed)
    val importFailed = stringResource(R.string.backups_import_failed)
    val importNewer = stringResource(R.string.backups_import_newer)
    val deleteFailed = stringResource(R.string.backups_delete_failed)

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) run {
            val result = withContext(Dispatchers.IO) { runCatching { container.backupService().importBackup(context, uri) } }
            result.exceptionOrNull()?.let { error ->
                val newer = (error as? BackupException)?.error == BackupError.MADE_BY_NEWER_APP
                message = null to (if (newer) importNewer else importFailed)
            }
        }
    }

    BackHandler(enabled = picked != null) { picked = null }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = stringResource(R.string.backups_title),
            subtitle = null,
            onBack = onBack,
            trailing = {
                IconButton(onClick = { picker.launch(arrayOf("*/*")) }, enabled = !busy) {
                    Icon(Icons.Outlined.FileUpload, contentDescription = stringResource(R.string.backups_action_import), tint = FinovaColors.Gray700)
                }
            },
        )
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(Spacing.S4),
        ) {
            Card(onClick = if (busy || picked != null) null else ({
                run {
                    val ok = withContext(Dispatchers.IO) { runCatching { container.createBackup() }.isSuccess }
                    message = if (ok) savedTitle to "" else null to failedText
                }
            })) {
                Icon(Icons.Outlined.AddCircleOutline, contentDescription = null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(Spacing.S3))
                Text(stringResource(R.string.backups_backup_now), style = FinovaType.TitleSM, color = FinovaColors.MainMagenta, modifier = Modifier.weight(1f))
                if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = FinovaColors.MainMagenta)
            }
            if (pending) {
                Text(stringResource(R.string.backups_pending), style = FinovaType.TextSM, color = FinovaColors.Gray600)
                Card(onClick = { container.backupService().cancelPendingRestore(); reload() }) {
                    Text(stringResource(R.string.backups_pending_cancel), style = FinovaType.TitleSM, color = FinovaColors.MainRed)
                }
            }
            val list = backups
            // The backup waiting to be restored can not be deleted until that restore is cancelled.
            val deletable = list.orEmpty().filter { it.file.name != pendingName }
            val choosing = picked
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                Text(
                    stringResource(R.string.backups_section_list).uppercase(),
                    style = FinovaType.TextXS,
                    color = FinovaColors.Gray500,
                    modifier = Modifier.weight(1f).padding(start = Spacing.S2),
                )
                if (choosing != null) {
                    TextButton(onClick = { picked = deletable.map { it.file.name }.toSet() }) {
                        Text(stringResource(R.string.early_select_all), color = FinovaColors.MainMagenta)
                    }
                    TextButton(onClick = { picked = null }) { Text(stringResource(R.string.alert_cancel), color = FinovaColors.MainMagenta) }
                } else if (deletable.isNotEmpty()) {
                    TextButton(onClick = { picked = emptySet() }, enabled = !busy) {
                        Text(stringResource(R.string.backups_action_select), color = FinovaColors.MainMagenta)
                    }
                }
            }
            when {
                list == null -> Unit
                list.isEmpty() -> Text(stringResource(R.string.backups_empty), style = FinovaType.TextSM, color = FinovaColors.Gray500, modifier = Modifier.padding(start = Spacing.S2))
                else -> list.forEach { backup ->
                    val name = backup.file.name
                    val canDelete = name != pendingName
                    val toggle = { picked = picked?.let { if (name in it) it - name else it + name } }
                    Card(onClick = when {
                        choosing == null -> ({ selected = backup })
                        canDelete -> toggle
                        else -> null
                    }) {
                        if (choosing != null && canDelete) {
                            Checkbox(
                                checked = name in choosing,
                                onCheckedChange = { toggle() },
                                colors = CheckboxDefaults.colors(checkedColor = FinovaColors.MainMagenta),
                            )
                        }
                        Column(Modifier.weight(1f).padding(vertical = Spacing.S3)) {
                            Text(reasonLabel(backup.tag), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                            Text(detailLine(context, backup), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                        }
                    }
                }
            }
            Text(stringResource(R.string.backups_footer), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S2))
        }
        picked?.let { names ->
            TextButton(
                onClick = { confirmDelete = backups.orEmpty().filter { it.file.name in names } },
                enabled = names.isNotEmpty() && !busy,
                modifier = Modifier.fillMaxWidth().background(FinovaColors.Gray100).navigationBarsPadding().heightIn(min = 56.dp),
            ) {
                Text(
                    if (names.isEmpty()) stringResource(R.string.alert_delete) else stringResource(R.string.backups_delete_selected, names.size),
                    style = FinovaType.TitleSM,
                    color = if (names.isEmpty()) FinovaColors.Gray500 else FinovaColors.MainRed,
                )
            }
        }
    }

    selected?.let { backup ->
        AlertDialog(
            onDismissRequest = { selected = null },
            title = { Text(reasonLabel(backup.tag)) },
            text = { Text(detailLine(context, backup)) },
            confirmButton = {
                TextButton(onClick = { selected = null; confirmRestore = backup }) {
                    Text(stringResource(R.string.backups_action_restore), color = FinovaColors.MainRed)
                }
            },
            dismissButton = {
                if (backup.file.name != pendingName) {
                    TextButton(onClick = { selected = null; confirmDelete = listOf(backup) }) {
                        Text(stringResource(R.string.alert_delete), color = FinovaColors.MainRed)
                    }
                }
                TextButton(onClick = { selected = null; share(context, backup) }) { Text(stringResource(R.string.backups_action_share)) }
            },
        )
    }

    confirmDelete.takeIf { it.isNotEmpty() }?.let { chosen ->
        val only = chosen.singleOrNull()
        val automatic = chosen.any { it.tag != BackupNaming.MANUAL && it.tag != BackupNaming.IMPORTED }
        val text = listOfNotNull(
            only?.let { reasonLabel(it.tag) + " · " + detailLine(context, it) },
            if (automatic) stringResource(R.string.backups_delete_automatic) else null,
            stringResource(R.string.backups_delete_message),
        ).joinToString("\n\n")
        AlertDialog(
            onDismissRequest = { confirmDelete = emptyList() },
            title = { Text(if (only != null) stringResource(R.string.backups_delete_title_one) else stringResource(R.string.backups_delete_title_many, chosen.size)) },
            text = { Text(text) },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = emptyList()
                    picked = null
                    run {
                        val service = container.backupService()
                        val allGone = withContext(Dispatchers.IO) { chosen.map { service.delete(it.file) }.all { it } }
                        if (!allGone) message = null to deleteFailed
                    }
                }) { Text(stringResource(R.string.alert_delete), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = emptyList() }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }

    confirmRestore?.let { backup ->
        AlertDialog(
            onDismissRequest = { confirmRestore = null },
            title = { Text(stringResource(R.string.backups_restore_title)) },
            text = { Text(stringResource(R.string.backups_restore_message)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmRestore = null
                    run {
                        val staged = withContext(Dispatchers.IO) { runCatching { container.backupService().stageRestore(backup.file) } }
                        if (staged.isSuccess) restartApp(context) else message = null to importFailed
                    }
                }) { Text(stringResource(R.string.backups_action_restore), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmRestore = null }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }

    message?.let { (title, text) ->
        AlertDialog(
            onDismissRequest = { message = null },
            title = title?.let { { Text(it) } },
            text = text.takeIf { it.isNotEmpty() }?.let { { Text(it) } },
            confirmButton = { TextButton(onClick = { message = null }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
}

/** Shows the result of a restore once, on the screen the app opens to after the restart. */
@Composable
fun RestoreOutcomeDialog() {
    val context = LocalContext.current
    var outcome by remember { mutableStateOf<RestoreOutcome?>(null) }
    LaunchedEffect(Unit) { outcome = context.appContainer.backupService().takeLastRestoreOutcome() }
    val shown = outcome ?: return
    val restored = shown == RestoreOutcome.RESTORED
    AlertDialog(
        onDismissRequest = { outcome = null },
        title = { Text(stringResource(if (restored) R.string.backups_restored_title else R.string.backups_restore_failed_title)) },
        text = { Text(stringResource(if (restored) R.string.backups_restored_message else R.string.backups_restore_failed_message)) },
        confirmButton = { TextButton(onClick = { outcome = null }) { Text(stringResource(R.string.alert_ok)) } },
    )
}

@Composable
private fun Card(onClick: (() -> Unit)?, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clip(RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = Spacing.S4),
        content = content,
    )
}

@Composable
private fun reasonLabel(tag: String): String = stringResource(
    when (tag) {
        BackupNaming.MANUAL -> R.string.backups_reason_manual
        BackupNaming.IMPORTED -> R.string.backups_reason_imported
        BackupNaming.PRE_RESTORE -> R.string.backups_reason_pre_restore
        else -> R.string.backups_reason_other
    },
)

private fun detailLine(context: Context, backup: BackupInfo): String {
    val date = DateUtils.formatDateTime(
        context,
        backup.epochSeconds * 1000,
        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_YEAR or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH,
    )
    val parts = listOfNotNull(
        date,
        backup.transactionCount?.let { context.resources.getQuantityString(R.plurals.backups_count, it, it) },
        Formatter.formatShortFileSize(context, backup.sizeBytes),
    )
    return parts.joinToString(" · ")
}

private fun share(context: Context, backup: BackupInfo) {
    val uri = FileProvider.getUriForFile(context, context.packageName + ".backups", backup.file)
    val send = Intent(Intent.ACTION_SEND).apply {
        type = "application/octet-stream"
        putExtra(Intent.EXTRA_STREAM, uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(Intent.createChooser(send, null))
}

/**
 * Starts the app again in a new process, so the staged restore runs before anything opens the
 * database. Every screen and repository is built fresh on the restored file.
 */
private fun restartApp(context: Context) {
    val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
    context.startActivity(Intent.makeRestartActivityTask(launch.component))
    (context as? Activity)?.finishAffinity()
    Runtime.getRuntime().exit(0)
}
