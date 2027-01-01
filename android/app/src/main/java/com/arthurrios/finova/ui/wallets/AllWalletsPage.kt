package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.tags.AllocationTagBook
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.dashboard.AllWalletsCard
import com.arthurrios.finova.ui.dashboard.BudgetFace
import com.arthurrios.finova.ui.dashboard.DeleteTransactionDialog
import com.arthurrios.finova.ui.dashboard.MonthCard
import com.arthurrios.finova.ui.dashboard.TransactionEmptyState
import com.arthurrios.finova.ui.dashboard.TransactionListBox
import com.arthurrios.finova.ui.dashboard.TransactionListHeader
import com.arthurrios.finova.ui.dashboard.TransactionRow
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.TransactionSearchBar
import com.arthurrios.finova.ui.dashboard.addButtonClearance
import com.arthurrios.finova.ui.filter.TransactionFilterSheet
import com.arthurrios.finova.ui.filter.TransactionFilters
import com.arthurrios.finova.ui.filter.filtered
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.YearMonth

/** What the "All wallets" page opens. */
class AllWalletsActions(
    /** A row of the main account: its details, or its statement. */
    val onOpenMain: (TransactionRowUi) -> Unit = {},
    /** Deletes a row of the main account, with the questions its own list asks. */
    val onDeleteMain: (TransactionRowUi) -> Unit = {},
    val onOpenEntry: (String) -> Unit = {},
    /** A category's total and its part in each wallet. */
    val onOpenCategory: (YearMonth, TransactionCategory) -> Unit = { _, _ -> },
    /** The month's limit for all wallets. */
    val onOpenLimit: (YearMonth) -> Unit = {},
    val onOpenHistory: (YearMonth) -> Unit = {},
    val onAdjustBalance: () -> Unit = {},
    val onOpenTags: () -> Unit = {},
    val onEditTag: (String) -> Unit = {},
    val createTag: (String) -> String? = { null },
)

/** "All wallets" on the dashboard: the same month card and list, over every account (iOS AllWalletsView). */
@Composable
fun AllWalletsPage(
    viewModel: WalletsViewModel,
    month: YearMonth,
    hidden: Boolean,
    showsChart: Boolean,
    onToggleChart: () -> Unit,
    onToggleValues: () -> Unit,
    showingBudget: Boolean,
    onFlip: () -> Unit,
    tagBook: AllocationTagBook,
    actions: AllWalletsActions,
) {
    val revision by viewModel.revision.collectAsStateWithLifecycle()
    val data by produceState<AllDashboardPage?>(null, month, revision) { value = viewModel.allPage(month) }
    val d = data ?: return
    val main = viewModel.service.mainCurrency
    if (showingBudget) {
        BudgetFace(
            page = d.page, currencyCode = main, valuesHidden = hidden, tagBook = tagBook, onFlip = onFlip,
            onOpenBudgets = { actions.onOpenLimit(it ?: month) },
            onOpenAllocation = actions.onOpenCategory,
            onOpenTags = actions.onOpenTags, onEditTag = actions.onEditTag, onOpenHistory = actions.onOpenHistory,
            spendHistories = { d.histories }, createTag = actions.createTag,
        )
        return
    }
    AllWalletsMonth(d, main, hidden, showsChart, onToggleChart, onToggleValues, onFlip, actions) { viewModel.write({ deleteRow(it) }) }
}

private suspend fun com.arthurrios.finova.domain.wallet.WalletService.deleteRow(request: RowDelete) {
    val entry = request.entry
    val transfer = entry.transferUuid
    when {
        transfer != null -> deleteTransfer(transfer)
        entry.series != null -> deleteSeries(entry.uuid, request.option)
        else -> deleteEntry(entry.uuid)
    }
}

internal class RowDelete(val entry: com.arthurrios.finova.domain.wallet.WalletEntry, val option: com.arthurrios.finova.domain.series.SeriesDeleteOption)

