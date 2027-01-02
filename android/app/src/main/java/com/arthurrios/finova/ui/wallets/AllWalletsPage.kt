package com.arthurrios.finova.ui.wallets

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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.tags.AllocationTagBook
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.WalletView
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.dashboard.AllWalletsCard
import com.arthurrios.finova.ui.dashboard.BudgetFace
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
import com.arthurrios.finova.ui.dashboard.addButtonClearance
import com.arthurrios.finova.ui.filter.TransactionFilterSheet
import com.arthurrios.finova.ui.filter.TransactionFilters
import com.arthurrios.finova.ui.filter.filtered
import com.arthurrios.finova.ui.filter.HomeSearch
import com.arthurrios.finova.ui.filter.RowPart
import com.arthurrios.finova.ui.filter.rememberSearchResult
import com.arthurrios.finova.ui.dashboard.TransactionListBody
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

/** "All wallets", or one of the person's own views ([view]), on the dashboard: the same month card and list, over every account (iOS AllWalletsView). */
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
    search: HomeSearch = remember { HomeSearch() },
    view: String? = null,
) {
    val revision by viewModel.revision.collectAsStateWithLifecycle()
    // A new key starts empty: another view never shows the rows of the one before while it loads.
    val data by androidx.compose.runtime.key(month, view) { produceState<AllDashboardPage?>(null, revision) { value = viewModel.allPage(month, view) } }
    // Every month's rows are read when a search starts, and again after a change.
    val every by androidx.compose.runtime.key(view) {
        produceState<AllEveryRow?>(null, search.isOn, revision) { value = if (search.isOn) viewModel.allEveryRow(view) else null }
    }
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
    AllWalletsMonth(d, main, hidden, showsChart, onToggleChart, onToggleValues, onFlip, actions, search, every) { viewModel.write({ deleteRow(it) }) }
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
    search: HomeSearch = remember { HomeSearch() },
    every: AllEveryRow? = null,
    onDelete: (RowDelete) -> Unit,
) {
    val page = d.page
    val month = page.month
    val mainName = mainAccountName()
    var filters by remember { mutableStateOf(TransactionFilters()) }
    var filterOpen by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<Pair<TransactionRowUi, AllWallets.Row>?>(null) }
    val context = LocalContext.current
    /** "Itaú → Nubank". */
    val moveTitle = stringResource(R.string.all_wallets_move)
    fun titled(rows: List<TransactionRowUi>, byId: Map<Long, AllWallets.Row>) = rows.map { row ->
        when (val it = byId[row.id]) {
            is AllWallets.Row.Move ->
                row.copy(title = moveTitle.format(it.transfer.from?.name ?: mainName, it.transfer.to?.name ?: mainName))
            is AllWallets.Row.Main -> row.copy(account = mainName)
            is AllWallets.Row.Entry ->
                if (it.entry.splitOfTransactionId != null || row.title.isNotBlank()) row else row.copy(title = walletEntryTitle(context, it.entry, null, mainName))
            null -> row
        }
    }
    val everyTitled = remember(every, mainName, context) { every?.let { titled(it.rows, it.byId) } }
    val found = rememberSearchResult(search, everyTitled, filters)
    val order = rememberListOrder()
    val today = rememberToday()
    val parts = remember(found, search.isOn, page, mainName, context, filters, order, today) {
        if (search.isOn) found?.parts.orEmpty() else listOf(RowPart(null, monthRows(titled(page.transactions, d.rows).filtered(filters), order, today)))
    }
    val byId = if (search.isOn) every?.byId.orEmpty() else d.rows
    val filterActive = !filters.isEmpty(month.lengthOfMonth())
    // The rows are in several currencies: their sum is the view's, not the list's.
    val summed = found?.done ?: if (filterActive && !search.isOn) parts.flatMap { it.rows } else null
    val filteredTotal = summed?.let { rows -> d.all.total(rows.mapNotNull { byId[it.id] }) }
    MonthPageFrame(top = {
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
            isSearchTotal = found != null,
            all = AllWalletsCard(
                caption = " · " + allWalletsCaption(d.shown),
                isBalanceConverted = d.shown.isConverted,
                isUsedConverted = d.month.used.isConverted,
                isLimitConverted = d.month.limit?.isConverted == true,
                isFilterConverted = filteredTotal?.isConverted == true,
            ),
        )
        Spacer(Modifier.height(Spacing.S4))
        TransactionSearchBar(query = search.text, onQueryChange = { search.text = it }, onFilter = { filterOpen = true }, filterActive = filterActive)
        Spacer(Modifier.height(Spacing.S3))
    }) {
        TransactionListHeader(count = parts.sumOf { it.rows.size }, order = order.takeIf { !search.isOn && hasListOrders(parts.flatMap { it.rows }, today) })
        TransactionListBody(
            parts, search, isReady = !search.isOn || found != null, modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardTransactions), order = order,
        ) { row ->
            TransactionRow(
                row = row, currencyCode = main, valuesHidden = hidden, showsFullDate = search.isOn, today = today.takeIf { !search.isOn }, showsStatementDue = search.isOn,
                onClick = {
                    when (val it = byId[row.id]) {
                        is AllWallets.Row.Entry -> actions.onOpenEntry(it.entry.uuid)
                        is AllWallets.Row.Move -> actions.onOpenEntry(it.transfer.entry.uuid)
                        else -> actions.onOpenMain(row)
                    }
                },
                onDelete = {
                    val it = byId[row.id]
                    // A wallet's card row is the main ledger's, like the main account's own.
                    if (it is AllWallets.Row.Main || (it as? AllWallets.Row.Entry)?.entry?.card != null) actions.onDeleteMain(row)
                    else if (it != null) deleting = row to it
                },
            )
        }
    }
    if (filterOpen) TransactionFilterSheet(
        current = filters, daysInMonth = month.lengthOfMonth(),
        onApply = { filterOpen = false; filters = it },
        onClear = { filterOpen = false; filters = TransactionFilters() },
        onDismiss = { filterOpen = false },
    )
    deleting?.let { (row, it) ->
        when (it) {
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

/** "all wallets", the name of a view, or "2 of 4 wallets · without US$". */
@Composable
internal fun allWalletsCaption(shown: AllShown): String {
    val name = shown.view ?: if (shown.shown == shown.count) stringResource(R.string.all_wallets_caption) else stringResource(R.string.all_wallets_some, shown.shown, shown.count)
    return if (shown.missing.isEmpty()) name else name + " · " + withoutCurrencies(shown.missing)
}

/** "without US$, €": what a sum leaves out, for want of a rate. */
@Composable
internal fun withoutCurrencies(codes: List<String>): String =
    stringResource(R.string.all_wallets_without, codes.joinToString(", ") { FxFormat.symbol(it) })

/** "Wallets in this view": who counts in "All wallets". At least one stays. */
@Composable
fun WalletsInViewSheet(viewModel: WalletsViewModel, hidden: Boolean, onDismiss: () -> Unit, onSaveAs: ((Set<String>) -> Unit)? = null) {
    val accounts by produceState<List<ViewAccount>>(emptyList()) { value = viewModel.viewAccounts() }
    if (accounts.isEmpty()) return
    WalletSheet(stringResource(R.string.all_wallets_choose), onDismiss) {
        WalletsInView(accounts, hidden, onSaveAs) { out -> viewModel.setLeftOut(out); onDismiss() }
    }
}

@Composable
internal fun WalletsInView(accounts: List<ViewAccount>, hidden: Boolean, onSaveAs: ((Set<String>) -> Unit)? = null, onDone: (Set<String>) -> Unit) {
    var out by remember(accounts) { mutableStateOf(accounts.filter { !it.isShown }.map { it.id }.toSet()) }
    Text(stringResource(R.string.all_wallets_choose_hint), style = FinovaType.TextSM, color = FinovaColors.Gray500)
    // The last one in can't be taken out.
    AccountChecklist(accounts, accounts.map { it.id }.toSet() - out, hidden, keepsOne = true) { id, on -> out = if (on) out - id else out + id }
    FinovaButton(stringResource(R.string.all_wallets_done), onClick = { onDone(out) })
    // The same ticks under a name. "All wallets" stays as it was.
    if (onSaveAs != null) com.arthurrios.finova.ui.components.FinovaAccentOutlinedButton(
        stringResource(R.string.view_save_as), onClick = { onSaveAs(accounts.map { it.id }.toSet() - out) },
    )
}

@Composable
private fun AccountChecklist(accounts: List<ViewAccount>, picked: Set<String>, hidden: Boolean, keepsOne: Boolean, onPick: (String, Boolean) -> Unit) {
    Column {
        accounts.forEachIndexed { i, account ->
            if (i > 0) HorizontalDivider(color = FinovaColors.Gray300)
            val isIn = account.id in picked
            val isLast = keepsOne && isIn && accounts.count { it.id in picked } == 1
            Row(
                Modifier.fillMaxWidth()
                    .toggleable(value = isIn, enabled = !isLast, role = Role.Checkbox) { onPick(account.id, it) }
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
}

/** One of the person's own views: its name and its accounts. [view] null: a new one, with [picked] ticked. */
@Composable
fun WalletViewSheet(viewModel: WalletsViewModel, view: WalletView?, picked: Set<String>, hidden: Boolean, onDismiss: () -> Unit, onSaved: (String) -> Unit) {
    val accounts by produceState<List<ViewAccount>>(emptyList()) { value = viewModel.viewAccounts() }
    if (accounts.isEmpty()) return
    var busy by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    WalletSheet(stringResource(if (view == null) R.string.view_new else R.string.view_edit_title), onDismiss) {
        WalletViewForm(
            view, picked, accounts, viewModel.service.mainCurrency, hidden, failed, { viewModel.sumOf(it) },
            onSave = { name, ids ->
                if (!busy) {
                    busy = true
                    viewModel.saveView(view, name, ids) { key -> busy = false; if (key != null) onSaved(key) else failed = true }
                }
            },
            onDelete = { if (view != null) viewModel.deleteView(view) { error -> if (error == null) onDismiss() else failed = true } },
        )
    }
}

@Composable
internal fun WalletViewForm(
    view: WalletView?, start: Set<String>, accounts: List<ViewAccount>, main: String, hidden: Boolean, failed: Boolean,
    sumOf: suspend (Set<String>) -> AllWallets.Total,
    onSave: (String, Set<String>) -> Unit, onDelete: () -> Unit,
) {
    var name by rememberSaveable { mutableStateOf(view?.name.orEmpty()) }
    // Also holds the accounts the list can't show, such as an archived wallet: they stay in the view.
    var picked by remember { mutableStateOf(start) }
    var nameMissing by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val sum by produceState<AllWallets.Total?>(null, picked) { value = sumOf(picked) }
    val count = accounts.count { it.id in picked }
    FieldLabel(stringResource(R.string.view_name)) {
        FinovaTextField(
            value = name, onValueChange = { name = it.take(WalletView.NAME_MAX); nameMissing = false },
            placeholder = stringResource(R.string.view_name_hint), isError = nameMissing,
        )
    }
    AccountChecklist(accounts, picked, hidden, keepsOne = false) { id, on -> picked = if (on) picked + id else picked - id }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            if (count == 1) stringResource(R.string.view_one_wallet) else stringResource(R.string.view_wallets_together, count),
            style = FinovaType.TextSM, color = FinovaColors.Gray500, modifier = Modifier.weight(1f),
        )
        sum?.let {
            Text(
                (if (it.isConverted) "≈ " else "") + WalletText.money(it.minor, main, hidden) + if (it.missing.isEmpty()) "" else " · " + withoutCurrencies(it.missing),
                style = FinovaType.TextSMBold, color = FinovaColors.Gray700,
            )
        }
    }
    if (failed) Text(stringResource(R.string.wallet_form_failed), style = FinovaType.TextSM, color = FinovaColors.MainRed)
    FinovaButton(
        stringResource(if (view == null) R.string.view_create else R.string.wallet_save), enabled = count > 0,
        onClick = { if (name.isBlank()) nameMissing = true else onSave(name, picked) },
    )
    if (view != null) TextButton(onClick = { deleting = true }, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.view_delete), style = FinovaType.TextSMBold, color = FinovaColors.MainRed)
    }
    Spacer(Modifier.height(Spacing.S2))
    if (deleting && view != null) AlertDialog(
        onDismissRequest = { deleting = false },
        title = { Text(stringResource(R.string.view_delete_title, view.name)) },
        text = { Text(stringResource(R.string.view_delete_body)) },
        confirmButton = { TextButton(onClick = { deleting = false; onDelete() }) { Text(stringResource(R.string.view_delete), color = FinovaColors.MainRed) } },
        dismissButton = { TextButton(onClick = { deleting = false }) { Text(stringResource(R.string.alert_cancel)) } },
        containerColor = FinovaColors.Gray100,
    )
}

/** One question with the accounts as answers: "Adjust which account?". [view]: only the accounts of one of the person's own views. */
@Composable
fun AccountPickerSheet(viewModel: WalletsViewModel, title: String, hidden: Boolean, onDismiss: () -> Unit, view: String? = null, onPick: (ViewAccount) -> Unit) {
    val accounts by produceState<List<ViewAccount>>(emptyList()) { value = viewModel.viewAccounts(view).filter { view == null || it.isShown } }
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
