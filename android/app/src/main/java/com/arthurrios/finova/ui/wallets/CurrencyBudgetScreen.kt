package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.CurrencyBudgetRow
import com.arthurrios.finova.domain.wallet.WalletFollowSettings
import com.arthurrios.finova.domain.wallet.WalletMath
import com.arthurrios.finova.ui.categories.CategoryPickerField
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.YearMonth

private data class CurrencyBudgetUi(
    val used: Long,
    val budget: Long?,
    val follow: WalletFollowSettings,
    val incomeIn: Long,
    val movedOut: Long,
    val available: Long,
    val lines: List<WalletMath.CategoryLine>,
    val rows: List<CurrencyBudgetRow>,
)

/**
 * A wallet currency's budget for a month (mockup f): used of budget, follows-income switch and
 * percent, the amounts set, and the plan by category. Separate from the main budget: nothing here
 * changes the main account.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CurrencyBudgetScreen(viewModel: WalletsViewModel, currency: String, onBack: () -> Unit, embedded: Boolean = false) {
    val service = viewModel.service
    val changes by service.changes.collectAsStateWithLifecycle()
    val balances by viewModel.balances.collectAsStateWithLifecycle()
    val hidden = balances.hidden
    var month by remember { mutableStateOf(YearMonth.now()) }
    var ui by remember { mutableStateOf<CurrencyBudgetUi?>(null) }
    LaunchedEffect(currency, month, changes) {
        val entries = service.currencyEntries(currency)
        ui = CurrencyBudgetUi(
            used = service.usedTotal(currency, month),
            budget = service.budgetAmount(currency, month),
            follow = service.followSettings(currency),
            incomeIn = WalletMath.incomeByMonth(entries)[month] ?: 0,
            movedOut = WalletMath.transfersOutByMonth(entries)[month] ?: 0,
            available = service.availableByMonth(currency)[month] ?: 0,
            lines = service.categoryLines(currency, month),
            rows = service.budgetRows(currency),
        )
    }
    var amount by remember { mutableLongStateOf(0L) }
    var editLine by remember { mutableStateOf<String?>(null) }
    var addingCategory by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        if (!embedded) ScreenHeader(
            title = stringResource(R.string.wallet_budget_title, currency),
            subtitle = stringResource(R.string.wallet_budget_main_unchanged).replaceFirstChar { it.titlecase() },
            onBack = onBack,
        )
        val d = ui ?: return@Column
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(Spacing.S4).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) {
            // Month switcher.
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { month = month.minusMonths(1) }) {
                    Icon(painterResource(R.drawable.ic_chevron_left), null, tint = FinovaColors.Gray700, modifier = Modifier.size(16.dp))
                }
                Text(
                    month.format(java.time.format.DateTimeFormatter.ofPattern("MMMM yyyy")).replaceFirstChar { it.titlecase() },
                    style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                    modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
                IconButton(onClick = { month = month.plusMonths(1) }) {
                    Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray700, modifier = Modifier.size(16.dp))
                }
            }
            WalletCard(spacing = Spacing.S2) {
                WalletCaption(stringResource(R.string.wallet_budget_used_title))
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                    Text(WalletText.money(d.used, currency, hidden), style = FinovaType.TitleLG, color = FinovaColors.Gray700)
                    Text(
                        d.budget?.let { stringResource(R.string.wallet_budget_of, WalletText.money(it, currency, hidden)) }
                            ?: stringResource(R.string.wallet_budget_no_budget),
                        style = FinovaType.TextSM, color = FinovaColors.Gray500,
                    )
                }
                WalletProgress(d.used, d.budget ?: 0)
                d.budget?.let { b ->
                    val left = b - d.used
                    Text(
                        if (left >= 0) stringResource(R.string.wallet_budget_left, WalletText.money(left, currency, hidden))
                        else stringResource(R.string.wallet_budget_over, WalletText.money(-left, currency, hidden)),
                        style = FinovaType.TextSMBold, color = if (left >= 0) FinovaColors.MainGreen else FinovaColors.MainRed,
                    )
                }
            }
            // Follows income (Q4 = b): this currency's income minus what went back to Main.
            WalletCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.wallet_budget_follows_title, currency), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                    Switch(
                        checked = d.follow.isEnabled,
                        onCheckedChange = { on ->
                            val s = d.follow
                            viewModel.write({
                                setFollowSettings(currency, if (on) s.copy(isEnabled = true, startMonth = s.startMonth ?: YearMonth.now()) else s.copy(isEnabled = false))
                            })
                        },
                        colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta),
                    )
                }
                Text(stringResource(R.string.wallet_budget_follows_hint, currency), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                if (d.follow.isEnabled) {
                    KeyValue(stringResource(R.string.wallet_budget_income_in), WalletText.money(d.incomeIn, currency, hidden))
                    if (d.movedOut > 0) KeyValue(stringResource(R.string.wallet_budget_moved_out), "−" + WalletText.money(d.movedOut, currency, hidden))
                    KeyValue(stringResource(R.string.wallet_budget_available, currency), WalletText.money(d.available, currency, hidden))
                    KeyValue(
                        stringResource(R.string.wallet_budget_budget_percent, d.follow.percent),
                        WalletText.money(BudgetFollowsIncome.budget(d.available, d.follow.percent), currency, hidden), bold = true,
                    )
                    Text(stringResource(R.string.wallet_budget_change_percent), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                        BudgetFollowsIncome.PERCENT_PRESETS.forEach { p ->
                            FilterChip(
                                selected = d.follow.percent == p,
                                onClick = { viewModel.write({ setFollowSettings(currency, d.follow.copy(percent = p)) }) },
                                label = { Text("$p%") },
                                colors = FilterChipDefaults.filterChipColors(selectedContainerColor = FinovaColors.LowMagenta),
                            )
                        }
                    }
                }
            }
            // Set the amount (when not following income for this month).
            if (!d.follow.isEnabled || month < (d.follow.startMonth ?: month) || month in d.follow.optedOutMonths) {
                WalletCard {
                    WalletCaption(stringResource(R.string.wallet_budget_set_amount))
                    CurrencyTextField(amount, { amount = it }, currency)
                    FinovaButton(stringResource(R.string.wallet_save), onClick = {
                        val a = amount
                        if (a > 0) viewModel.write({ setBudget(currency, month, a) }) { if (it == null) amount = 0 }
                    })
                }
            }
            if (d.rows.isNotEmpty()) {
                WalletListCard(stringResource(R.string.budgets_table_header_title), d.rows.size) {
                    d.rows.forEach { row ->
                        WalletRow(
                            title = row.month.format(java.time.format.DateTimeFormatter.ofPattern("MMM yyyy")).replace(".", "").replaceFirstChar { it.titlecase() },
                            subtitle = null,
                            amount = WalletText.money(row.amount, currency, hidden),
                        )
                    }
                }
            }
            // Plan by category.
            WalletListCard(stringResource(R.string.wallet_budget_by_category), d.lines.size) {
                if (d.lines.isEmpty()) {
                    WalletRow(stringResource(R.string.wallet_budget_no_categories), null, null)
                }
                d.lines.forEach { line ->
                    val category = WalletText.category(line.categoryKey, isIncome = false)
                    WalletRow(
                        title = category.displayName(),
                        subtitle = if (line.allocated > 0) stringResource(
                            R.string.wallet_budget_line_of,
                            WalletText.money(line.used, currency, hidden), WalletText.money(line.allocated, currency, hidden),
                        ) else null,
                        amount = if (line.allocated > 0) null else WalletText.money(line.used, currency, hidden),
                        iconRes = category.icon(TransactionType.Expense),
                        amountColor = FinovaColors.MainRed,
                        chevron = true,
                        onClick = { editLine = line.categoryKey },
                    )
                }
                Text(
                    stringResource(R.string.wallet_budget_add_category),
                    style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta,
                    modifier = Modifier.clickable { addingCategory = true }.padding(Spacing.S4),
                )
            }
        }
        val editing = editLine
        if (editing != null || addingCategory) {
            AllocationSheet(
                currency = currency,
                initialCategory = editing?.let { WalletText.category(it, false) },
                initialAmount = d.lines.firstOrNull { it.categoryKey == editing }?.allocated ?: 0,
                onDismiss = { editLine = null; addingCategory = false },
                onSave = { key, value ->
                    viewModel.write({ setAllocation(currency, month, key, value) }) { if (it == null) { editLine = null; addingCategory = false } }
                },
            )
        }
    }
}

/** A category's monthly plan in a wallet currency. 0 removes it from this month on. */
@Composable
private fun AllocationSheet(
    currency: String,
    initialCategory: TransactionCategory?,
    initialAmount: Long,
    onDismiss: () -> Unit,
    onSave: (String, Long) -> Unit,
) {
    var category by remember { mutableStateOf(initialCategory) }
    var amount by remember { mutableLongStateOf(initialAmount) }
    WalletSheet(stringResource(R.string.wallet_budget_by_category), onDismiss) {
        CategoryPickerField(
            selected = category,
            placeholder = R.string.add_transaction_input_category,
            type = TransactionType.Expense,
            onSelect = { category = it },
        )
        CurrencyTextField(amount, { amount = it }, currency)
        FinovaButton(stringResource(R.string.wallet_save), onClick = { category?.let { onSave(it.key, amount) } })
    }
}
