package com.arthurrios.finova.ui.budgetstab

import android.content.SharedPreferences
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.fx.ForeignCurrencyService
import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.history.BudgetHistory
import com.arthurrios.finova.domain.history.BudgetHistoryReader
import com.arthurrios.finova.domain.wallet.AllCurrenciesBudgetSummary
import com.arthurrios.finova.domain.wallet.AllCurrenciesMonth
import com.arthurrios.finova.domain.wallet.CurrencyBudgetHistory
import com.arthurrios.finova.domain.wallet.RateBook
import com.arthurrios.finova.domain.wallet.WalletBudgetHistory
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.history.HistorySpan
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.LocalDate
import java.time.YearMonth

/** "All", or one currency (the main one or a wallet's). Port of AccountSwitcher.BudgetItem. */
sealed interface BudgetItem {
    data object All : BudgetItem
    data class Currency(val code: String) : BudgetItem

    val storageValue: String get() = when (this) {
        All -> "all"
        is Currency -> "currency:$code"
    }

    companion object {
        fun of(value: String?): BudgetItem? = when {
            value == "all" -> All
            value?.startsWith("currency:") == true -> Currency(value.removePrefix("currency:"))
            else -> null
        }
    }
}

data class BudgetsTabUiState(
    val isLoaded: Boolean = false,
    val mainCurrency: String = "BRL",
    val items: List<BudgetItem> = emptyList(),
    val selected: BudgetItem = BudgetItem.All,
    val summary: AllCurrenciesBudgetSummary = AllCurrenciesBudgetSummary.Empty,
    val span: HistorySpan = HistorySpan.SixMonths,
    val selectedMonth: YearMonth = YearMonth.now(),
    val hidden: Boolean = false,
    /** Today's rate per foreign currency, for the rate lines under the chart. */
    val todayRates: Map<String, Long> = emptyMap(),
    /** Wallets with a budget of their own, by plan key. */
    val ownPlans: Map<String, com.arthurrios.finova.domain.wallet.Wallet> = emptyMap(),
    /** The plans in the wallets' order, as the split form shows them. */
    val planOrder: List<String> = emptyList(),
) {
    /** The currency an item's money is in. */
    fun currency(code: String): String = ownPlans[code]?.currency ?: com.arthurrios.finova.domain.wallet.BudgetKey.currency(code)

    /** The past bars on screen: the chosen span, minus leading months with nothing in them. */
    val pastMonths: List<AllCurrenciesMonth>
        get() = summary.pastMonths.takeLast(span.months).dropWhile { it.segments.isEmpty() && !it.isCurrent }

    /** The projected bars. Empty when no month ahead has anything. */
    val forecastMonths: List<AllCurrenciesMonth>
        get() = summary.forecastMonths.takeIf { months -> months.any { it.segments.isNotEmpty() } }.orEmpty()

    val visibleMonths: List<AllCurrenciesMonth> get() = pastMonths + forecastMonths

    val month: AllCurrenciesMonth? get() = visibleMonths.firstOrNull { it.month == selectedMonth } ?: pastMonths.lastOrNull()

    val offersLongerRange: Boolean
        get() = summary.pastMonths.takeLast(HistorySpan.TwelveMonths.months).dropWhile { it.segments.isEmpty() && !it.isCurrent }.size > HistorySpan.SixMonths.months

    /** Some past month on screen is converted at today's rate, waiting for its close. */
    val hasStandInRates: Boolean
        get() = pastMonths.any { m -> m.segments.any { it.rate.source == RateBook.Source.TodayForPast } }

    /** The same colours as in the split form: main first, the plans in the wallets' order, then the rest. */
    fun colorIndex(currency: String): Int =
        if (currency == summary.mainCurrency) 0 else (planOrder + summary.currencies.filter { it != summary.mainCurrency && it !in planOrder }).indexOf(currency) + 1
}

/**
 * The Budgets tab (2.0): "All" with every currency on one chart in the main currency, and one
 * history per currency. Port of BudgetsTabViewController + AllCurrenciesBudgetViewModel +
 * AllCurrenciesBudgetLoader.
 */
