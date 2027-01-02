package com.arthurrios.finova.ui.wallets

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.AllWalletsPlanWriter
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.fx.ForeignCurrencyService
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.MainMonths
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.domain.wallet.PlanRepeat
import com.arthurrios.finova.domain.wallet.RateBook
import com.arthurrios.finova.domain.wallet.SplitForm
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.domain.wallet.WalletSplit
import com.arthurrios.finova.domain.wallet.WalletView
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.toRowUi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.YearMonth

/** One currency on the Balances screen: its total and, with several wallets, each wallet. */
data class BalanceGroupUi(val currency: String, val total: Long, val wallets: List<Pair<Wallet, Long>>, val rateLine: String?)

data class BalancesUiState(
    val isLoaded: Boolean = false,
    val mainCurrency: String = "BRL",
    val mainBalance: Long = 0,
    val groups: List<BalanceGroupUi> = emptyList(),
    /** Main + every wallet in the main currency at today's rate. Null while a rate is missing. */
    val totalInMain: Long? = null,
    val hidden: Boolean = false,
    /** How far ahead the rows and the total are read, in months (0 = today). */
    val aheadMonths: Int = 0,
    /** The total in the main currency for today (index 0) and the end of each month ahead. Null while a rate is missing. */
    val totals: List<Long>? = null,
    /** "Income this month": every account's income in [incomeMonth]. Null with no wallet. */
    val income: com.arthurrios.finova.domain.wallet.WalletMonthIncome? = null,
)

/** One account in the dashboard switcher. [walletUuid] and [name] are null for the main balance. */
data class SwitcherAccount(
    val walletUuid: String?, val currency: String, val name: String?, val balance: Long,
    /** Set on "All wallets" ([walletUuid] is then [AllWallets.ACCOUNT_ID]). */
    val all: AllShown? = null,
    /** Left out of "All wallets" by the person, and in none of their views. */
    val isOut: Boolean = false,
    /** Set on one of the person's own views ([walletUuid] is then its [WalletView.key]). */
    val view: WalletView? = null,
    /** How many steps to the right it stands in the menu. */
    val step: Int = 0,
) {
    /** "All wallets" or a view: several accounts added up. */
    val isSum: Boolean get() = all != null
}

/** What "All wallets" counts, for its chip, its picker row and its card. */
data class AllShown(
    val shown: Int, val count: Int,
    /** Another currency is in the sum ("≈"). */
    val isConverted: Boolean,
    /** Currencies left out for want of a rate. */
    val missing: List<String>,
    /** The name of the person's own view. Null: "All wallets". */
    val view: String? = null,
)

/** One account of "Wallets in this view". [id]: a wallet's uuid or [AllWallets.MAIN]. */
data class ViewAccount(val id: String, val name: String?, val currency: String, val balance: Long, val isShown: Boolean)

/** A month of "All wallets" as the dashboard shows it. [rows] maps each row id to what it stands for. */
data class AllDashboardPage(
    val page: com.arthurrios.finova.ui.dashboard.MonthPageUi,
    val daily: List<Long>,
    val rows: Map<Long, AllWallets.Row>,
    val all: AllWallets,
    val month: AllWallets.Month,
    val shown: AllShown,
    val histories: Map<com.arthurrios.finova.domain.model.TransactionCategory, com.arthurrios.finova.domain.allocation.CategorySpendHistory>,
)

/** Every month's rows of a wallet, for a search. [entries] maps each row id to its entry. */
class WalletEveryRow(val rows: List<com.arthurrios.finova.ui.dashboard.TransactionRowUi>, val entries: Map<Long, WalletEntry>)

/** Every month's rows of "All wallets", for a search. */
class AllEveryRow(val rows: List<com.arthurrios.finova.ui.dashboard.TransactionRowUi>, val byId: Map<Long, AllWallets.Row>)

/** How the form calls a part: a wallet's [name], the wallets of [sharedCurrency] together, or (both null) the main account. */
data class PartName(val name: String?, val sharedCurrency: String?)

/** The split form as it opens. */
data class SplitOpening(
    val month: YearMonth,
    /** Null: the month's limit, or a new amount without a category yet. */
    val category: TransactionCategory?,
    val form: SplitForm,
    val before: Map<String, Long>,
    val repeat: com.arthurrios.finova.domain.wallet.PlanRepeat,
    val names: Map<String, PartName>,
    val isPast: Boolean,
    /** Categories that already have an amount this month. */
    val taken: Set<TransactionCategory> = emptySet(),
    /** The person's own view whose accounts these are. */
    val view: WalletView? = null,
    /** Each part's place among every account, so it has the same color in a view. */
    val places: List<Int> = emptyList(),
) {
    fun place(index: Int): Int = places.getOrElse(index) { index }
}

/** A wallet's month as the dashboard shows it. [entries] maps each row id to its entry. */
data class WalletDashboardPage(
    val wallet: Wallet,
    /** The plan the wallet follows this month ([com.arthurrios.finova.domain.wallet.PlanKey]). */
    val planKey: String,
    val page: com.arthurrios.finova.ui.dashboard.MonthPageUi,
    val daily: List<Long>,
    val entries: Map<Long, WalletEntry>,
    /** The wallet on the other side of a transfer, by entry uuid. */
    val others: Map<String, Wallet> = emptyMap(),
    /** What closed months say about each planned category, for "How this is worked out". */
    val histories: Map<com.arthurrios.finova.domain.model.TransactionCategory, com.arthurrios.finova.domain.allocation.CategorySpendHistory> = emptyMap(),
)

