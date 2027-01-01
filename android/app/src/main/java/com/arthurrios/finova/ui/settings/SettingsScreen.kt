package com.arthurrios.finova.ui.settings

import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Contrast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Backup
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Fingerprint
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Payments
import androidx.compose.material.icons.outlined.PrivacyTip
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.ads.AdPlacement
import com.arthurrios.finova.ads.NativeAdSlot
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/**
 * Statement import is not ready to ship. This row is its only way in, so turning this on brings the
 * whole feature back; the screens, the engine and their tables stay in the app.
 */
private const val STATEMENT_IMPORT_ENABLED = true

/** Port of SettingsView: security, preferences, notifications, about and account. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    viewModel: SettingsViewModel,
    onBack: () -> Unit,
    onNotifications: () -> Unit,
    onSignedOut: () -> Unit,
    onImport: () -> Unit = {},
    onGuides: () -> Unit = {},
    onCategories: () -> Unit = {},
    onBackups: () -> Unit = {},
    onSync: () -> Unit = {},
    onGroups: () -> Unit = {},
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val activity = androidx.activity.compose.LocalActivity.current as? FragmentActivity
    var pickingCurrency by rememberSaveable { mutableStateOf(false) }
    var pickingAppearance by rememberSaveable { mutableStateOf(false) }
    val deviceCurrency = remember { runCatching { java.util.Currency.getInstance(java.util.Locale.getDefault()).currencyCode }.getOrDefault("BRL") }
    val biometricName = stringResource(R.string.biometric_name)
    val promptTitle = stringResource(R.string.biometric_prompt_title)
    val enableReason = stringResource(R.string.settings_biometric_enable_reason)
    val cancel = stringResource(R.string.alert_cancel)
    val ads = LocalContext.current.appContainer.ads
    val privacyOptionsRequired by ads.privacyOptionsRequired.collectAsStateWithLifecycle()

    LifecycleResumeEffect(Unit) {
        viewModel.refresh()
        onPauseOrDispose { }
    }
    LaunchedEffect(state.signedOut) { if (state.signedOut) onSignedOut() }

    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
            ScreenHeader(title = stringResource(R.string.settings_title), subtitle = null, onBack = onBack)
            Column(
                verticalArrangement = Arrangement.spacedBy(Spacing.S4),
                modifier = Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState())
                    .navigationBarsPadding()
                    .padding(Spacing.S4),
            ) {
                Section(stringResource(R.string.settings_section_security))
                Row(Icons.Outlined.Fingerprint, biometricName) {
                    Switch(
                        checked = state.biometricEnabled,
                        onCheckedChange = { viewModel.setBiometric(it, activity, promptTitle, enableReason, cancel) },
                        colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta),
                    )
                }
                Section(stringResource(R.string.settings_section_preferences))
                Row(Icons.Outlined.Payments, stringResource(R.string.settings_currency), onClick = { pickingCurrency = true }) {
                    Text(currencyLabel(state.currency, deviceCurrency), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    Spacer(Modifier.width(Spacing.S2))
                    Chevron()
                }
                Row(Icons.Outlined.Contrast, stringResource(R.string.settings_appearance), onClick = { pickingAppearance = true }) {
                    Text(appearanceLabel(com.arthurrios.finova.ui.theme.AppearancePreference.mode), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    Spacer(Modifier.width(Spacing.S2))
                    Chevron()
                }
                Row(Icons.Outlined.Category, stringResource(R.string.settings_categories), onClick = onCategories) { Chevron() }
                Section(stringResource(R.string.settings_section_data))
                Row(Icons.Outlined.Backup, stringResource(R.string.settings_backups_title), target = CoachMarkTarget.SettingsBackups, onClick = onBackups) { Chevron() }
                // Google Drive sync: every login in Release; test logins (sync-test…) in Debug.
                if (LocalContext.current.appContainer.sync.loginMaySync) {
                    Row(Icons.Outlined.Sync, stringResource(R.string.sync_settings_title), target = CoachMarkTarget.SettingsSync, onClick = onSync) { Chevron() }
                    Row(Icons.Outlined.Groups, stringResource(R.string.groups_settings_row), onClick = onGroups) { Chevron() }
                }
                if (STATEMENT_IMPORT_ENABLED) {
                    Row(Icons.Outlined.FileDownload, stringResource(R.string.settings_import_title), target = CoachMarkTarget.SettingsImport, onClick = onImport) { Chevron() }
                }
                Section(stringResource(R.string.settings_section_notifications))
                Row(Icons.Outlined.Notifications, stringResource(R.string.settings_notifications), onClick = onNotifications) { Chevron() }
                Section(stringResource(R.string.settings_section_guides))
                Row(Icons.Outlined.Lightbulb, stringResource(R.string.settings_guides_title), onClick = onGuides) { Chevron() }
                Section(stringResource(R.string.settings_section_about))
                Row(Icons.Outlined.Info, stringResource(R.string.settings_version)) {
                    Text(viewModel.appVersion, style = FinovaType.TextSM, color = FinovaColors.Gray500)
                }
                // Google UMP: users where consent rules apply (EEA, UK) must be able to change it.
                if (privacyOptionsRequired && activity != null) {
                    Row(Icons.Outlined.PrivacyTip, stringResource(R.string.settings_privacy_choices), onClick = { ads.showPrivacyOptions(activity) }) { Chevron() }
                }
                Section(stringResource(R.string.settings_section_account))
                Row(Icons.Outlined.Delete, stringResource(R.string.settings_delete_account), tint = FinovaColors.MainRed, onClick = viewModel::askDelete) {}
                // Ads (1.7.0): one native ad below the last section, never between rows.
                NativeAdSlot(
                    AdPlacement.SETTINGS,
                    modifier = Modifier
                        .padding(top = Spacing.S2)
                        .clip(RoundedCornerShape(CornerRadius.Large))
                        .background(FinovaColors.Gray100),
                )
            }
        }
        if (state.deleting) {
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.3f)), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Spacing.S3),
                    modifier = Modifier.clip(RoundedCornerShape(CornerRadius.ExtraLarge)).background(FinovaColors.Gray100).padding(Spacing.S6)) {
                    CircularProgressIndicator(color = FinovaColors.MainMagenta)
                    Text(stringResource(R.string.settings_delete_processing), style = FinovaType.TextSM, color = FinovaColors.Gray700)
                }
            }
        }
    }

    if (pickingCurrency) {
        ModalBottomSheet(
            onDismissRequest = { pickingCurrency = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false),
            containerColor = FinovaColors.SheetSurface,
        ) {
            Text(stringResource(R.string.settings_currency_picker_title), style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                modifier = Modifier.padding(horizontal = Spacing.S6))
            Text(stringResource(R.string.settings_currency_picker_message), style = FinovaType.TextSM, color = FinovaColors.Gray500,
                modifier = Modifier.padding(start = Spacing.S6, end = Spacing.S6, top = Spacing.S1, bottom = Spacing.S3))
            val options = listOf(UserSettingsStore.CURRENCY_AUTO to currencyLabel(UserSettingsStore.CURRENCY_AUTO, deviceCurrency)) +
                SettingsViewModel.currencies.map { (code, name) -> code to "$code - $name" }
            LazyColumn(Modifier.navigationBarsPadding()) {
                items(options, key = { it.first }) { (code, label) ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .selectable(selected = state.currency == code, role = Role.RadioButton) {
                                viewModel.setCurrency(code)
                                pickingCurrency = false
                            }
                            .padding(horizontal = Spacing.S5, vertical = Spacing.S3),
                    ) {
                        RadioButton(selected = state.currency == code, onClick = null,
                            colors = RadioButtonDefaults.colors(selectedColor = FinovaColors.MainMagenta))
                        Spacer(Modifier.width(Spacing.S3))
                        Text(label, style = FinovaType.TextSM, color = FinovaColors.Gray700)
                    }
                }
            }
        }
    }

    if (pickingAppearance) {
        ModalBottomSheet(
            onDismissRequest = { pickingAppearance = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = FinovaColors.SheetSurface,
        ) {
            Text(stringResource(R.string.settings_appearance), style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                modifier = Modifier.padding(start = Spacing.S6, end = Spacing.S6, bottom = Spacing.S3))
            Column(Modifier.navigationBarsPadding().padding(bottom = Spacing.S4)) {
                com.arthurrios.finova.ui.theme.AppearanceMode.entries.forEach { mode ->
                    val selected = com.arthurrios.finova.ui.theme.AppearancePreference.mode == mode
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .selectable(selected = selected, role = Role.RadioButton) {
                                viewModel.setAppearance(mode)
                                pickingAppearance = false
                            }
                            .padding(horizontal = Spacing.S5, vertical = Spacing.S3),
                    ) {
                        RadioButton(selected = selected, onClick = null,
                            colors = RadioButtonDefaults.colors(selectedColor = FinovaColors.MainMagenta))
                        Spacer(Modifier.width(Spacing.S3))
                        Text(appearanceLabel(mode), style = FinovaType.TextSM, color = FinovaColors.Gray700)
                    }
                }
            }
        }
    }

    when (state.dialog) {
        SettingsDialog.BiometricNotEnrolled -> SimpleDialog(
            title = biometricName,
            text = stringResource(R.string.settings_biometric_not_enrolled_message, biometricName),
            confirm = stringResource(R.string.settings_biometric_open_settings),
            onConfirm = viewModel::openBiometricSettings,
            onDismiss = viewModel::dismissDialog,
        )
        SettingsDialog.BiometricError -> SimpleDialog(
            title = stringResource(R.string.settings_biometric_error_title),
            text = stringResource(R.string.settings_biometric_error_message),
            confirm = stringResource(R.string.alert_ok),
            onConfirm = viewModel::dismissDialog,
            onDismiss = null,
        )
        SettingsDialog.DeleteConfirm -> SimpleDialog(
            title = stringResource(R.string.settings_delete_account),
            text = stringResource(R.string.settings_delete_warning) + groupDeleteWarning(state.groupWarning),
            confirm = stringResource(R.string.settings_delete_confirm),
            danger = true,
            onConfirm = viewModel::deleteAccount,
            onDismiss = viewModel::dismissDialog,
        )
        SettingsDialog.NeedsRecentLogin -> SimpleDialog(
            title = stringResource(R.string.settings_reauth_title),
            text = stringResource(R.string.settings_reauth_message),
            confirm = stringResource(R.string.settings_reauth_signout),
            onConfirm = viewModel::signOutAndClear,
            onDismiss = viewModel::dismissDialog,
        )
        SettingsDialog.Deleted -> SimpleDialog(
            title = stringResource(R.string.settings_deleted_title),
            text = stringResource(R.string.settings_deleted_message),
            confirm = stringResource(R.string.alert_ok),
            onConfirm = viewModel::finishDeleted,
            onDismiss = null,
        )
        SettingsDialog.DeleteFailed -> SimpleDialog(
            title = stringResource(R.string.settings_delete_error_title),
            text = stringResource(R.string.settings_delete_error_message),
            confirm = stringResource(R.string.alert_ok),
            onConfirm = viewModel::dismissDialog,
            onDismiss = null,
        )
        SettingsDialog.CloudEraseFailed -> CloudEraseFailedDialog(
            problem = state.cloudProblem,
            onRetry = viewModel::retryCloudErase,
            onManual = viewModel::showManualCloudErase,
        )
        SettingsDialog.CloudEraseManual -> SimpleDialog(
            title = stringResource(R.string.settings_cloud_erase_manual_title),
            text = stringResource(R.string.settings_cloud_erase_manual_drive) + "\n\n" +
                stringResource(R.string.settings_cloud_erase_manual_later),
            confirm = stringResource(R.string.alert_ok),
            onConfirm = viewModel::finishWithoutCloudErase,
            onDismiss = null,
        )
        null -> Unit
    }
}

/** The account is gone but its Google Drive copy is not: why, and what the user can do. */
@Composable
private fun CloudEraseFailedDialog(
    problem: com.arthurrios.finova.domain.sync.DriveAccountEraser.Problem?,
    onRetry: () -> Unit,
    onManual: () -> Unit,
) {
    val reason = when (problem) {
        com.arthurrios.finova.domain.sync.DriveAccountEraser.Problem.Offline -> stringResource(R.string.settings_cloud_erase_reason_offline)
        com.arthurrios.finova.domain.sync.DriveAccountEraser.Problem.SignedOut -> stringResource(R.string.settings_cloud_erase_reason_signed_out)
        com.arthurrios.finova.domain.sync.DriveAccountEraser.Problem.OtherAccount -> stringResource(R.string.settings_cloud_erase_reason_other_account)
        else -> stringResource(R.string.settings_cloud_erase_reason_failed)
    }
    AlertDialog(
        onDismissRequest = {},
        title = { Text(stringResource(R.string.settings_cloud_erase_failed_title)) },
        text = { Text(stringResource(R.string.settings_cloud_erase_failed_message) + "\n\n" + reason) },
        confirmButton = { TextButton(onClick = onRetry) { Text(stringResource(R.string.settings_cloud_erase_retry)) } },
        dismissButton = { TextButton(onClick = onManual) { Text(stringResource(R.string.settings_cloud_erase_manual)) } },
    )
}

