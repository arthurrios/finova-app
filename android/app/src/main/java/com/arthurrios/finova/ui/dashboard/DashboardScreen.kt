package com.arthurrios.finova.ui.dashboard

import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.LocalCoachMarks
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.scrollable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.HorizontalDivider
import androidx.compose.foundation.lazy.itemsIndexed
import com.arthurrios.finova.ads.AdPlacement
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ads.AdsPolicy
import com.arthurrios.finova.ads.NativeAdSlot
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.FloatingActionButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.outlined.HourglassEmpty
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.CornerRadius
import androidx.compose.foundation.layout.size
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.clickable
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import com.arthurrios.finova.ui.budget.projection
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.addtransaction.AddTransactionRequest
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.ui.filter.TransactionFilterSheet
import com.arthurrios.finova.ui.filter.TransactionFilters
import com.arthurrios.finova.ui.filter.filtered
import com.arthurrios.finova.ui.filter.filteredTotal
import com.arthurrios.finova.ui.filter.HomeSearch
import com.arthurrios.finova.ui.filter.RowPart
import com.arthurrios.finova.ui.filter.rememberSearchResult
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaTheme
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch
import java.time.YearMonth

/** Everything the dashboard can ask its owner to do. */
interface DashboardActions : com.arthurrios.finova.ui.budget.AllocationSheetActions {
    override fun createAllocation(category: com.arthurrios.finova.domain.model.TransactionCategory, amount: Long, month: YearMonth, repeating: Boolean, endMonth: YearMonth?, overwrite: Boolean, conflicting: List<Long>) {}
    override fun editAllocation(id: Long, amount: Long, scope: com.arthurrios.finova.domain.allocation.AllocationEditScope, through: YearMonth?) {}
    /** What the closed months before the page's month say about each allocated category. */
    /** Creates a tag; returns its id so the caller can open it for editing. */
    fun createTag(name: String): String? = null
    fun spendHistories(page: MonthPageUi): Map<com.arthurrios.finova.domain.model.TransactionCategory, com.arthurrios.finova.domain.allocation.CategorySpendHistory> = emptyMap()
    fun onSelectMonth(index: Int) {}
    fun balanceForDay(page: MonthPageUi, day: Int): Long = page.finalBalance ?: 0
    /** End-of-day balances of the page's month, for the daily balance chart. */
    fun dailyBalances(page: MonthPageUi): List<Long> = emptyList()
    fun onToggleDailyChart() {}
    fun onToggleValues() {}
    fun onSaveTransaction(request: AddTransactionRequest) {}
    fun onProfile() {}
    fun onNotifications() {}
    /** The balance today, which "Adjust balance" calibrates against. */
    fun currentBalanceToday(): Long = 0
    fun onConfirmAdjustBalance(realBalance: Long, appBalance: Long) {}
    fun onTransaction(row: TransactionRowUi) {}
    fun onDeleteTransaction(row: TransactionRowUi, option: SeriesDeleteOption = SeriesDeleteOption.ThisOnly) {}
    /** Says whether this income has wallet parts (the delete then asks about them). */
    fun checkSplit(id: Long, onResult: (Boolean) -> Unit) = onResult(false)
    /** Deletes a split income with its parts, or leaves them as plain transfers. */
    fun onDeleteSplitIncome(row: TransactionRowUi, option: SeriesDeleteOption, deleteParts: Boolean) = onDeleteTransaction(row, option)
}

/** The main account's forms and questions, for "All wallets", whose rows and "+" can be the main account's. */
class WalletPageActions(
    /** Deletes a main account's row, after the questions its own list asks. */
    val onDeleteMain: (TransactionRowUi) -> Unit,
    /** Opens the form for a new transaction, which asks for its wallet. */
    val onAdd: () -> Unit,
    /** Opens the main account's "Adjust balance". */
    val onAdjustMain: () -> Unit,
    /** What is typed in the page's search field. */
    val search: HomeSearch = HomeSearch(),
)

