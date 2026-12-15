package com.arthurrios.finova.ui.paywall

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.DocumentScanner
import androidx.compose.material.icons.outlined.Wallet
import androidx.compose.material3.AlertDialog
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.purchases.PaywallOption
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch

/**
 * Subscriptions (2.0): shows the paywall whenever [com.arthurrios.finova.data.purchases.Entitlements.paywallRequest]
 * asks for it. Sits once at the app root (MainActivity), so a gate
 * anywhere only calls `entitlements.requirePlus(...)`.
 */
@Composable
fun PaywallHost() {
    val context = LocalContext.current
    val container = context.appContainer
    val entitlements = container.entitlements
    val request by entitlements.paywallRequest.collectAsStateWithLifecycle()
    request?.let { feature -> PaywallDialog(feature, onClose = entitlements::paywallClosed) }
}

/**
 * Founders: once per login, say nothing was taken away and Plus is theirs (plan 4a). Placed on the
 * Dashboard only, so it never covers a sheet, an import or a settings screen.
 */
@Composable
fun FounderNote() {
    val context = LocalContext.current
    val container = context.appContainer
    val plan by container.entitlements.state.collectAsStateWithLifecycle()
    val prefs = remember { context.getSharedPreferences("nituva_entitlements_ui", android.content.Context.MODE_PRIVATE) }
    val uid = container.authRepository.currentUser()?.firebaseUid
    var founderNote by remember { mutableStateOf(false) }
    LaunchedEffect(plan.isFounder, uid) {
        if (plan.isFounder && uid != null && !prefs.getBoolean("founderWelcome.$uid", false)) {
            prefs.edit().putBoolean("founderWelcome.$uid", true).apply()
            founderNote = true
        }
    }
    if (founderNote) FounderNoteDialog(onDismiss = { founderNote = false })
}

/** The Founder note itself, with no state (the debug screenshot screen shows it too). */
@Composable
internal fun FounderNoteDialog(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Outlined.AutoAwesome, contentDescription = null, tint = FinovaColors.IconAccent) },
        title = { Text(stringResource(R.string.founder_title), style = FinovaType.TitleMD, textAlign = TextAlign.Center) },
        text = { Text(stringResource(R.string.founder_body), style = FinovaType.TextSM) },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.founder_ok), color = FinovaColors.AccentText) } },
        containerColor = FinovaColors.SheetSurface,
    )
}

@Composable
private fun PaywallDialog(feature: PaidFeature, onClose: () -> Unit) {
    val context = LocalContext.current
    val activity = androidx.activity.compose.LocalActivity.current
    val container = context.appContainer
    val entitlements = container.entitlements
    val plan by entitlements.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var options by remember { mutableStateOf<List<PaywallOption>?>(null) }
    var selected by remember { mutableStateOf<PaywallOption?>(null) }
    var message by remember { mutableStateOf<Int?>(null) }
    var busy by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        // Android sells Plus only (AndroidPlans.FAMILY_OFFERED is off): never ask Play for Family.
        val loaded = runCatching { container.billing.options(family = false) }.getOrDefault(emptyList())
        options = loaded
        selected = loaded.firstOrNull { it.basePlanId == PlayProducts.BASE_YEARLY } ?: loaded.firstOrNull()
        if (loaded.isEmpty()) message = R.string.paywall_error_load
    }
    // A purchase that went through closes the paywall.
    val startedFree = remember { !entitlements.hasPlus }
    LaunchedEffect(plan.tier) { if (startedFree && plan.tier?.hasPlusFeatures == true) onClose() }

    val alreadyPlus = plan.isFounder || plan.tier?.hasPlusFeatures == true

    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        PaywallContent(
            feature = feature,
            isFounder = plan.isFounder,
            alreadyPlus = alreadyPlus,
            hasPaidPlan = plan.tier?.hasPlusFeatures == true,
            options = options,
            selected = selected,
            busy = busy,
            message = message,
            onSelect = { selected = it },
            onBuy = { option ->
                activity?.let { host ->
                    val result = container.billing.launch(host, option)
                    if (result.responseCode != com.android.billingclient.api.BillingClient.BillingResponseCode.OK) message = R.string.paywall_error_buy
                }
            },
            onRestore = {
                busy = true
                scope.launch {
                    entitlements.refreshStore()
                    busy = false
                    message = if (entitlements.hasPlus) R.string.paywall_restore_done else R.string.paywall_restore_none
                }
            },
            onManage = { open(context, PlayProducts.manageUrl(context.packageName)) },
            onClose = onClose,
        )
    }
}

