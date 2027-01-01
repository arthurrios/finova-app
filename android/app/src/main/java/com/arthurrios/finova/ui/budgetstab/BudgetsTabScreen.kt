package com.arthurrios.finova.ui.budgetstab

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius as GeoCornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.wallet.AllCurrenciesMonth
import com.arthurrios.finova.domain.wallet.BudgetKey
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.ui.components.RoundIconButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.format.HiddenValue
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.history.HistorySpan
import com.arthurrios.finova.ui.history.longMonth
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import com.arthurrios.finova.ui.wallets.WalletProgress
import com.arthurrios.finova.ui.wallets.WalletText
import java.time.YearMonth

private fun BudgetsTabUiState.color(currency: String): Color = if (currency == PlanKey.ALL) FinovaColors.Gray400 else com.arthurrios.finova.ui.wallets.partColor(colorIndex(currency))

/** "Main account" for the main currency, the currency's name for the others. */
@Composable
fun itemTitle(item: BudgetItem, state: BudgetsTabUiState): String = when (item) {
    BudgetItem.All -> stringResource(R.string.budgets_tab_all)
    is BudgetItem.View -> state.view(item)?.view?.name ?: stringResource(R.string.budgets_tab_all)
    is BudgetItem.Currency -> when {
        item.code == state.mainCurrency -> com.arthurrios.finova.ui.wallets.mainAccountName()
        BudgetKey.isMainWallets(item.code) || item.code in state.ownPlans -> keyLabel(item.code, state)
        else -> WalletText.currencyName(item.code)
    }
}

/** A [BudgetKey]'s name: the main account's, the wallet's for a plan of its own, the currency's symbol, or "R$ wallets" for the main-currency wallets. */
@Composable
private fun keyLabel(key: String, state: BudgetsTabUiState): String =
    if (key == PlanKey.ALL) stringResource(R.string.split_not_in_wallet) else if (key == state.mainCurrency) com.arthurrios.finova.ui.wallets.mainAccountName() else state.ownPlans[key]?.name ?: if (BudgetKey.isMainWallets(key)) stringResource(R.string.wallet_balances_currency_group, FxFormat.symbol(BudgetKey.currency(key)))
    else FxFormat.symbol(key)

/** "Main · R$", "US dollar · US$"; the main-currency wallets need no symbol after their name. */
@Composable
private fun itemSubtitle(item: BudgetItem.Currency, state: BudgetsTabUiState): String =
    if (BudgetKey.isMainWallets(item.code)) itemTitle(item, state) else itemTitle(item, state) + " · " + FxFormat.symbol(state.currency(item.code))

/**
 * The Budgets tab (2.0). A tab root: the header has no back button. The switcher picks "All" or one
 * currency, or one of the person's own views; the gear opens that currency's budget settings ("All" asks
 * which one first, a view opens its total).
 */