@Composable
private fun appearanceLabel(mode: com.arthurrios.finova.ui.theme.AppearanceMode): String = when (mode) {
    com.arthurrios.finova.ui.theme.AppearanceMode.System -> stringResource(R.string.settings_appearance_system)
    com.arthurrios.finova.ui.theme.AppearanceMode.Light -> stringResource(R.string.settings_appearance_light)
    com.arthurrios.finova.ui.theme.AppearanceMode.Dark -> stringResource(R.string.settings_appearance_dark)
}

@Composable
private fun currencyLabel(setting: String, device: String): String =
    if (setting == UserSettingsStore.CURRENCY_AUTO) "${stringResource(R.string.settings_currency_auto)} ($device)" else setting

@Composable
private fun Section(title: String) {
    Text(title.uppercase(), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(start = Spacing.S2, top = Spacing.S2))
}

@Composable
private fun Chevron() {
    Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
}

/** One 56dp settings row with whatever sits at its end (a switch, a value, a chevron). */
@Composable
private fun Row(
    icon: ImageVector,
    label: String,
    tint: Color = FinovaColors.Gray600,
    target: CoachMarkTarget? = null,
    onClick: (() -> Unit)? = null,
    trailing: @Composable () -> Unit,
) {
    androidx.compose.foundation.layout.Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = (if (target != null) Modifier.coachMarkTarget(target) else Modifier)
            .fillMaxWidth()
            .height(56.dp)
            .clip(RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = Spacing.S4),
    ) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(Spacing.S3))
        Text(label, style = FinovaType.TitleSM, color = if (tint == FinovaColors.MainRed) tint else FinovaColors.Gray700, modifier = Modifier.weight(1f))
        trailing()
    }
}

