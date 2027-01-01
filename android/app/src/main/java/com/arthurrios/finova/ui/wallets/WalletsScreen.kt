package com.arthurrios.finova.ui.wallets

import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.wallet.WalletTransferSide
import com.arthurrios.finova.ui.components.RoundIconButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/**
 * The Wallets tab: every balance by currency, the approximate total and the actions. Port of
 * BalancesViewController (mockup b). A tab root: no back button.
 */
@Composable
fun WalletsScreen(
    viewModel: WalletsViewModel,
    onOpenMain: () -> Unit,
    onOpenWallet: (String) -> Unit,
    onNewWallet: () -> Unit,
    /** Family groups: an adult who shares their own money with the owner. */
    onOpenLinked: (groupId: String, uid: String) -> Unit = { _, _ -> },
    onTogether: (groupId: String) -> Unit = {},
) {
    var movesFamilyMoney by remember { mutableStateOf(false) }
    var namesMain by remember { mutableStateOf(false) }
    val canMove = com.arthurrios.finova.ui.family.rememberCanMoveMoney()
    // Family groups (layer 1, iOS newWallet): only the owner makes the group's wallets. A lock on
    // the button, and the reason on a tap, before any form opens.
    val manageLock = com.arthurrios.finova.ui.groups.rememberGroupLock(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets)
    val newWallet = { if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(manageLock)) onNewWallet() }
    val state by viewModel.balances.collectAsStateWithLifecycle()
    var transferFrom by remember { mutableStateOf<String?>(null) }
    val hidden = state.hidden
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = stringResource(R.string.wallet_list_title),
            subtitle = stringResource(R.string.wallet_balances_subtitle),
            onBack = null,
            trailing = {
                RoundIconButton(onClick = viewModel::toggleValues) {
                    Icon(
                        painterResource(if (hidden) R.drawable.ic_eye else R.drawable.ic_eye_closed),
                        contentDescription = stringResource(if (hidden) R.string.month_card_show_values else R.string.month_card_hide_values),
                        modifier = Modifier.size(24.dp),
                    )
                }
            },
        )
        if (!state.isLoaded) return@Column
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) {
            WalletListCard(stringResource(R.string.wallet_balances_by_currency), count = null, modifier = Modifier.coachMarkTarget(CoachMarkTarget.WalletsList)) {
                WalletRow(
                    title = mainAccountName(),
                    subtitle = state.mainCurrency,
                    amount = WalletText.money(state.mainBalance, state.mainCurrency, hidden),
                    iconText = FxFormat.symbol(state.mainCurrency),
                    chevron = true,
                    onClick = onOpenMain,
                )
                for (group in state.groups) {
                    val several = group.wallets.size > 1
                    WalletRow(
                        title = if (several) stringResource(R.string.wallet_balances_currency_group, group.currency) else group.wallets.first().first.name,
                        subtitle = if (several) stringResource(R.string.wallet_balances_wallet_count, group.currency, group.wallets.size) else group.currency,
                        amount = WalletText.money(group.total, group.currency, hidden),
                        iconText = FxFormat.symbol(group.currency),
                        chevron = true,
                        onClick = { onOpenWallet(group.wallets.first().first.uuid) },
                    )
                    if (several) for ((wallet, balance) in group.wallets) {
                        WalletRow(
                            title = wallet.name, subtitle = null, amount = WalletText.money(balance, wallet.currency, hidden),
                            chevron = true, background = FinovaColors.Gray200, indent = true,
                            onClick = { onOpenWallet(wallet.uuid) },
                        )
                    }
                }
            }
            if (viewModel.canNameMain) Text(
                stringResource(R.string.main_account_rename), style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta,
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.WalletsRename).clickable { namesMain = true }.padding(horizontal = Spacing.S1, vertical = Spacing.S2),
            )
            if (state.groups.isNotEmpty()) {
                Box(Modifier.coachMarkTarget(CoachMarkTarget.WalletsTotal)) {
                    BalancesTotalCard(state, hidden, onSelect = viewModel::selectAhead, monthTitle = { viewModel.readDate(it) })
                }
                state.income?.let { Box(Modifier.coachMarkTarget(CoachMarkTarget.WalletsIncome)) { MonthIncomeCard(it, hidden, onShift = viewModel::shiftIncomeMonth) } }
                Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    WalletGhostButton(stringResource(R.string.wallet_screen_transfer), { transferFrom = state.groups.first().wallets.first().first.uuid }, Modifier.weight(1f).coachMarkTarget(CoachMarkTarget.WalletsTransfer))
                    WalletGhostButton(stringResource(R.string.wallet_balances_new_wallet), newWallet, Modifier.weight(1f).coachMarkTarget(CoachMarkTarget.WalletsNew), locked = manageLock != null)
                }
            } else {
                WalletCard {
                    Text(stringResource(R.string.wallet_intro_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                    Text(stringResource(R.string.wallet_balances_empty_body), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    Text(stringResource(R.string.wallet_intro_body2), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    Text(stringResource(R.string.wallet_intro_body3), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    // No wallets yet: Transfer still moves money between Personal and the family group.
                    if (canMove) WalletGhostButton(stringResource(R.string.wallet_screen_transfer), { movesFamilyMoney = true }, Modifier.weight(1f).coachMarkTarget(CoachMarkTarget.WalletsTransfer))
                    WalletGhostButton(stringResource(R.string.wallet_balances_new_wallet), newWallet, Modifier.weight(1f).coachMarkTarget(CoachMarkTarget.WalletsNew), locked = manageLock != null)
                }
            }
            com.arthurrios.finova.ui.family.FamilyLinkedCard(hidden, onOpenLinked, onTogether)
        }
    }
    if (namesMain) MainNameDialog(onSave = { namesMain = false; viewModel.nameMain(it) }) { namesMain = false }
    if (movesFamilyMoney) com.arthurrios.finova.ui.family.FamilyTransferSheet(
        androidx.compose.ui.platform.LocalContext.current.appContainer.spaceNow().groupId,
        onWallets = state.groups.firstOrNull()?.let { first -> { movesFamilyMoney = false; transferFrom = first.wallets.first().first.uuid } },
    ) { movesFamilyMoney = false }
    transferFrom?.let { uuid ->
        WalletTransferSheet(
            onFamily = if (canMove) { { transferFrom = null; movesFamilyMoney = true } } else null,
            viewModel = viewModel,
            initialFrom = WalletTransferSide.Main,
            initialTo = WalletTransferSide.Of(uuid),
            onDismiss = { transferFrom = null },
        )
    }
}

@Composable
internal fun MainNameDialog(onSave: (String) -> Unit, onDismiss: () -> Unit) {
    val saved = mainAccountNameOrNull().orEmpty()
    var name by remember(saved) { mutableStateOf(saved) }
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.main_account_rename_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
                Text(stringResource(R.string.main_account_rename_body))
                com.arthurrios.finova.ui.components.FinovaTextField(
                    name, { name = it.take(com.arthurrios.finova.data.sync.SyncedSettings.MAIN_ACCOUNT_NAME_MAX) }, stringResource(R.string.wallet_balances_main),
                )
            }
        },
        confirmButton = { androidx.compose.material3.TextButton(onClick = { onSave(name) }) { Text(stringResource(R.string.wallet_save)) } },
        dismissButton = { androidx.compose.material3.TextButton(onClick = onDismiss) { Text(stringResource(R.string.wallet_cancel)) } },
        containerColor = FinovaColors.Gray100,
    )
}

