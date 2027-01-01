package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.wallet.SplitIncome
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.domain.wallet.WalletTransferSide
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

private sealed interface AccountSheet {
    data object Transfer : AccountSheet
    data class Entry(val kind: WalletEntryKind) : AccountSheet
    data object Edit : AccountSheet
}

/**
 * One wallet: dark balance card with its actions, the currency budget card, the entries and
 * "Edit wallet". Port of WalletViewController (mockup c).
 */
@Composable
fun WalletAccountScreen(
    viewModel: WalletsViewModel,
    walletUuid: String,
    onBack: () -> Unit,
    onOpenBudget: (String) -> Unit,
    onOpenEntry: (String) -> Unit,
) {
    LaunchedEffect(walletUuid) { viewModel.open(walletUuid) }
    val account by viewModel.account.collectAsStateWithLifecycle()
    val gone by viewModel.accountGone.collectAsStateWithLifecycle()
    val balances by viewModel.balances.collectAsStateWithLifecycle()
    LaunchedEffect(gone) { if (gone) onBack() }
    var sheet by remember { mutableStateOf<AccountSheet?>(null) }
    // Family groups (layer 1, iOS didTapEdit): only the owner edits the group's wallets.
    val manageLock = com.arthurrios.finova.ui.groups.rememberGroupLock(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets)
    val ui = account?.takeIf { it.wallet.uuid == walletUuid }
    val hidden = balances.hidden
    val main = balances.mainCurrency
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = ui?.wallet?.name?.uppercase().orEmpty(),
            subtitle = ui?.let { stringResource(R.string.wallet_screen_subtitle, it.wallet.currency) },
            onBack = onBack,
        )
        if (ui == null) return@Column
        val wallet = ui.wallet
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(Spacing.S4).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) {
            // Balance card (dark, like the dashboard month card). Today, like the main balance.
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.ExtraLarge)).background(FinovaColors.Gray700).padding(Spacing.S5),
                verticalArrangement = Arrangement.spacedBy(Spacing.S2),
            ) {
                WalletCaption(stringResource(R.string.wallet_screen_balance), FinovaColors.Gray400)
                Text(WalletText.money(ui.balance, wallet.currency, hidden), style = FinovaType.TitleLG, color = FinovaColors.Gray100)
                val notInMain = stringResource(R.string.wallet_screen_not_in_main)
                val note = ui.approxInMain?.takeIf { !hidden }?.let {
                    stringResource(R.string.wallet_screen_approx_today, WalletText.money(it, main)) + " · " + notInMain
                } ?: notInMain
                Text(note, style = FinovaType.TextSM, color = FinovaColors.Gray400)
                Row(Modifier.padding(top = Spacing.S2), horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    DarkAction(stringResource(R.string.wallet_screen_transfer), primary = true, Modifier.weight(1.2f)) { sheet = AccountSheet.Transfer }
                    DarkAction(stringResource(R.string.wallet_screen_add_expense), primary = false, Modifier.weight(1f)) { sheet = AccountSheet.Entry(WalletEntryKind.Expense) }
                    DarkAction(stringResource(R.string.wallet_screen_add_income), primary = false, Modifier.weight(1f)) { sheet = AccountSheet.Entry(WalletEntryKind.Income) }
                }
            }
            // Budget summary for the wallet's currency (shared by its wallets).
            WalletCard(Modifier.clickable { onOpenBudget(ui.planKey) }, spacing = Spacing.S2) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        stringResource(R.string.wallet_budget_card_title, wallet.currency, WalletText.monthShort(ui.month)).uppercase(),
                        style = FinovaType.TitleXS, color = FinovaColors.Gray500, modifier = Modifier.weight(1f),
                    )
                    Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
                }
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    Text(WalletText.money(ui.used, wallet.currency, hidden), style = FinovaType.TitleMD, color = FinovaColors.Gray700)
                    Text(
                        ui.budget?.let { stringResource(R.string.wallet_budget_of, WalletText.money(it, wallet.currency, hidden)) }
                            ?: stringResource(R.string.wallet_budget_no_budget),
                        style = FinovaType.TextSM, color = FinovaColors.Gray500,
                    )
                }
                WalletProgress(ui.used, ui.budget ?: 0)
                ui.followsPercent?.let {
                    Text(stringResource(R.string.wallet_budget_follows_short, wallet.currency, it), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                }
            }
            WalletListCard(stringResource(R.string.wallet_screen_entries), ui.entries.size) {
                if (ui.entries.isEmpty()) {
                    WalletRow(
                        title = stringResource(R.string.wallet_screen_no_entries),
                        subtitle = stringResource(R.string.wallet_screen_no_entries_body),
                        amount = null,
                        iconText = FxFormat.symbol(wallet.currency),
                    )
                } else ui.entries.forEach { e ->
                    WalletEntryRow(e, wallet.currency, main, hidden, ui.others[e.uuid]) { onOpenEntry(e.uuid) }
                }
            }
            WalletGhostButton(
                stringResource(R.string.wallet_screen_edit),
                { if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(manageLock)) sheet = AccountSheet.Edit },
                locked = manageLock != null,
            )
        }
        when (val s = sheet) {
            AccountSheet.Transfer -> WalletTransferSheet(viewModel, WalletTransferSide.Of(walletUuid), WalletTransferSide.Main, onDismiss = { sheet = null })
            is AccountSheet.Entry -> WalletEntrySheet(viewModel, walletUuid, s.kind, onDismiss = { sheet = null })
            AccountSheet.Edit -> WalletFormSheet(viewModel, wallet, onDismiss = { sheet = null }, onDeleted = onBack)
            null -> Unit
        }
    }
}