class BudgetsTabViewModel(
    val wallets: WalletService,
    private val repository: FinanceRepository,
    private val allocations: AllocationRepository,
    private val fx: ForeignCurrencyService,
    private val settings: UserSettingsStore,
    private val prefs: SharedPreferences,
    private val uid: String,
    private val today: () -> LocalDate = LocalDate::now,
    /**
     * Subscriptions (2.0): "All currencies" is Plus. Called with true when the user taps it; returns
     * whether it may open (it shows the paywall when not). Called with false only to ask.
     */
    private val allCurrencies: (userTapped: Boolean) -> Boolean = { true },
) : ViewModel() {
    private val _state = MutableStateFlow(BudgetsTabUiState(mainCurrency = settings.currencyCode, hidden = settings.hideValues))
    val state: StateFlow<BudgetsTabUiState> = _state

    private var mainHistory: CurrencyBudgetHistory? = null
    private var totals: Map<YearMonth, Long> = emptyMap()
    private var histories: List<CurrencyBudgetHistory> = emptyList()
    private var refresh: Job? = null
    private val selectionKey get() = "budgetsTab.selected.$uid"

    init {
        viewModelScope.launch {
            combine(repository.ledgerRows, repository.budgets, repository.balanceOffset, allocations.all, repository.statements) { rows, budgets, offset, allocationRows, statements ->
                val now = today()
                CurrencyBudgetHistory(
                    settings.currencyCode,
                    BudgetHistoryReader.read(rows, budgets, offset, allocationRows, now),
                    BudgetHistoryReader.forecast(rows, budgets, offset, allocationRows, statements, now),
                )
            }.combine(wallets.changes) { main, _ -> main }.collect { main ->
                mainHistory = main
                load()
            }
        }
    }

    /** Main first, then the wallet currencies A→Z. */
    private suspend fun load() {
        val main = mainHistory ?: return
        val now = today()
        // Many reads of the database: not on the main thread.
        val (own, codes, order) = withContext(Dispatchers.Default) { readPlans(main, now) }
        val items = if (codes.isEmpty()) listOf<BudgetItem>(BudgetItem.Currency(main.currency))
        else listOf(BudgetItem.All, BudgetItem.Currency(main.currency)) + codes.map { BudgetItem.Currency(it) }
        val saved = BudgetItem.of(prefs.getString(selectionKey, null)) ?: BudgetItem.All
        var selected = if (saved in items) saved else items.first()
        // Free opens on the main currency; "All currencies" is Plus.
        if (selected == BudgetItem.All && !allCurrencies(false)) selected = BudgetItem.Currency(main.currency)
        val cached = cachedRates()
        _state.update { it.copy(ownPlans = own, planOrder = order) }
        apply(cached, items, selected)
        refresh?.cancel()
        refresh = viewModelScope.launch {
            val fresh = refreshedRates(cached)
            if (fresh != cached) apply(fresh, items, selected = _state.value.selected)
        }
    }

    /** Reads every budget's history and the totals. Returns the wallets with a plan of their own, the other budgets, and the plans in the wallets' order. */
    private suspend fun readPlans(main: CurrencyBudgetHistory, now: LocalDate): Triple<Map<String, com.arthurrios.finova.domain.wallet.Wallet>, List<String>, List<String>> {
        val since = YearMonth.from(now).minusMonths(BudgetHistory.MINIMUM_WINDOW_MONTHS - 1L)
        val own = wallets.ownPlans()
        val codes = wallets.budgetCurrencies(since) + own.keys
        histories = listOf(main) + codes.map { code ->
            // A key may be the main-currency wallets ("BRL+wallets"): their money is in BRL.
            val currency = own[code]?.currency ?: com.arthurrios.finova.domain.wallet.BudgetKey.currency(code)
            val reader = WalletBudgetHistory(if (code in own) code else currency, wallets)
            CurrencyBudgetHistory(currency, reader.history(now), reader.forecast(now), key = code.takeIf { it != currency })
        }
        val open = YearMonth.from(now)
        totals = (-(BudgetHistory.MAXIMUM_WINDOW_MONTHS - 1L)..com.arthurrios.finova.domain.history.BudgetForecast.MONTHS_AHEAD.toLong()).map(open::plusMonths)
            .mapNotNull { month -> wallets.budgetAmount(com.arthurrios.finova.domain.wallet.PlanKey.ALL, month)?.takeIf { it > 0 }?.let { month to it } }.toMap()
        val plans = wallets.plans()
        return Triple(own, codes, plans.wallets.filter { !it.isArchived }.map { plans.keyOf(it, open) }.distinct())
    }

    private fun apply(rates: RateBook, items: List<BudgetItem>, selected: BudgetItem) {
        val summary = AllCurrenciesBudgetSummary.of(histories, rates, settings.currencyCode, totals)
        _state.update { s ->
            val next = s.copy(
                isLoaded = true,
                mainCurrency = settings.currencyCode,
                items = items,
                selected = selected,
                summary = summary,
                todayRates = rates.today,
            )
            if (next.visibleMonths.any { it.month == next.selectedMonth }) next else next.copy(selectedMonth = summary.current)
        }
    }

    /** The rates already saved on the phone. Never the network. */
    private fun cachedRates(): RateBook {
        val main = settings.currencyCode
        val today = mutableMapOf<String, Long>()
        val closes = mutableMapOf<String, MutableMap<YearMonth, Long>>()
        for (item in histories) {
            if (item.currency == main) continue
            fx.cachedLatest(item.currency)?.let { today[item.currency] = it.rateMicros }
            for (month in pastMonthsWithFigures(item)) {
                fx.cachedClose(item.currency, RateBook.closeDay(month))?.let { closes.getOrPut(item.currency) { mutableMapOf() }[month] = it.rateMicros }
            }
        }
        return RateBook(main, YearMonth.from(today()), today, closes)
    }

    /** Downloads today's rate and every missing month close. Offline it returns what it has. */
    private suspend fun refreshedRates(book: RateBook): RateBook {
        val todayRates = book.today.toMutableMap()
        val closes = book.closes.mapValues { it.value.toMutableMap() }.toMutableMap()
        for (item in histories) {
            if (item.currency == book.mainCurrency) continue
            fx.latest(item.currency)?.let { todayRates[item.currency] = it.rateMicros }
            for (month in pastMonthsWithFigures(item)) {
                if (closes[item.currency]?.get(month) != null) continue
                fx.close(item.currency, RateBook.closeDay(month))?.let { closes.getOrPut(item.currency) { mutableMapOf() }[month] = it.rateMicros }
            }
        }
        return book.copy(today = todayRates, closes = closes)
    }

    /** Past months (before the open one) where the currency has a budget or spending. */
    private fun pastMonthsWithFigures(item: CurrencyBudgetHistory): List<YearMonth> {
        val current = YearMonth.from(today())
        return item.history.wholeMonth.months.filter { it.month < current && (it.planned > 0 || it.spent > 0) }.map { it.month }
    }

    fun show(item: BudgetItem, month: YearMonth? = null) {
        if (item !in _state.value.items) return
        if (item == BudgetItem.All && !allCurrencies(true)) return
        prefs.edit().putString(selectionKey, item.storageValue).apply()
        _state.update { s -> s.copy(selected = item, selectedMonth = month ?: s.selectedMonth) }
    }

    fun selectMonth(month: YearMonth) = _state.update { s ->
        if (s.visibleMonths.any { it.month == month }) s.copy(selectedMonth = month) else s
    }

    fun selectSpan(span: HistorySpan) = _state.update { s ->
        val next = s.copy(span = span)
        if (next.visibleMonths.any { it.month == next.selectedMonth }) next else next.copy(selectedMonth = s.summary.current)
    }

    fun toggleValues() {
        settings.hideValues = !settings.hideValues
        _state.update { it.copy(hidden = settings.hideValues) }
    }

    private val entryUuids = java.util.concurrent.ConcurrentHashMap<String, Map<Long, String>>()

    /** The wallet entry behind a (negative) row id of a wallet history. */
    fun entryUuid(currency: String, rowId: Long): String? = entryUuids[currency]?.get(rowId)

    /** A wallet currency's history, as the embedded history screen reads it. */
    fun walletSource(currency: String) = wallets.changes.let { changes ->
        kotlinx.coroutines.flow.flow {
            changes.collect {
                val reader = WalletBudgetHistory(currency, wallets)
                val now = today()
                val expenses = reader.expenses()
                entryUuids[currency] = reader.entryUuids
                emit(Triple(reader.history(now), reader.forecast(now), expenses))
            }
        }
    }
}
