package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.fx.FxMath
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletCostBreakdown
import com.arthurrios.finova.domain.wallet.WalletCostMath
import com.arthurrios.finova.domain.wallet.WalletCosts
import com.arthurrios.finova.domain.wallet.WalletEditScope
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletSeriesKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.domain.wallet.WalletTransferSide
import com.arthurrios.finova.ui.addtransaction.AddMode
import com.arthurrios.finova.ui.addtransaction.BusinessDayRuleButton
import com.arthurrios.finova.ui.addtransaction.ModeSelector
import com.arthurrios.finova.ui.categories.CategoryPickerField
import com.arthurrios.finova.ui.coachmarks.CoachMarkSheet
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.format.LocaleDates
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

// ---- Shared pieces ----------------------------------------------------------------------------

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WalletSheet(title: String, onDismiss: () -> Unit, content: @Composable () -> Unit) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = FinovaColors.Gray100,
    ) {
        // Its own screen to a guide, which waits for it to close.
        CoachMarkSheet {
            Column(
                Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .imePadding()
                    .navigationBarsPadding()
                    .padding(horizontal = Spacing.S6, vertical = Spacing.S2),
                verticalArrangement = Arrangement.spacedBy(Spacing.S4),
            ) {
                Text(title.uppercase(), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                content()
            }
        }
    }
}

@Composable
internal fun FieldLabel(text: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        Text(text, style = FinovaType.TextXS, color = FinovaColors.Gray500)
        content()
    }
}

/** A date field that opens the Material 3 DatePickerDialog. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WalletDateField(date: LocalDate, onDate: (LocalDate) -> Unit, modifier: Modifier = Modifier) {
    var open by remember { mutableStateOf(false) }
    FinovaTextField(
        value = date.format(LocaleDates.numericDate()),
        onValueChange = {},
        placeholder = "",
        leadingIcon = R.drawable.ic_calendar,
        onClick = { open = true },
        modifier = modifier,
    )
    if (open) {
        val state = rememberDatePickerState(initialSelectedDateMillis = date.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli())
        DatePickerDialog(
            onDismissRequest = { open = false },
            confirmButton = {
                TextButton(onClick = {
                    state.selectedDateMillis?.let { onDate(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }
                    open = false
                }) { Text(stringResource(R.string.alert_ok)) }
            },
            dismissButton = { TextButton(onClick = { open = false }) { Text(stringResource(R.string.alert_cancel)) } },
        ) { DatePicker(state = state) }
    }
}

@Composable
internal fun KeyValue(key: String, value: String, bold: Boolean = false) {
    Row(Modifier.fillMaxWidth()) {
        Text(key, style = FinovaType.TextSM, color = FinovaColors.Gray500, modifier = Modifier.weight(1f))
        Text(value, style = if (bold) FinovaType.TextSMBold else FinovaType.TextSM, color = FinovaColors.Gray700)
    }
}

@Composable
private fun ErrorText(message: String?) {
    if (message != null) Text(message, style = FinovaType.TextXS, color = FinovaColors.MainRed)
}

/** "1,1" → 110 basis points. Null when it is not a percent from 0 to 99,99. Empty → [empty]. */
internal fun parsePercentBps(text: String, empty: Long?): Long? {
    val t = text.trim().replace(',', '.')
    if (t.isEmpty()) return empty
    val value = t.toBigDecimalOrNull() ?: return null
    if (value < BigDecimal.ZERO || value >= BigDecimal(100)) return null
    return value.movePointRight(2).setScale(0, java.math.RoundingMode.HALF_EVEN).toLong()
}

internal fun bpsText(bps: Long?): String = bps?.let { BigDecimal.valueOf(it, 2).stripTrailingZeros().toPlainString().replace('.', decimalSeparator()) }.orEmpty()

/** "0,05" (main per 1 unit) → 50_000 micros. */
internal fun parseMicros(text: String): Long? {
    val t = text.trim().replace(',', '.')
    if (t.isEmpty()) return 0
    val value = t.toBigDecimalOrNull() ?: return null
    if (value < BigDecimal.ZERO) return null
    return value.movePointRight(6).setScale(0, java.math.RoundingMode.HALF_EVEN).toLong()
}