@Composable
fun BudgetsTabScreen(
    viewModel: BudgetsTabViewModel,
    onOpenMainSettings: () -> Unit,
    onOpenWalletSettings: (String) -> Unit,
    /** The month's total for every wallet, or for those of a view (its key), and the part of each. */
    onSplitTotal: (YearMonth, String?) -> Unit = { _, _ -> },
    onManageWallets: () -> Unit = {},
    currencyContent: @Composable (String) -> Unit,
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    var askCurrency by remember { mutableStateOf(false) }
    val main = state.mainCurrency
    fun openSettings(code: String) = if (code == main) onOpenMainSettings() else onOpenWalletSettings(BudgetKey.currency(code))
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = stringResource(R.string.budgets_tab_title),
            subtitle = when (val s = state.selected) {
                is BudgetItem.Currency -> itemSubtitle(s, state)
                else -> itemTitle(s, state)
            },
            onBack = null,
            trailing = {
                Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    RoundIconButton(onClick = viewModel::toggleValues) {
                        Icon(
                            painterResource(if (state.hidden) R.drawable.ic_eye else R.drawable.ic_eye_closed),
                            contentDescription = stringResource(if (state.hidden) R.string.month_card_show_values else R.string.month_card_hide_values),
                            modifier = Modifier.size(24.dp),
                        )
                    }
                    RoundIconButton(onClick = {
                        when (val s = state.selected) {
                            BudgetItem.All -> askCurrency = true
                            is BudgetItem.View -> onSplitTotal(YearMonth.now(), s.key)
                            is BudgetItem.Currency -> openSettings(s.code)
                        }
                    }) { Icon(Icons.Filled.Settings, contentDescription = stringResource(R.string.budgets_tab_set_budget), modifier = Modifier.size(20.dp)) }
                }
            },
        )
        if (!state.isLoaded) return@Column
        if (state.items.size > 1) AccountSwitcher(state, viewModel, onManageWallets)
        Box(Modifier.weight(1f)) {
            when (val s = state.selected) {
                is BudgetItem.Currency -> currencyContent(s.code)
                else -> AllCurrenciesContent(state, viewModel) { month -> onSplitTotal(month, (s as? BudgetItem.View)?.key) }
            }
        }
    }
    if (askCurrency) {
        AlertDialog(
            onDismissRequest = { askCurrency = false },
            title = { Text(stringResource(R.string.budgets_tab_settings_pick)) },
            text = {
                Column {
                    // The total for every wallet first, with its split.
                    TextButton(onClick = { askCurrency = false; onSplitTotal(YearMonth.now(), null) }, modifier = Modifier.fillMaxWidth()) {
                        Text(stringResource(R.string.budgets_tab_all))
                    }
                    state.items.filterIsInstance<BudgetItem.Currency>().forEach { item ->
                        TextButton(onClick = { askCurrency = false; openSettings(item.code) }, modifier = Modifier.fillMaxWidth()) {
                            Text(itemSubtitle(item, state))
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { askCurrency = false }) { Text(stringResource(R.string.wallet_cancel)) } },
        )
    }
}

/** The compact switcher under the header: the picked item, and a menu with each item's month line. */
@Composable
private fun AccountSwitcher(state: BudgetsTabUiState, viewModel: BudgetsTabViewModel, onManage: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    val main = state.mainCurrency
    Box(Modifier.padding(start = Spacing.S4, end = Spacing.S4, top = Spacing.S3)) {
        Row(
            Modifier
                .clip(RoundedCornerShape(50))
                .background(FinovaColors.Gray100)
                .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(50))
                .clickable { open = true }
                .padding(horizontal = Spacing.S4, vertical = Spacing.S2),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(itemTitle(state.selected, state), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            Spacer(Modifier.width(Spacing.S2))
            Icon(painterResource(R.drawable.ic_arrow_down), null, tint = FinovaColors.Gray500, modifier = Modifier.size(12.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.Gray100) {
            state.rows.forEach { (item, step) ->
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(itemTitle(item, state), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                            monthLine(state, item)?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.Gray500) }
                        }
                    },
                    leadingIcon = (item as? BudgetItem.Currency)?.let { c ->
                        { Box(Modifier.size(10.dp).clip(CircleShape).background(state.color(c.code))) }
                    },
                    trailingIcon = if (item == state.selected) {
                        { Icon(Icons.Filled.Check, null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(16.dp)) }
                    } else null,
                    // The single budgets and the views are parts of "All wallets": to the right of it.
                    modifier = Modifier.padding(start = Spacing.S4 * step),
                    onClick = { open = false; viewModel.show(item) },
                )
            }
            HorizontalDivider(color = FinovaColors.Gray300)
            DropdownMenuItem(
                text = { Text(stringResource(R.string.wallet_switcher_manage), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                leadingIcon = { Icon(painterResource(R.drawable.ic_lucide_icon_wallet), null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp)) },
                onClick = { open = false; onManage() },
            )
        }
    }
}

/** "R$ 12.480 of R$ 14.000": the open month's spending of its plan. A currency reads its own money. */
@Composable
private fun monthLine(state: BudgetsTabUiState, item: BudgetItem): String? {
    if (state.hidden) return HiddenValue
    val month = state.summaryOf(item).let { it.month(it.current) } ?: return null
    return when (item) {
        BudgetItem.All, is BudgetItem.View -> {
            if (!month.hasPlan && month.totalUsed <= 0) return null
            val prefix = if (month.isApproximate) "≈ " else ""
            stringResource(R.string.budgets_tab_all_of_plain, prefix + whole(month.totalUsed, state.mainCurrency), prefix + whole(month.totalBudget, state.mainCurrency))
        }
        is BudgetItem.Currency -> month.ownFigures(item.code)?.let {
            if (it.budget <= 0) whole(it.used, it.currency) + " " + stringResource(R.string.budgets_tab_all_no_limit)
            else stringResource(R.string.budgets_tab_all_of_plain, whole(it.used, it.currency), whole(it.budget, it.currency))
        }
    }
}

