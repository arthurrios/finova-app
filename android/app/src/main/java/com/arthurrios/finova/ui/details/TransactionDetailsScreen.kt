package com.arthurrios.finova.ui.details

import androidx.compose.foundation.clickable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.EventAvailable
import androidx.compose.material.icons.outlined.Link
import androidx.compose.ui.graphics.vector.ImageVector
import com.arthurrios.finova.ui.dashboard.CardBody
import com.arthurrios.finova.ui.dashboard.CardHeader
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.LooseSeriesPlan
import com.arthurrios.finova.domain.series.OldCopiesPlan
import com.arthurrios.finova.domain.series.RepeatSeries
import com.arthurrios.finova.domain.series.SeriesEditOption
import com.arthurrios.finova.ui.addtransaction.capitalTitle
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.domain.series.SeriesRepair
import com.arthurrios.finova.ui.addtransaction.AddTransactionRequest
import com.arthurrios.finova.ui.addtransaction.AddTransactionSheet
import com.arthurrios.finova.ui.components.FinovaAccentOutlinedButton
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.RoundIconButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.DeleteTransactionDialog
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.ui.format.HiddenValue
import com.arthurrios.finova.ui.fx.FxBadge
import com.arthurrios.finova.ui.fx.FxFormat
import androidx.compose.material.icons.outlined.Edit
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.format.DateTimeFormatter

private val CardShape = RoundedCornerShape(CornerRadius.ExtraLarge)
// Display only, in the user's own order (en_US 12/20/2026, pt_BR 20/12/2026).
private val DateFormat: DateTimeFormatter get() = com.arthurrios.finova.ui.format.LocaleDates.numericDate()