@Composable
internal fun AllWalletsMonth(
    d: AllDashboardPage,
    main: String,
    hidden: Boolean,
    showsChart: Boolean,
    onToggleChart: () -> Unit,
    onToggleValues: () -> Unit,
    onFlip: () -> Unit,
    actions: AllWalletsActions,
    onDelete: (RowDelete) -> Unit,
) {
    val page = d.page
    val month = page.month
    val mainName = mainAccountName()
    var query by rememberSaveable(month) { mutableStateOf("") }
    var filters by remember { mutableStateOf(TransactionFilters()) }
    var filterOpen by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<TransactionRowUi?>(null) }
    val titled = page.transactions.map { row ->
        when (val it = d.rows[row.id]) {
            is AllWallets.Row.Move -> row.copy(title = moveTitle(it.transfer, mainName))
            is AllWallets.Row.Main -> row.copy(account = mainName)
            is AllWallets.Row.Entry -> if (it.entry.splitOfTransactionId != null || row.title.isNotBlank()) row else row.copy(title = walletEntryTitle(it.entry))
            null -> row
        }
    }
    val rows = remember(titled, query, filters) { titled.filtered(query, filters) }
    val filterActive = !filters.isEmpty(month.lengthOfMonth())
    // The rows are in several currencies: their sum is the view's, not the list's.
    val filteredTotal = if (filterActive || query.isNotBlank()) d.all.total(rows.mapNotNull { d.rows[it.id] }) else null
    Column(
        Modifier.fillMaxSize()
            .padding(start = Spacing.S4, end = Spacing.S4, top = Spacing.S4)
            .navigationBarsPadding()
            .padding(bottom = Spacing.S2),
    ) {
        MonthCard(
            page = page,
            currencyCode = main,
            valuesHidden = hidden,
            balanceForDay = { day -> d.daily.getOrNull(day - 1) ?: (page.finalBalance ?: 0) },
            showsChart = showsChart,
            onToggleChart = onToggleChart,
            dailyBalances = { d.daily },
            onToggleValues = onToggleValues,
            onAdjustBalance = actions.onAdjustBalance,
            onBudgetView = onFlip,
            onHistory = { actions.onOpenHistory(month) },
            onSettings = { actions.onOpenLimit(month) },
            onDefineBudget = { actions.onOpenLimit(month) },
            filteredTotal = filteredTotal?.minor,
            all = AllWalletsCard(
                caption = " · " + allWalletsCaption(d.shown),
                isBalanceConverted = d.shown.isConverted,
                isUsedConverted = d.month.used.isConverted,
                isLimitConverted = d.month.limit?.isConverted == true,
                isFilterConverted = filteredTotal?.isConverted == true,
            ),
        )
        Spacer(Modifier.height(Spacing.S4))
        TransactionSearchBar(query = query, onQueryChange = { query = it }, onFilter = { filterOpen = true }, filterActive = filterActive)
        Spacer(Modifier.height(Spacing.S3))
        TransactionListHeader(count = rows.size)
        if (rows.isEmpty()) TransactionEmptyState() else {
            val listState = rememberLazyListState()
            TransactionListBox(modifier = Modifier.weight(1f, fill = false)) {
                LazyColumn(state = listState, contentPadding = addButtonClearance(listState), modifier = Modifier.fillMaxWidth()) {
                    itemsIndexed(rows, key = { _, row -> row.id }) { index, row ->
                        if (index > 0) HorizontalDivider(color = FinovaColors.Gray300)
                        TransactionRow(
                            row = row, currencyCode = main, valuesHidden = hidden, showsFullDate = false,
                            onClick = {
                                when (val it = d.rows[row.id]) {
                                    is AllWallets.Row.Entry -> actions.onOpenEntry(it.entry.uuid)
                                    is AllWallets.Row.Move -> actions.onOpenEntry(it.transfer.entry.uuid)
                                    else -> actions.onOpenMain(row)
                                }
                            },
                            onDelete = {
                                val it = d.rows[row.id]
                                // A wallet's card row is the main ledger's, like the main account's own.
                                if (it is AllWallets.Row.Main || (it as? AllWallets.Row.Entry)?.entry?.card != null) actions.onDeleteMain(row) else deleting = row },
                        )
                    }
                }
            }
        }
    }
    if (filterOpen) TransactionFilterSheet(
        current = filters, daysInMonth = month.lengthOfMonth(),
        onApply = { filterOpen = false; filters = it },
        onClear = { filterOpen = false; filters = TransactionFilters() },
        onDismiss = { filterOpen = false },
    )
    deleting?.let { row ->
        when (val it = d.rows[row.id]) {
            is AllWallets.Row.Entry -> DeleteTransactionDialog(
                kind = row.seriesKind,
                onDelete = { option -> deleting = null; onDelete(RowDelete(it.entry, option)) },
                onDismiss = { deleting = null },
            )
            is AllWallets.Row.Move -> AlertDialog(
                onDismissRequest = { deleting = null },
                title = { Text(stringResource(R.string.wallet_entry_delete_transfer_title)) },
                text = { Text(stringResource(R.string.wallet_entry_delete_transfer_body)) },
                confirmButton = {
                    TextButton(onClick = {
                        deleting = null
                        onDelete(RowDelete(it.transfer.entry, com.arthurrios.finova.domain.series.SeriesDeleteOption.ThisOnly))
                    }) { Text(stringResource(R.string.wallet_details_delete_transfer), color = FinovaColors.MainRed) }
                },
                dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.alert_cancel)) } },
                containerColor = FinovaColors.Gray100,
            )
            else -> deleting = null
        }
    }
}