/**
 * "Income this month": one total in the main currency and one row per account in its own currency,
 * with the converted value under it. Has its own month arrows (the tab shows no month).
 */
@Composable
private fun MonthIncomeCard(
    income: com.arthurrios.finova.domain.wallet.WalletMonthIncome,
    hidden: Boolean,
    onShift: (Long) -> Unit,
) {
    val main = income.mainCurrency
    WalletListCard(stringResource(R.string.wallet_income_title), count = null) {
        Column(
            Modifier.padding(start = Spacing.S4, end = Spacing.S4, bottom = Spacing.S3),
            verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        ) {
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                androidx.compose.material3.IconButton(onClick = { onShift(-1) }) {
                    Icon(
                        painterResource(R.drawable.ic_chevron_left), stringResource(R.string.wallet_income_previous),
                        tint = FinovaColors.Gray700, modifier = Modifier.size(16.dp),
                    )
                }
                Text(
                    com.arthurrios.finova.ui.history.longMonth(income.month),
                    style = FinovaType.TextSMBold, color = FinovaColors.Gray700,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    modifier = Modifier.weight(1f).semantics { heading() },
                )
                androidx.compose.material3.IconButton(onClick = { onShift(1) }) {
                    Icon(
                        painterResource(R.drawable.ic_chevron_right), stringResource(R.string.wallet_income_next),
                        tint = FinovaColors.Gray700, modifier = Modifier.size(16.dp),
                    )
                }
            }
            Text(
                (if (income.isEstimate) "≈ " else "") + WalletText.money(income.totalMainMinor, main, hidden),
                style = FinovaType.TitleLG, color = FinovaColors.Gray700,
            )
            Text(stringResource(R.string.wallet_income_total, main), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        val mainName = mainAccountName()
        val noRate = stringResource(R.string.wallet_income_no_rate_short)
        for (row in income.rows) {
            val converted = when {
                row.isMain -> null
                row.mainMinor == null -> noRate
                else -> (if (row.isEstimate) "≈ " else "") + WalletText.money(row.mainMinor, main, hidden)
            }
            WalletRow(
                title = row.name ?: mainName,
                subtitle = listOfNotNull(row.currency, converted).joinToString(" · "),
                amount = WalletText.money(row.ownMinor, row.currency, hidden),
                iconText = FxFormat.symbol(row.currency),
                amountColor = if (row.ownMinor > 0) FinovaColors.MainGreen else FinovaColors.Gray700,
            )
        }
        androidx.compose.material3.HorizontalDivider(color = FinovaColors.Gray200)
        Column(Modifier.padding(Spacing.S4), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
            if (income.missingRateCurrencies.isNotEmpty()) {
                Text(
                    stringResource(R.string.wallet_income_missing_rate, income.missingRateCurrencies.joinToString(", ")),
                    style = FinovaType.TextXS, color = FinovaColors.Gray500,
                )
            }
            if (income.isEstimate) Text(stringResource(R.string.wallet_income_estimate_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            Text(stringResource(R.string.wallet_income_transfers_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
    }
}

/**
 * The approximate total, dressed like the month card: the dark card, the total for today and the
 * end of each month ahead as a line with a dot on the chosen month, and the slider. Port of
 * BalancesTotalCard.swift. The rows above follow the chosen month once the slider is let go.
 */
@Composable
private fun BalancesTotalCard(
    state: BalancesUiState,
    hidden: Boolean,
    onSelect: (Int) -> Unit,
    monthTitle: (Int) -> java.time.LocalDate,
) {
    val max = WalletsViewModel.MAX_AHEAD_MONTHS
    var shown by remember(state.aheadMonths) { mutableStateOf(state.aheadMonths) }
    val totals = state.totals
    fun label(months: Int): String = monthTitle(months)
        .format(java.time.format.DateTimeFormatter.ofPattern("MMM/yyyy", java.util.Locale.getDefault()))
        .replace(".", "").lowercase()
    val aheadText = if (shown == 0) null else stringResource(R.string.wallet_balances_until, label(shown))
    val stateText = aheadText ?: stringResource(R.string.wallet_balances_as_of_today)
    Column(
        Modifier.fillMaxWidth()
            .clip(androidx.compose.foundation.shape.RoundedCornerShape(com.arthurrios.finova.ui.theme.CornerRadius.ExtraLarge))
            .background(com.arthurrios.finova.ui.dashboard.CardGradient)
            .padding(Spacing.S5),
        verticalArrangement = Arrangement.spacedBy(Spacing.S2),
    ) {
        Text(stringResource(R.string.wallet_balances_total_title).uppercase(), style = FinovaType.TitleXS, color = FinovaColors.Gray400)
        if (totals == null) {
            Text(stringResource(R.string.wallet_balances_no_rate), style = FinovaType.TextSM, color = FinovaColors.Gray400)
        } else {
            Text(
                "≈ " + WalletText.money(totals[shown.coerceIn(0, totals.lastIndex)], state.mainCurrency, hidden),
                style = FinovaType.TitleLG, color = FinovaColors.Gray100,
            )
            com.arthurrios.finova.ui.dashboard.DailyBalanceChart(
                balances = totals,
                today = 1,
                isFutureMonth = false,
                selectedDay = shown + 1,
                onDayChange = { shown = it - 1; onSelect(it - 1) },
                stateText = stateText,
                modifier = Modifier.padding(bottom = Spacing.S2),
            )
        }
        com.arthurrios.finova.ui.dashboard.DaySlider(
            day = shown + 1,
            daysInMonth = max + 1,
            todayInMonth = 1,
            onDayChange = { shown = it - 1 },
            onChangeFinished = { onSelect(shown) },
            stateText = stateText,
        )
        Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            androidx.compose.material3.TextButton(
                onClick = { shown = 0; onSelect(0) },
                enabled = shown != 0,
                colors = androidx.compose.material3.ButtonDefaults.textButtonColors(
                    contentColor = FinovaColors.MainMagenta, disabledContentColor = FinovaColors.Gray400,
                ),
                contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp),
            ) { Text(stringResource(R.string.wallet_balances_as_of_today), style = FinovaType.TextSMBold) }
            androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
            if (aheadText != null) Text(aheadText, style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta)
        }
        state.groups.mapNotNull { it.rateLine }.forEach { Text(it, style = FinovaType.TextXS, color = FinovaColors.Gray400) }
        Text(stringResource(R.string.wallet_balances_estimate_note), style = FinovaType.TextXS, color = FinovaColors.Gray400)
    }
}