/** Port of TransactionDetailsView / ViewController on iOS 1.5.2 (cards and payments come later). */
@Composable
fun TransactionDetailsScreen(
    viewModel: TransactionDetailsViewModel,
    onBack: () -> Unit,
    onCreateCard: () -> Unit = {},
    onPayEarly: () -> Unit = {},
    onOpenTransaction: (Long) -> Unit = {},
    /** Opens one part of a split income (its wallet entry). */
    onOpenWalletEntry: (String) -> Unit = {},
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val failure by viewModel.failure.collectAsStateWithLifecycle()
    // After a cancellation, show the refund credit and what it covers; this installment stays behind it.
    val createdRefund by viewModel.createdRefund.collectAsStateWithLifecycle()
    LaunchedEffect(createdRefund) {
        createdRefund?.let {
            viewModel.refundShown()
            onOpenTransaction(it)
        }
    }
    val repair by viewModel.repair.collectAsStateWithLifecycle()
    var repairing by remember { mutableStateOf<SeriesRepair?>(null) }
    var confirmCancel by rememberSaveable { mutableStateOf(false) }
    var confirmUndo by rememberSaveable { mutableStateOf(false) }
    var movingStatement by rememberSaveable { mutableStateOf(false) }
    var enteringReceived by rememberSaveable { mutableStateOf(false) }
    val cards by viewModel.cards.collectAsStateWithLifecycle()
    var showEdit by rememberSaveable { mutableStateOf(false) }
    var showDelete by rememberSaveable { mutableStateOf(false) }
    var splitDelete by remember { mutableStateOf<com.arthurrios.finova.domain.series.SeriesDeleteOption?>(null) }
    var pendingEdit by remember { mutableStateOf<AddTransactionRequest?>(null) }

    LaunchedEffect(state.gone) { if (state.gone) onBack() }
    // One side of money between Personal and a family group: both sides change and go together.
    val family = if (viewModel.isWallet) null else com.arthurrios.finova.ui.family.rememberFamilyTransfer(state.row?.familyTransfer)
    var editsFamily by rememberSaveable { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = stringResource(R.string.details_header_title),
            subtitle = stringResource(R.string.details_header_subtitle),
            onBack = onBack,
            trailing = {
                RoundIconButton(onClick = viewModel::toggleValues) {
                    Icon(
                        painterResource(if (state.valuesHidden) R.drawable.ic_eye else R.drawable.ic_eye_closed),
                        contentDescription = stringResource(if (state.valuesHidden) R.string.month_card_show_values else R.string.month_card_hide_values),
                        modifier = Modifier.size(24.dp),
                    )
                }
            },
        )
        val row = state.row ?: return@Column
        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) {
            InfoCard(row, state)
            DetailsCard(row, state)
            family?.let { com.arthurrios.finova.ui.family.FamilyTransferCard(it) }
            row.foreign?.let { fx ->
                ExchangeRateCard(row, fx, state, viewModel.fx)
            }
            // At any time, before payday too: the user types what the money is worth, and no rate changes it.
            val finalLock = com.arthurrios.finova.ui.groups.rememberRowLock(
                com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, false, viewModel.transactionId,
                owner = { if (viewModel.isWallet) null else currentDatabase().transactions().ownerOf(viewModel.transactionId) },
            )
            state.walletFinalValue?.let { value ->
                Card(stringResource(R.string.fx_details_header)) {
                    DetailRow(
                        stringResource(if (value.typed) R.string.fx_received_title else R.string.wallet_details_value_then),
                        value.valueMinor?.let { (if (value.typed || state.valuesHidden) "" else "≈ ") + Money.formatMasked(it, value.mainCurrency, state.valuesHidden) } ?: "—",
                    )
                }
            }
            if ((row.foreign != null && (state.split?.restMinor ?: 0L) >= 0) || state.walletFinalValue != null) {
                ActionRow(
                    icon = Icons.Outlined.Edit,
                    label = stringResource(R.string.fx_details_enter_received),
                    value = null,
                    onClick = { if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(finalLock)) enteringReceived = true },
                )
            }
            state.split?.let { SplitCard(it, onOpenWalletEntry) }
            if (state.installments.isNotEmpty()) InstallmentsCard(row, state)
            state.statementDue?.let { due ->
                ActionRow(
                    icon = Icons.Outlined.Description,
                    label = stringResource(R.string.move_statement_row),
                    value = due.format(DateTimeFormatter.ofPattern("MMMM yyyy", java.util.Locale.getDefault()))
                        .replaceFirstChar { it.titlecase() },
                    onClick = { movingStatement = true },
                )
            }
            EarlyPaymentAndCancellation(
                state = state,
                onPayEarly = onPayEarly,
                onCancel = { confirmCancel = true },
                onUndo = { confirmUndo = true },
            )
            repair?.let { offer ->
                ActionRow(
                    icon = Icons.Outlined.Link,
                    label = stringResource(if (offer is SeriesRepair.Link) R.string.link_series_entry else R.string.old_copies_entry),
                    value = stringResource(R.string.link_series_entry_count, offer.count),
                    onClick = { repairing = offer },
                )
            }
            // Who added it and who changed what: only for a row of a family group.
            (if (viewModel.isWallet) viewModel.walletEntryUuid(viewModel.transactionId) else row.uuid)?.let { uuid ->
                com.arthurrios.finova.ui.groups.GroupHistoryCard(
                    table = if (viewModel.isWallet) "wallet_entries" else "transactions", uuid = uuid, amount = row.amount, version = row,
                    money = { Money.formatMasked(it, state.currencyCode, state.valuesHidden) },
                )
            }
        }
        // Edit and Delete stay at the bottom, like the iOS footer.
        Column(
            Modifier
                .fillMaxWidth()
                .background(FinovaColors.Gray100)
                .navigationBarsPadding()
                .padding(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
        ) {
            // Family groups (layer 1, iOS TransactionDetailsView.setGroupLocks): a lock on Edit or
            // Delete when this member may not do it, and the reason on a tap, before any form opens.
            val kind = com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS
            val id = viewModel.transactionId
            val owner: suspend com.arthurrios.finova.AppContainer.() -> com.arthurrios.finova.data.db.RowOwner? =
                { if (viewModel.isWallet) null else currentDatabase().transactions().ownerOf(id) }
            val editLock = com.arthurrios.finova.ui.groups.rememberRowLock(kind, false, id, owner = owner)
            val deleteLock = com.arthurrios.finova.ui.groups.rememberRowLock(kind, true, id, owner = owner)
            FinovaButton(text = stringResource(R.string.details_edit), locked = editLock != null, onClick = {
                if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(editLock)) { if (state.row?.familyTransfer != null) editsFamily = true else showEdit = true }
            })
            FinovaAccentOutlinedButton(text = stringResource(R.string.details_delete), locked = deleteLock != null, onClick = {
                if (!com.arthurrios.finova.ui.groups.GroupLocks.ensure(deleteLock)) return@FinovaAccentOutlinedButton
                // A split one-time income asks about its parts instead (iOS SplitDeleteAlert).
                if (state.kind == SeriesKind.Simple && state.splitCount > 0) splitDelete = com.arthurrios.finova.domain.series.SeriesDeleteOption.ThisOnly
                else showDelete = true
            })
        }
    }

    val receivedFor = state.row?.foreign
    val walletValue = state.walletFinalValue
    val receivedText = when {
        walletValue != null -> state.row?.let { FxFormat.amount(it.amount, state.currencyCode) }
        // A split income: ask only for the share that stayed in the main account. With nothing left
        // there, for the whole income.
        receivedFor != null -> FxFormat.amount(state.split?.restMinor?.takeIf { it > 0 } ?: receivedFor.amount, receivedFor.currency)
        else -> null
    }
    if (enteringReceived && receivedText != null) {
        ReceivedAmountDialog(
            fxText = receivedText,
            currencyCode = walletValue?.mainCurrency ?: state.currencyCode,
            onDismiss = { enteringReceived = false },
            onSave = {
                viewModel.saveReceived(it)
                enteringReceived = false
            },
            onUseRate = if (walletValue?.typed ?: (receivedFor?.isReceivedAmount == true)) {
                {
                    viewModel.useExchangeRate()
                    enteringReceived = false
                }
            } else null,
        )
    }

    if (editsFamily && family != null) {
        if (family.mayChange) com.arthurrios.finova.ui.family.FamilyTransferSheet(family.link.groupId, editing = family.link) { editsFamily = false }
        else AlertDialog(
            onDismissRequest = { editsFamily = false },
            title = { Text(stringResource(R.string.groups_denied_title)) },
            text = { Text(stringResource(R.string.family_transfer_error_change, family.groupName)) },
            confirmButton = { TextButton(onClick = { editsFamily = false }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
    if (showEdit && state.editRequest != null) {
        AddTransactionSheet(
            currencyCode = state.currencyCode,
            defaultRule = viewModel.defaultRule,
            editing = state.editRequest,
            cards = cards,
            allowForeignAndCards = !viewModel.isWallet,
            joinable = state.joinable,
            onCreateCard = {
                showEdit = false
                onCreateCard()
            },
            onSave = { request ->
                showEdit = false
                when (state.kind) {
                    SeriesKind.Simple -> viewModel.saveOneOff(request)
                    // Series edits ask how far to go first, like the iOS scope alert.
                    else -> pendingEdit = request
                }
            },
            onDismiss = { showEdit = false },
        )
    }
    pendingEdit?.let { request ->
        val row = state.row
        val note = if (request.repeat != null && row != null) {
            stringResource(R.string.repeat_change_note, maxOf(row.unadjusted, java.time.LocalDate.now()).format(DateFormat))
        } else null
        val save = { option: SeriesEditOption ->
            pendingEdit = null
            if (state.kind == SeriesKind.Installments) viewModel.saveInstallments(request) else viewModel.saveRecurring(request, option)
        }
        if (note != null && row != null && !request.splitEdited && !RepeatSeries.valuesChanged(request.draft, row)) {
            // Only the repeat changed: nothing to ask about the values.
            AlertDialog(
                onDismissRequest = { pendingEdit = null },
                title = { Text(stringResource(R.string.repeat_change_title)) },
                text = { Text(note) },
                confirmButton = { TextButton(onClick = { save(SeriesEditOption.ThisOnly) }) { Text(stringResource(R.string.repeat_change_action)) } },
                dismissButton = { TextButton(onClick = { pendingEdit = null }) { Text(stringResource(R.string.alert_cancel)) } },
            )
        } else {
            EditScopeDialog(state.kind, RepeatSeries.oneDay(row), note, onPick = save, onDismiss = { pendingEdit = null })
        }
    }
    if (movingStatement) {
        MoveToStatementSheet(
            options = state.moveOptions,
            onPick = { month ->
                movingStatement = false
                viewModel.moveToStatement(month)
            },
            onDismiss = { movingStatement = false },
        )
    }
    if (confirmCancel) {
        val title = stringResource(R.string.cancel_transaction_title, state.row?.title.orEmpty())
        AlertDialog(
            onDismissRequest = { confirmCancel = false },
            title = { Text(stringResource(R.string.cancel_confirm_title)) },
            text = {
                Text(
                    stringResource(
                        if (state.cancelCount == 1) R.string.cancel_confirm_one else R.string.cancel_confirm_other,
                        state.cancelCount,
                        Money.format(state.cancelAmount, state.currencyCode),
                    )
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmCancel = false
                    viewModel.cancelPurchase(title, R.string.cancel_error)
                }) { Text(stringResource(R.string.cancel_confirm_action), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmCancel = false }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    repairing?.let { offer ->
        SeriesRepairDialog(
            offer,
            onLink = { plan, repeats ->
                repairing = null
                viewModel.linkSeries(plan, repeats)
            },
            onDeleteCopies = { plan, keepOldAmounts ->
                repairing = null
                viewModel.deleteOldCopies(plan, keepOldAmounts)
            },
            onDismiss = { repairing = null },
        )
    }
    if (confirmUndo) {
        val early = state.earlyPaidInstallments != null
        AlertDialog(
            onDismissRequest = { confirmUndo = false },
            title = { Text(stringResource(if (early) R.string.early_undo_title else R.string.cancel_undo_title)) },
            text = { Text(stringResource(if (early) R.string.early_undo_message else R.string.cancel_undo_message)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmUndo = false
                    viewModel.undo()
                }) { Text(stringResource(if (early) R.string.early_undo_action else R.string.cancel_undo_action), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmUndo = false }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    failure?.let { message ->
        AlertDialog(
            onDismissRequest = viewModel::clearFailure,
            title = { Text(stringResource(R.string.alert_error)) },
            text = { Text(stringResource(message)) },
            confirmButton = { TextButton(onClick = viewModel::clearFailure) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
    if (showDelete) {
        DeleteTransactionDialog(
            message = family?.let { stringResource(R.string.family_transfer_delete, it.groupName) },
            kind = state.kind,
            oneDay = RepeatSeries.oneDay(state.row),
            onDelete = { option ->
                showDelete = false
                viewModel.delete(option)
            },
            onDismiss = { showDelete = false },
        )
    }
    splitDelete?.let { option ->
        com.arthurrios.finova.ui.wallets.SplitDeleteDialog(
            onDeleteAll = { splitDelete = null; viewModel.deleteSplit(true, option) },
            onDeleteIncomeOnly = { splitDelete = null; viewModel.deleteSplit(false, option) },
            onDismiss = { splitDelete = null },
        )
    }
}

/** Port of `showEditScopeAlert`: three choices for recurring, "Edit All" only for installments. */
@Composable
private fun EditScopeDialog(kind: SeriesKind, oneDay: RepeatDay?, note: String?, onPick: (SeriesEditOption) -> Unit, onDismiss: () -> Unit) {
    val recurring = kind == SeriesKind.Recurring
    val choices = if (recurring) listOf(
        SeriesEditOption.ThisOnly to stringResource(R.string.edit_alert_edit_single),
        // A repeat with several days a month: only this day (the 15th, not the 31st).
        SeriesEditOption.ThisDayAndLater to oneDay?.let { stringResource(R.string.repeat_edit_this_day, it.capitalTitle()) },
        SeriesEditOption.ThisAndLater to stringResource(R.string.edit_alert_edit_future),
        SeriesEditOption.All to stringResource(R.string.edit_alert_edit_all),
    ) else listOf(SeriesEditOption.All to stringResource(R.string.edit_alert_edit_all))
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(if (recurring) R.string.edit_alert_recurring_title else R.string.edit_alert_installments_title)) },
        text = {
            Column {
                Text(stringResource(if (recurring) R.string.edit_alert_recurring_message else R.string.edit_alert_installments_message))
                if (note != null) Text(note, modifier = Modifier.padding(top = Spacing.S3))
                choices.forEach { (option, label) ->
                    if (label == null) return@forEach
                    TextButton(onClick = { onPick(option) }, modifier = Modifier.fillMaxWidth()) {
                        Text(label, color = FinovaColors.AccentText, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.End)
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}

@Composable
private fun Card(title: String, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().clip(CardShape).background(FinovaColors.Gray100).border(1.dp, FinovaColors.Gray300, CardShape)) {
        Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = Spacing.S5), contentAlignment = Alignment.CenterStart) {
            Text(title.uppercase(), style = FinovaType.Title2XS, color = FinovaColors.Gray500)
        }
        HorizontalDivider(color = FinovaColors.Gray300)
        Column(Modifier.padding(Spacing.S5), verticalArrangement = Arrangement.spacedBy(Spacing.S4)) { content() }
    }
}

@Composable
private fun InfoCard(row: Transaction, state: TransactionDetailsUiState) {
    Card(stringResource(R.string.details_info_header)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(Spacing.S8).clip(RoundedCornerShape(CornerRadius.Medium)).background(FinovaColors.Gray200)
                    .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.Medium)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(row.category.icon(row.type)), null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(Spacing.S5))
            }
            Spacer(Modifier.width(Spacing.S4))
            Text(row.category.displayName(), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
            Column(horizontalAlignment = Alignment.End) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(Money.annotated(row.amount, state.currencyCode, FinovaType.TextXS, state.valuesHidden), style = FinovaType.TitleMD, color = FinovaColors.Gray700)
                    Spacer(Modifier.width(Spacing.S1))
                    Icon(
                        painterResource(if (row.type == TransactionType.Income) R.drawable.ic_arrow_up else R.drawable.ic_arrow_down),
                        null,
                        tint = if (row.type == TransactionType.Income) FinovaColors.MainGreen else FinovaColors.MainRed,
                        modifier = Modifier.size(14.dp),
                    )
                }
                if (row.installmentNumber != null) {
                    Text("(${row.installmentNumber}/${row.totalInstallments})", style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
            }
        }
        Text(row.title, style = FinovaType.Input, color = FinovaColors.Gray700)
        // "One-time transaction · US$ 5,000.00", like the row.
        val foreignText = row.foreign?.let { fx ->
            " · " + if (state.valuesHidden) "${FxFormat.symbol(fx.currency)} $HiddenValue" else FxFormat.amount(fx.amount, fx.currency)
        }.orEmpty()
        Text(
            stringResource(
                when (state.kind) {
                    SeriesKind.Simple -> R.string.transaction_mode_desc_normal
                    SeriesKind.Recurring -> R.string.transaction_mode_desc_recurring
                    SeriesKind.Installments -> R.string.transaction_mode_desc_installments
                }
            ) + foreignText,
            style = FinovaType.TextSM,
            color = FinovaColors.Gray500,
        )
    }
}

@Composable
private fun DetailsCard(row: Transaction, state: TransactionDetailsUiState) {
    Card(stringResource(R.string.details_details_header)) {
        DetailRow(stringResource(R.string.details_label_date), row.date.format(DateFormat))
        DetailRow(
            stringResource(R.string.details_label_type),
            stringResource(if (row.type == TransactionType.Income) R.string.details_type_income else R.string.details_type_expense),
        )
        state.paymentMethod?.let { DetailRow(stringResource(R.string.details_label_payment_method), it) }
        state.totalValue?.let { DetailRow(stringResource(R.string.details_label_total_value), Money.formatMasked(it, state.currencyCode, state.valuesHidden)) }
        state.lastInstallment?.let { DetailRow(stringResource(R.string.details_label_last_installment), it.format(DateFormat)) }
    }
}

/**
 * The EXCHANGE RATE card: received in, rate, rate date, provider difference and fee, change since
 * added, and a footnote. Port of `configureExchangeRate` on iOS.
 */
@Composable
private fun ExchangeRateCard(
    row: Transaction,
    fx: com.arthurrios.finova.domain.fx.ForeignAmount,
    state: TransactionDetailsUiState,
    service: com.arthurrios.finova.data.fx.ForeignCurrencyService?,
) {
    val app = state.currencyCode
    val version = service?.quotesVersion?.collectAsStateWithLifecycle()?.value
    val live = remember(fx.currency, version) { service?.cachedLatest(fx.currency) }
    val rateMicros = if (fx.isLocked) fx.rateMicros else live?.rateMicros
    val market = stringResource(R.string.fx_details_market)
    val ecb = stringResource(R.string.fx_details_ecb)
    // Locked: the saved quote time and source. Live: the saved market quote (or the ECB fallback).
    val rateDateText: String? = when {
        fx.isLocked -> fx.rateDate?.let { at ->
            if (fx.rateSource == com.arthurrios.finova.domain.fx.FxSource.Market.key) "${FxFormat.fullDate(at)} ${FxFormat.shortTime(at)} · $market"
            else "${FxFormat.fullDate(at)} · $ecb"
        }
        live == null -> null
        live.source == com.arthurrios.finova.domain.fx.FxSource.Market && live.quotedAt != null ->
            "${FxFormat.fullDate(live.quotedAt)} ${FxFormat.shortTime(live.quotedAt)} · $market"
        else -> com.arthurrios.finova.domain.fx.FxDay.epoch(live.date)?.let { "${FxFormat.fullDate(it)} · $ecb" }
    }
    Card(stringResource(R.string.fx_details_header)) {
        val received = if (state.valuesHidden) "${FxFormat.symbol(fx.currency)} $HiddenValue" else FxFormat.amount(fx.amount, fx.currency)
        DetailRow(stringResource(R.string.fx_details_received_in), received)
        rateMicros?.let {
            DetailRow(
                stringResource(if (fx.isReceivedAmount) R.string.fx_details_implied_rate else R.string.fx_details_rate),
                FxFormat.rate(it, fx.currency, app),
            )
        }
        if (rateDateText != null && !fx.isReceivedAmount) DetailRow(stringResource(R.string.fx_details_rate_date), rateDateText)
        val spread = fx.spreadMicros
        if (spread != null && spread > 0 && !fx.isReceivedAmount) {
            DetailRow(
                stringResource(R.string.fx_details_diff),
                stringResource(R.string.fx_details_diff_value, FxFormat.smallMoney(spread, app), "${FxFormat.symbol(fx.currency)} 1"),
            )
            rateMicros?.let {
                DetailRow(
                    stringResource(R.string.fx_details_your_rate),
                    FxFormat.rate(com.arthurrios.finova.domain.fx.FxMath.effectiveRateMicros(it, spread), fx.currency, app),
                )
            }
        }
        val fee = fx.feeBps
        if (fee != null && fee > 0 && !fx.isReceivedAmount) DetailRow(stringResource(R.string.fx_details_fee), FxFormat.fee(fee) + "%")
        fx.changeTenths(live?.rateMicros)?.let { tenths ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.fx_details_change), style = FinovaType.Input, color = FinovaColors.Gray500, modifier = Modifier.weight(1f))
                FxBadge(
                    tenths, isIncome = row.type == TransactionType.Income, isLocked = fx.isLocked,
                    trailingText = stringResource(R.string.fx_details_since_added),
                )
            }
        }
        val lines = buildList {
            val entry = fx.entryRateMicros
            val entryDate = fx.entryRateDate
            if (entry != null && entryDate != null) {
                add(stringResource(R.string.fx_details_was, FxFormat.smallMoney(entry, app, 4, 4), FxFormat.shortDate(entryDate)))
            }
            when {
                fx.isReceivedAmount -> add(stringResource(R.string.fx_details_received_note))
                fx.isLocked -> add(stringResource(R.string.fx_details_locked_on, FxFormat.shortDate(fx.lockedAt ?: 0)))
                else -> add(stringResource(R.string.fx_details_locks_on_payday))
            }
        }
        var note = lines.joinToString(" ")
        if (!fx.isReceivedAmount) note += "\n" + stringResource(R.string.fx_details_estimate)
        Text(note, style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

/** "Final value": what the money is worth in the app currency, typed by the user. */
@Composable
private fun ReceivedAmountDialog(fxText: String, currencyCode: String, onDismiss: () -> Unit, onSave: (Long) -> Unit, onUseRate: (() -> Unit)?) {
    var cents by remember { mutableStateOf(0L) }
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.fx_received_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
                Text(stringResource(R.string.fx_received_message, fxText))
                com.arthurrios.finova.ui.components.CurrencyTextField(cents = cents, onCentsChange = { cents = it }, currencyCode = currencyCode)
                onUseRate?.let { TextButton(onClick = it) { Text(stringResource(R.string.fx_received_use_rate)) } }
            }
        },
        confirmButton = {
            androidx.compose.material3.TextButton(onClick = { if (cents > 0) onSave(cents) else onDismiss() }) {
                Text(stringResource(R.string.fx_received_save))
            }
        },
        dismissButton = { androidx.compose.material3.TextButton(onClick = onDismiss) { Text(stringResource(R.string.fx_cancel)) } },
    )
}

@Composable
private fun DetailRow(label: String, value: String) {
    Row {
        Text(label, style = FinovaType.Input, color = FinovaColors.Gray500, modifier = Modifier.weight(1f))
        Spacer(Modifier.width(Spacing.S3))
        // A long value (a rate and its time) wraps under itself instead of squeezing the label.
        Text(
            value,
            style = FinovaType.Input,
            color = FinovaColors.Gray700,
            textAlign = androidx.compose.ui.text.style.TextAlign.End,
            modifier = Modifier.weight(1.4f, fill = false),
        )
    }
}

@Composable
private fun InstallmentsCard(row: Transaction, state: TransactionDetailsUiState) {
    Card(stringResource(R.string.details_installments_header)) {
        state.installments.forEach { item ->
            val current = item.id == row.id
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        stringResource(R.string.details_installment_row, item.installmentNumber ?: 0, item.totalInstallments ?: 0),
                        style = if (current) FinovaType.TextSMBold else FinovaType.TextSM,
                        color = FinovaColors.Gray700,
                    )
                    Text(item.date.format(DateFormat), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
                Text(Money.formatMasked(item.amount, state.currencyCode, state.valuesHidden), style = FinovaType.TextSM, color = FinovaColors.Gray700)
            }
        }
    }
}

/**
 * The early-payment and cancellation parts of iOS TransactionDetailsView: the entry rows on an
 * installment with installments still to bill, and on a debit or credit the installments it
 * covers plus the undo row.
 */
@Composable
private fun EarlyPaymentAndCancellation(
    state: TransactionDetailsUiState,
    onPayEarly: () -> Unit,
    onCancel: () -> Unit,
    onUndo: () -> Unit,
) {
    if (state.payableCount > 0) {
        ActionRow(
            icon = Icons.Outlined.EventAvailable,
            label = stringResource(R.string.early_entry),
            value = stringResource(
                if (state.payableCount == 1) R.string.early_entry_count_one else R.string.early_entry_count_other,
                state.payableCount,
            ),
            onClick = onPayEarly,
        )
    }
    state.earlyPaidInstallments?.let { covered ->
        CoveredInstallments(stringResource(R.string.early_included_header), covered, state)
        ActionRow(Icons.AutoMirrored.Outlined.Undo, stringResource(R.string.early_undo_title), null, onUndo, danger = true)
    }
    if (state.cancelCount > 0) {
        ActionRow(
            icon = Icons.Outlined.Cancel,
            label = stringResource(R.string.cancel_entry),
            value = Money.formatMasked(state.cancelAmount, state.currencyCode, state.valuesHidden),
            onClick = onCancel,
        )
    }
    state.refundedInstallments?.let { covered ->
        CoveredInstallments(stringResource(R.string.cancel_refunded_header), covered, state)
        Text(stringResource(R.string.cancel_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        ActionRow(Icons.AutoMirrored.Outlined.Undo, stringResource(R.string.cancel_undo_title), null, onUndo, danger = true)
    }
}

/** The questions before months are linked or old copies go (iOS didTapLinkSeries / confirmDeleteOldCopies). */
@Composable
private fun SeriesRepairDialog(
    offer: SeriesRepair,
    onLink: (LooseSeriesPlan, Boolean) -> Unit,
    onDeleteCopies: (OldCopiesPlan, Boolean) -> Unit,
    onDismiss: () -> Unit,
) {
    val months = DateTimeFormatter.ofPattern("MMMM yyyy", java.util.Locale.getDefault())
    val text = mutableListOf<String>()
    val title: String
    val actions = mutableListOf<Pair<String, () -> Unit>>()
    when (offer) {
        is SeriesRepair.Link -> {
            val plan = offer.plan
            val mayRepeat = plan.overlap != LooseSeriesPlan.Overlap.SameDay
            title = stringResource(R.string.link_series_title)
            text += stringResource(R.string.link_series_message, plan.count, plan.firstMonth.format(months), plan.lastMonth.format(months))
            if (plan.extraCopies > 0) text += stringResource(R.string.link_series_extra_copies, plan.extraCopies)
            when (plan.overlap) {
                LooseSeriesPlan.Overlap.None -> Unit
                LooseSeriesPlan.Overlap.OtherDay -> text += stringResource(R.string.link_series_overlap_other_day)
                LooseSeriesPlan.Overlap.SameDay -> text += stringResource(R.string.link_series_overlap)
            }
            if (mayRepeat && plan.monthsToAdd > 0) text += stringResource(R.string.link_series_months_to_add, plan.monthsToAdd)
            if (mayRepeat) actions += stringResource(R.string.link_series_repeat) to { onLink(plan, true) }
            actions += stringResource(R.string.link_series_link_only) to { onLink(plan, false) }
        }
        is SeriesRepair.DeleteCopies -> {
            val plan = offer.plan
            title = stringResource(R.string.old_copies_title)
            text += stringResource(R.string.old_copies_message, plan.ids.size, plan.firstMonth.format(months), plan.lastMonth.format(months))
            if (plan.otherAmounts.isNotEmpty()) text += stringResource(R.string.old_copies_other_amounts, plan.otherAmounts.size)
            if (plan.extraCopies > 0) text += stringResource(R.string.link_series_extra_copies, plan.extraCopies)
            if (plan.otherAmounts.isEmpty()) {
                actions += stringResource(R.string.old_copies_delete) to { onDeleteCopies(plan, false) }
            } else {
                actions += stringResource(R.string.old_copies_keep_old) to { onDeleteCopies(plan, true) }
                actions += stringResource(R.string.old_copies_keep_new) to { onDeleteCopies(plan, false) }
            }
        }
    }
    val color = if (offer is SeriesRepair.DeleteCopies) FinovaColors.MainRed else FinovaColors.MainMagenta
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(text.joinToString("\n\n"), modifier = Modifier.verticalScroll(rememberScrollState())) },
        // One under the other: the labels are too long for one line.
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                actions.forEach { (label, act) -> TextButton(onClick = act) { Text(label, color = color) } }
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) }
            }
        },
    )
}