private fun whole(amount: Long, currency: String): String {
    val digits = com.arthurrios.finova.domain.fx.FxCurrency.digits(currency)
    var factor = 1L
    repeat(digits) { factor *= 10 }
    return FxFormat.amount(Math.round(amount.toDouble() / factor) * factor, currency).replace(Regex("[.,]0+(?=\\D*$)"), "")
}

private fun money(state: BudgetsTabUiState, amount: Long, approximate: Boolean): String =
    if (state.hidden) HiddenValue else (if (approximate) "≈ " else "") + FxFormat.amount(amount, state.mainCurrency)

private fun plain(state: BudgetsTabUiState, amount: Long, currency: String): String =
    if (state.hidden) HiddenValue else FxFormat.amount(amount, currency)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AllCurrenciesContent(state: BudgetsTabUiState, viewModel: BudgetsTabViewModel, onSplitTotal: (YearMonth) -> Unit) {
    if (state.summary.isEmpty) {
        Column(
            Modifier.fillMaxSize().padding(Spacing.S8),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(stringResource(R.string.budgets_tab_all_empty_title), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
            Spacer(Modifier.height(Spacing.S2))
            Text(stringResource(R.string.budgets_tab_all_empty_message), style = FinovaType.TextSM, color = FinovaColors.Gray500)
        }
        return
    }
    val main = state.mainCurrency
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Spacing.S4),
        verticalArrangement = Arrangement.spacedBy(Spacing.S4),
    ) {
        if (state.summary.missingRates.isNotEmpty()) {
            Text(
                stringResource(R.string.budgets_tab_all_no_rate, state.summary.missingRates.map { keyLabel(it, state) }.joinToString(", ")),
                style = FinovaType.TextXS, color = FinovaColors.Gray600,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large)).background(Color(0x1FF5A623)).padding(Spacing.S3),
            )
        }
        // Chart card.
        Card(stringResource(R.string.budgets_tab_all_chart_title, FxFormat.symbol(main)), trailing = {
            if (state.offersLongerRange) SpanPicker(state.span, viewModel::selectSpan)
        }) {
            state.month?.let { Readout(state, it) }
            AllCurrenciesChart(state, onSelect = viewModel::selectMonth)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.S3), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
                state.summary.currencies.forEach { code ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(8.dp).clip(CircleShape).background(state.color(code)))
                        Spacer(Modifier.width(Spacing.S1))
                        Text(
                            if (code == main || code == PlanKey.ALL || BudgetKey.isMainWallets(code) || state.currency(code) == main) keyLabel(code, state)
                            else if (code in state.ownPlans) keyLabel(code, state) + " → " + FxFormat.symbol(main) else stringResource(R.string.budgets_tab_all_legend_converted, FxFormat.symbol(code), FxFormat.symbol(main)),
                            style = FinovaType.TextXS, color = FinovaColors.Gray500,
                        )
                    }
                }
                Text("- - " + stringResource(R.string.budgets_tab_all_legend_plan), style = FinovaType.TextXS, color = FinovaColors.MainMagenta)
            }
            val rateLines = state.todayRates.entries.sortedBy { it.key }.map { (code, rate) -> FxFormat.rate(rate, code, main) }
            if (rateLines.isNotEmpty()) {
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large)).background(FinovaColors.MainMagenta.copy(alpha = 0.07f)).padding(Spacing.S3),
                    verticalArrangement = Arrangement.spacedBy(Spacing.S1),
                ) {
                    Text(
                        stringResource(R.string.budgets_tab_all_rates_today, longMonth(state.summary.current).substringBefore(" ").let { if (java.util.Locale.getDefault().language == "en") it else it.lowercase() }, rateLines.joinToString(" · ")),
                        style = FinovaType.TextXS, color = FinovaColors.Gray600,
                    )
                    Text(stringResource(R.string.budgets_tab_all_rates_past), style = FinovaType.TextXS, color = FinovaColors.Gray600)
                    if (state.hasStandInRates) Text(stringResource(R.string.budgets_tab_all_rates_approx), style = FinovaType.TextXS, color = FinovaColors.Gray600)
                }
            }
        }
        // Breakdown by currency.
        state.month?.let { month -> Breakdown(state, month, onOpen = { if (it == PlanKey.ALL) onSplitTotal(month.month) else viewModel.show(BudgetItem.Currency(it), month.month) }) }
    }
}