/** The paywall page with no state of its own (the debug screenshot screen shows it with sample prices). */
@Composable
internal fun PaywallContent(
    feature: PaidFeature,
    isFounder: Boolean,
    alreadyPlus: Boolean,
    hasPaidPlan: Boolean,
    options: List<PaywallOption>?,
    selected: PaywallOption?,
    busy: Boolean,
    message: Int?,
    onSelect: (PaywallOption) -> Unit,
    onBuy: (PaywallOption) -> Unit,
    onRestore: () -> Unit,
    onManage: () -> Unit,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    Box(Modifier.fillMaxSize().background(FinovaColors.SheetSurface).statusBarsPadding().navigationBarsPadding()) {
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = Spacing.S6, vertical = Spacing.S4)
                .padding(top = Spacing.S10),
        ) {
            Text(stringResource(R.string.paywall_title_plus), style = FinovaType.TitleLG, color = FinovaColors.Gray700, modifier = Modifier.semantics { heading() })
            reasonText(feature)?.let { Text(it, style = FinovaType.TextSM, color = FinovaColors.Gray600) }
            when {
                isFounder -> Text(stringResource(R.string.paywall_status_founder), style = FinovaType.TextSMBold, color = FinovaColors.AccentText)
                alreadyPlus -> Text(stringResource(R.string.paywall_status_plus), style = FinovaType.TextSMBold, color = FinovaColors.AccentText)
            }
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3), modifier = Modifier.padding(bottom = Spacing.S2)) {
                Feature(Icons.Outlined.Block, R.string.paywall_feature_no_ads)
                Feature(Icons.Outlined.Wallet, R.string.paywall_feature_wallets)
                Feature(Icons.Outlined.DocumentScanner, R.string.paywall_feature_pdf)
                Feature(Icons.Outlined.Category, R.string.paywall_feature_categories)
                Feature(Icons.Outlined.BarChart, R.string.paywall_feature_budgets)
                Feature(Icons.Outlined.CloudSync, R.string.paywall_feature_sync)
            }
            if (!alreadyPlus) {
                when (val list = options) {
                    null -> CircularProgressIndicator(color = FinovaColors.MainMagenta, modifier = Modifier.align(Alignment.CenterHorizontally))
                    else -> list.forEach { option -> OptionCard(option, option == selected) { onSelect(option) } }
                }
                selected?.let { option ->
                    FinovaButton(
                        text = stringResource(if (option.trialDays != null) R.string.paywall_buy_trial else R.string.paywall_buy),
                        loading = busy,
                        onClick = { onBuy(option) },
                    )
                }
            }
            message?.let { Text(stringResource(it), style = FinovaType.TextSM, color = FinovaColors.Gray600, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) }
            TextButton(onClick = onRestore, modifier = Modifier.fillMaxWidth()) { Text(stringResource(R.string.paywall_restore), style = FinovaType.TextSMBold, color = FinovaColors.AccentText) }
            if (hasPaidPlan) {
                TextButton(onClick = onManage, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.paywall_manage), style = FinovaType.TextSMBold, color = FinovaColors.AccentText)
                }
            }
            Text(stringResource(R.string.paywall_legal_android), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                TextButton(onClick = { open(context, PlayProducts.TERMS_URL) }) { Text(stringResource(R.string.paywall_terms), style = FinovaType.TextXS, color = FinovaColors.AccentText) }
                TextButton(onClick = { open(context, PlayProducts.PRIVACY_URL) }) { Text(stringResource(R.string.paywall_privacy), style = FinovaType.TextXS, color = FinovaColors.AccentText) }
            }
        }
        IconButton(onClick = onClose, modifier = Modifier.align(Alignment.TopEnd).padding(Spacing.S2)) {
            Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.paywall_close), tint = FinovaColors.Gray700)
        }
    }
}