@Composable
private fun DarkAction(text: String, primary: Boolean, modifier: Modifier, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        shape = RoundedCornerShape(CornerRadius.Large),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (primary) FinovaColors.MainMagenta else FinovaColors.Gray600,
            contentColor = FinovaColors.Gray100,
        ),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = Spacing.S2),
        modifier = modifier.height(Spacing.S10),
    ) { Text(text, style = FinovaType.ButtonSM, maxLines = 1, overflow = TextOverflow.Ellipsis) }
}

// ---- One entry: details, edit, delete. A transfer shows both legs. --------------------------------

private data class EntryDetailsUi(
    val entry: WalletEntry,
    val wallet: Wallet,
    val mainLeg: WalletService.MainLeg?,
    val splitParent: Pair<SplitIncome, String>?,
    /** The wallet on the other side of a transfer. Null: the main account. */
    val other: Wallet? = null,
)

/** Port of WalletEntryDetailsViewController. */
@Composable
fun WalletEntryDetailsScreen(
    viewModel: WalletsViewModel,
    entryUuid: String,
    onBack: () -> Unit,
    onOpenTransaction: (Long) -> Unit,
) {
    val service = viewModel.service
    val changes by service.changes.collectAsStateWithLifecycle()
    var ui by remember { mutableStateOf<EntryDetailsUi?>(null) }
    var loaded by remember { mutableStateOf(false) }
    LaunchedEffect(entryUuid, changes) {
        val e = service.entry(entryUuid)
        val w = e?.let { service.wallet(it.walletUuid) }
        ui = if (e == null || w == null) null else EntryDetailsUi(
            e, w,
            e.transferUuid?.let { service.mainLeg(it) },
            e.splitOfTransactionId?.let { id -> service.splitIncome(id)?.let { (income, row) -> income to row.title } },
            (service.otherSide(e) as? WalletTransferSide.Of)?.let { service.wallet(it.walletUuid) },
        )
        loaded = true
    }
    LaunchedEffect(loaded, ui) { if (loaded && ui == null) onBack() }
    var editing by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val balances by viewModel.balances.collectAsStateWithLifecycle()
    val main = balances.mainCurrency
    val d = ui
    val isTransfer = d?.entry?.transferUuid != null
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = stringResource(if (isTransfer) R.string.wallet_details_transfer_title else R.string.wallet_details_title),
            subtitle = d?.wallet?.name,
            onBack = onBack,
        )
        if (d == null) return@Column
        val e = d.entry
        val wallet = d.wallet
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(Spacing.S4).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) {
            val (amountText, color) = when (e.kind) {
                WalletEntryKind.Income -> WalletText.signed(e.amountMinor, wallet.currency) to FinovaColors.MainGreen
                WalletEntryKind.Expense -> WalletText.signed(-e.amountMinor, wallet.currency) to FinovaColors.MainRed
                else -> ((if (e.signedAmount < 0) "−" else "+") + WalletText.money(e.amountMinor, wallet.currency)) to FinovaColors.Gray700
            }
            WalletCard(spacing = Spacing.S2) {
                WalletCaption(kindName(e, d.other))
                Text(amountText, style = FinovaType.TitleLG, color = color)
                if (!e.title.isNullOrBlank()) Text(e.title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            }
            WalletCard {
                KeyValue(stringResource(R.string.wallet_details_date), e.date.format(com.arthurrios.finova.ui.format.LocaleDates.numericDate()))
                if (!isTransfer && e.kind != WalletEntryKind.Adjustment) {
                    KeyValue(stringResource(R.string.wallet_details_category), categoryName(e))
                }
                KeyValue(stringResource(R.string.wallet_details_wallet), "${wallet.name} · ${wallet.currency}")
                if (e.kind == WalletEntryKind.Income) e.counterAmountMinor?.let {
                    KeyValue(
                        stringResource(if (e.hasFinalValue) R.string.fx_received_title else R.string.wallet_details_value_then),
                        (if (e.hasFinalValue) "" else "≈ ") + WalletText.money(it, main),
                    )
                }
            }
            d.splitParent?.let { (income, title) ->
                WalletCard(Modifier.clickable { e.splitOfTransactionId?.let(onOpenTransaction) }) {
                    Text(
                        stringResource(R.string.wallet_split_part_of, title, WalletText.money(income.sourceMinor, income.currency)),
                        style = FinovaType.TextSMBold, color = FinovaColors.Gray700,
                    )
                }
            }
            if (isTransfer) {
                val toWallet = e.kind == WalletEntryKind.TransferIn
                val otherCurrency = d.other?.currency ?: main
                val mainText = WalletText.money(d.mainLeg?.amount ?: e.counterAmountMinor ?: 0, otherCurrency)
                val walletText = WalletText.money(e.amountMinor, wallet.currency)
                WalletListCard(stringResource(R.string.wallet_details_legs), 2) {
                    WalletRow(
                        d.other?.name ?: mainAccountName(),
                        stringResource(if (toWallet) R.string.wallet_details_leg_out else R.string.wallet_details_leg_in),
                        (if (toWallet) "−" else "+") + mainText,
                        iconText = FxFormat.symbol(otherCurrency),
                    )
                    WalletRow(
                        wallet.name,
                        stringResource(if (toWallet) R.string.wallet_details_leg_in else R.string.wallet_details_leg_out),
                        (if (toWallet) "+" else "−") + walletText,
                        iconText = FxFormat.symbol(wallet.currency),
                    )
                }
                // The rate is main currency per unit, so its other side is whichever isn't in the main one.
                val rateCurrency = if (wallet.currency == main) otherCurrency else wallet.currency
                if (d.other == null || e.rateMicros != null && rateCurrency != main) WalletCard {
                    WalletCaption(stringResource(R.string.wallet_details_costs))
                    e.rateMicros?.let { KeyValue(stringResource(R.string.wallet_transfer_rate_used), FxFormat.rate(it, rateCurrency, main), bold = true) }
                    e.marketRateMicros?.let { KeyValue(stringResource(R.string.wallet_costs_market_rate), FxFormat.rate(it, wallet.currency, main)) }
                    e.costs?.let { c ->
                        if (c.spreadMicros > 0) KeyValue(stringResource(R.string.wallet_costs_spread), WalletText.money(c.spreadMicros / 10_000, main))
                        if (c.feeBps > 0) KeyValue(stringResource(R.string.wallet_costs_fee_line, bpsText(c.feeBps)), e.feeMainMinor?.let { WalletText.money(it, main) } ?: "—")
                        if ((c.iofBps ?: 0) > 0) KeyValue(stringResource(R.string.wallet_costs_iof_line, bpsText(c.iofBps)), e.iofMainMinor?.let { WalletText.money(it, main) } ?: "—")
                        if (c.fixedFeeMinor > 0) KeyValue(stringResource(R.string.wallet_costs_fixed_line), WalletText.money(c.fixedFeeMinor, c.fixedFeeCurrency ?: wallet.currency))
                    }
                    Text(stringResource(R.string.wallet_details_costs_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
                Text(stringResource(R.string.wallet_details_both_legs), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            if (e.kind != WalletEntryKind.Adjustment) {
                WalletGhostButton(stringResource(if (isTransfer) R.string.wallet_details_edit_transfer else R.string.wallet_details_edit), { editing = true })
            }
            WalletDangerButton(stringResource(if (isTransfer) R.string.wallet_details_delete_transfer else R.string.wallet_details_delete), { confirmDelete = true })
        }
        if (editing) {
            if (isTransfer) {
                val toWallet = e.kind == WalletEntryKind.TransferIn
                val otherSide = d.other?.let { WalletTransferSide.Of(it.uuid) } ?: WalletTransferSide.Main
                WalletTransferSheet(
                    viewModel,
                    if (toWallet) otherSide else WalletTransferSide.Of(wallet.uuid),
                    if (toWallet) WalletTransferSide.Of(wallet.uuid) else otherSide,
                    editing = e,
                    onDismiss = { editing = false },
                )
            } else WalletEntrySheet(viewModel, wallet.uuid, e.kind, editing = e, onDismiss = { editing = false })
        }
        if (confirmDelete) {
            val series = e.series
            AlertDialog(
                onDismissRequest = { confirmDelete = false },
                title = { Text(stringResource(if (isTransfer) R.string.wallet_entry_delete_transfer_title else R.string.wallet_entry_delete_title)) },
                text = {
                    Column {
                        if (isTransfer) Text(stringResource(R.string.wallet_entry_delete_transfer_body))
                        if (series != null) {
                            // A series asks which rows go, like the main app.
                            listOf(
                                SeriesDeleteOption.ThisOnly to R.string.recurring_delete_current,
                                SeriesDeleteOption.ThisAndLater to R.string.recurring_delete_future,
                                SeriesDeleteOption.All to R.string.recurring_delete_all,
                            ).forEach { (option, label) ->
                                TextButton(onClick = {
                                    confirmDelete = false
                                    viewModel.write({ deleteSeries(e.uuid, option) })
                                }, modifier = Modifier.fillMaxWidth()) { Text(stringResource(label), color = FinovaColors.MainRed) }
                            }
                        }
                    }
                },
                confirmButton = {
                    if (series == null) TextButton(onClick = {
                        confirmDelete = false
                        viewModel.write({ deleteEntry(e.uuid) })
                    }) { Text(stringResource(R.string.wallet_delete), color = FinovaColors.MainRed) }
                },
                dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text(stringResource(R.string.wallet_cancel)) } },
            )
        }
    }
}

@Composable
private fun categoryName(e: WalletEntry): String =
    WalletText.category(e.category, e.kind == WalletEntryKind.Income).displayName()

@Composable
private fun kindName(e: WalletEntry, other: Wallet?): String = when (e.kind) {
    WalletEntryKind.TransferIn, WalletEntryKind.TransferOut -> transferTitle(e.kind == WalletEntryKind.TransferIn, other)
    else -> stringResource(when (e.kind) {
        WalletEntryKind.Income -> R.string.wallet_details_kind_income
        WalletEntryKind.Expense -> R.string.wallet_details_kind_expense
        else -> R.string.wallet_entry_adjustment
    })
}