/** A settings-style row: icon, label, optional value, chevron (makeActionRow on iOS). */
@Composable
private fun ActionRow(icon: ImageVector, label: String, value: String?, onClick: () -> Unit, danger: Boolean = false) {
    val shape = RoundedCornerShape(CornerRadius.Large)
    val tint = if (danger) FinovaColors.MainRed else FinovaColors.Gray600
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(FinovaColors.Gray100)
            .clickable(onClick = onClick)
            .padding(horizontal = Spacing.S4, vertical = Spacing.S4),
    ) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
        Spacer(Modifier.width(Spacing.S3))
        Text(label, style = FinovaType.TitleSM, color = if (danger) FinovaColors.MainRed else FinovaColors.Gray700, modifier = Modifier.weight(1f))
        if (value != null) {
            Spacer(Modifier.width(Spacing.S3))
            Text(value, style = FinovaType.TextSM, color = FinovaColors.Gray500)
        }
        Spacer(Modifier.width(Spacing.S2))
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = FinovaColors.Gray500, modifier = Modifier.size(14.dp))
    }
}

/** The read-only list of installments an early payment paid or a cancellation refunds. */
@Composable
private fun CoveredInstallments(title: String, installments: List<Transaction>, state: TransactionDetailsUiState) {
    val monthYear = DateTimeFormatter.ofPattern("MMM/yy", java.util.Locale.getDefault())
    Column {
        CardHeader(title, installments.size)
        if (installments.isNotEmpty()) {
            CardBody {
                installments.forEachIndexed { index, item ->
                    if (index > 0) HorizontalDivider(color = FinovaColors.Gray300)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            if (item.installmentNumber != null && item.totalInstallments != null)
                                stringResource(R.string.early_row, item.installmentNumber, item.totalInstallments, item.date.format(monthYear))
                            else item.title,
                            style = FinovaType.TextSMBold,
                            color = FinovaColors.Gray700,
                            modifier = Modifier.weight(1f),
                        )
                        Text(Money.formatMasked(item.amount, state.currencyCode, state.valuesHidden), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    }
                }
            }
        }
    }
}