@Composable
private fun SimpleDialog(
    title: String,
    text: String,
    confirm: String,
    onConfirm: () -> Unit,
    onDismiss: (() -> Unit)?,
    danger: Boolean = false,
) {
    AlertDialog(
        onDismissRequest = { onDismiss?.invoke() ?: onConfirm() },
        title = { Text(title) },
        text = { Text(text) },
        confirmButton = {
            TextButton(onClick = onConfirm) { Text(confirm, color = if (danger) FinovaColors.MainRed else Color.Unspecified) }
        },
        dismissButton = onDismiss?.let { dismiss -> { TextButton(onClick = dismiss) { Text(stringResource(R.string.alert_cancel)) } } },
    )
}

/** "Casa has 2 other members. It will be deleted for them too." per owned group (iOS `AccountDeletionGroupWarning`). */
@Composable
private fun groupDeleteWarning(owned: List<Pair<String, Int>>): String {
    if (owned.isEmpty()) return ""
    val lines = owned.map { (name, others) ->
        if (others == 1) stringResource(R.string.groups_deleteAccount_line_one, name)
        else stringResource(R.string.groups_deleteAccount_line_other, name, others)
    }
    return "\n\n" + lines.joinToString("\n") + "\n\n" + stringResource(R.string.groups_deleteAccount_footer_drive)
}
