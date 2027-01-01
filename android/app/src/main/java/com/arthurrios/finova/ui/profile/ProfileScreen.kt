package com.arthurrios.finova.ui.profile

import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Badge
import androidx.compose.material.icons.outlined.AlternateEmail
import androidx.compose.material.icons.outlined.CreditCard
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.Avatar
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/** Port of ProfileView ("My Account"): the user, then Financial, General and Account sections. */
@Composable
fun ProfileScreen(
    viewModel: ProfileViewModel,
    /** Null on the tab root: no back button. */
    onBack: (() -> Unit)?,
    onCreditCards: () -> Unit,
    onSettings: () -> Unit,
    onLoggedOut: () -> Unit,
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    var confirmLogout by rememberSaveable { mutableStateOf(false) }
    // The system photo picker: no storage permission needed.
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) viewModel.setPhoto(uri)
    }
    val pickPhoto = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
    LifecycleResumeEffect(Unit) {
        viewModel.reload()
        onPauseOrDispose { }
    }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.profile_title), subtitle = null, onBack = onBack)
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(Spacing.S4),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Spacing.S1),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
                    .background(FinovaColors.Gray100)
                    .padding(Spacing.S6),
            ) {
                Box(Modifier.clickable(onClick = pickPhoto)) {
                    Avatar(size = 80.dp, image = remember(state.photo) { state.photo?.asImageBitmap() })
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .offset(x = 2.dp, y = 2.dp)
                            .size(24.dp)
                            .clip(CircleShape)
                            .background(FinovaColors.AccentFill),
                    ) {
                        Icon(Icons.Outlined.Edit, contentDescription = stringResource(R.string.profile_change_photo),
                            tint = FinovaColors.TextOnColor, modifier = Modifier.size(12.dp))
                    }
                }
                Spacer(Modifier.height(Spacing.S2))
                Text(state.name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, textAlign = TextAlign.Center)
                Text(state.email, style = FinovaType.TextXS, color = FinovaColors.Gray500, textAlign = TextAlign.Center)
            }
            // Nituva Plus (2.0): the user's plan, under the user card. It was in Settings;
            // Arthur moved it to Profile (2026-12-12) because the plan belongs with the account.
            // Opens the paywall, which is also the status page (restore, manage).
            val plus = androidx.compose.ui.platform.LocalContext.current.appContainer.entitlements
            val plusPlan by plus.state.collectAsStateWithLifecycle()
            SettingRow(
                Icons.Outlined.AutoAwesome,
                stringResource(R.string.settings_plus_title),
                value = com.arthurrios.finova.ui.paywall.planStatusText(plusPlan.tier, plusPlan.isFounder, plusPlan.planFromGift).ifEmpty { null },
                iconTint = FinovaColors.IconAccent,
                onClick = { plus.showPaywall(com.arthurrios.finova.domain.purchases.PaidFeature.SETTINGS) },
            )
            SectionHeader(stringResource(R.string.profile_section_financial))
            SettingRow(
                Icons.Outlined.CreditCard,
                stringResource(R.string.credit_cards_title),
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.ProfileCreditCards),
                onClick = onCreditCards,
            )
            SectionHeader(stringResource(R.string.profile_section_general))
            SettingRow(Icons.Outlined.Settings, stringResource(R.string.profile_settings), modifier = Modifier.coachMarkTarget(CoachMarkTarget.ProfileSettings), onClick = onSettings)
            SectionHeader(stringResource(R.string.profile_section_account))
            // Gift list (docs/gift-list.md): the exact keys a relative sends Arthur. Tap copies.
            val context = androidx.compose.ui.platform.LocalContext.current
            val firebaseUser = remember {
                if (com.google.firebase.FirebaseApp.getApps(context).isEmpty()) null
                else com.google.firebase.auth.FirebaseAuth.getInstance().currentUser
            }
            val copiedText = stringResource(R.string.profile_copied)
            fun copy(label: String, text: String) {
                val clipboard = context.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                clipboard.setPrimaryClip(android.content.ClipData.newPlainText(label, text))
                android.widget.Toast.makeText(context, copiedText, android.widget.Toast.LENGTH_SHORT).show()
            }
            firebaseUser?.email?.let { email ->
                val label = stringResource(R.string.profile_signin_email)
                SettingRow(Icons.Outlined.AlternateEmail, label, value = email) { copy(label, email) }
            }
            firebaseUser?.uid?.let { uid ->
                val label = stringResource(R.string.profile_account_id)
                SettingRow(Icons.Outlined.Badge, label, value = uid) { copy(label, uid) }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(56.dp)
                    .clip(RoundedCornerShape(CornerRadius.Large))
                    .background(FinovaColors.Gray100)
                    .clickable { confirmLogout = true }
                    .padding(horizontal = Spacing.S4),
            ) {
                Icon(painterResource(R.drawable.ic_logout), contentDescription = null, tint = FinovaColors.MainRed, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(Spacing.S3))
                Text(stringResource(R.string.profile_logout), style = FinovaType.TitleSM, color = FinovaColors.MainRed)
            }
            Text(
                viewModel.appVersion,
                style = FinovaType.TextXS,
                color = FinovaColors.Gray500,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(top = Spacing.S2),
            )
        }
    }

    if (confirmLogout) {
        AlertDialog(
            onDismissRequest = { confirmLogout = false },
            title = { Text(stringResource(R.string.profile_logout)) },
            text = { Text(stringResource(R.string.profile_logout_message)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmLogout = false
                    viewModel.logout()
                    onLoggedOut()
                }) { Text(stringResource(R.string.profile_logout), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmLogout = false }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        title.uppercase(),
        style = FinovaType.TextXS,
        color = FinovaColors.Gray500,
        modifier = Modifier.padding(start = Spacing.S2, top = Spacing.S2),
    )
}

/** A 56dp settings row: icon, label, chevron. */
@Composable
fun SettingRow(icon: ImageVector, label: String, value: String? = null, modifier: Modifier = Modifier, iconTint: androidx.compose.ui.graphics.Color = FinovaColors.Gray600, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .height(56.dp)
            .clip(RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .clickable(onClick = onClick)
            .padding(horizontal = Spacing.S4),
    ) {
        Icon(icon, contentDescription = null, tint = iconTint, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(Spacing.S3))
        Text(label, style = FinovaType.TitleSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
        if (value != null) {
            Text(value, style = FinovaType.TextSM, color = FinovaColors.Gray500, maxLines = 1,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 200.dp))
            Spacer(Modifier.width(Spacing.S2))
        }
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
    }
}