/** Port of DashboardView / DashboardViewController layout on iOS. */
@Composable
fun DashboardScreen(
    state: DashboardUiState,
    actions: DashboardActions,
    onOpenBudgets: (YearMonth?) -> Unit = {},
    onOpenTransaction: (Long) -> Unit = {},
    onOpenStatement: (Long) -> Unit = {},
    onCreateCard: () -> Unit = {},
    avatar: androidx.compose.ui.graphics.ImageBitmap? = null,
    onOpenProfile: () -> Unit = {},
    /** An allocation (or a category spent in without one) for a month: opens its details. */
    onOpenAllocation: (YearMonth, com.arthurrios.finova.domain.model.TransactionCategory) -> Unit = { _, _ -> },
    onOpenTags: () -> Unit = {},
    onEditTag: (String) -> Unit = {},
    onOpenNotifications: () -> Unit = actions::onNotifications,
    /** The budget history, with this month selected. */
    onOpenHistory: (YearMonth) -> Unit = {},
    /** 2.0: the + lives in the tab bar, which bumps this to press it. 0 is never pressed. */
    addRequests: Int = 0,
    /** False while the tab bar shows its own +. */
    showAddButton: Boolean = true,
    /** The account chip in the header (2.0). */
    accountChip: @Composable () -> Unit = {},
    /** Family groups: the active space's name, and the switcher it opens. */
    spaceTitle: String? = null,
    onSpaceTitle: (() -> Unit)? = null,
    /** Set while a wallet is chosen in the chip: draws that wallet's month in place of the card and list. */
    /** A wallet's month; the flag and the flip are the card's budget side, shared with the main account. */
    walletPage: (@Composable (YearMonth, Boolean, () -> Unit, WalletPageActions) -> Unit)? = null,
    /** The + on a wallet: a new transaction, or on the budget side an allocation for that month. */
    onAddToWallet: ((budget: Boolean, month: YearMonth?, main: WalletPageActions) -> Unit)? = null,
    /** The account on screen: another one starts without the search. */
    account: String? = null,
    /** The wallets a new transaction can go to. Null: only the main account. */
    wallets: com.arthurrios.finova.ui.wallets.WalletsViewModel? = null,
) {
    val pagerState = rememberPagerState(initialPage = state.selectedMonth) { state.months.size }
    val scope = rememberCoroutineScope()
    val search = rememberSaveable(saver = HomeSearch.Saver) { HomeSearch() }
    val noSearch = remember { HomeSearch() }
    var searchedAccount by rememberSaveable { mutableStateOf(account) }
    LaunchedEffect(account) { if (searchedAccount != account) { searchedAccount = account; search.text = "" } }
    // iOS always asks before deleting; a swipe or the trash icon only opens the question.
    var pendingDelete by remember { mutableStateOf<TransactionRowUi?>(null) }
    var pendingSplitDelete by remember { mutableStateOf<Pair<TransactionRowUi, SeriesDeleteOption>?>(null) }
    var showAddSheet by rememberSaveable { mutableStateOf(false) }
    // The budget face, shown on every month at once (iOS isGlobalBudgetViewActive).
    var showingBudget by rememberSaveable { mutableStateOf(false) }
    var planFor by remember { mutableStateOf<com.arthurrios.finova.domain.allocation.AllocationDraft?>(null) }
    var addAllocationFor by remember { mutableStateOf<YearMonth?>(null) }
    var adjustFrom by remember { mutableStateOf<Long?>(null) }
    // Port of DashboardViewController.globalFilters: type, mode and category follow every month.
    var globalFilters by remember { mutableStateOf(TransactionFilters()) }
    // A Custom day range belongs to the month it was set on only, and iOS drops it once that
    // month scrolls away, so it is kept apart with its month.
    var dayFiltered by remember { mutableStateOf<Pair<YearMonth, TransactionFilters>?>(null) }
    var filterFor by remember { mutableStateOf<MonthPageUi?>(null) }
    fun filtersFor(page: MonthPageUi) = dayFiltered?.takeIf { it.first == page.month }?.second ?: globalFilters
    val coachMarks = LocalCoachMarks.current
    // Family groups (layer 1, iOS GroupLockedAction): a member who may not add gets a lock on the +
    // and the reason on a tap, before any form opens. The personal space never locks.
    val addLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
        com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS),
    )
    val addBudgetLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
        com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS),
    )
    // A group that just became a part (or whole again) starts on the month side.
    val isPart = state.family != null
    var wasPart by rememberSaveable { mutableStateOf(isPart) }
    LaunchedEffect(isPart) { if (wasPart != isPart) { wasPart = isPart; showingBudget = false } }
    val container = androidx.compose.ui.platform.LocalContext.current.appContainer
    val coachSession = coachMarks?.session?.collectAsStateWithLifecycle()
    val reminder = coachMarks?.reminder?.collectAsStateWithLifecycle()

    // A guide's facts describe this month, so it runs on this month.
    val guideMonth = remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(coachSession?.value?.guide, state.months.isNotEmpty()) {
        if (state.months.isNotEmpty() && coachMarks?.takeMonthResetRequest() == true) {
            val today = com.arthurrios.finova.domain.time.SeriesMonths.todayIndex()
            // The view model first, or the effect below sends the pager back to its old month.
            if (pagerState.settledPage != today) guideMonth.value = today
            actions.onSelectMonth(today)
            pagerState.scrollToPage(today)
        }
    }

    // The pager reports the settled page; the tabs follow it.
    // Ads start here, once signed in (never on launch or sign-in screens), so the ad-free list can
    // be checked before any consent form shows. Only the first call does anything.
    val adsActivity = androidx.activity.compose.LocalActivity.current
    val adsController = androidx.compose.ui.platform.LocalContext.current.appContainer.ads
    // Subscriptions (2.0): tried again when the plan becomes known (no ads while it is unknown).
    val adsPlan by androidx.compose.ui.platform.LocalContext.current.appContainer.entitlements.state.collectAsStateWithLifecycle()
    LaunchedEffect(adsPlan.tier, adsPlan.isFounder, adsPlan.paywallEnabled) { adsActivity?.let(adsController::start) }
    LaunchedEffect(pagerState) {
        var previous: Int? = null
        snapshotFlow { pagerState.settledPage }.collect { index ->
            // A guide that starts on this month went there itself: the person did not try the months.
            val isGuideMove = index == guideMonth.value
            guideMonth.value = null
            actions.onSelectMonth(index)
            if (previous != null && previous != index && !isGuideMove) coachMarks?.post(CoachMarkEvent.DashboardMonthChanged)
            // A search is of every month. The next month's page starts without one.
            if (previous != null && previous != index) search.text = ""
            previous = index
            if (dayFiltered?.first != state.months.getOrNull(index)?.month) dayFiltered = null
        }
    }
    // And when the app picks a month itself (after adding a transaction), the pager goes there.
    LaunchedEffect(state.selectedMonth) {
        if (state.months.isNotEmpty() && pagerState.settledPage != state.selectedMonth) {
            pagerState.animateScrollToPage(state.selectedMonth)
        }
    }

    fun requestDelete(row: TransactionRowUi) {
        // Family groups: a refused delete says why, before any question (iOS).
        com.arthurrios.finova.ui.groups.GroupLocks.ensureRow(
            scope, container, com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, delete = true,
            owner = { currentDatabase().transactions().ownerOf(row.id) },
        ) {
            // A split one-time income asks about its parts instead (iOS SplitDeleteAlert).
            if (row.isIncome && row.seriesKind == SeriesKind.Simple) {
                actions.checkSplit(row.id) { split -> if (split) pendingSplitDelete = row to SeriesDeleteOption.ThisOnly else pendingDelete = row }
            } else pendingDelete = row
        }
    }
    fun walletPageActions(search: HomeSearch) = WalletPageActions(
        search = search,
        onDeleteMain = ::requestDelete,
        onAdd = { if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addLock)) showAddSheet = true },
        onAdjustMain = { adjustFrom = actions.currentBalanceToday() },
    )

    com.arthurrios.finova.ui.backups.RestoreOutcomeDialog()
    Box(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        // The setup strip gets its own room under the page, so it never covers a row.
        val reminding = reminder?.value
        var stripHeight by remember { mutableStateOf(0.dp) }
        val density = androidx.compose.ui.platform.LocalDensity.current
        Column(Modifier.fillMaxSize().padding(bottom = if (reminding != null && stripHeight > 0.dp) stripHeight + Spacing.S2 else 0.dp)) {
            DashboardHeader(
                userName = state.userName,
                unreadNotifications = state.unreadNotifications,
                onProfile = onOpenProfile,
                onNotifications = onOpenNotifications,
                avatar = avatar,
                accountChip = accountChip,
                spaceTitle = spaceTitle,
                onSpaceTitle = onSpaceTitle,
            )
            val waitsForFiles = com.arthurrios.finova.ui.groups.rememberWaitsForFiles()
            if (waitsForFiles != null) com.arthurrios.finova.ui.groups.GroupFilesStep(
                waitsForFiles, partOf = state.family?.takeIf { !it.hasArrived }?.let { it.ownerName.ifEmpty { stringResource(R.string.groups_denied_theOwner) } },
            )
            if (state.family?.hasArrived == false && waitsForFiles == null) HomePullToRefresh(Modifier.weight(1f)) {
                // Pulled down, it asks for the part again.
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Spacing.S4)) {
                    com.arthurrios.finova.ui.family.FamilyNote(
                        stringResource(
                            R.string.family_space_waiting,
                            state.family.ownerName.ifEmpty { stringResource(R.string.groups_denied_theOwner) },
                        ),
                        androidx.compose.material.icons.Icons.Outlined.HourglassEmpty, warning = true,
                    )
                }
            }
            if (state.months.isNotEmpty()) HomePullToRefresh(Modifier.weight(1f)) {
                Spacer(Modifier.height(Spacing.S3))
                MonthTabs(
                    months = state.months.map { it.month },
                    selected = pagerState.currentPage,
                    onSelect = { scope.launch { pagerState.animateScrollToPage(it) } },
                    modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardMonthSelector),
                )
                // A search's results are of every month, so a swipe does not change the month under them.
                HorizontalPager(
                    state = pagerState, userScrollEnabled = !search.isOn || showingBudget, modifier = Modifier.weight(1f).pullAnywhere(),
                ) { index ->
                    val pageSearch = if (index == pagerState.settledPage) search else noSearch
                    if (walletPage != null) {
                        walletPage(state.months[index].month, showingBudget, { showingBudget = !showingBudget }, walletPageActions(pageSearch))
                        return@HorizontalPager
                    }
                    MonthPage(
                        page = state.months[index],
                        state = state,
                        actions = actions,
                        filters = filtersFor(state.months[index]),
                        search = pageSearch,
                        onOpenFilter = { filterFor = it },
                        onRequestDelete = ::requestDelete,
                        onAdjustBalance = { adjustFrom = actions.currentBalanceToday() },
                        onOpenBudgets = onOpenBudgets,
                        onOpenTransaction = onOpenTransaction,
                        onOpenStatement = onOpenStatement,
                        showingBudget = showingBudget,
                        onFlip = { showingBudget = !showingBudget },
                        onOpenAllocation = onOpenAllocation,
                        onOpenTags = onOpenTags,
                        onEditTag = onEditTag,
                        onOpenHistory = onOpenHistory,
                        onPlan = { draft -> if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addBudgetLock)) planFor = draft },
                        showsUnplanned = addBudgetLock == null,
                        // Only the settled month carries the ad, so one ad is never in two places.
                        showsAd = index == pagerState.settledPage,
                    )
                }
            }
        }
        // On the budget face the add button adds an allocation, as on iOS.
        val onAdd = {
            if (onAddToWallet != null) onAddToWallet(showingBudget, state.months.getOrNull(pagerState.currentPage)?.month, walletPageActions(search))
            else if (showingBudget && state.family == null) {
                if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addBudgetLock)) addAllocationFor = state.months.getOrNull(pagerState.currentPage)?.month
            } else if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addLock)) showAddSheet = true
        }
        // Each + tap opens the form once. The count lives above this screen, so coming back here
        // must not count an old tap again: remember which taps this screen already handled.
        var handledAddRequests by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableIntStateOf(addRequests) }
        androidx.compose.runtime.LaunchedEffect(addRequests) {
            if (addRequests > handledAddRequests) {
                handledAddRequests = addRequests
                onAdd()
            }
        }
        if (showAddButton) FloatingActionButton(
            onClick = onAdd,
            shape = CircleShape,
            containerColor = FinovaColors.Gray100,
            contentColor = FinovaColors.AccentText,
            elevation = FloatingActionButtonDefaults.elevation(defaultElevation = 4.dp),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .padding(bottom = Spacing.S2)
                .coachMarkTarget(CoachMarkTarget.DashboardAdd),
        ) {
            com.arthurrios.finova.ui.groups.LockBadged(locked = addLock != null && onAddToWallet == null && (!showingBudget || state.family != null)) {
                Icon(painterResource(R.drawable.ic_plus), contentDescription = stringResource(R.string.dashboard_add_transaction))
            }
        }
        reminding?.let { guide ->
            com.arthurrios.finova.ui.coachmarks.CoachMarkReminderBanner(
                guide = guide,
                onOpen = { coachMarks.startReplay(guide) },
                onDismiss = coachMarks::dismissReminder,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(start = Spacing.S4, end = Spacing.S4, bottom = Spacing.S2 + if (showAddButton) FabHeight + Spacing.S2 else 0.dp)
                    .onSizeChanged { stripHeight = with(density) { it.height.toDp() } },
            )
        }
    }

    adjustFrom?.let { appBalance ->
        AdjustBalanceSheet(
            currentBalance = appBalance,
            currencyCode = state.currencyCode,
            onConfirm = { real ->
                adjustFrom = null
                actions.onConfirmAdjustBalance(real, appBalance)
            },
            onDismiss = { adjustFrom = null },
        )
    }

    planFor?.let { draft ->
        com.arthurrios.finova.ui.budget.AllocationSheet(
            month = draft.month,
            allocations = state.allocationRows,
            currencyCode = state.currencyCode,
            actions = actions,
            onDismiss = { planFor = null },
            draft = draft,
        )
    }
    addAllocationFor?.let { month ->
        com.arthurrios.finova.ui.budget.AllocationSheet(
            month = month,
            allocations = state.allocationRows,
            currencyCode = state.currencyCode,
            actions = actions,
            onDismiss = { addAllocationFor = null },
        )
    }

    // Money the group sent, or a question: it opens by itself once, when nothing else is open.
    if (!showAddSheet && pendingDelete == null) com.arthurrios.finova.ui.family.FamilyMoneyPrompt()
    var transferring by remember { mutableStateOf(false) }
    if (transferring) com.arthurrios.finova.ui.family.FamilyTransferSheet(androidx.compose.ui.platform.LocalContext.current.appContainer.spaceNow().groupId) { transferring = false }
    if (showAddSheet) {
        com.arthurrios.finova.ui.addtransaction.NewTransactionForm(
            wallets = wallets,
            openAccount = account,
            currencyCode = state.currencyCode,
            defaultRule = state.defaultBusinessDayRule,
            cards = state.cards,
            onSaveMain = actions::onSaveTransaction,
            onSaved = {
                showAddSheet = false
                coachMarks?.post(CoachMarkEvent.TransactionSaved)
            },
            onDismiss = { showAddSheet = false },
            onCreateCard = onCreateCard,
            onTransfer = { showAddSheet = false; transferring = true },
            canAllocate = { category, month ->
                addBudgetLock == null && com.arthurrios.finova.domain.allocation.AllocationDrafts.isFree(state.allocationRows, category, month)
            },
            previewAllocation = actions::previewRepeat,
        )
    }

    filterFor?.let { page ->
        val days = page.month.lengthOfMonth()
        TransactionFilterSheet(
            current = filtersFor(page),
            daysInMonth = days,
            onApply = { filters ->
                filterFor = null
                globalFilters = filters.withoutDayFilter()
                dayFiltered = if (filters.hasDayFilter(days)) page.month to filters else null
            },
            onClear = {
                filterFor = null
                globalFilters = TransactionFilters()
                dayFiltered = null
            },
            onDismiss = { filterFor = null },
        )
    }

    pendingDelete?.let { row ->
        DeleteTransactionDialog(
            kind = row.seriesKind,
            oneDay = row.oneDay,
            message = com.arthurrios.finova.ui.family.rememberFamilyTransfer(row.familyTransfer)?.let { androidx.compose.ui.res.stringResource(R.string.family_transfer_delete, it.groupName) },
            onDelete = { option ->
                pendingDelete = null
                actions.onDeleteTransaction(row, option)
            },
            onDismiss = { pendingDelete = null },
        )
    }
    pendingSplitDelete?.let { (row, option) ->
        com.arthurrios.finova.ui.wallets.SplitDeleteDialog(
            onDeleteAll = { pendingSplitDelete = null; actions.onDeleteSplitIncome(row, option, true) },
            onDeleteIncomeOnly = { pendingSplitDelete = null; actions.onDeleteSplitIncome(row, option, false) },
            onDismiss = { pendingSplitDelete = null },
        )
    }
}

