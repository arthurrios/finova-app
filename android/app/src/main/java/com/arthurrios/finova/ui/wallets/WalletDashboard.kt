package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Edit
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.dashboard.AdjustBalanceSheet
import com.arthurrios.finova.ui.dashboard.DeleteTransactionDialog
import com.arthurrios.finova.ui.dashboard.MonthCard
import com.arthurrios.finova.ui.dashboard.MonthPageFrame
import com.arthurrios.finova.ui.dashboard.hasListOrders
import com.arthurrios.finova.ui.dashboard.monthRows
import com.arthurrios.finova.ui.dashboard.rememberListOrder
import com.arthurrios.finova.ui.dashboard.rememberToday
import com.arthurrios.finova.ui.dashboard.TransactionEmptyState
import com.arthurrios.finova.ui.dashboard.TransactionListBox
import com.arthurrios.finova.ui.dashboard.TransactionListHeader
import com.arthurrios.finova.ui.dashboard.TransactionRow
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.TransactionSearchBar
import com.arthurrios.finova.ui.filter.TransactionFilterSheet
import com.arthurrios.finova.ui.filter.TransactionFilters
import com.arthurrios.finova.ui.filter.filtered
import com.arthurrios.finova.ui.filter.filteredTotal
import com.arthurrios.finova.ui.filter.HomeSearch
import com.arthurrios.finova.ui.filter.RowPart
import com.arthurrios.finova.ui.filter.rememberSearchResult
import com.arthurrios.finova.ui.dashboard.TransactionListBody
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.YearMonth

/**
 * The account chip in the dashboard header (iOS AccountSwitcher, compact): the main balance and
 * each wallet, with "Manage wallets" last. Hidden with no wallet (nothing to switch).
 */