@Composable
private fun reasonText(feature: PaidFeature): String? = when (feature) {
    PaidFeature.EXTRA_WALLET -> stringResource(R.string.paywall_reason_wallet)
    PaidFeature.PDF_IMPORT -> stringResource(R.string.paywall_reason_pdf)
    PaidFeature.CUSTOM_CATEGORY -> stringResource(R.string.paywall_reason_categories)
    PaidFeature.ALL_CURRENCY_BUDGETS -> stringResource(R.string.paywall_reason_budgets)
    PaidFeature.CLOUD_SYNC -> stringResource(R.string.paywall_reason_sync)
    PaidFeature.FAMILY_GROUP ->
        if (com.arthurrios.finova.domain.purchases.AndroidPlans.FAMILY_OFFERED) stringResource(R.string.paywall_reason_family) else null
    PaidFeature.NO_ADS, PaidFeature.SETTINGS -> null
}

@Composable
private fun Feature(icon: ImageVector, text: Int) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, contentDescription = null, tint = FinovaColors.IconAccent, modifier = Modifier.size(24.dp))
        Spacer(Modifier.size(Spacing.S3))
        Text(stringResource(text), style = FinovaType.TextSM, color = FinovaColors.Gray700)
    }
}

/** The billed amount is the biggest text; the trial line is smaller (Play subscription policy). */
@Composable
private fun OptionCard(option: PaywallOption, selected: Boolean, onClick: () -> Unit) {
    val name = stringResource(
        when (option.basePlanId) {
            PlayProducts.BASE_YEARLY -> R.string.paywall_option_yearly
            PlayProducts.BASE_MONTHLY -> R.string.paywall_option_monthly
            else -> R.string.paywall_option_lifetime
        },
    )
    val price = when {
        option.period?.endsWith("Y") == true -> stringResource(R.string.paywall_price_year, option.price)
        option.period?.endsWith("M") == true -> stringResource(R.string.paywall_price_month, option.price)
        else -> stringResource(R.string.paywall_price_once, option.price)
    }
    val detail = when {
        option.trialDays != null -> stringResource(R.string.paywall_trial, option.trialDays, price)
        option.productId == PlayProducts.PLUS_LIFETIME -> stringResource(
            if (com.arthurrios.finova.domain.purchases.AndroidPlans.FAMILY_OFFERED) R.string.paywall_option_lifetime_detail
            else R.string.paywall_option_lifetime_detail_plus_only,
        )
        else -> null
    }
    Column(
        verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
            .background(FinovaColors.Surface)
            .border(if (selected) 2.dp else 1.dp, if (selected) FinovaColors.MainMagenta else FinovaColors.Gray300, RoundedCornerShape(CornerRadius.ExtraLarge))
            .clickable(role = Role.RadioButton, onClick = onClick)
            .padding(horizontal = Spacing.S4, vertical = Spacing.S3),
    ) {
        Text(name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
        Text(price, style = FinovaType.TitleMD, color = FinovaColors.Gray700)
        detail?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.Gray600) }
    }
}

private fun open(context: android.content.Context, url: String) {
    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}

/** The Settings row text for the user's plan ("" while unknown). */
@Composable
fun planStatusText(tier: PlanTier?, isFounder: Boolean, fromGift: Boolean = false): String = when {
    fromGift -> stringResource(R.string.settings_plus_status_gift)
    tier == PlanTier.FAMILY_OWNER || tier == PlanTier.FAMILY_MEMBER -> stringResource(R.string.settings_plus_status_family)
    tier == PlanTier.PLUS -> stringResource(R.string.settings_plus_status_plus)
    isFounder -> stringResource(R.string.settings_plus_status_founder)
    tier == null -> ""
    else -> stringResource(R.string.settings_plus_status_free)
}