/**
 * Pull to refresh on Home (iOS `DashboardView.pullToRefreshControl`): a pull runs sync for the
 * personal space and every group ([HomeRefresh]). Like iOS, the spinner shows above the month bar.
 * It stops when the runs end (at most [HomeRefresh.MAX_WAIT_MILLIS]). The wallet view on Home is a
 * page of the same pager, so it gets the pull too.
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun HomePullToRefresh(modifier: Modifier, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    val pullState = androidx.compose.material3.pulltorefresh.rememberPullToRefreshState()
    androidx.compose.material3.pulltorefresh.PullToRefreshBox(
        isRefreshing = refreshing,
        onRefresh = {
            refreshing = true
            scope.launch {
                try {
                    com.arthurrios.finova.data.sync.HomeRefresh.run(context, context.appContainer)
                } finally {
                    refreshing = false
                }
            }
        },
        state = pullState,
        modifier = modifier,
        indicator = {
            androidx.compose.material3.pulltorefresh.PullToRefreshDefaults.Indicator(
                state = pullState,
                isRefreshing = refreshing,
                color = FinovaColors.MainMagenta,
                modifier = Modifier.align(Alignment.TopCenter),
            )
        },
    ) {
        Column(Modifier.fillMaxSize(), content = content)
    }
}

/**
 * The card, the search bar and an empty list do not scroll. This hands a vertical drag on them to
 * the pull to refresh above, as iOS pulls from anywhere on the month page. It scrolls nothing itself.
 */
