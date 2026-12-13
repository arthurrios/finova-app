package com.arthurrios.finova.ui.sync

import android.Manifest
import android.app.Activity
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.sync.GoogleDriveAuth
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.sync.SyncProgress
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.NumberFormat

/**
 * Settings → Sync (every login in Release; test logins only in Debug). The Android side of the iOS Settings → Sync
 * screen, with Google Drive as the one cloud. Material 3: cards, a filled button for the main action,
 * an outlined one for disconnect, a linear progress bar while a run is on.
 */
@Composable
fun SyncSettingsScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val sync = context.appContainer.sync
    val entitlements = context.appContainer.entitlements
    val status by sync.status.collectAsStateWithLifecycle()
    // Re-read the Plus gate whenever the plan changes (purchase, restore, lapse).
    val plusState by entitlements.state.collectAsStateWithLifecycle()
    val plusAllowed = remember(plusState, status.needsPlus) { sync.plusAllowsSync }
    val scope = rememberCoroutineScope()
    var connected by remember { mutableStateOf(sync.auth.isConnected) }
    var email by remember { mutableStateOf(sync.auth.connectedEmail) }
    var message by remember { mutableStateOf<String?>(null) }
    var files by remember { mutableStateOf<String?>(null) }

    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    val googleSheet = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            runCatching { sync.auth.finishConnect(result.data) }
                .onSuccess { email = it; connected = true; sync.requestSync("connect") }
                .onFailure { message = it.message }
        }
    }

    /** Connects Drive. Without Plus this is the free restore: one download, then sync pauses. */
    fun connect() {
        val activity = context as? Activity ?: return
        if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        scope.launch {
            runCatching { sync.auth.connect(activity) }
                .onSuccess { step ->
                    when (step) {
                        is GoogleDriveAuth.Step.Connected -> { email = step.email; connected = true; sync.requestSync("connect") }
                        is GoogleDriveAuth.Step.NeedsSheet -> googleSheet.launch(IntentSenderRequest.Builder(step.sender).build())
                    }
                }
                .onFailure { message = it.message }
        }
    }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.sync_settings_title), subtitle = stringResource(R.string.sync_settings_subtitle), onBack = onBack)
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
            modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(Spacing.S4),
        ) {
            if (!sync.loginMaySync) {
                Card { Text(stringResource(R.string.sync_not_test_login), style = FinovaType.TextSM, color = FinovaColors.Gray600) }
                return@Column
            }
            Text(stringResource(R.string.sync_settings_explainer), style = FinovaType.TextSM, color = FinovaColors.Gray500,
                modifier = Modifier.padding(horizontal = Spacing.S2))

            // Sync is part of Nituva Plus (plan 5f): plain words, the paywall, and the free restore.
            if (!plusAllowed) {
                Card {
                    Text(
                        stringResource(if (connected) R.string.sync_plus_paused_title else R.string.sync_plus_needs_title),
                        style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                    )
                    Text(
                        stringResource(if (connected) R.string.sync_plus_paused_body else R.string.sync_plus_needs_body),
                        style = FinovaType.TextSM, color = FinovaColors.Gray600,
                    )
                    Spacer(Modifier.size(Spacing.S3))
                    Button(
                        onClick = { entitlements.showPaywall(PaidFeature.CLOUD_SYNC) },
                        colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(stringResource(R.string.sync_plus_button)) }
                    if (!connected) {
                        TextButton(onClick = ::connect, modifier = Modifier.fillMaxWidth()) {
                            Text(stringResource(R.string.sync_plus_restore), color = FinovaColors.MainMagenta)
                        }
                    }
                }
            }

            Card {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(if (connected) Icons.Outlined.CloudDone else Icons.Outlined.CloudOff, contentDescription = null,
                        tint = if (connected) FinovaColors.MainGreen else FinovaColors.Gray500, modifier = Modifier.size(24.dp))
                    Spacer(Modifier.width(Spacing.S3))
                    Column(Modifier.weight(1f)) {
                        Text(stringResource(R.string.sync_place_drive), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                        Text(
                            if (connected) stringResource(R.string.sync_drive_connected, email ?: "Google") else stringResource(R.string.sync_drive_not_connected),
                            style = FinovaType.TextSM, color = FinovaColors.Gray500,
                        )
                        if (connected && !plusAllowed && !status.running) {
                            Text(stringResource(R.string.sync_status_paused_plus), style = FinovaType.TextSM, color = FinovaColors.Gray600)
                        }
                    }
                }
                Spacer(Modifier.size(Spacing.S3))
                if (connected) {
                    Button(
                        onClick = { if (entitlements.requirePlus(PaidFeature.CLOUD_SYNC, sync.plusAllowsSync)) sync.requestSync("sync-now") },
                        enabled = !status.running,
                        colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(stringResource(R.string.sync_now)) }
                    OutlinedButton(
                        onClick = { sync.disconnect(); connected = false; email = null },
                        enabled = !status.running,
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(stringResource(R.string.sync_drive_disconnect), color = FinovaColors.Gray700) }
                } else {
                    Button(
                        // Turning sync on needs Nituva Plus. The free one-time download is on the Plus card.
                        onClick = { if (entitlements.requirePlus(PaidFeature.CLOUD_SYNC, sync.plusAllowsSync)) connect() },
                        colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(stringResource(R.string.sync_drive_connect)) }
                }
            }

            Card {
                Text(stringResource(R.string.sync_status_title), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                Spacer(Modifier.size(Spacing.S2))
                if (status.running) {
                    val progress = status.progress
                    val fraction = when (progress) {
                        is SyncProgress.Saving -> if (progress.total > 0) progress.saved.toFloat() / progress.total else 0f
                        is SyncProgress.Sending -> if (progress.total > 0) progress.sent.toFloat() / progress.total else 0f
                        else -> null
                    }
                    if (fraction == null) {
                        LinearProgressIndicator(color = FinovaColors.MainMagenta, modifier = Modifier.fillMaxWidth())
                    } else {
                        LinearProgressIndicator(progress = { fraction }, color = FinovaColors.MainMagenta, modifier = Modifier.fillMaxWidth())
                    }
                    Spacer(Modifier.size(Spacing.S2))
                    Text(progressText(progress), style = FinovaType.TextSM, color = FinovaColors.Gray600)
                }
                Text(status.lastResult ?: stringResource(R.string.sync_status_never), style = FinovaType.TextSM, color = FinovaColors.Gray600)
                status.lastError?.let { Text(it, style = FinovaType.TextSM, color = FinovaColors.MainRed) }
                (message)?.let { Text(it, style = FinovaType.TextSM, color = FinovaColors.MainRed) }
                if (status.deletesWaiting > 0) {
                    Spacer(Modifier.size(Spacing.S2))
                    Text("Another device deleted ${status.deletesWaiting} items. A backup was taken.", style = FinovaType.TextSM, color = FinovaColors.Gray700)
                    TextButton(onClick = { sync.requestSync("confirm-deletes", confirmDeletes = true) }) {
                        Text("Apply the deletes", color = FinovaColors.MainMagenta)
                    }
                }
            }

            // Test tools: Debug builds only.
            if (connected && com.arthurrios.finova.BuildConfig.DEBUG) {
                Card {
                    Text(stringResource(R.string.sync_test_tools), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                    TextButton(onClick = {
                        scope.launch { files = withContext(Dispatchers.IO) { runCatching { sync.fileSummary() }.getOrElse { it.message } } }
                    }) { Text(stringResource(R.string.sync_test_files), color = FinovaColors.MainMagenta) }
                    TextButton(onClick = {
                        if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                        sync.playDemoNotification(scope)
                    }) { Text(stringResource(R.string.sync_test_demo_notification), color = FinovaColors.MainMagenta) }
                    TextButton(onClick = { sync.enforcePlusInDebug = !sync.enforcePlusInDebug }) {
                        Text(
                            if (sync.enforcePlusInDebug) "Plus gate: ON for this test login (tap to turn off)" else "Plus gate: off for test logins (tap to try it)",
                            color = FinovaColors.MainMagenta,
                        )
                    }
                    files?.let { Text(it, style = FinovaType.TextXS.copy(fontFamily = FontFamily.Monospace), color = FinovaColors.Gray600) }
                }
            }
        }
    }
}

@Composable
private fun progressText(progress: SyncProgress?): String {
    val number = NumberFormat.getIntegerInstance()
    return when (progress) {
        is SyncProgress.Downloading -> stringResource(R.string.sync_step_receiving, number.format(progress.received))
        is SyncProgress.Saving -> stringResource(R.string.sync_step_saving, number.format(progress.saved), number.format(progress.total))
        is SyncProgress.Sending -> stringResource(R.string.sync_step_sending, number.format(progress.sent), number.format(progress.total))
        else -> stringResource(R.string.sync_step_connecting)
    }
}

@Composable
private fun Card(content: @Composable () -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .padding(Spacing.S4),
    ) { content() }
}
