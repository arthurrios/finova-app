package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.TextButton
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import com.arthurrios.finova.R
import com.arthurrios.finova.data.fx.ForeignCurrencyService
import com.arthurrios.finova.domain.wallet.IncomeSplitPart
import com.arthurrios.finova.domain.wallet.SplitIncome
import com.arthurrios.finova.domain.wallet.SplitQuote
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType

/** What one part has left: the income minus every other part. */
fun splitRemainder(income: SplitIncome, parts: List<IncomeSplitPart>): Long = income.sourceMinor - parts.sumOf { it.sourceMinor }

/**
 * "Split across wallets": the parts of one income, then the form of one part. Port of iOS
 * SplitIncomeViewController + SplitPartViewController. Parts are edited in memory; the add/edit
 * sheet saves them with the income.
 */
@Composable
fun WalletSplitSheet(
    service: WalletService,
    fx: ForeignCurrencyService,
    income: SplitIncome,
    initialParts: List<IncomeSplitPart>,
    onDone: (List<IncomeSplitPart>) -> Unit,
    onDismiss: () -> Unit,
) {
    var parts by remember { mutableStateOf(initialParts) }
    var wallets by remember { mutableStateOf<List<Wallet>>(emptyList()) }
    LaunchedEffect(Unit) { wallets = service.wallets() }
    /** null: the list; -1: a new part; else the index being edited. */
    var editing by remember { mutableStateOf<Int?>(null) }
    val index = editing
    if (index != null) {
        val part = parts.getOrNull(index)
        val others = parts.filterIndexed { i, _ -> i != index }.sumOf { it.sourceMinor }
        SplitPartSheet(service, fx, income, wallets, part, available = income.sourceMinor - others, onDone = { result ->
            parts = when {
                part == null -> if (result != null) parts + result else parts
                result == null -> parts.filterIndexed { i, _ -> i != index }
                else -> parts.mapIndexed { i, p -> if (i == index) result else p }
            }
            editing = null
        }, onBack = { editing = null })
        return
    }
    val quotesVersion by fx.quotesVersion.collectAsState()
    var quotes by remember { mutableStateOf<List<SplitQuote?>>(emptyList()) }
    LaunchedEffect(parts, wallets, quotesVersion) { quotes = parts.map { service.quote(it, income, fx::cachedLatestMicros) } }
    val rest = splitRemainder(income, parts)
    WalletSheet(stringResource(R.string.wallet_split_title), onDismiss) {
        WalletListCard(stringResource(R.string.wallet_split_parts), parts.size) {
            WalletRow(
                title = stringResource(R.string.wallet_balances_main),
                subtitle = stringResource(R.string.wallet_split_rest),
                amount = WalletText.money(rest, income.currency),
                iconText = FxFormat.symbol(service.mainCurrency),
                amountColor = if (rest < 0) FinovaColors.MainRed else FinovaColors.Gray700,
            )
            parts.forEachIndexed { i, part ->
                val wallet = wallets.firstOrNull { it.uuid == part.walletUuid } ?: return@forEachIndexed
                WalletRow(
                    title = wallet.name,
                    subtitle = quotes.getOrNull(i)?.let { "→ " + WalletText.money(it.receivedMinor, wallet.currency) },
                    amount = WalletText.money(part.sourceMinor, income.currency),
                    iconText = FxFormat.symbol(wallet.currency),
                    chevron = true,
                    onClick = { editing = i },
                )
            }
        }
        if (rest < 0) Text(stringResource(R.string.wallet_split_over_total), style = FinovaType.TextXS, color = FinovaColors.MainRed)
        if (wallets.isNotEmpty()) WalletGhostButton(stringResource(R.string.wallet_split_add_part), onClick = { editing = -1 })
        FinovaButton(stringResource(R.string.wallet_split_done), enabled = rest >= 0, onClick = {
            onDone(parts)
            onDismiss()
        })
    }
}