@Composable
internal fun Modifier.pullAnywhere(): Modifier = this.scrollable(
    state = androidx.compose.foundation.gestures.rememberScrollableState { 0f },
    orientation = androidx.compose.foundation.gestures.Orientation.Vertical,
)

@Composable
private fun MonthPage(
    page: MonthPageUi,
    state: DashboardUiState,
    actions: DashboardActions,
    filters: TransactionFilters,
    search: HomeSearch,
    onOpenFilter: (MonthPageUi) -> Unit,
    onRequestDelete: (TransactionRowUi) -> Unit,
    onAdjustBalance: () -> Unit,
    onOpenBudgets: (YearMonth?) -> Unit,
    onOpenTransaction: (Long) -> Unit,
    onOpenStatement: (Long) -> Unit,
    showingBudget: Boolean,
    onFlip: () -> Unit,
    onOpenAllocation: (YearMonth, com.arthurrios.finova.domain.model.TransactionCategory) -> Unit,
    onOpenTags: () -> Unit,
    onEditTag: (String) -> Unit,
    onOpenHistory: (YearMonth) -> Unit,
    onPlan: (com.arthurrios.finova.domain.allocation.AllocationDraft) -> Unit,
    /** False where the user may not add allocations. */
    showsUnplanned: Boolean,
    showsAd: Boolean = false,
) {
    if (showingBudget && page.family?.isEmpty != true) {
        BudgetFace(
            if (showsUnplanned) page else page.copy(unplanned = emptyList()), state.currencyCode, state.valuesHidden, state.tagBook, onFlip, onOpenBudgets, onOpenAllocation, onOpenTags, onEditTag,
            onOpenHistory = onOpenHistory, spendHistories = actions::spendHistories, createTag = actions::createTag, onPlan = onPlan,
        )
        return
    }
    val found = rememberSearchResult(search, state.everyRow, filters)
    val order = rememberListOrder()
    val today = rememberToday()
    val parts = remember(found, page.transactions, filters, order, today) { found?.parts ?: listOf(RowPart(null, monthRows(page.transactions.filtered(filters), order, today))) }
    val filterActive = !filters.isEmpty(page.month.lengthOfMonth())
    // iOS swaps the card's balance for the shown rows' total whenever a search or filter is on. A
    // search adds up only what is done: the next one of a repeat is not spent yet.
    val filteredTotal = found?.done?.filteredTotal() ?: if (filterActive) parts.flatMap { it.rows }.filteredTotal() else null
    val adAfterRow = if (showsAd) AdsPolicy.dashboardAdAfterRow(parts.firstOrNull()?.rows?.size ?: 0) else null
    // Like iOS, the card, the search bar and the list header stay put; only the rows scroll,
    // inside the rounded list box that fills the rest of the page (small screens: [MonthPageFrame]).
    MonthPageFrame(top = {
        MonthCard(
            page = page,
            currencyCode = state.currencyCode,
            valuesHidden = state.valuesHidden,
            balanceForDay = { actions.balanceForDay(page, it) },
            showsChart = state.showsDailyChart,
            onToggleChart = actions::onToggleDailyChart,
            dailyBalances = { actions.dailyBalances(page) },
            onToggleValues = actions::onToggleValues,
            onAdjustBalance = onAdjustBalance,
            canAdjustBalance = com.arthurrios.finova.ui.groups.rememberGroupLock(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets) == null,
            onBudgetView = onFlip,
            onHistory = { onOpenHistory(page.month) },
            // The gear opens every budget, "Set budget" opens this month's (as on iOS).
            onSettings = { onOpenBudgets(null) },
            onDefineBudget = { onOpenBudgets(page.month) },
            filteredTotal = filteredTotal,
            isSearchTotal = found != null,
        )
        Spacer(Modifier.height(Spacing.S4))
        TransactionSearchBar(
            query = search.text,
            onQueryChange = { search.text = it },
            onFilter = { onOpenFilter(page) },
            filterActive = filterActive,
        )
        Spacer(Modifier.height(Spacing.S3))
    }) {
        TransactionListHeader(count = parts.sumOf { it.rows.size }, order = order.takeIf { !search.isOn && hasListOrders(parts.flatMap { it.rows }, today) })
        TransactionListBody(
            parts, search, isReady = true, modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardTransactions), adAfterRow = adAfterRow, order = order,
        ) { row ->
            TransactionRow(
                row = row,
                currencyCode = state.currencyCode,
                valuesHidden = state.valuesHidden,
                showsFullDate = search.isOn,
                today = today.takeIf { !search.isOn },
                showsStatementDue = search.isOn,
                onClick = {
                    val statementId = row.statementId
                    if (row.statementTransactionCount != null && statementId != null) onOpenStatement(statementId)
                    else onOpenTransaction(row.id)
                },
                onDelete = { onRequestDelete(row) },
            )
        }
    }
}