@Composable
private fun Card(title: String, trailing: @Composable () -> Unit = {}, content: @Composable () -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.ExtraLarge)),
    ) {
        Row(Modifier.fillMaxWidth().height(48.dp).padding(horizontal = Spacing.S4), verticalAlignment = Alignment.CenterVertically) {
            Text(title.uppercase(), style = FinovaType.TitleXS, color = FinovaColors.Gray500, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            trailing()
        }
        HorizontalDivider(color = FinovaColors.Gray300)
        Column(Modifier.padding(Spacing.S5), verticalArrangement = Arrangement.spacedBy(Spacing.S4)) { content() }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SpanPicker(span: HistorySpan, onSelect: (HistorySpan) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.height(32.dp)) {
        HistorySpan.entries.forEachIndexed { i, option ->
            SegmentedButton(
                selected = span == option,
                onClick = { onSelect(option) },
                shape = SegmentedButtonDefaults.itemShape(i, HistorySpan.entries.size),
                colors = SegmentedButtonDefaults.colors(activeContainerColor = FinovaColors.MainMagenta, activeContentColor = FinovaColors.Gray100),
                icon = {},
            ) { Text(stringResource(if (option == HistorySpan.SixMonths) R.string.history_range_6m else R.string.history_range_12m), style = FinovaType.TextXS) }
        }
    }
}

@Composable
private fun Readout(state: BudgetsTabUiState, month: AllCurrenciesMonth) {
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
            Text(longMonth(month.month), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            if (month.isForecast) Pill(stringResource(R.string.history_forecast_badge), FinovaColors.Gray600, FinovaColors.Gray200)
            else if (month.isCurrent) Pill(stringResource(R.string.history_status_in_progress), FinovaColors.MainMagenta, FinovaColors.MainMagenta.copy(alpha = 0.1f))
        }
        Text(
            state.view(state.selected)?.let { stringResource(if (month.isForecast) R.string.view_expected else R.string.view_spent, it.view.name) }
                ?: stringResource(if (month.isForecast) R.string.budgets_tab_all_expected else R.string.budgets_tab_all_spent),
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
        Text(money(state, month.totalUsed, month.isApproximate), style = FinovaType.TitleLG, color = FinovaColors.Gray700)
        val plan = if (!month.hasPlan) stringResource(R.string.history_hero_no_plan) else {
            var line = stringResource(R.string.history_hero_of_format, money(state, month.totalBudget, month.isApproximate))
            month.percentUsed?.let { line += " · " + stringResource(R.string.history_percent_format, it) }
            line
        }
        Text(plan, style = FinovaType.TextSM, color = if (month.isOver) FinovaColors.MainRed else FinovaColors.Gray500)
    }
}

@Composable
private fun Pill(text: String, tint: Color, fill: Color) {
    Text(text, style = FinovaType.TextXS, color = tint, modifier = Modifier.clip(RoundedCornerShape(50)).background(fill).padding(horizontal = Spacing.S2, vertical = 2.dp))
}

/** Stacked bars in the main currency, one colour per currency; the plan dashed; ahead months faded. */
@Composable
private fun AllCurrenciesChart(state: BudgetsTabUiState, onSelect: (YearMonth) -> Unit) {
    val months = state.visibleMonths
    if (months.isEmpty()) return
    val selected = state.month?.month
    val maxValue = months.maxOf { maxOf(it.totalUsed, it.totalBudget) }.coerceAtLeast(1)
    val colors = state.summary.currencies.associateWith { state.color(it) }
    Column {
        Canvas(
            Modifier
                .fillMaxWidth()
                .height(170.dp)
                .pointerInput(months) {
                    detectTapGestures { offset ->
                        val index = (offset.x / (size.width / months.size.toFloat())).toInt().coerceIn(0, months.lastIndex)
                        onSelect(months[index].month)
                    }
                },
        ) {
            val slot = size.width / months.size
            val barWidth = (slot * 0.55f).coerceAtMost(28.dp.toPx())
            months.forEachIndexed { i, m ->
                val left = i * slot
                if (m.month == selected) drawRoundRect(FinovaColors.Gray200, Offset(left + 2f, 0f), Size(slot - 4f, size.height), GeoCornerRadius(8.dp.toPx()))
                val x = left + (slot - barWidth) / 2
                var top = size.height
                val alpha = if (m.isForecast) 0.45f else 1f
                m.segments.forEach { seg ->
                    val h = seg.usedMain.toFloat() / maxValue * size.height * 0.92f
                    if (h > 0) {
                        top -= h
                        drawRect(colors[seg.id] ?: FinovaColors.MainMagenta, Offset(x, top), Size(barWidth, h), alpha = alpha)
                    }
                }
                if (m.totalBudget > 0) {
                    val y = size.height - m.totalBudget.toFloat() / maxValue * size.height * 0.92f
                    drawLine(
                        FinovaColors.MainMagenta, Offset(x - 4f, y), Offset(x + barWidth + 4f, y), strokeWidth = 2.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 4f)),
                    )
                }
            }
        }
        Row(Modifier.fillMaxWidth()) {
            months.forEach { m ->
                Text(
                    WalletText.monthShort(m.month).take(3),
                    style = FinovaType.TextXS,
                    color = if (m.month == selected) FinovaColors.Gray700 else FinovaColors.Gray500,
                    modifier = Modifier.weight(1f),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun Breakdown(state: BudgetsTabUiState, month: AllCurrenciesMonth, onOpen: (String) -> Unit) {
    val main = state.mainCurrency
    Card(stringResource(R.string.budgets_tab_all_by_currency, longMonth(month.month))) {
        month.segments.forEach { seg ->
            Column(
                Modifier.fillMaxWidth().clickable { onOpen(seg.id) },
                verticalArrangement = Arrangement.spacedBy(Spacing.S1),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(10.dp).clip(CircleShape).background(state.color(seg.id)))
                    Spacer(Modifier.width(Spacing.S2))
                    Text(keyLabel(seg.id, state), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                    seg.percentUsed?.let { Text("$it%", style = FinovaType.TextXS, color = if (it > 100) FinovaColors.MainRed else FinovaColors.Gray500) }
                }
                Text(
                    plain(state, seg.usedOriginal, seg.currency) + " " +
                        if (seg.budgetOriginal > 0) stringResource(R.string.budgets_tab_all_of, plain(state, seg.budgetOriginal, seg.currency)) else stringResource(R.string.budgets_tab_all_no_limit),
                    style = FinovaType.TextSM, color = FinovaColors.Gray700,
                )
                if (seg.isConverted) Text(
                    if (seg.budgetMain > 0) stringResource(R.string.budgets_tab_all_of_plain, money(state, seg.usedMain, true), money(state, seg.budgetMain, true))
                    else money(state, seg.usedMain, true),
                    style = FinovaType.TextXS, color = FinovaColors.Gray500,
                )
                WalletProgress(seg.usedOriginal, seg.budgetOriginal)
            }
            HorizontalDivider(color = FinovaColors.Gray300)
        }
        month.unconverted.forEach { own ->
            Column(Modifier.fillMaxWidth().clickable { onOpen(own.id) }) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(10.dp).clip(CircleShape).background(state.color(own.id)))
                    Spacer(Modifier.width(Spacing.S2))
                    Text(keyLabel(own.id, state), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                    Text(stringResource(R.string.budgets_tab_all_no_rate_row), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
                // Its own money still shows: a missing rate never hides a currency's figures.
                Text(
                    if (own.budget > 0) stringResource(R.string.budgets_tab_all_of_plain, plain(state, own.used, own.currency), plain(state, own.budget, own.currency))
                    else plain(state, own.used, own.currency) + " " + stringResource(R.string.budgets_tab_all_no_limit),
                    style = FinovaType.TextSM, color = FinovaColors.Gray700,
                )
            }
            HorizontalDivider(color = FinovaColors.Gray300)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.budgets_tab_all_total), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
            Text(
                money(state, month.totalUsed, month.isApproximate) + " " + stringResource(R.string.budgets_tab_all_of, money(state, month.totalBudget, month.isApproximate)),
                style = FinovaType.TextSMBold, color = FinovaColors.Gray700,
            )
        }
        Text(stringResource(R.string.budgets_tab_all_tap_hint), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}