/** "Itaú → Nubank". */
@Composable
private fun moveTitle(t: AllWallets.Transfer, mainName: String): String =
    stringResource(R.string.all_wallets_move, t.from?.name ?: mainName, t.to?.name ?: mainName)

/** "all wallets", or "2 of 4 wallets · without US$". */
@Composable
internal fun allWalletsCaption(shown: AllShown): String {
    val name = if (shown.shown == shown.count) stringResource(R.string.all_wallets_caption) else stringResource(R.string.all_wallets_some, shown.shown, shown.count)
    return if (shown.missing.isEmpty()) name else name + " · " + withoutCurrencies(shown.missing)
}

/** "without US$, €": what a sum leaves out, for want of a rate. */
@Composable
internal fun withoutCurrencies(codes: List<String>): String =
    stringResource(R.string.all_wallets_without, codes.joinToString(", ") { FxFormat.symbol(it) })

/** "Wallets in this view": who counts in "All wallets". At least one stays. */
@Composable
fun WalletsInViewSheet(viewModel: WalletsViewModel, hidden: Boolean, onDismiss: () -> Unit) {
    val accounts by produceState<List<ViewAccount>>(emptyList()) { value = viewModel.viewAccounts() }
    if (accounts.isEmpty()) return
    WalletSheet(stringResource(R.string.all_wallets_choose), onDismiss) {
        WalletsInView(accounts, hidden) { out -> viewModel.setLeftOut(out); onDismiss() }
    }
}

@Composable
internal fun WalletsInView(accounts: List<ViewAccount>, hidden: Boolean, onDone: (Set<String>) -> Unit) {
    var out by remember(accounts) { mutableStateOf(accounts.filter { !it.isShown }.map { it.id }.toSet()) }
    Text(stringResource(R.string.all_wallets_choose_hint), style = FinovaType.TextSM, color = FinovaColors.Gray500)
    Column {
        accounts.forEachIndexed { i, account ->
            if (i > 0) HorizontalDivider(color = FinovaColors.Gray300)
            val isIn = account.id !in out
            // The last one in can't be taken out.
            val isLast = isIn && accounts.count { it.id !in out } == 1
            Row(
                Modifier.fillMaxWidth()
                    .toggleable(value = isIn, enabled = !isLast, role = Role.Checkbox) { on -> out = if (on) out - account.id else out + account.id }
                    .padding(vertical = Spacing.S2),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Spacing.S2),
            ) {
                Checkbox(checked = isIn, onCheckedChange = null, enabled = !isLast, colors = CheckboxDefaults.colors(checkedColor = FinovaColors.MainMagenta))
                Text(account.name ?: mainAccountName(), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                Text(WalletText.money(account.balance, account.currency, hidden), style = FinovaType.TextSM, color = FinovaColors.Gray500)
            }
        }
    }
    FinovaButton(stringResource(R.string.all_wallets_done), onClick = { onDone(out) })
}

/** One question with the accounts as answers: "Add to which account?". [onPick] gets null for the main account. */
@Composable
fun AccountPickerSheet(viewModel: WalletsViewModel, title: String, hidden: Boolean, onDismiss: () -> Unit, onPick: (ViewAccount) -> Unit) {
    val accounts by produceState<List<ViewAccount>>(emptyList()) { value = viewModel.viewAccounts() }
    if (accounts.isEmpty()) return
    WalletSheet(title, onDismiss) {
        Column {
            accounts.forEachIndexed { i, account ->
                if (i > 0) HorizontalDivider(color = FinovaColors.Gray300)
                Row(
                    Modifier.fillMaxWidth().clickable(role = Role.Button) { onPick(account) }.padding(vertical = Spacing.S3),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(account.name ?: mainAccountName(), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                    Text(WalletText.money(account.balance, account.currency, hidden), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                }
            }
        }
    }
}