/**
 * The budget side of a month: the budget card, then its allocations and the categories spent in
 * without one. Like the transaction side, only the rows scroll.
 */
@Composable
internal fun BudgetFace(
    page: MonthPageUi,
    currencyCode: String,
    valuesHidden: Boolean,
    tagBook: com.arthurrios.finova.domain.tags.AllocationTagBook,
    onFlip: () -> Unit,
    onOpenBudgets: (YearMonth?) -> Unit,
    onOpenAllocation: (YearMonth, com.arthurrios.finova.domain.model.TransactionCategory) -> Unit,
    onOpenTags: () -> Unit,
    onEditTag: (String) -> Unit,
    /** Null hides the history entry (a wallet's history reads the main ledger only, as on iOS). */
    onOpenHistory: ((YearMonth) -> Unit)?,
    spendHistories: (MonthPageUi) -> Map<com.arthurrios.finova.domain.model.TransactionCategory, com.arthurrios.finova.domain.allocation.CategorySpendHistory>,
    createTag: (String) -> String?,
    /** Opens a new allocation filled in from a transaction without one. */
    onPlan: (com.arthurrios.finova.domain.allocation.AllocationDraft) -> Unit = {},
) {
    val state = BudgetFaceLook(currencyCode, valuesHidden, tagBook)
    var explaining by remember { mutableStateOf(false) }
    var creatingTag by remember { mutableStateOf(false) }
    val breakdown = remember(page, state.tagBook) {
        com.arthurrios.finova.domain.tags.AllocationTagBreakdown.of(
            page.allocations, page.offPlan, page.unallocated.unallocated, page.unallocated.totalBudget,
            if (page.family == null) state.tagBook else com.arthurrios.finova.domain.tags.AllocationTagBook(),
        )
    }
    var chosenTag by rememberSaveable(page.month) { mutableStateOf<String?>(null) }
    // A tag with no money this month (or deleted) cannot stay selected.
    val selectedTag = chosenTag?.takeIf { breakdown.arc(it) != null }
    val allocations = if (selectedTag == null) page.allocations
        else page.allocations.filter { breakdown.segmentBelongsTo("alloc-${it.category.key}", selectedTag) }
    val unplanned = if (selectedTag == null) page.unplanned else emptyList()
    val offPlan = if (selectedTag == null) com.arthurrios.finova.domain.allocation.AllocationDrafts.withoutCovered(page.offPlan, unplanned)
        else page.offPlan.filter { breakdown.segmentBelongsTo("offplan-${it.category.key}", selectedTag) }
    MonthPageFrame(top = {
        com.arthurrios.finova.ui.budget.BudgetCard(
            page = page,
            currencyCode = state.currencyCode,
            valuesHidden = state.valuesHidden,
            onFlipBack = onFlip,
            onHistory = onOpenHistory?.takeIf { page.family == null }?.let { open -> { open(page.month) } },
            onSettings = { onOpenBudgets(page.month) },
            onDefineBudget = { onOpenBudgets(page.month) },
            onOpenCategory = { onOpenAllocation(page.month, it) },
            breakdown = breakdown,
            selectedTagId = selectedTag,
            onTagSelected = { chosenTag = it },
            onProjection = { explaining = true },
        )
        Spacer(Modifier.height(Spacing.S4))
    }) {
        // The count beside a filtered list is the filtered count, as on iOS.
        val family = page.family
        val familyRows = family?.rows.orEmpty()
        val count = allocations.size + unplanned.size + offPlan.size + familyRows.size
        val projection = if (family == null) page.projection() else null
        CardHeader(stringResource(R.string.budget_allocations_title), count) {
            // Silent without a projection: the card hides the block it would explain.
            if (projection != null) {
                CompactIconButton(onClick = { explaining = true }, size = Spacing.S5) {
                    Icon(
                        androidx.compose.material.icons.Icons.AutoMirrored.Outlined.HelpOutline,
                        contentDescription = stringResource(R.string.projection_open),
                        tint = FinovaColors.Gray500,
                        modifier = Modifier.size(Spacing.S5),
                    )
                }
            }
            if (family == null) Text(
                stringResource(R.string.budget_tags_manage),
                style = FinovaType.TitleXS,
                color = FinovaColors.MainMagenta,
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardTags).clip(RoundedCornerShape(CornerRadius.Small)).clickable(onClick = onOpenTags).padding(Spacing.S1),
            )
        }
        if (explaining && projection != null) {
            com.arthurrios.finova.ui.budget.ProjectionExplainerSheet(
                projection = projection,
                balanceDay = page.month.lengthOfMonth(),
                allocations = page.allocations,
                histories = remember(page) { spendHistories(page) },
                currencyCode = state.currencyCode,
                valuesHidden = state.valuesHidden,
                breakdown = page.commitment,
                onDismiss = { explaining = false },
            )
        }
        if (breakdown.hasTags && family == null) {
            com.arthurrios.finova.ui.tags.TagStrip(
                breakdown = breakdown,
                selectedTagId = selectedTag,
                currencyCode = state.currencyCode,
                valuesHidden = state.valuesHidden,
                onSelect = { chosenTag = it },
                onCreate = { creatingTag = true },
            )
        }
        if (creatingTag) {
            com.arthurrios.finova.ui.tags.CreateTagDialog(
                onCreate = { name ->
                    creatingTag = false
                    createTag(name)?.let(onEditTag)
                },
                onDismiss = { creatingTag = false },
            )
        }
        if (count == 0) {
            Box(Modifier.coachMarkTarget(CoachMarkTarget.DashboardAllocations)) {
                com.arthurrios.finova.ui.budget.AllocationsEmpty(
                    stringResource(if (selectedTag == null) R.string.budget_allocations_empty else R.string.budget_allocations_filtered_empty),
                )
            }
        } else {
            // A new allocation lands at the top; show it instead of keeping the old first row in view.
            val listState = androidx.compose.foundation.lazy.rememberLazyListState()
            LaunchedEffect(page.allocations.size) { listState.scrollToItem(0) }
            TransactionListBox(modifier = Modifier.weight(1f, fill = false).coachMarkTarget(CoachMarkTarget.DashboardAllocations)) {
                LazyColumn(state = listState, contentPadding = addButtonClearance(listState), modifier = Modifier.fillMaxWidth()) {
                    itemsIndexed(allocations, key = { _, a -> "a${a.id}" }) { index, allocation ->
                        if (index > 0) HorizontalDivider(color = FinovaColors.Gray300)
                        com.arthurrios.finova.ui.budget.AllocationRowView(allocation, state.currencyCode, state.valuesHidden) {
                            onOpenAllocation(page.month, allocation.category)
                        }
                    }
                    itemsIndexed(unplanned, key = { _, d -> "t${d.transactionId}" }) { index, draft ->
                        if (index > 0 || allocations.isNotEmpty()) HorizontalDivider(color = FinovaColors.Gray300)
                        Box(Modifier.coachMarkTarget(CoachMarkTarget.DashboardMissingAllocation, enabled = index == 0)) {
                            com.arthurrios.finova.ui.budget.UnplannedRowView(draft, state.currencyCode, state.valuesHidden) { onPlan(draft) }
                        }
                    }
                    itemsIndexed(offPlan, key = { _, o -> "o${o.category.key}" }) { index, spending ->
                        if (index > 0 || allocations.isNotEmpty() || unplanned.isNotEmpty()) HorizontalDivider(color = FinovaColors.Gray300)
                        com.arthurrios.finova.ui.budget.OffPlanRowView(spending, state.currencyCode, state.valuesHidden) {
                            onOpenAllocation(page.month, spending.category)
                        }
                    }
                    itemsIndexed(familyRows, key = { _, r -> "f${r.key}" }) { index, row ->
                        if (index > 0 || allocations.isNotEmpty()) HorizontalDivider(color = FinovaColors.Gray300)
                        com.arthurrios.finova.ui.budget.FamilyRowView(row) {
                            onOpenAllocation(page.month, com.arthurrios.finova.domain.model.TransactionCategory.fromKey(row.key))
                        }
                    }
                }
            }
        }
    }
}

/** What the budget face reads from the account it shows (the main one or a wallet). */
private data class BudgetFaceLook(
    val currencyCode: String,
    val valuesHidden: Boolean,
    val tagBook: com.arthurrios.finova.domain.tags.AllocationTagBook,
)

/** The Material floating action button's size. */
private val FabHeight = 56.dp

@Preview(showBackground = true, heightDp = 915)
@Composable
private fun DashboardPreview() {
    FinovaTheme { DashboardScreen(DashboardSamples.state(), object : DashboardActions {}) }
}