@Composable
fun AccountSwitcherChip(
    accounts: List<SwitcherAccount>,
    selected: String?,
    hidden: Boolean,
    onSelect: (String?) -> Unit,
    onManage: () -> Unit,
    /** "Wallets in this view". */
    onChoose: () -> Unit = {},
    onNewView: () -> Unit = {},
    onEditView: (com.arthurrios.finova.domain.wallet.WalletView) -> Unit = {},
) {
    if (accounts.size < 2) return
    var open by remember { mutableStateOf(false) }
    val item = accounts.firstOrNull { it.walletUuid == selected } ?: accounts.first { it.walletUuid == null }
    val shared = accounts.filter { it.currency == item.currency && !it.isSum }.distinctBy { it.walletUuid }.size > 1
    val mainName = mainAccountName()
    val allName = stringResource(R.string.all_wallets_title)
    fun nameOf(a: SwitcherAccount) = if (a.isSum) a.name ?: allName else a.name ?: mainName
    val title = item.all?.let {
        if (item.view != null) chipName(item.view.name)
        else if (it.shown == it.count) stringResource(R.string.all_wallets_short) else stringResource(R.string.all_wallets_some_short, it.shown, it.count)
    } ?: (FxFormat.symbol(item.currency) + if (shared) " " + (item.name ?: mainName).substringBefore(" ") else "")
    val label = stringResource(R.string.wallet_switcher_accessibility)
    Box {
        Row(
            Modifier
                .coachMarkTarget(CoachMarkTarget.DashboardAccounts)
                .heightIn(min = 36.dp)
                .clip(CircleShape)
                .background(FinovaColors.Gray200)
                .border(1.dp, FinovaColors.Gray300, CircleShape)
                .semantics { role = Role.DropdownList; contentDescription = "$label, ${nameOf(item)}" }
                .clickable { open = true }
                .padding(horizontal = Spacing.S3, vertical = Spacing.S2),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Spacing.S1),
        ) {
            Text(title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 1)
            Icon(androidx.compose.material.icons.Icons.Filled.ArrowDropDown, null, tint = FinovaColors.Gray500, modifier = Modifier.size(12.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            // "All wallets" is the parent: the views and what counts in it to the right, always open, then what was left out.
            val firstOut = accounts.firstOrNull { it.isOut }
            val hasViews = accounts.any { it.view != null }
            for (a in accounts) {
                if (a == firstOut) Text(
                    stringResource(if (hasViews) R.string.view_outside_all else R.string.all_wallets_outside), style = FinovaType.TextXS, color = FinovaColors.Gray500,
                    modifier = Modifier.padding(start = Spacing.S3, end = Spacing.S3, top = Spacing.S3, bottom = Spacing.S1),
                )
                DropdownMenuItem(
                    modifier = Modifier.padding(start = Spacing.S4 * a.step),
                    text = {
                        Column {
                            Text(nameOf(a), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                            val missing = a.all?.missing?.takeIf { it.isNotEmpty() }?.let { " · " + withoutCurrencies(it) }.orEmpty()
                            Text((if (a.all?.isConverted == true) "≈ " else "") + WalletText.money(a.balance, a.currency, hidden) + missing, style = FinovaType.TextXS, color = FinovaColors.Gray500)
                        }
                    },
                    leadingIcon = {
                        Text(FxFormat.symbol(a.currency), style = FinovaType.TitleXS, color = FinovaColors.MainMagenta)
                    },
                    trailingIcon = if (a.walletUuid == selected) {
                        { Icon(androidx.compose.material.icons.Icons.Filled.Check, null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(16.dp)) }
                    } else null,
                    onClick = { open = false; onSelect(a.walletUuid) },
                )
            }
            HorizontalDivider(color = FinovaColors.Gray300)
            DropdownMenuItem(
                text = { Text(stringResource(R.string.view_new), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                leadingIcon = { Icon(androidx.compose.material.icons.Icons.Filled.Add, null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp)) },
                onClick = { open = false; onNewView() },
            )
            if (item.view != null) DropdownMenuItem(
                text = { Text(stringResource(R.string.view_edit, item.view.name), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                leadingIcon = { Icon(androidx.compose.material.icons.Icons.Filled.Edit, null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp)) },
                onClick = { open = false; onEditView(item.view) },
            ) else if (item.isSum) DropdownMenuItem(
                text = { Text(stringResource(R.string.all_wallets_choose), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                leadingIcon = { Icon(painterResource(R.drawable.ic_filter), null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp)) },
                onClick = { open = false; onChoose() },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.wallet_switcher_manage), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                leadingIcon = { Icon(painterResource(R.drawable.ic_lucide_icon_wallet), null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp)) },
                onClick = { open = false; onManage() },
            )
        }
    }
}

/** A view's name on the chip, which has room for a short one. */
internal fun chipName(name: String): String = if (name.length > 14) name.take(13).trimEnd() + "…" else name

/**
 * A wallet's month on the dashboard (iOS WalletAccountView): the dashboard's own month card in the
 * wallet's currency, then the search, the filter and the entries of the month. A row opens the
 * entry; the gear, "Set budget" and the card's budget side open the currency's budget.
 */
@Composable
fun WalletMonthPage(
    viewModel: WalletsViewModel,
    walletUuid: String,
    month: YearMonth,
    hidden: Boolean,
    showsChart: Boolean,
    onToggleChart: () -> Unit,
    onToggleValues: () -> Unit,
    onOpenEntry: (String) -> Unit,
    /** Deletes a row of the wallet's card, with the questions the main list asks. */
    onDeleteCardRow: (TransactionRowUi) -> Unit = {},
    /** With the plan's key. The plan by category (the card's budget side and history). */
    onOpenBudget: (String) -> Unit,
    /** The currency's budgets on the main Budgets screen (the gear and "Set budget"). */
    onOpenBudgets: (String) -> Unit = onOpenBudget,
    /** The card's budget side (iOS setBudgetFace), shared with the main account's flip. */
    showingBudget: Boolean = false,
    onFlip: () -> Unit = {},
    tagBook: com.arthurrios.finova.domain.tags.AllocationTagBook = com.arthurrios.finova.domain.tags.AllocationTagBook(),
    /** A category's plan in this currency, on the main Allocation Details screen. */
    onOpenAllocation: (String, YearMonth, com.arthurrios.finova.domain.model.TransactionCategory) -> Unit = { _, _, _ -> },
    /** "Set budget" on a month without one. */
    onDefineBudget: () -> Unit = {},
    onOpenTags: () -> Unit = {},
    onEditTag: (String) -> Unit = {},
    createTag: (String) -> String? = { null },
    search: HomeSearch = remember { HomeSearch() },
) {
    val revision by viewModel.revision.collectAsStateWithLifecycle()
    // A new key starts empty: another wallet never shows the rows of the one before while it loads.
    val data by androidx.compose.runtime.key(walletUuid, month) {
        produceState<WalletDashboardPage?>(null, revision) { value = viewModel.dashboardPage(walletUuid, month) }
    }
    // Every month's rows are read when a search starts, and again after a change.
    val every by androidx.compose.runtime.key(walletUuid) {
        produceState<WalletEveryRow?>(null, search.isOn, revision) { value = if (search.isOn) viewModel.everyRow(walletUuid) else null }
    }
    val d = data ?: return
    val page = d.page
    if (showingBudget) {
        // The main account's budget side, in this wallet's currency. History reads the main ledger
        // only, so its button hides here.
        val code = d.wallet.currency
        val key = d.planKey
        com.arthurrios.finova.ui.dashboard.BudgetFace(
            page = page,
            currencyCode = code,
            valuesHidden = hidden,
            tagBook = tagBook,
            onFlip = onFlip,
            onOpenBudgets = { if (page.hasBudget) onOpenBudgets(key) else onDefineBudget() },
            onOpenAllocation = { m, category -> onOpenAllocation(key, m, category) },
            onOpenTags = onOpenTags,
            onEditTag = onEditTag,
            onOpenHistory = null,
            spendHistories = { d.histories },
            createTag = createTag,
        )
        return
    }
    var filters by remember(walletUuid) { mutableStateOf(TransactionFilters()) }
    var filterOpen by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<Pair<TransactionRowUi, com.arthurrios.finova.domain.wallet.WalletEntry>?>(null) }
    var adjustFrom by remember { mutableStateOf<Long?>(null) }
    // Transfer and adjustment rows take the same names as on the wallet's own screen.
    val context = androidx.compose.ui.platform.LocalContext.current
    val mainName = mainAccountNameOrNull()
    fun titled(rows: List<TransactionRowUi>, entries: Map<Long, com.arthurrios.finova.domain.wallet.WalletEntry>) = rows.map { row ->
        val e = entries[row.id]
        if (e == null || e.card != null || e.splitOfTransactionId != null || row.title.isNotBlank() && e.kind != com.arthurrios.finova.domain.wallet.WalletEntryKind.TransferIn &&
            e.kind != com.arthurrios.finova.domain.wallet.WalletEntryKind.TransferOut
        ) row else row.copy(title = walletEntryTitle(context, e, d.others[e.uuid], mainName))
    }
    val everyTitled = remember(every, d.others, mainName, context) { every?.let { titled(it.rows, it.entries) } }
    val found = rememberSearchResult(search, everyTitled, filters)
    val order = rememberListOrder()
    val today = rememberToday()
    val parts = remember(found, search.isOn, page, mainName, context, filters, order, today) {
        if (search.isOn) found?.parts.orEmpty() else listOf(RowPart(null, monthRows(titled(page.transactions, d.entries).filtered(filters), order, today)))
    }
    val entries = if (search.isOn) every?.entries.orEmpty() else d.entries
    val filterActive = !filters.isEmpty(month.lengthOfMonth())
    val filteredTotal = found?.done?.filteredTotal() ?: if (filterActive) parts.flatMap { it.rows }.filteredTotal() else null
    val currency = d.wallet.currency
    MonthPageFrame(top = {
        MonthCard(
            page = page,
            currencyCode = currency,
            valuesHidden = hidden,
            balanceForDay = { day -> d.daily.getOrNull(day - 1) ?: (page.finalBalance ?: 0) },
            showsChart = showsChart,
            onToggleChart = onToggleChart,
            dailyBalances = { d.daily },
            onToggleValues = onToggleValues,
            onAdjustBalance = { adjustFrom = page.currentBalance ?: page.finalBalance ?: 0 },
            onBudgetView = onFlip,
            onHistory = { onOpenBudget(d.planKey) },
            onSettings = { if (page.hasBudget) onOpenBudgets(d.planKey) else onDefineBudget() },
            onDefineBudget = onDefineBudget,
            filteredTotal = filteredTotal,
            isSearchTotal = found != null,
        )
        Spacer(Modifier.height(Spacing.S4))
        TransactionSearchBar(query = search.text, onQueryChange = { search.text = it }, onFilter = { filterOpen = true }, filterActive = filterActive)
        Spacer(Modifier.height(Spacing.S3))
    }) {
        TransactionListHeader(count = parts.sumOf { it.rows.size }, order = order.takeIf { !search.isOn && hasListOrders(parts.flatMap { it.rows }, today) })
        TransactionListBody(parts, search, isReady = !search.isOn || found != null, order = order) { row ->
            TransactionRow(
                row = row,
                currencyCode = currency,
                valuesHidden = hidden,
                showsFullDate = search.isOn,
                today = today.takeIf { !search.isOn },
                showsStatementDue = search.isOn,
                onClick = { entries[row.id]?.let { onOpenEntry(it.uuid) } },
                onDelete = { if (entries[row.id]?.card != null) onDeleteCardRow(row) else entries[row.id]?.let { pendingDelete = row to it } },
            )
        }
    }
    if (filterOpen) {
        val days = month.lengthOfMonth()
        TransactionFilterSheet(
            current = filters,
            daysInMonth = days,
            onApply = { filterOpen = false; filters = it },
            onClear = { filterOpen = false; filters = TransactionFilters() },
            onDismiss = { filterOpen = false },
        )
    }
    pendingDelete?.let { (row, entry) ->
        DeleteTransactionDialog(
            kind = row.seriesKind,
            onDelete = { option ->
                pendingDelete = null
                viewModel.deleteRow(entry, option)
            },
            onDismiss = { pendingDelete = null },
        )
    }
    adjustFrom?.let { appBalance ->
        AdjustBalanceSheet(
            currentBalance = appBalance,
            currencyCode = currency,
            onConfirm = { real ->
                adjustFrom = null
                viewModel.adjustBalance(walletUuid, real, appBalance)
            },
            onDismiss = { adjustFrom = null },
        )
    }
}