internal fun microsText(micros: Long): String =
    if (micros == 0L) "" else BigDecimal.valueOf(micros, 6).stripTrailingZeros().toPlainString().replace('.', decimalSeparator())

private fun decimalSeparator(): Char = java.text.DecimalFormatSymbols.getInstance().decimalSeparator

/** Spread, fee, IOF and a fixed fee of one account. Port of WalletCostsEditor. */
@Composable
internal fun WalletCostsEditor(walletCurrency: String, mainCurrency: String, costs: WalletCosts, onChange: (WalletCosts?) -> Unit) {
    var spread by remember { mutableStateOf(microsText(costs.spreadMicros)) }
    var fee by remember { mutableStateOf(bpsText(costs.feeBps.takeIf { it > 0 })) }
    var iof by remember { mutableStateOf(bpsText(costs.iofBps)) }
    var fixed by remember { mutableLongStateOf(costs.fixedFeeMinor) }
    var fixedCurrency by remember { mutableStateOf(costs.fixedFeeCurrency ?: walletCurrency) }
    // A wallet in the main currency converts nothing: only the fixed fee (a TED fee, say) shows.
    val converts = walletCurrency.uppercase() != mainCurrency.uppercase()
    fun emit() {
        if (!converts) return onChange(WalletCosts(fixedFeeMinor = fixed, fixedFeeCurrency = walletCurrency))
        val s = parseMicros(spread)
        val f = parsePercentBps(fee, 0)
        val i = parsePercentBps(iof, -1)
        onChange(if (s == null || f == null || i == null) null else WalletCosts(s, f, i.takeIf { it >= 0 }, fixed, fixedCurrency))
    }
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
        Text(stringResource(R.string.wallet_costs_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
        Text(stringResource(R.string.wallet_costs_body), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        if (converts) {
            FieldLabel(stringResource(R.string.wallet_costs_spread) + " · " + stringResource(R.string.wallet_costs_spread_hint, FxFormat.symbol(walletCurrency))) {
                FinovaTextField(spread, { spread = it; emit() }, "0" + decimalSeparator() + "05", keyboardType = KeyboardType.Decimal, prefix = FxFormat.symbol(mainCurrency) + " ")
            }
            FieldLabel(stringResource(R.string.wallet_costs_fee)) {
                FinovaTextField(fee, { fee = it; emit() }, "0", keyboardType = KeyboardType.Decimal, suffix = " %")
            }
            FieldLabel(stringResource(R.string.wallet_costs_iof) + " · " + stringResource(R.string.wallet_costs_iof_hint)) {
                FinovaTextField(iof, { iof = it; emit() }, "", keyboardType = KeyboardType.Decimal, suffix = " %")
            }
        }
        FieldLabel(stringResource(R.string.wallet_costs_fixed)) {
            Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                CurrencyTextField(fixed, { fixed = it; emit() }, if (converts) fixedCurrency else walletCurrency, modifier = Modifier.weight(1f))
                if (converts) CurrencyToggle(listOf(walletCurrency, mainCurrency), fixedCurrency) { fixedCurrency = it; emit() }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CurrencyToggle(options: List<String>, selected: String, onSelect: (String) -> Unit) {
    SingleChoiceSegmentedButtonRow {
        options.forEachIndexed { i, code ->
            SegmentedButton(
                selected = code == selected,
                onClick = { onSelect(code) },
                shape = SegmentedButtonDefaults.itemShape(i, options.size),
                icon = {},
            ) { Text(FxFormat.symbol(code), style = FinovaType.TextSM) }
        }
    }
}

// ---- Create / edit a wallet --------------------------------------------------------------------

/** Port of WalletEditFormViewController: name, currency, opening balance, costs, archive, delete. */
@Composable
fun WalletFormSheet(viewModel: WalletsViewModel, wallet: Wallet?, onDismiss: () -> Unit, onCreated: (String) -> Unit = {}, onDeleted: () -> Unit = {}) {
    val service = viewModel.service
    val main = service.mainCurrency
    var name by remember { mutableStateOf(wallet?.name.orEmpty()) }
    var currency by remember { mutableStateOf(wallet?.currency ?: main) }
    var opening by remember { mutableLongStateOf(wallet?.openingBalanceMinor ?: 0L) }
    var openingDate by remember { mutableStateOf(wallet?.openingDate ?: LocalDate.now()) }
    val defaults = remember(currency) {
        wallet?.costs ?: if (currency == main) WalletCosts.defaults(currency, 0, 0)
        else WalletCosts.defaults(currency, viewModel.fx.store.providerDiffMicros(currency), viewModel.fx.store.providerFeeBps(currency))
    }
    var costs by remember(currency) { mutableStateOf<WalletCosts?>(defaults) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmDelete by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    // The cards that go back to the main account when this wallet closes.
    val hasCards by androidx.compose.runtime.produceState(false, wallet?.uuid) { value = wallet != null && !wallet.isArchived && service.walletCards(wallet.uuid).isNotEmpty() }
    val mainName = mainAccountName()
    val scope = rememberCoroutineScope()
    val nameMissing = stringResource(R.string.wallet_form_name_missing)
    val failed = stringResource(R.string.wallet_form_failed)
    val invalidCosts = stringResource(R.string.wallet_costs_invalid)

    WalletSheet(stringResource(if (wallet == null) R.string.wallet_form_new_title else R.string.wallet_form_edit_title), onDismiss) {
        FieldLabel(stringResource(R.string.wallet_form_name)) {
            FinovaTextField(name, { name = it }, stringResource(R.string.wallet_form_name_placeholder))
        }
        FieldLabel(stringResource(R.string.wallet_form_currency)) {
            if (wallet == null) CurrencyMenu(currency, main) { currency = it }
            else Text("${wallet.currency} · ${WalletText.currencyName(wallet.currency)}", style = FinovaType.Input, color = FinovaColors.Gray700)
        }
        FieldLabel(stringResource(R.string.wallet_form_opening)) {
            CurrencyTextField(opening, { opening = it }, currency)
        }
        Text(stringResource(R.string.wallet_form_opening_hint), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        FieldLabel(stringResource(R.string.wallet_form_opening_date)) { WalletDateField(openingDate, { openingDate = it }) }
        HorizontalDivider(color = FinovaColors.Gray300)
        WalletCostsEditor(currency, main, defaults) { costs = it }
        ErrorText(error)
        FinovaButton(stringResource(R.string.wallet_save), onClick = {
            val c = costs
            when {
                name.isBlank() -> error = nameMissing
                c == null -> error = invalidCosts
                wallet == null -> viewModel.write({ val w = createWallet(name, currency, opening, openingDate, c); onCreated(w.uuid) }) { e ->
                    if (e == null) onDismiss() else error = failed
                }
                else -> viewModel.write({ updateWallet(wallet.uuid, name, opening, openingDate, c) }) { e -> if (e == null) onDismiss() else error = failed }
            }
        })
        if (wallet != null) {
            Text(
                stringResource(R.string.wallet_form_archive_hint) + if (hasCards) " " + stringResource(R.string.wallet_form_archive_cards, mainName) else "",
                style = FinovaType.TextXS, color = FinovaColors.Gray500)
            com.arthurrios.finova.ui.components.FinovaOutlinedButton(
                stringResource(if (wallet.isArchived) R.string.wallet_form_unarchive else R.string.wallet_form_archive),
                onClick = { viewModel.write({ setArchived(wallet.uuid, !wallet.isArchived) }) { if (it == null) onDismiss() } },
            )
            WalletDangerButton(stringResource(R.string.wallet_form_delete), onClick = {
                scope.launch { confirmDelete = service.deleteImpact(wallet.uuid) }
            })
        }
    }
    confirmDelete?.let { (entries, transfers) ->
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            title = { Text(stringResource(R.string.wallet_form_delete_title, wallet?.name.orEmpty())) },
            text = {
                Text(
                    stringResource(R.string.wallet_form_delete_body, entries, transfers) +
                        if (hasCards) "\n\n" + stringResource(R.string.wallet_form_delete_cards, mainName) else "",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = null
                    viewModel.write({ deleteWallet(wallet!!.uuid) }) { if (it == null) { onDismiss(); onDeleted() } }
                }) { Text(stringResource(R.string.wallet_delete), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text(stringResource(R.string.wallet_cancel)) } },
        )
    }
}

@Composable
internal fun CurrencyMenu(selected: String, mainCurrency: String, onSelect: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FinovaTextField(
            value = "$selected · ${WalletText.currencyName(selected)}",
            onValueChange = {},
            placeholder = "",
            onClick = { open = true },
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.Gray100) {
            // The main currency first (a wallet per bank), then the common ones.
            val common = FxCurrency.common.filter { it != mainCurrency }.toMutableList()
            common.add(0, mainCurrency)
            val codes = common + FxCurrency.all.filter { it !in common }
            codes.forEach { code ->
                DropdownMenuItem(
                    text = { Text("$code · ${FxFormat.symbol(code)} · ${WalletText.currencyName(code)}", style = FinovaType.TextSM) },
                    onClick = { open = false; onSelect(code) },
                )
            }
        }
    }
}

// ---- Transfer ----------------------------------------------------------------------------------

/**
 * Main ↔ wallet. Port of TransferFormViewController (mockup d): the received amount is suggested
 * from today's rate and the account's costs until the user types it; the rate saved is the one the
 * two typed amounts imply.
 */
@Composable
fun WalletTransferSheet(
    viewModel: WalletsViewModel,
    initialFrom: WalletTransferSide,
    initialTo: WalletTransferSide,
    editing: WalletEntry? = null,
    /** "Personal and family group" in the main account's menu: the other transfer form takes its place. */
    onFamily: (() -> Unit)? = null,
    onDismiss: () -> Unit,
) {
    val service = viewModel.service
    val main = service.mainCurrency
    var from by remember { mutableStateOf(initialFrom) }
    var to by remember { mutableStateOf(initialTo) }
    var wallets by remember { mutableStateOf<List<Wallet>>(emptyList()) }
    LaunchedEffect(Unit) { wallets = service.wallets() }
    val walletUuid = (from as? WalletTransferSide.Of)?.walletUuid ?: (to as? WalletTransferSide.Of)?.walletUuid
    val wallet = wallets.firstOrNull { it.uuid == walletUuid }
    // Straight from one wallet to another: no costs of its own, only what was sent and what arrived.
    val between = from is WalletTransferSide.Of && to is WalletTransferSide.Of
    val walletCurrency = wallet?.currency
    val mainFrom = from == WalletTransferSide.Main
    var sent by remember { mutableLongStateOf(if (editing == null) 0L else if (editing.kind == WalletEntryKind.TransferIn) editing.counterAmountMinor ?: 0 else editing.amountMinor) }
    var received by remember { mutableLongStateOf(if (editing == null) 0L else if (editing.kind == WalletEntryKind.TransferIn) editing.amountMinor else editing.counterAmountMinor ?: 0) }
    var receivedEdited by remember { mutableStateOf(editing != null) }
    var date by remember { mutableStateOf(editing?.date ?: LocalDate.now()) }
    var showCosts by remember { mutableStateOf(false) }
    var costs by remember(walletUuid) { mutableStateOf<WalletCosts?>(editing?.costs ?: wallet?.costs) }
    var error by remember { mutableStateOf<String?>(null) }
    val quotesVersion by viewModel.fx.quotesVersion.collectAsState()
    fun currencyOf(side: WalletTransferSide) = (side as? WalletTransferSide.Of)?.let { s -> wallets.firstOrNull { it.uuid == s.walletUuid }?.currency } ?: main
    val (fromCurrency, toCurrency) = currencyOf(from) to currencyOf(to)
    LaunchedEffect(fromCurrency, toCurrency) { if (fromCurrency != toCurrency) for (code in setOf(fromCurrency, toCurrency) - main) viewModel.fx.latest(code) }
    /** What should arrive in the other wallet at today's rates. Null with no rate yet. */
    val cross = remember(between, sent, fromCurrency, toCurrency, quotesVersion) {
        if (!between || sent <= 0) null
        else com.arthurrios.finova.domain.wallet.WalletMath.crossAmount(sent, fromCurrency, toCurrency, main) { viewModel.fx.cachedLatest(it)?.rateMicros }
    }
    val market = remember(walletCurrency, quotesVersion) { walletCurrency?.let { viewModel.fx.cachedLatest(it) } }
    val quote: WalletCostBreakdown? = if (!between && walletCurrency != null && market != null && sent > 0) {
        WalletCostMath.quote(sent, mainFrom, market.rateMicros, costs ?: wallet?.costs ?: WalletCosts.None, walletCurrency, main)
    } else null
    LaunchedEffect(quote?.netReceivedMinor, cross) { if (!receivedEdited) (cross ?: quote?.netReceivedMinor)?.let { received = it } }
    val amountsMissing = stringResource(R.string.wallet_transfer_amounts_missing)
    val invalidCosts = stringResource(R.string.wallet_costs_invalid)
    val failed = stringResource(R.string.wallet_form_failed)

    WalletSheet(stringResource(if (editing == null) R.string.wallet_transfer_title else R.string.wallet_transfer_edit_title), onDismiss) {
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            SideBox(stringResource(R.string.wallet_transfer_from), from, wallets, main, canPick = editing == null, Modifier.weight(1f), onFamily) { if (it == to) to = from; from = it }
            if (editing == null) IconButton(onClick = {
                val f = from; from = to; to = f
                val s = sent; sent = received; received = s
            }) { Icon(Icons.Filled.SwapHoriz, contentDescription = stringResource(R.string.wallet_transfer_swap), tint = FinovaColors.Gray700) }
            SideBox(stringResource(R.string.wallet_transfer_to), to, wallets, main, canPick = editing == null, Modifier.weight(1f), onFamily) { if (it == from) from = to; to = it }
        }
        FieldLabel(stringResource(R.string.wallet_transfer_you_send)) { CurrencyTextField(sent, { sent = it }, currencyOf(from)) }
        FieldLabel(stringResource(R.string.wallet_transfer_you_get)) { CurrencyTextField(received, { received = it; receivedEdited = true }, currencyOf(to)) }
        if (between && (cross != null || fromCurrency != toCurrency)) WalletCard(spacing = Spacing.S2) {
            if (cross != null) KeyValue(stringResource(R.string.wallet_costs_net_estimate), WalletText.money(cross, toCurrency), bold = true)
            else Text(stringResource(R.string.wallet_costs_no_rate), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        if (!between) WalletCard(spacing = Spacing.S2) {
            // Same currency on both sides: no rate lines, only a fixed fee and what arrives.
            val same = walletCurrency == main
            val c = (costs ?: WalletCosts.None).let { if (same) it.withoutConversionCosts() else it }
            if (quote != null && walletCurrency != null) {
                if (!same) KeyValue(stringResource(R.string.wallet_costs_market_rate), FxFormat.rate(quote.marketRateMicros, walletCurrency, main))
                if (c.spreadMicros > 0) KeyValue(stringResource(R.string.wallet_costs_provider_rate), FxFormat.rate(quote.providerRateMicros, walletCurrency, main))
                if (c.feeBps > 0) KeyValue(stringResource(R.string.wallet_costs_fee_line, bpsText(c.feeBps)), "−" + WalletText.money(quote.feeMainMinor, main))
                if ((c.iofBps ?: 0) > 0) KeyValue(stringResource(R.string.wallet_costs_iof_line, bpsText(c.iofBps)), "−" + WalletText.money(quote.iofMainMinor, main))
                if (quote.fixedFeeMinor > 0) KeyValue(stringResource(R.string.wallet_costs_fixed_line), "−" + WalletText.money(quote.fixedFeeMinor, quote.fixedFeeCurrency ?: walletCurrency))
                HorizontalDivider(color = FinovaColors.Gray300)
                KeyValue(stringResource(R.string.wallet_costs_net_estimate), WalletText.money(quote.netReceivedMinor, currencyOf(to)), bold = true)
            } else {
                Text(stringResource(R.string.wallet_costs_no_rate), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            if (walletCurrency != null && !same) {
                val mainMinor = if (mainFrom) sent else received
                val walletMinor = if (mainFrom) received else sent
                FxMath.impliedRateMicros(mainMinor, walletMinor, FxCurrency.digits(walletCurrency), FxCurrency.digits(main))?.let {
                    KeyValue(stringResource(R.string.wallet_transfer_rate_used), FxFormat.rate(it, walletCurrency, main), bold = true)
                }
            }
            if (!same) Text(stringResource(R.string.wallet_transfer_rate_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        if (wallet != null && !between) {
            Text(
                stringResource(if (showCosts) R.string.wallet_transfer_costs_hide else R.string.wallet_transfer_costs_show),
                style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta,
                modifier = Modifier.clickable { showCosts = !showCosts },
            )
            if (showCosts) WalletCostsEditor(wallet.currency, main, editing?.costs ?: wallet.costs) { costs = it }
        }
        FieldLabel(stringResource(R.string.wallet_transfer_date)) { WalletDateField(date, { date = it }) }
        ErrorText(error)
        FinovaButton(stringResource(R.string.wallet_transfer_save), onClick = {
            val c = if (between) WalletCosts.None else costs
            when {
                sent <= 0 || received <= 0 -> error = amountsMissing
                c == null -> { error = invalidCosts; showCosts = true }
                else -> {
                    val transferUuid = editing?.transferUuid
                    viewModel.write({
                        if (transferUuid != null) replaceTransfer(transferUuid, from, to, sent, received, date, quote?.marketRateMicros ?: editing?.marketRateMicros, c, quote)
                        else transfer(from, to, sent, received, date, quote?.marketRateMicros, c, quote)
                    }) { e -> if (e == null) onDismiss() else error = failed }
                }
            }
        })
    }
}

@Composable
private fun SideBox(caption: String, side: WalletTransferSide, wallets: List<Wallet>, main: String, canPick: Boolean, modifier: Modifier, onFamily: (() -> Unit)?, onPick: (WalletTransferSide) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val wallet = (side as? WalletTransferSide.Of)?.let { s -> wallets.firstOrNull { it.uuid == s.walletUuid } }
    val name = wallet?.name ?: mainAccountName()
    val code = wallet?.currency ?: main
    Box(modifier) {
        WalletCard(Modifier.clickable(enabled = canPick && (wallets.size > 1 || onFamily != null)) { open = true }, spacing = Spacing.S1) {
            Text(caption, style = FinovaType.TextXS, color = FinovaColors.Gray500)
            Text("$name · ${FxFormat.symbol(code)}", style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 2)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.Gray100) {
            Text(stringResource(R.string.wallet_transfer_pick_wallet), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S4))
            // Either side can be the main account or any wallet.
            DropdownMenuItem(text = { Text("${mainAccountName()} · $main") }, onClick = { open = false; onPick(WalletTransferSide.Main) })
            wallets.forEach { w ->
                DropdownMenuItem(text = { Text("${w.name} · ${w.currency}") }, onClick = { open = false; onPick(WalletTransferSide.Of(w.uuid)) })
            }
            // Money between Personal and a family group has its own form.
            if (onFamily != null) {
                HorizontalDivider(color = FinovaColors.Gray300)
                DropdownMenuItem(text = { Text(stringResource(R.string.family_transfer_family)) }, onClick = { open = false; onFamily() })
            }
        }
    }
}

// ---- Income or expense in a wallet --------------------------------------------------------------

/**
 * An income or an expense made in a wallet: once, repeating monthly, or in installments, with the
 * business-day rule (the main add sheet's wallet branch on iOS, AddTransactionModalView §wallet).
 * Editing a series row asks the scope (this / this and next / all); installments always edit all.
 */
@Composable
fun WalletEntrySheet(
    viewModel: WalletsViewModel,
    walletUuid: String,
    kind: WalletEntryKind,
    editing: WalletEntry? = null,
    defaultRule: BusinessDayRule = BusinessDayRule.Exact,
    onDismiss: () -> Unit,
) {
    val service = viewModel.service
    var wallet by remember { mutableStateOf<Wallet?>(null) }
    LaunchedEffect(walletUuid) { wallet = service.wallet(walletUuid) }
    val currency = wallet?.currency ?: "USD"
    var type by remember { mutableStateOf(editing?.kind ?: kind) }
    val isIncome = type == WalletEntryKind.Income
    var title by remember { mutableStateOf(editing?.title.orEmpty()) }
    var category by remember { mutableStateOf<TransactionCategory?>(editing?.category?.let { WalletText.category(it, editing.kind == WalletEntryKind.Income) }) }
    val series = editing?.series
    var mode by remember {
        mutableStateOf(
            when (series?.kind) {
                WalletSeriesKind.Recurring -> AddMode.Recurring
                WalletSeriesKind.Installments -> AddMode.Installments
                null -> AddMode.Normal
            }
        )
    }
    var amount by remember { mutableLongStateOf(if (series?.kind == WalletSeriesKind.Installments) series.originalAmountMinor ?: editing.amountMinor else editing?.amountMinor ?: 0L) }
    var installments by remember { mutableStateOf(series?.totalInstallments?.toString().orEmpty()) }
    var date by remember { mutableStateOf(editing?.unadjustedDate ?: editing?.date ?: LocalDate.now()) }
    var rule by remember { mutableStateOf(editing?.businessDayRule ?: defaultRule) }
    var error by remember { mutableStateOf<String?>(null) }
    var askScope by remember { mutableStateOf(false) }
    val amountsMissing = stringResource(R.string.wallet_transfer_amounts_missing)
    val failed = stringResource(R.string.wallet_form_failed)
    val count = installments.toIntOrNull() ?: 0
    // The wallet's own cards, on a new expense only: an entry that exists was not paid with one.
    val cards by androidx.compose.runtime.produceState(emptyList<com.arthurrios.finova.domain.model.CreditCard>(), walletUuid) {
        if (editing == null) value = service.walletCards(walletUuid)
    }
    var payWithCard by remember { mutableStateOf(false) }
    var cardId by remember { mutableStateOf<Long?>(null) }
    val card = cards.firstOrNull { it.id == cardId }?.takeIf { payWithCard && !isIncome }

    // A purchase needs a title: an untitled one takes its category's name, as the list shows it.
    val cardTitle = (category ?: TransactionCategory.Miscellaneous).displayName()

    fun save(scope: WalletEditScope?) {
        val key = category?.key ?: if (isIncome) TransactionCategory.Salary.key else TransactionCategory.Miscellaneous.key
        val t = title.trim().ifEmpty { null }
        viewModel.write({
            when {
                card != null -> viewModel.addCardPurchase(
                    com.arthurrios.finova.domain.series.TransactionDraft(
                        t ?: cardTitle, TransactionCategory.fromKey(key), TransactionType.Expense, amount, date, rule, creditCardId = card.id,
                    ), mode, count,
                )
                editing != null && editing.series != null -> editSeries(
                    editing.uuid, scope ?: WalletEditScope.All, amount, date, rule, t, key, type,
                    installmentCount = if (editing.series.kind == WalletSeriesKind.Installments) count else null,
                )
                editing != null -> updateEntry(editing.uuid, amount, date, t, key, type, rule)
                mode == AddMode.Normal -> {
                    val (rate, counter) = incomeValue(viewModel, isIncome, currency, amount)
                    val adjusted = com.arthurrios.finova.domain.time.BusinessDayAdjuster.adjust(date, rule)
                    addEntry(
                        walletUuid, type, amount, adjusted, t, key, rate, counter,
                        businessDayRule = rule.takeIf { it != BusinessDayRule.Exact },
                        unadjustedDate = date.takeIf { rule != BusinessDayRule.Exact },
                    )
                }
                else -> {
                    val (rate, counter) = if (mode == AddMode.Recurring) incomeValue(viewModel, isIncome, currency, amount) else null to null
                    val draft = WalletService.SeriesDraft(walletUuid, type, amount, date, rule, t, key, rate, counter)
                    if (mode == AddMode.Recurring) addRecurring(draft) else addInstallments(draft, count)
                }
            }
        }) { e -> if (e == null) onDismiss() else error = failed }
    }

    val titleText = when {
        editing != null -> stringResource(if (isIncome) R.string.wallet_entry_edit_income else R.string.wallet_entry_edit_expense)
        else -> stringResource(if (isIncome) R.string.wallet_entry_new_income else R.string.wallet_entry_new_expense, wallet?.name.orEmpty())
    }
    WalletSheet(titleText, onDismiss) {
        if (editing == null || editing.series == null || editing.series.kind == WalletSeriesKind.Recurring) {
            TypeToggle(isIncome) { type = if (it) WalletEntryKind.Income else WalletEntryKind.Expense }
        }
        FinovaTextField(title, { title = it }, stringResource(R.string.add_transaction_input_title))
        CategoryPickerField(
            selected = category,
            placeholder = R.string.add_transaction_input_category,
            type = if (isIncome) TransactionType.Income else TransactionType.Expense,
            onSelect = { category = it },
        )
        if (editing == null) ModeSelector(mode, { mode = it })
        if (mode == AddMode.Installments && (editing == null || series?.kind == WalletSeriesKind.Installments)) {
            FinovaTextField(
                installments, { installments = it.filter(Char::isDigit).take(3) },
                stringResource(R.string.add_transaction_installments_placeholder),
                keyboardType = KeyboardType.Number,
                suffix = if (installments.isEmpty()) null else " " + stringResource(R.string.add_transaction_installments_suffix),
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S4)) {
            Column(Modifier.weight(1f)) { CurrencyTextField(amount, { amount = it }, currency) }
            Column(Modifier.weight(1f)) {
                WalletDateField(date, { date = it })
                BusinessDayRuleButton(rule, { rule = it })
            }
        }
        if (cards.isNotEmpty() && !isIncome) com.arthurrios.finova.ui.addtransaction.PaymentMethodSection(
            payWithCard = payWithCard, cards = cards, selected = card, purchaseDate = date, defaultRule = defaultRule,
            onPayWithCard = { on ->
                payWithCard = on
                if (on && card == null) cardId = (cards.firstOrNull { it.isDefault } ?: cards.first()).id
            },
            onSelectCard = { cardId = it.id },
            onCreateCard = {},
        )
        if (card == null) Text(
            stringResource(if (isIncome) R.string.wallet_entry_income_note else R.string.wallet_entry_expense_note, currency),
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
        ErrorText(error)
        FinovaButton(stringResource(R.string.wallet_save), onClick = {
            when {
                amount <= 0 -> error = amountsMissing
                mode == AddMode.Installments && count < 2 -> error = amountsMissing
                editing?.series?.kind == WalletSeriesKind.Recurring -> askScope = true
                else -> save(null)
            }
        })
    }
    if (askScope) {
        EditScopeDialog(onDismiss = { askScope = false }) { askScope = false; save(it) }
    }
}

/** An income keeps its value in the main currency on the day received (history and the ≈ total only). */
private fun incomeValue(viewModel: WalletsViewModel, isIncome: Boolean, currency: String, amount: Long): Pair<Long?, Long?> {
    if (!isIncome) return null to null
    val quote = viewModel.fx.cachedLatest(currency) ?: return null to null
    return quote.rateMicros to FxConversion.convert(amount, currency, quote.rateMicros, viewModel.service.mainCurrency)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TypeToggle(isIncome: Boolean, onSelect: (Boolean) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        listOf(false to R.string.wallet_filter_expense, true to R.string.wallet_filter_income).forEachIndexed { i, (income, label) ->
            SegmentedButton(
                selected = isIncome == income,
                onClick = { onSelect(income) },
                shape = SegmentedButtonDefaults.itemShape(i, 2),
                colors = SegmentedButtonDefaults.colors(activeContainerColor = FinovaColors.MainMagenta, activeContentColor = FinovaColors.Gray100),
                icon = {},
            ) { Text(stringResource(label), style = FinovaType.TextSM) }
        }
    }
}

/** "This month only / This and next months / All" — the main app's recurring edit question. */
@Composable
internal fun EditScopeDialog(onDismiss: () -> Unit, onPick: (WalletEditScope) -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.edit_alert_recurring_title)) },
        text = {
            Column {
                listOf(
                    WalletEditScope.ThisOnly to R.string.edit_alert_edit_single,
                    WalletEditScope.ThisAndNext to R.string.edit_alert_edit_future,
                    WalletEditScope.All to R.string.edit_alert_edit_all,
                ).forEach { (scope, label) ->
                    TextButton(onClick = { onPick(scope) }, modifier = Modifier.fillMaxWidth()) { Text(stringResource(label)) }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.wallet_cancel)) } },
    )
}
