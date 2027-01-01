package com.arthurrios.finova.ui.wallets

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.fx.ForeignCurrencyService
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.dashboard.icon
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
data class SwitcherAccount(val walletUuid: String?, val currency: String, val name: String?, val balance: Long)

/** A wallet's month as the dashboard shows it. [entries] maps each row id to its entry. */
data class WalletDashboardPage(
    val wallet: Wallet,
    val page: com.arthurrios.finova.ui.dashboard.MonthPageUi,
    val daily: List<Long>,
    val entries: Map<Long, WalletEntry>,
    /** What closed months say about each planned category, for "How this is worked out". */
    val histories: Map<com.arthurrios.finova.domain.model.TransactionCategory, com.arthurrios.finova.domain.allocation.CategorySpendHistory> = emptyMap(),
)

data class WalletAccountUi(
    val wallet: Wallet,
    val balance: Long,
    val approxInMain: Long?,
    val entries: List<WalletEntry>,
    val month: YearMonth,
    val used: Long,
    val budget: Long?,
    val followsPercent: Int?,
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
) : ViewModel() {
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

    init {
        viewModelScope.launch {
            combine(service.changes, repository.ledgerRows, repository.balanceOffset, fx.quotesVersion) { _, rows, offset, _ -> rows to offset }
                .collect { (rows, offset) ->
                    mainRows = rows
                    mainOffset = offset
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
        val follow = service.followSettings(wallet.currency)
        _account.value = WalletAccountUi(
            wallet = wallet,
            balance = balance,
            approxInMain = fx.cachedLatest(wallet.currency)?.takeIf { wallet.currency != service.mainCurrency }?.let { FxConversion.convert(balance, wallet.currency, it.rateMicros, service.mainCurrency) },
            entries = service.entries(uuid),
            month = month,
            used = service.usedTotal(wallet.currency, month),
            budget = service.budgetAmount(wallet.currency, month),
            followsPercent = follow.percent.takeIf { follow.isEnabled },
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
        val monthEntries = service.entries(walletUuid).filter { it.monthAnchor == month }
        val ids = monthEntries.mapIndexed { i, e -> (WALLET_ROW_ID_BASE - i) to e }.toMap()
        val rows = ids.map { (id, e) ->
            val isIncome = e.signedAmount >= 0
            // A part of a split income shows as that income: its title and category (iOS title(of:)).
            val splitRow = e.splitOfTransactionId?.let { service.splitIncome(it)?.second }
            val category = splitRow?.category ?: WalletText.category(e.category, isIncome)
            val series = e.series
            com.arthurrios.finova.ui.dashboard.TransactionRowUi(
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
            )
        }
        val daily = (1..month.lengthOfMonth()).map { service.balance(walletUuid, month.atDay(it)) }
        val budget = service.budgetAmount(wallet.currency, month)
        val plan = WalletBudgetFace.of(month, service.categoryLines(wallet.currency, month), budget)
        val history = com.arthurrios.finova.domain.wallet.WalletBudgetHistory(wallet.currency, service)
        val commitment = history.commitments(day, month)[month]
        val page = com.arthurrios.finova.ui.dashboard.MonthPageUi(
            month = month,
            isCurrentMonth = month == current,
            isPastMonth = month < current,
            usedValue = service.usedTotal(wallet.currency, month),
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
        )
        return WalletDashboardPage(wallet, page, daily, ids, history.spendHistories(month, day))
    }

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

    /** The accounts the dashboard switcher lists: the main balance, then each wallet by currency. Balances today. */
    suspend fun switcherAccounts(): List<SwitcherAccount> {
        val day = today()
        val items = mutableListOf(SwitcherAccount(null, service.mainCurrency, null, LedgerCalculator.balanceOn(mainRows, mainOffset, day)))
        for (group in service.balancesByCurrency(day)) for (w in group.wallets) {
            items += SwitcherAccount(w.uuid, w.currency, w.name, service.balance(w.uuid, day))
        }
        return items
    }

    companion object {
        /** Wallet rows on the dashboard use ids from here down, clear of every real (positive) id. */
        const val WALLET_ROW_ID_BASE = -1_000_000_000L

        /** The slider's right end: the end of the 12th month ahead. */
        const val MAX_AHEAD_MONTHS = 12
    }
}