/** One part: destination wallet, amount in the income's currency, the rate and what arrives, an optional fee. */
@Composable
private fun SplitPartSheet(
    service: WalletService,
    fx: ForeignCurrencyService,
    income: SplitIncome,
    wallets: List<Wallet>,
    part: IncomeSplitPart?,
    available: Long,
    onDone: (IncomeSplitPart?) -> Unit,
    onBack: () -> Unit,
) {
    val isNew = part == null
    var walletUuid by remember { mutableStateOf(part?.walletUuid ?: wallets.firstOrNull()?.uuid.orEmpty()) }
    var amount by remember { mutableLongStateOf(part?.sourceMinor ?: 0L) }
    var rateText by remember { mutableStateOf(part?.rateMicros?.let(::microsText).orEmpty()) }
    var fee by remember { mutableLongStateOf(part?.feeMinor ?: 0L) }
    var showFee by remember { mutableStateOf((part?.feeMinor ?: 0L) > 0) }
    var menuOpen by remember { mutableStateOf(false) }
    val wallet = wallets.firstOrNull { it.uuid == walletUuid }
    val converts = wallet != null && wallet.currency != income.currency
    val quotesVersion by fx.quotesVersion.collectAsState()
    // A new destination: the rate of the income's day when it is saved, else the latest; editable.
    var prefill by remember { mutableStateOf(part?.rateMicros == null) }
    LaunchedEffect(walletUuid, quotesVersion) {
        val w = wallet ?: return@LaunchedEffect
        if (w.currency == income.currency) return@LaunchedEffect
        if (fx.cachedLatest(w.currency) == null) fx.latest(w.currency)
        if (prefill) {
            val rate = fx.cachedClose(w.currency, income.date.toString())?.rateMicros ?: fx.cachedLatestMicros(w.currency)
            if (rate != null) {
                rateText = microsText(rate)
                prefill = false
            }
        }
    }
    val rateMicros = if (converts) parseMicros(rateText)?.takeIf { it > 0 } else null
    val draft = IncomeSplitPart(walletUuid, amount, rateMicros, if (converts && showFee) fee else 0, part?.transferUuid)
    var quote by remember { mutableStateOf<SplitQuote?>(null) }
    LaunchedEffect(draft) { quote = service.quote(draft, income) { null } }
    val over = amount > available
    val valid = !over && amount > 0 && quote != null && (!converts || rateMicros != null)

    WalletSheet(stringResource(if (isNew) R.string.wallet_split_new_part else R.string.wallet_split_edit_part), onBack) {
        FieldLabel(stringResource(R.string.wallet_split_destination)) {
            Box {
                FinovaTextField(
                    wallet?.let { "${it.name} · ${FxFormat.symbol(it.currency)}" }.orEmpty(), {}, "",
                    enabled = false, modifier = Modifier.clickable { menuOpen = true },
                )
                Box(Modifier.matchParentSize().clickable { menuOpen = true })
                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                    wallets.forEach { w ->
                        DropdownMenuItem(
                            text = { Text("${w.name} · ${w.currency}") },
                            onClick = {
                                menuOpen = false
                                if (w.uuid != walletUuid) {
                                    walletUuid = w.uuid
                                    rateText = ""
                                    fee = 0
                                    prefill = true
                                }
                            },
                        )
                    }
                }
            }
        }
        FieldLabel(stringResource(R.string.wallet_split_amount, FxFormat.symbol(income.currency))) {
            CurrencyTextField(amount, { amount = it }, income.currency, isError = over)
        }
        if (converts && wallet != null) {
            FieldLabel(stringResource(R.string.wallet_split_rate, FxFormat.symbol(service.mainCurrency), FxFormat.symbol(wallet.currency))) {
                FinovaTextField(rateText, { rateText = it }, "0", keyboardType = KeyboardType.Decimal)
            }
        }
        val preview = when {
            over -> stringResource(R.string.wallet_split_over_total)
            quote != null && wallet != null -> "≈ " + WalletText.money(quote!!.receivedMinor, wallet.currency)
            converts && rateMicros == null -> stringResource(R.string.wallet_split_need_rate)
            else -> null
        }
        if (preview != null) Text(preview, style = FinovaType.TextSM, color = if (over) FinovaColors.MainRed else FinovaColors.Gray500)
        if (converts && wallet != null) {
            if (showFee) {
                FieldLabel(stringResource(R.string.wallet_split_fee)) { CurrencyTextField(fee, { fee = it }, wallet.currency) }
            } else {
                Text(
                    stringResource(R.string.wallet_split_add_fee), style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta,
                    modifier = Modifier.clickable { showFee = true },
                )
            }
        }
        FinovaButton(stringResource(R.string.wallet_split_save_part), enabled = valid, onClick = { onDone(draft) })
        if (!isNew) WalletDangerButton(stringResource(R.string.wallet_split_remove_part), onClick = { onDone(null) })
    }
}

/** Deleting a split income never happens silently: its parts go too, or stay as plain transfers. */
@Composable
fun SplitDeleteDialog(onDeleteAll: () -> Unit, onDeleteIncomeOnly: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.wallet_split_delete_title)) },
        text = {
            Column {
                Text(stringResource(R.string.wallet_split_delete_message))
                TextButton(onClick = onDeleteAll, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.wallet_split_delete_all), color = FinovaColors.MainRed, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.End)
                }
                TextButton(onClick = onDeleteIncomeOnly, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.wallet_split_delete_income_only), color = FinovaColors.MainMagenta, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.End)
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}