data class WalletAccountUi(
    val wallet: Wallet,
    val balance: Long,
    val approxInMain: Long?,
    val entries: List<WalletEntry>,
    val month: YearMonth,
    val planKey: String,
    val used: Long,
    val budget: Long?,
    val followsPercent: Int?,
    /** The wallet on the other side of a transfer, by entry uuid. */
    val others: Map<String, Wallet> = emptyMap(),
)

/**
 * The Wallets tab and a wallet's screen. Port of BalancesViewController and WalletViewController.
 * Reads again whenever a wallet, the main ledger or a saved rate changes.
 */
class WalletsViewModel(
    val service: WalletService,
    private val repository: FinanceRepository,
    val fx: ForeignCurrencyService,
    private val settings: UserSettingsStore,
    /** After a write: the main budget follows income net of transfers, so it is computed again. */
    private val afterWrite: suspend () -> Unit = {},
    private val today: () -> LocalDate = LocalDate::now,
    private val allocations: com.arthurrios.finova.data.repo.AllocationRepository? = null,
    private val accounts: com.arthurrios.finova.data.AccountPrefs? = null,
    /** Saves the split form. */
    private val planWriter: com.arthurrios.finova.data.AllWalletsPlanWriter? = null,
) : ViewModel() {
    private val groupId: String? get() = repository.space.groupId
    private val _balances = MutableStateFlow(BalancesUiState(mainCurrency = settings.currencyCode, hidden = settings.hideValues))
    val balances: StateFlow<BalancesUiState> = _balances

    /** Goes up after every read: screens that read the service themselves (the dashboard's wallet page) read again. */
    private val _revision = MutableStateFlow(0)
    val revision: StateFlow<Int> = _revision

    private val _account = MutableStateFlow<WalletAccountUi?>(null)
    val account: StateFlow<WalletAccountUi?> = _account
    private var accountUuid: String? = null

    /** The wallet a screen asked for no longer exists (deleted): it closes. */
    private val _accountGone = MutableStateFlow(false)
    val accountGone: StateFlow<Boolean> = _accountGone

    private var mainRows = emptyList<com.arthurrios.finova.domain.model.Transaction>()
    /** The month the income card shows. The current month each time the screen model is made. */
    private var incomeMonth: YearMonth = YearMonth.from(today())
    private var mainOffset = 0L
    private var mainMonths = MainMonths(today = today())
    /** Done once the main account was read: a form opened before it would show, and save over, zeros. */
    private val mainRead = kotlinx.coroutines.CompletableDeferred<Unit>()

    init {
        viewModelScope.launch {
            val plans = combine(repository.budgets, allocations?.all ?: kotlinx.coroutines.flow.flowOf(emptyList()), repository.statements, ::Triple)
            combine(service.changes, repository.ledgerRows, repository.balanceOffset, fx.quotesVersion, plans) { _, rows, offset, _, plan -> Triple(rows, offset, plan) }
                .collect { (rows, offset, plan) ->
                    mainRows = rows
                    mainOffset = offset
                    mainMonths = MainMonths(rows, offset, plan.first, plan.second, plan.third, today())
                    mainRead.complete(Unit)
                    reload()
                }
        }
    }

    fun open(walletUuid: String) {
        accountUuid = walletUuid
        _accountGone.value = false
        viewModelScope.launch { reloadAccount() }
    }

    /** Months ahead the Balances screen reads at. 0 (today) each time the screen model is made. */
    private var aheadMonths = 0

    /** Today, or the last day of the month [months] ahead. Port of BalancesViewController.readDate. */
    fun readDate(months: Int): LocalDate =
        if (months <= 0) today() else YearMonth.from(today()).plusMonths(months.toLong()).atEndOfMonth()

    /** Main + every wallet in the main currency at [day], at today's rate. Null while a rate is missing. */
    private suspend fun totalInMain(day: LocalDate): Long? {
        var total = LedgerCalculator.balanceOn(mainRows, mainOffset, day)
        for (group in service.balancesByCurrency(day)) {
            val quote = fx.cachedLatest(group.currency) ?: return null
            total += FxConversion.convert(group.totalMinor, group.currency, quote.rateMicros, service.mainCurrency)
        }
        return total
    }

    /** Moves the rows and the total to [months] ahead (the slider, on release). */
    fun selectAhead(months: Int) {
        val m = months.coerceIn(0, MAX_AHEAD_MONTHS)
        if (m == aheadMonths) return
        aheadMonths = m
        viewModelScope.launch { reload() }
    }

    private suspend fun reload() {
        val main = service.mainCurrency
        val day = readDate(aheadMonths)
        val mainBalance = LedgerCalculator.balanceOn(mainRows, mainOffset, day)
        var missing = false
        val groups = service.balancesByCurrency(day).map { group ->
            val quote = fx.cachedLatest(group.currency)
            if (quote == null) {
                missing = true
                viewModelScope.launch { fx.latest(group.currency) }
            }
            BalanceGroupUi(
                group.currency, group.totalMinor,
                group.wallets.map { it to service.balance(it.uuid, day) },
                // A wallet in the main currency adds 1 = 1: no rate line.
                quote?.takeIf { group.currency != main }?.let { com.arthurrios.finova.ui.fx.FxFormat.rate(it.rateMicros, group.currency, main) },
            )
        }
        val total = if (missing) null else mainBalance + groups.sumOf { g ->
            FxConversion.convert(g.total, g.currency, fx.cachedLatest(g.currency)!!.rateMicros, main)
        }
        val totals = if (groups.isEmpty()) null else (0..MAX_AHEAD_MONTHS).map { totalInMain(readDate(it)) }.takeIf { all -> all.none { it == null } }?.map { it!! }
        _balances.value = BalancesUiState(
            true, main, mainBalance, groups, total, settings.hideValues,
            aheadMonths = aheadMonths, totals = totals,
            income = if (groups.isEmpty()) null else monthIncome(),
        )
        _revision.update { it + 1 }
        reloadAccount()
    }

    private suspend fun reloadAccount() {
        val uuid = accountUuid ?: return
        val wallet = service.wallet(uuid)
        if (wallet == null) {
            _account.value = null
            _accountGone.value = true
            return
        }
        val balance = service.balance(uuid, today())
        val month = YearMonth.from(today())
        val key = service.plans().viewKey(wallet, month)
        val follow = service.followSettings(key)
        _account.value = WalletAccountUi(
            wallet = wallet,
            balance = balance,
            approxInMain = fx.cachedLatest(wallet.currency)?.takeIf { wallet.currency != service.mainCurrency }?.let { FxConversion.convert(balance, wallet.currency, it.rateMicros, service.mainCurrency) },
            entries = service.listEntries(uuid),
            month = month,
            planKey = key,
            used = service.usedTotal(key, month),
            budget = service.budgetAmount(key, month),
            followsPercent = follow.percent.takeIf { follow.isEnabled },
            others = service.otherWallets(),
        )
    }

    private suspend fun monthIncome(): com.arthurrios.finova.domain.wallet.WalletMonthIncome {
        val month = incomeMonth
        val main = service.mainCurrency
        val all = service.wallets(includeArchived = true)
        val entries = all.flatMap { service.entries(it.uuid) }
        val incomeRows = com.arthurrios.finova.domain.wallet.WalletMonthIncome.mainIncomeRows(mainRows, month)
        val incomeIds = incomeRows.map { it.id }.toSet()
        val shown = com.arthurrios.finova.domain.wallet.WalletMonthIncome.shownWallets(all, entries, month, incomeIds)
        val rates = shown.map { it.currency }.distinct().mapNotNull { code -> fx.cachedLatest(code)?.let { code to it.rateMicros } }.toMap()
        val summary = com.arthurrios.finova.domain.wallet.WalletMonthIncome.summary(
            month, main, incomeRows.sumOf { it.amount },
            shown, entries, rates, today(), mainIncomeIds = incomeIds,
        )
        // A missing rate is fetched; the saved quote bumps quotesVersion and the card reads again.
        for (code in summary.missingRateCurrencies) viewModelScope.launch { fx.latest(code) }
        return summary
    }

    /** Moves the income card one month back (-1) or ahead (+1). */
    fun shiftIncomeMonth(by: Long) {
        incomeMonth = incomeMonth.plusMonths(by)
        viewModelScope.launch {
            val income = monthIncome()
            _balances.update { it.copy(income = income) }
        }
    }

    fun toggleValues() {
        settings.hideValues = !settings.hideValues
        _balances.update { it.copy(hidden = settings.hideValues) }
    }

    /** Runs a write; [onDone] gets null on success or the error. */
    fun write(block: suspend WalletService.() -> Unit, onDone: (Throwable?) -> Unit = {}) {
        viewModelScope.launch {
            val error = runCatching { service.block() }.exceptionOrNull()
            if (error == null) runCatching { afterWrite() }
            onDone(error)
        }
    }

    /**
     * One month of a wallet, dressed as the dashboard's page (iOS WalletAccountView): the month
     * card's figures in the wallet's currency and its entries as list rows. Row ids are negative
     * and map back to entries through [WalletDashboardPage.entries].
     */
    suspend fun dashboardPage(walletUuid: String, month: YearMonth): WalletDashboardPage? {
        val wallet = service.wallet(walletUuid) ?: return null
        val day = today()
        val current = YearMonth.from(day)
        val monthEntries = service.listEntries(walletUuid).filter { it.monthAnchor == month }
        val ids = rowIds(monthEntries)
        val rows = ids.map { (id, e) -> rowOf(id, e) }
        val daily = (1..month.lengthOfMonth()).map { service.balance(walletUuid, month.atDay(it)) }
        val key = service.plans().viewKey(wallet, month)
        val budget = service.budgetAmount(key, month)
        val plan = WalletBudgetFace.of(month, service.categoryLines(key, month), budget)
        val history = com.arthurrios.finova.domain.wallet.WalletBudgetHistory(key, service)
        val commitment = history.commitments(day, month)[month]
        val page = com.arthurrios.finova.ui.dashboard.MonthPageUi(
            month = month,
            isCurrentMonth = month == current,
            isPastMonth = month < current,
            usedValue = service.usedTotal(key, month),
            budgetLimit = budget,
            finalBalance = daily.lastOrNull(),
            currentBalance = if (month == current) service.balance(walletUuid, day) else null,
            transactions = rows,
            allocations = plan.allocations,
            unallocated = plan.unallocated,
            offPlan = plan.offPlan,
            reservedPlan = commitment?.reservedPlan,
            commitment = commitment,
            budgetBalance = history.closingBalance(month),
            deferredCardSpending = service.cards().deferred(listOf(walletUuid), month),
        )
        return WalletDashboardPage(wallet, key, page, daily, ids, service.otherWallets(), history.spendHistories(month, day))
    }

    /** A card's row keeps the ledger's id: it opens and is deleted there. */
    private fun rowIds(entries: List<WalletEntry>): Map<Long, WalletEntry> =
        entries.mapIndexed { i, e -> (e.card?.transaction?.id ?: (WALLET_ROW_ID_BASE - i)) to e }.toMap()

    suspend fun everyRow(walletUuid: String): WalletEveryRow {
        val ids = rowIds(service.listEntries(walletUuid))
        return WalletEveryRow(ids.map { (id, e) -> rowOf(id, e) }, ids)
    }

    /** [view]: one of the person's own views. Null: "All wallets". */
    suspend fun allEveryRow(view: String? = null): AllEveryRow {
        val all = allWallets(view)
        val byId = linkedMapOf<Long, AllWallets.Row>()
        return AllEveryRow(rowsOf(all.rows(null, mainMonths.rows(null), mainMonths::exists), byId), byId)
    }

    /** A wallet entry as a list row. */
    private suspend fun rowOf(id: Long, e: WalletEntry): com.arthurrios.finova.ui.dashboard.TransactionRowUi {
        e.card?.let { return it.transaction.toRowUi() }
        val isIncome = e.signedAmount >= 0
        // A part of a split income shows as that income: its title and category (iOS title(of:)).
        val splitRow = e.splitOfTransactionId?.let { service.splitIncome(it)?.second }
        val category = splitRow?.category ?: WalletText.category(e.category, isIncome)
        val series = e.series
        return com.arthurrios.finova.ui.dashboard.TransactionRowUi(
            id = id,
            title = splitRow?.title ?: e.title.orEmpty(),
            date = e.date,
            amount = kotlin.math.abs(e.signedAmount),
            isIncome = isIncome,
            icon = category.icon(if (isIncome) com.arthurrios.finova.domain.model.TransactionType.Income else com.arthurrios.finova.domain.model.TransactionType.Expense),
            category = category,
            mode = when (series?.kind) {
                com.arthurrios.finova.domain.wallet.WalletSeriesKind.Recurring -> com.arthurrios.finova.ui.dashboard.TransactionModeUi.Recurring
                com.arthurrios.finova.domain.wallet.WalletSeriesKind.Installments -> com.arthurrios.finova.ui.dashboard.TransactionModeUi.Installments
                null -> com.arthurrios.finova.ui.dashboard.TransactionModeUi.Normal
            },
            installmentNumber = series?.installmentNumber,
            totalInstallments = series?.totalInstallments,
            seriesKind = when (series?.kind) {
                com.arthurrios.finova.domain.wallet.WalletSeriesKind.Recurring -> com.arthurrios.finova.domain.series.SeriesKind.Recurring
                com.arthurrios.finova.domain.wallet.WalletSeriesKind.Installments -> com.arthurrios.finova.domain.series.SeriesKind.Installments
                null -> com.arthurrios.finova.domain.series.SeriesKind.Simple
            },
            // A part of a split income carries the split mark (iOS WalletScreens: isSplit: splitRow != nil).
            isSplit = splitRow != null,
            addedByUid = e.createdByUid,
            series = "entry:" + (series?.uuid ?: e.uuid),
        )
    }

    // ---- All wallets ----

    private fun shown(all: AllWallets, total: AllWallets.Total) = AllShown(all.shownCount, all.accountCount, total.isConverted, total.missing, all.view?.name)

    /** The rates already saved on the phone; what is missing is asked for once and bumps `quotesVersion`. */
    private fun rateBook(currencies: Set<String>): RateBook {
        val current = YearMonth.from(today())
        val past = com.arthurrios.finova.domain.time.SeriesMonths.carouselMonths(current).filter { it < current }
        val rates = mutableMapOf<String, Long>()
        val closes = mutableMapOf<String, Map<YearMonth, Long>>()
        for (code in currencies - service.mainCurrency) {
            val now = fx.cachedLatest(code)
            if (now != null) rates[code] = now.rateMicros else askOnce(code) { fx.latest(code) }
            closes[code] = past.mapNotNull { month -> fx.cachedClose(code, RateBook.closeDay(month))?.let { month to it.rateMicros } }.toMap()
        }
        return RateBook(service.mainCurrency, current, rates, closes)
    }

    private val asked = mutableSetOf<String>()
    private fun askOnce(key: String, ask: suspend () -> Unit) {
        if (asked.add(key)) viewModelScope.launch { runCatching { ask() } }
    }

    /**
     * The accounts added up, without the ones this person left out. [key]: one of the person's own views
     * ([WalletView.key]), with only its accounts. A view that is gone is "All wallets".
     */
    suspend fun allWallets(key: String? = null): AllWallets = added(key?.let { k -> views().firstOrNull { it.key == k } })

    private suspend fun added(view: WalletView?): AllWallets {
        mainRead.await()
        val plans = service.plans()
        return AllWallets(
            service.mainCurrency, plans, rateBook(plans.wallets.map { it.currency }.toSet()), accounts?.leftOut(groupId).orEmpty(), view,
            // The budgets of a group are everyone's and a view is one person's, so there it has no total.
            totalKey = if (view == null) PlanKey.ALL else view.key.takeIf { groupId == null },
        )
    }

    /** The person's own views with an account that is still there and open. */
    suspend fun views(): List<WalletView> = accounts?.views(groupId).orEmpty().let { all -> if (all.isEmpty()) all else service.wallets().let { open -> all.filter { it.isShown(open) } } }

    /** What [picked] add up to today, for the form of a view. */
    suspend fun sumOf(picked: Set<String>): AllWallets.Total = today().let { added(WalletView("", "", picked, groupId)).balance(mainMonths.balance(it), it) }

    /** Saves a view, a new one without [old]. [onDone] gets its key, or null when it wasn't saved. */
    fun saveView(old: WalletView?, name: String, picked: Set<String>, onDone: (String?) -> Unit) {
        viewModelScope.launch {
            onDone(runCatching { if (old == null) accounts?.createView(groupId, name, picked) else accounts?.saveView(old.copy(name = name, accounts = picked)) }.getOrNull()?.key)
        }
    }

    fun deleteView(view: WalletView, onDone: (Throwable?) -> Unit) {
        viewModelScope.launch { onDone(runCatching { accounts?.deleteView(view) }.exceptionOrNull()) }
    }

    fun mainMonth(month: YearMonth): AllWallets.MainMonth = mainMonths.month(month)

    /** The rows as the list draws them. [rows] gets each one by its id. */
    private suspend fun rowsOf(list: List<AllWallets.Row>, rows: MutableMap<Long, AllWallets.Row>): List<com.arthurrios.finova.ui.dashboard.TransactionRowUi> {
        val split = service.splitIncomeIds()
        return list.mapIndexed { i, row ->
            when (row) {
                is AllWallets.Row.Main -> {
                    rows[row.transaction.id] = row
                    row.transaction.toRowUi().copy(account = "", isSplit = row.transaction.id in split)
                }
                is AllWallets.Row.Entry -> {
                    val id = row.entry.card?.transaction?.id ?: (WALLET_ROW_ID_BASE - i)
                    rows[id] = row
                    rowOf(id, row.entry).copy(account = row.wallet.name, currencyCode = row.wallet.currency)
                }
                is AllWallets.Row.Move -> {
                    val id = WALLET_ROW_ID_BASE - i
                    rows[id] = row
                    rowOf(id, row.transfer.entry).copy(
                        title = "", amount = row.transfer.sentMinor, currencyCode = row.transfer.sentCurrency, isMove = true,
                        category = com.arthurrios.finova.domain.model.TransactionCategory.Transfer,
                        icon = com.arthurrios.finova.domain.model.TransactionCategory.Transfer.icon(com.arthurrios.finova.domain.model.TransactionType.Expense),
                    )
                }
            }
        }
    }

    suspend fun allPage(month: YearMonth, view: String? = null): AllDashboardPage {
        val all = allWallets(view)
        val day = today()
        val current = YearMonth.from(day)
        // A past month is converted at its own close, when the phone has it.
        if (month < current) for (code in all.plans.wallets.map { it.currency }.toSet() - service.mainCurrency) {
            val close = RateBook.closeDay(month)
            if (fx.cachedClose(code, close) == null) askOnce("$code|$close") { fx.close(code, close) }
        }
        val ledger = mainMonths
        val figures = all.month(month, ledger::month)
        val mainDays = ledger.dailyBalances(month)
        val days = mainDays.mapIndexed { i, balance -> all.balance(balance, month.atDay(i + 1)) }
        val now = if (month == current) all.balance(ledger.balance(day), day) else null
        val rows = linkedMapOf<Long, AllWallets.Row>()
        val listed = rowsOf(all.rows(month, ledger.rows(month), ledger::exists), rows)
        val planned = figures.lines.filter { it.allocated > 0 && it.category != null }.mapIndexed { i, line ->
            com.arthurrios.finova.domain.allocation.BudgetAllocation(-(i + 1L), month, line.category!!, line.allocated, false, null, line.used)
        }
        val offPlan = figures.lines.filter { it.allocated == 0L && it.used > 0 && it.category != null }
            .map { com.arthurrios.finova.domain.allocation.UnallocatedSpending(it.category!!, it.used) }.sortedByDescending { it.spent }
        val total = now ?: days.last()
        return AllDashboardPage(
            page = com.arthurrios.finova.ui.dashboard.MonthPageUi(
                month = month, isCurrentMonth = month == current, isPastMonth = month < current,
                usedValue = figures.used.minor, budgetLimit = figures.limit?.minor?.takeIf { it > 0 },
                finalBalance = days.last().minor, currentBalance = now?.minor, transactions = listed,
                allocations = planned,
                unallocated = com.arthurrios.finova.domain.allocation.UnallocatedSummary(
                    month, figures.limit?.minor ?: 0, planned.sumOf { it.allocated }, offPlan.sumOf { it.spent },
                ),
                offPlan = offPlan, deferredCardSpending = figures.deferredCardSpending,
                reservedPlan = figures.commitment?.reservedPlan, commitment = figures.commitment,
            ),
            daily = days.map { it.minor }, rows = rows, all = all, month = figures,
            shown = shown(all, total).copy(missing = (total.missing + figures.missing).distinct().sorted()),
            histories = spendHistories(all, month, current),
        )
    }

    /** What closed months say about each planned category, every account together. */
    private fun spendHistories(all: AllWallets, month: YearMonth, current: YearMonth) =
        mutableMapOf<com.arthurrios.finova.domain.model.TransactionCategory, MutableMap<YearMonth, Double>>().also { ratios ->
            for (back in 1..com.arthurrios.finova.domain.allocation.CategorySpendHistory.SAMPLE_WINDOW) {
                val closed = current.minusMonths(back.toLong())
                if (closed < month) for (line in all.month(closed, mainMonths::month).lines) {
                    if (line.allocated > 0) ratios.getOrPut(line.category ?: continue) { mutableMapOf() }[closed] = line.used.toDouble() / line.allocated
                }
            }
        }.mapValues { com.arthurrios.finova.domain.allocation.CategorySpendHistory(it.value) }

    /** Every open account, for "Wallets in this view" and the questions that ask for an account. */
    suspend fun viewAccounts(view: String? = null): List<ViewAccount> {
        val day = today()
        val all = allWallets(view)
        return listOf(ViewAccount(AllWallets.MAIN, null, service.mainCurrency, mainMonths.balance(day), all.showsMain)) +
            service.wallets().map { ViewAccount(it.uuid, it.name, it.currency, service.balance(it.uuid, day), all.shows(it)) }
    }

    // ---- The split form ----

    /**
     * An amount for all wallets and its part in each account, as the form opens. [category] null: the
     * month's limit; with [isNew], a category still to be picked. [view]: only the accounts of one of the
     * person's own views, whose ready-made splits are never saved.
     */
    suspend fun openSplit(month: YearMonth, category: TransactionCategory?, isNew: Boolean = false, view: String? = null): SplitOpening {
        val all = allWallets(view)
        val saved = (if (all.view == null) accounts?.split(groupId) else null) ?: WalletSplit.None
        val figures = splitFigures(all, month, category, isNew)
        val form = SplitForm.opening(service.mainCurrency, figures.typed, figures.parts, saved, all.totalKey)
        val before = figures.parts.associate { it.key to it.amount } + listOfNotNull(all.totalKey?.let { it to figures.typed })
        val set = before.filterValues { it > 0 }.keys
        val repeat = when {
            isNew || set.isEmpty() -> PlanRepeat.every(1, month)
            category == null -> {
                val next = splitFigures(all, month.plusMonths(1), null, false)
                val same = next.typed == figures.typed && next.parts.associate { it.key to it.amount } == figures.parts.associate { it.key to it.amount }
                if (same) PlanRepeat.every(1, month) else PlanRepeat.Once
            }
            else -> (listOfNotNull(all.totalKey) + before.keys).filter { it in set }.firstNotNullOfOrNull { planWriter?.repeatOf(it, category, month) } ?: PlanRepeat.Once
        }
        val isPast = month < YearMonth.from(today())
        return SplitOpening(
            month, category, form, before, if (isPast) PlanRepeat.Once else repeat, figures.names, isPast,
            taken = if (isNew) all.month(month, mainMonths::month).lines.filter { it.full > 0 }.mapNotNull { it.category }.toSet() else emptySet(),
            view = all.view,
            places = if (all.view == null) emptyList() else splitFigures(added(null), month, category, isNew).parts.map { it.key }.let { every -> form.parts.map { every.indexOf(it.key) } },
        )
    }

    private class SplitFigures(val typed: Long, val parts: List<SplitForm.Part>, val names: Map<String, PartName>)

    private fun splitFigures(all: AllWallets, month: YearMonth, category: TransactionCategory?, isNew: Boolean): SplitFigures {
        val parts = all.formParts(month, category, mainMonths.month(month))
        val typed = when {
            isNew -> 0
            all.totalKey == null -> 0
            category == null -> all.plans.limit(all.totalKey, month) ?: 0
            else -> all.plans.lines(all.totalKey, month).firstOrNull { it.categoryKey == category.key }?.allocated ?: 0
        }
        return SplitFigures(
            typed,
            parts.map { p ->
                SplitForm.Part(
                    p.key, p.wallets.map { it.uuid }.ifEmpty { listOf(AllWallets.MAIN) }, p.currency, all.rate(p.currency, month).takeIf { p.currency != all.main },
                    if (isNew) 0 else p.allocated, if (isNew) 0 else p.used,
                )
            },
            parts.associate { it.key to PartName(it.wallets.singleOrNull()?.name, it.currency.takeIf { _ -> it.wallets.size > 1 }) },
        )
    }

    /**
     * The amounts set before that follow [old] from this month on, for "Split the 6 amounts you already
     * set too?". Each one's changes give it [new]. One split by hand is not in it. [except]: the amount
     * on screen, null for the limit.
     */
    suspend fun earlierAmounts(old: WalletSplit, new: WalletSplit, except: SplitOpening): List<List<AllWalletsPlanWriter.Change>> {
        val writer = planWriter ?: return emptyList()
        val all = allWallets()
        val first = YearMonth.from(today())
        val months = (0..SPLIT_MONTHS).map(first::plusMonths)
        val categories = months.flatMap { all.plans.lines(PlanKey.ALL, it) }.filter { it.allocated > 0 }.map { com.arthurrios.finova.domain.wallet.WalletMath.category(it.categoryKey, false) }.distinct()
        return (listOf<TransactionCategory?>(null) + categories).filter { it != except.category }.mapNotNull { category ->
            val figures = months.associateWith { splitFigures(all, it, category, false) }
            fun follows(month: YearMonth) = figures.getValue(month).let { f -> f.typed > 0 && SplitForm.opening(all.main, f.typed, f.parts, old).choice == WalletSplit.current(old, f.parts.flatMap { it.ids }) }
            val changes = mutableListOf<AllWalletsPlanWriter.Change>()
            for ((i, month) in months.withIndex()) {
                if (!follows(month)) continue
                val f = figures.getValue(month)
                val filled = SplitForm.opening(all.main, f.typed, f.parts, new).choosing(new)
                val later = months.drop(i + 1)
                // One repeating change when every later month is the same amount: else month by month.
                val repeat = (if (category == null) PlanRepeat.every(1, month) else writer.repeatOf(PlanKey.ALL, category, month))
                    ?.takeIf { it is PlanRepeat.From && later.all { m -> figures.getValue(m).let { g -> g.typed == 0L && g.parts.all { p -> p.amount == 0L } || g.typed == f.typed && follows(m) } } }
                val before = f.parts.associate { it.key to it.amount }
                changes += AllWalletsPlanWriter.Change(month, category, filled.parts.associate { it.key to it.amount }, repeat ?: PlanRepeat.Once, before, repeat)
                if (repeat != null) break
            }
            changes.takeIf { it.isNotEmpty() }
        }
    }

    /** Saves the form. [every]: the split new amounts start with from now on, when it changed. */
    fun saveSplit(
        opening: SplitOpening, form: SplitForm, repeat: PlanRepeat, category: TransactionCategory?, every: WalletSplit?,
        earlier: List<AllWalletsPlanWriter.Change>, onDone: (Throwable?) -> Unit,
    ) {
        val amounts = form.amounts.toMutableMap()
        // A total nobody typed isn't saved: parts above an old one only show it at their sum.
        form.totalKey?.let { if (form.typed == opening.form.typed) amounts[it] = opening.before[it] ?: 0 }
        viewModelScope.launch {
            val error = runCatching {
                planWriter!!.save(listOf(AllWalletsPlanWriter.Change(opening.month, category, amounts, repeat, opening.before, opening.repeat)) + earlier)
                if (every != null) accounts?.setSplit(groupId, every)
            }.exceptionOrNull()
            if (error == null) runCatching { afterWrite() }
            onDone(error)
        }
    }

    /** A category's month in every account, for its sheet. */
    /** Where each account (Main or a wallet's uuid) stands in the split form, so it keeps its color everywhere. */
    suspend fun partOrder(month: YearMonth, category: TransactionCategory): Map<String, Int> =
        allWallets().formParts(month, category, mainMonths.month(month))
            .flatMapIndexed { i, part -> (part.wallets.map { it.uuid } + part.key).map { it to i } }.toMap()

    suspend fun categoryLine(month: YearMonth, category: TransactionCategory, view: String? = null): AllWallets.Line? =
        allWallets(view).month(month, mainMonths::month).lines.firstOrNull { it.category == category }

    fun setLeftOut(out: Set<String>) { viewModelScope.launch { accounts?.setLeftOut(groupId, out) } }

    /** "Adjust balance" on a wallet's card: one adjustment entry today for the difference. */
    fun adjustBalance(walletUuid: String, realBalance: Long, appBalance: Long) {
        val diff = realBalance - appBalance
        if (diff == 0L) return
        write({ addEntry(walletUuid, com.arthurrios.finova.domain.wallet.WalletEntryKind.Adjustment, diff, today(), null, null) })
    }

    /** Deletes a dashboard row: a transfer with both legs, a series with the chosen scope, else the entry. */
    fun deleteRow(entry: WalletEntry, option: com.arthurrios.finova.domain.series.SeriesDeleteOption) {
        write({
            val transfer = entry.transferUuid
            when {
                transfer != null -> deleteTransfer(transfer)
                entry.series != null -> deleteSeries(entry.uuid, option)
                else -> deleteEntry(entry.uuid)
            }
        })
    }

    /** The bank the main account is, for someone with one wallet per bank. It is the person's own: a group's has none. */
    val canNameMain: Boolean get() = accounts != null && groupId == null
    fun nameMain(name: String) { viewModelScope.launch { accounts?.setMainName(name) } }

    /** A new income or expense that goes to a wallet, from the form every new transaction uses. [onDone]: see [write]. */
    fun addEntry(walletUuid: String, request: com.arthurrios.finova.ui.addtransaction.AddTransactionRequest, onDone: (Throwable?) -> Unit) = write({
        val draft = request.draft
        val isIncome = draft.type == com.arthurrios.finova.domain.model.TransactionType.Income
        val kind = if (isIncome) com.arthurrios.finova.domain.wallet.WalletEntryKind.Income else com.arthurrios.finova.domain.wallet.WalletEntryKind.Expense
        val currency = wallet(walletUuid)?.currency ?: throw com.arthurrios.finova.domain.wallet.WalletException(com.arthurrios.finova.domain.wallet.WalletException.Reason.NotFound)
        // An income keeps its value in the main currency on the day received (history and the ≈ total only).
        val quote = fx.cachedLatest(currency).takeIf { isIncome && request.mode != com.arthurrios.finova.ui.addtransaction.AddMode.Installments }
        val rate = quote?.rateMicros
        val counter = rate?.let { com.arthurrios.finova.domain.fx.FxConversion.convert(draft.amount, currency, it, mainCurrency) }
        val exact = draft.rule == com.arthurrios.finova.domain.model.BusinessDayRule.Exact
        val series = WalletService.SeriesDraft(walletUuid, kind, draft.amount, draft.date, draft.rule, draft.title, draft.category.key, rate, counter)
        when (request.mode) {
            com.arthurrios.finova.ui.addtransaction.AddMode.Normal -> addEntry(
                walletUuid, kind, draft.amount, com.arthurrios.finova.domain.time.BusinessDayAdjuster.adjust(draft.date, draft.rule),
                draft.title, draft.category.key, rate, counter,
                businessDayRule = draft.rule.takeUnless { exact }, unadjustedDate = draft.date.takeUnless { exact },
            )
            com.arthurrios.finova.ui.addtransaction.AddMode.Recurring -> addRecurring(series)
            com.arthurrios.finova.ui.addtransaction.AddMode.Installments -> addInstallments(series, request.installments)
        }
    }, onDone)

    /** The wallets a new transaction can go to. */
    suspend fun entryWallets() = com.arthurrios.finova.domain.wallet.EntryWallet.options(service.mainCurrency, service.wallets())

    /** What the form's wallet starts with while [openAccount] is on Home. */
    suspend fun startWallet(options: List<com.arthurrios.finova.domain.wallet.EntryWalletOption>, openAccount: String?): String {
        val view = openAccount?.let(com.arthurrios.finova.domain.wallet.PlanKey::viewUuid)
        return com.arthurrios.finova.domain.wallet.EntryWallet.start(
            options, openAccount, view?.let { uuid -> views().firstOrNull { it.uuid == uuid }?.accounts }, accounts?.usedLast(groupId),
        )
    }

    /** Where the last new transaction went, for the next form opened from "All wallets" or a view. */
    fun wasUsed(account: String) { accounts?.setUsedLast(groupId, account) }

    /**
     * The accounts the dashboard switcher lists, in the menu's order: "All wallets"; each of the person's
     * views with its accounts inside; what counts in "All wallets" and is in no view; what was left out.
     */
    suspend fun switcherAccounts(): List<SwitcherAccount> {
        val day = today()
        val main = SwitcherAccount(null, service.mainCurrency, null, LedgerCalculator.balanceOn(mainRows, mainOffset, day))
        if (service.wallets().isEmpty()) return listOf(main)
        val all = allWallets()
        val total = all.balance(main.balance, day)
        val each = mutableListOf(main.copy(isOut = !all.showsMain))
        for (group in service.balancesByCurrency(day)) for (w in group.wallets) {
            each += SwitcherAccount(w.uuid, w.currency, w.name, service.balance(w.uuid, day), isOut = !all.shows(w))
        }
        val items = mutableListOf(SwitcherAccount(AllWallets.ACCOUNT_ID, service.mainCurrency, null, total.minor, shown(all, total)))
        val viewed = mutableSetOf<String>()
        for (view in views()) {
            val sum = added(view).let { it to it.balance(main.balance, day) }
            items += SwitcherAccount(view.key, service.mainCurrency, view.name, sum.second.minor, shown(sum.first, sum.second), view = view, step = 1)
            items += each.filter { (it.walletUuid ?: AllWallets.MAIN) in view.accounts }.map { it.copy(isOut = false, step = 2) }
            viewed += view.accounts
        }
        val rest = each.filter { (it.walletUuid ?: AllWallets.MAIN) !in viewed }
        return items + rest.filter { !it.isOut }.map { it.copy(step = 1) } + rest.filter { it.isOut }
    }

    companion object {
        /** Wallet rows on the dashboard use ids from here down, clear of every real (positive) id. */
        const val WALLET_ROW_ID_BASE = -1_000_000_000L

        /** The slider's right end: the end of the 12th month ahead. */
        const val MAX_AHEAD_MONTHS = 12

        /** How far ahead amounts set before are read, to split them too. */
        const val SPLIT_MONTHS = 12L
    }
}