/**
 * "Move to Statement": iOS asks with an action sheet of months; this is the Android sheet. Each
 * month is named by the due date of the statement it means.
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun MoveToStatementSheet(
    options: List<Pair<java.time.YearMonth, java.time.LocalDate>>,
    onPick: (java.time.YearMonth) -> Unit,
    onDismiss: () -> Unit,
) {
    val format = DateTimeFormatter.ofPattern("MMMM yyyy", java.util.Locale.getDefault())
    androidx.compose.material3.ModalBottomSheet(onDismissRequest = onDismiss, containerColor = FinovaColors.SheetSurface) {
        Column(Modifier.navigationBarsPadding().verticalScroll(rememberScrollState()).padding(bottom = Spacing.S4)) {
            Text(stringResource(R.string.move_statement_title), style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                modifier = Modifier.padding(horizontal = Spacing.S6))
            Text(stringResource(R.string.move_statement_message), style = FinovaType.TextSM, color = FinovaColors.Gray500,
                modifier = Modifier.padding(start = Spacing.S6, end = Spacing.S6, top = Spacing.S1, bottom = Spacing.S3))
            options.forEach { (month, due) ->
                Text(
                    due.format(format).replaceFirstChar { it.titlecase() },
                    style = FinovaType.TextSM,
                    color = FinovaColors.Gray700,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onPick(month) }
                        .padding(horizontal = Spacing.S6, vertical = Spacing.S4),
                )
            }
        }
    }
}

/** "SPLIT ACROSS WALLETS": the main account's rest, then each part (iOS configureSplit). */
@Composable
private fun SplitCard(card: SplitCardUi, onOpen: (String) -> Unit) {
    val money = { amount: Long, currency: String -> com.arthurrios.finova.ui.wallets.WalletText.money(amount, currency) }
    val symbol = { currency: String -> com.arthurrios.finova.ui.fx.FxFormat.symbol(currency) }
    com.arthurrios.finova.ui.wallets.WalletListCard(stringResource(R.string.wallet_split_details_header), null) {
        com.arthurrios.finova.ui.wallets.WalletRow(
            title = com.arthurrios.finova.ui.wallets.mainAccountName() + " (" + symbol(card.mainCurrency) + ")",
            subtitle = card.restInMainMinor?.let { "→ " + money(it, card.mainCurrency) } ?: stringResource(R.string.wallet_split_rest),
            amount = money(card.restMinor, card.incomeCurrency),
            iconText = symbol(card.mainCurrency),
        )
        card.parts.forEach { p ->
            val details = listOfNotNull(
                p.receivedMinor?.let { "→ " + money(it, p.walletCurrency) },
                p.feeMinor.takeIf { it > 0 }?.let { stringResource(R.string.wallet_split_fee_line, money(it, p.walletCurrency)) },
            )
            com.arthurrios.finova.ui.wallets.WalletRow(
                title = p.walletName + " (" + symbol(p.walletCurrency) + ")",
                subtitle = details.joinToString(" · ").ifEmpty { null },
                amount = money(p.sourceMinor, card.incomeCurrency),
                iconText = symbol(p.walletCurrency),
                chevron = p.entryUuid != null,
                onClick = p.entryUuid?.let { uuid -> { onOpen(uuid) } },
            )
        }
    }
}
