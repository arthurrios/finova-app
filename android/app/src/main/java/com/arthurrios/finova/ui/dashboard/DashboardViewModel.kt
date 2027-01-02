package com.arthurrios.finova.ui.dashboard

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.CardRepository
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.domain.time.SeriesMonths
import com.arthurrios.finova.ui.family.limited
import com.arthurrios.finova.ui.addtransaction.AddMode
import com.arthurrios.finova.ui.addtransaction.AddTransactionRequest
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.YearMonth

/**
 * Port of DashboardViewModel.swift. The database streams are combined into month pages every time
 * something changes, so there is no cache to invalidate (iOS keeps a 60-second one).
 */
class DashboardViewModel(
    private val repository: FinanceRepository,
    private val settings: UserSettingsStore,
    private val cardRepository: CardRepository,
    private val allocationRepository: AllocationRepository,
    private val tagRepository: com.arthurrios.finova.data.repo.TagRepository? = null,
    private val today: () -> LocalDate = LocalDate::now,
    /** Foreign-currency income: the lock pass and the "rate updated" hint. */
    private val fx: com.arthurrios.finova.data.fx.ForeignCurrencyService? = null,
    /** Keeps "budget follows income" months in step with income after every change. */
    private val followIncome: com.arthurrios.finova.data.BudgetFollowsIncomeService? = null,
    /** Saves an income's parts in wallets ("Split across wallets"). */
    private val wallets: com.arthurrios.finova.domain.wallet.WalletService? = null,
    /** The group's part on a limited person's phone; null for everyone who sees it all. */
    family: kotlinx.coroutines.flow.Flow<com.arthurrios.finova.domain.groups.FamilySpace?> = kotlinx.coroutines.flow.flowOf(null),
) : ViewModel(), DashboardActions {

    /** "Rate updated: US$ 1 = R$ 5,7651", at most once an hour. */
    val rateHints: kotlinx.coroutines.flow.Flow<com.arthurrios.finova.domain.fx.FxQuote> =
        fx?.rateHints ?: kotlinx.coroutines.flow.emptyFlow()

    private val selectedMonth = MutableStateFlow(SeriesMonths.todayIndex())
    private val valuesHidden = MutableStateFlow(settings.hideValues)
    private val showsDailyChart = MutableStateFlow(settings.showsDailyChart)

    // Kept for the day slider, which asks for balances as the user drags.
    private var latestRows: List<Transaction> = emptyList()
    private var latestOffset: Long = 0
    private var latestAllocations: List<AllocationRow> = emptyList()

    private data class Inputs(
        val budgets: List<com.arthurrios.finova.domain.model.Budget>,
        val offset: Long,
        val cards: List<com.arthurrios.finova.domain.model.CreditCard>,
        val allocations: List<AllocationRow>,
        val statements: List<com.arthurrios.finova.domain.model.CreditCardStatement>,
    )

    val state: StateFlow<DashboardUiState> = combine(
        repository.ledgerRows,
        combine(repository.budgets, repository.balanceOffset, cardRepository.activeCards, allocationRepository.all, repository.statements, ::Inputs),
        selectedMonth,
        combine(valuesHidden, showsDailyChart, family, ::Triple),
        tagRepository?.book ?: kotlinx.coroutines.flow.flowOf(com.arthurrios.finova.domain.tags.AllocationTagBook()),
    ) { rows, (budgets, offset, cards, allocations, statements), selected, (hidden, chart, part), tagBook ->
        // Allocation spending counts stored rows only, never the synthetic statement rows.
        val stored = rows.filterNot { it.isCreditCardStatement }
        latestRows = rows
        latestOffset = offset
        latestAllocations = allocations
        // The whole group may still be on this phone: nothing of it shows until this person's part is here.
        if (part?.hasArrived == false) {
            return@combine DashboardUiState(
                userName = shownName(), currencyCode = settings.currencyCode,
                valuesHidden = hidden, selectedMonth = selected, isLoading = false, family = part,
            )
        }
        val day = today()
        val thisMonth = YearMonth.from(day)
        val months = SeriesMonths.carouselMonths(thisMonth)
        val summaries = LedgerCalculator.monthlySummaries(rows, budgets, offset, months, day)
        // A card purchase shows once, on its purchase day, at full value (MonthList).
        // A split income shows once, with only the part that stayed; its wallet legs are not rows
        // (iOS rule). The balance above still reads every stored row.
        val splitSent = wallets?.splitTotals().orEmpty()
        val shown = wallets?.let { com.arthurrios.finova.domain.wallet.SplitRows.listed(rows, it.splitLegTransactionIds(), splitSent) } ?: rows
        val listed = com.arthurrios.finova.domain.ledger.MonthList.listed(shown)
            .sortedWith(compareByDescending<Transaction> { it.date }.thenByDescending { it.id })
            .map { tx -> tx.toRowUi().let { if (tx.id in splitSent) it.copy(isSplit = true) else it } }
        val byMonth = listed.groupBy { YearMonth.from(it.date) }
        // One table for every open month, the one the budget history reads.
        val commitments = Allocations.balanceCommitments(allocations, stored, statements, Allocations.statementsDue(rows), thisMonth, months.last())
        DashboardUiState(
            // iOS falls back to "User" when it has no name.
            userName = shownName(),
            currencyCode = settings.currencyCode,
            defaultBusinessDayRule = settings.defaultBusinessDayRule,
            valuesHidden = hidden,
            showsDailyChart = chart,
            months = summaries.map { summary ->
                MonthPageUi(
                    month = summary.month,
                    isCurrentMonth = summary.month == thisMonth,
                    isPastMonth = summary.month < thisMonth,
                    usedValue = summary.usedValue,
                    budgetLimit = summary.budgetLimit,
                    finalBalance = summary.finalBalance,
                    currentBalance = summary.currentBalance,
                    allocations = Allocations.withUsage(allocations, stored, summary.month).sortedByDescending { it.allocated },
                    unallocated = Allocations.unallocatedSummary(allocations, stored, budgets, summary.month),
                    offPlan = Allocations.unallocatedSpending(allocations, stored, summary.month),
                    deferredCardSpending = commitments[summary.month]?.outstandingCard
                        ?: Allocations.deferredCardSpending(stored, statements, summary.month),
                    reservedPlan = commitments[summary.month]?.reservedPlan,
                    commitment = commitments[summary.month],
                    unplanned = if (summary.month < thisMonth) emptyList()
                    else com.arthurrios.finova.domain.allocation.AllocationDrafts.missing(allocations, stored, summary.month, today()),
                    transactions = byMonth[summary.month].orEmpty(),
                ).let { page -> if (part == null) page else page.limited(part.view(page.month), part.card(page.month)) }
            },
            everyRow = listed,
            selectedMonth = selected,
            isLoading = false,
            cards = cards,
            allocationRows = allocations,
            tagBook = tagBook,
            family = part,
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), DashboardUiState(userName = shownName(), selectedMonth = SeriesMonths.todayIndex()))

    /** iOS falls back to "User" when it has no name. Known before any data, so the greeting never waits. */
    private fun shownName(): String = settings.currentUserName()?.takeIf { it.isNotBlank() } ?: "User"

    init {
        // iOS fills in recurring months after every dashboard load; once per open is enough here,
        // since new series generate their months when they are created.
        viewModelScope.launch {
            // In a family group these passes run only where the group's rules allow them; a refusal
            // there is not an error (another member's phone makes the rows).
            runCatching { repository.materializeRecurring(today()) }
                .onFailure { if (it !is com.arthurrios.finova.data.db.GroupWriteDenied) throw it }
            // iOS also tops up repeating allocations after every dashboard load.
            runCatching { allocationRepository.materializeAll(today()) }
                .onFailure { if (it !is com.arthurrios.finova.data.db.GroupWriteDenied) throw it }
            fx?.refreshAtOpen()
        }
        // Every add, edit, delete, recurring top-up and rate move changes the stored rows; the
        // months that follow income take their new budget from them (a no-op when it is off).
        // In a family group too, as on iOS: the switch is the user's, the linked months are the group's.
        followIncome?.let { service ->
            service.reload()
            viewModelScope.launch {
                repository.transactions.collect { service.recompute(repository, today()) }
            }
        }
    }

    override fun onSelectMonth(index: Int) {
        selectedMonth.value = index
    }

    override fun balanceForDay(page: MonthPageUi, day: Int): Long = page.family?.balance(day) ?:
        LedgerCalculator.balanceOn(latestRows, latestOffset, page.month.atDay(day.coerceIn(1, page.month.lengthOfMonth())))

    override fun dailyBalances(page: MonthPageUi): List<Long> = page.family?.card?.dayBalances ?:
        LedgerCalculator.dailyBalances(latestRows, latestOffset, page.month)

    override fun onToggleDailyChart() {
        val shows = !showsDailyChart.value
        settings.showsDailyChart = shows
        showsDailyChart.value = shows
    }

    override fun currentBalanceToday(): Long = LedgerCalculator.balanceOn(latestRows, latestOffset, today())

    /** Port of AdjustBalanceModalViewController.didTapConfirm: the gap goes into the offset. */
    override fun onConfirmAdjustBalance(realBalance: Long, appBalance: Long) {
        val newOffset = realBalance - appBalance + latestOffset
        viewModelScope.launch { repository.setBalanceOffset(newOffset) }
    }

    override fun onToggleValues() {
        val hidden = !valuesHidden.value
        settings.hideValues = hidden
        valuesHidden.value = hidden
    }

    /** Port of AddTransactionModalViewModel's add paths (no card yet). */
    override fun onSaveTransaction(request: AddTransactionRequest) {
        val draft = request.draft
        viewModelScope.launch {
            when (request.mode) {
                AddMode.Normal -> {
                    val date = BusinessDayAdjuster.adjust(draft.date, draft.rule)
                    val id = repository.add(
                        Transaction(
                            title = draft.title,
                            category = draft.category,
                            type = draft.type,
                            amount = draft.amount,
                            date = date,
                            // A one-off counts in the month it actually lands in.
                            budgetMonth = YearMonth.from(date),
                            businessDayRule = draft.rule,
                            unadjustedDate = draft.date,
                            creditCardId = draft.creditCardId,
                            foreign = draft.foreign,
                        )
                    )
                    val parts = request.split
                    if (parts != null && parts.isNotEmpty() && draft.type == com.arthurrios.finova.domain.model.TransactionType.Income) {
                        runCatching { wallets?.saveSplit(id, parts) { fx?.cachedLatestMicros(it) } }
                            .onFailure { android.util.Log.w("Wallet", "Split parts not saved", it) }
                    }
                }
                AddMode.Recurring -> {
                    // The series' first month is its parent row; the parts go to every month made.
                    // Its own days, interval or end: the rows carry a rule. A plain monthly repeat stays as it was.
                    val pattern = request.repeat?.takeUnless { it.isPlainMonthly(draft.date) }
                    val parentId = if (pattern == null) repository.addRecurring(draft, today())
                    else try {
                        repository.addRepeat(draft, pattern, today())
                    } catch (e: com.arthurrios.finova.domain.series.RepeatHasNoDates) {
                        return@launch // The form asks for a date that fits before it saves.
                    }
                    saveSeriesSplit(parentId, request)
                    request.allocation?.let { allocationRepository.saveRepeat(it, today()) }
                }
                AddMode.Installments -> {
                    // The parent is hidden (amount 0): the parts go on the first installment and every
                    // other one.
                    val parentId = repository.addInstallments(draft, request.installments)
                    saveSeriesSplit(repository.firstInstallmentId(parentId), request)
                    request.allocation?.let { allocationRepository.saveRepeat(it, today()) }
                }
            }
            // A foreign income dated today or earlier locks right away, not at the next launch.
            if (draft.foreign != null) fx?.refresh()
            // Open the month the new transaction lands in, as iOS scrolls the carousel there.
            val index = SeriesMonths.carouselMonths(YearMonth.from(today())).indexOf(YearMonth.from(draft.date))
            if (index >= 0) selectedMonth.value = index
        }
    }

    /** A new repeating or installment income split across wallets: every month gets the parts, or none does. */
    private suspend fun saveSeriesSplit(firstMonthId: Long?, request: AddTransactionRequest) {
        val parts = request.split
        if (parts.isNullOrEmpty() || request.draft.type != com.arthurrios.finova.domain.model.TransactionType.Income) return
        com.arthurrios.finova.ui.wallets.SeriesSplitFailures.saveForNewSeries(
            firstMonthId, log = { android.util.Log.w("Wallet", "Series split not saved", it) },
        ) { id ->
            val wallets = wallets ?: error("No wallet service")
            wallets.applySplitToSeries(
                id, parts, futureOnly = false, cachedRate = { fx?.cachedLatestMicros(it) },
                dayRate = { currency, day -> fx?.cachedClose(currency, day.toString())?.rateMicros },
            )
        }
    }

    override fun createTag(name: String): String? = tagRepository?.create(name)?.id

    override fun spendHistories(page: MonthPageUi) =
        com.arthurrios.finova.domain.allocation.CategorySpendHistory.of(
            page.allocations.map { it.category }, page.month, latestAllocations, latestRows, YearMonth.from(today()),
        )

    override fun createAllocation(
        category: com.arthurrios.finova.domain.model.TransactionCategory, amount: Long, month: YearMonth,
        repeating: Boolean, endMonth: YearMonth?, overwrite: Boolean, conflicting: List<Long>,
    ) {
        viewModelScope.launch {
            if (conflicting.isNotEmpty()) allocationRepository.deleteEach(conflicting)
            allocationRepository.create(category, amount, month, repeating, endMonth, today())
        }
    }

    override fun editAllocation(id: Long, amount: Long, scope: com.arthurrios.finova.domain.allocation.AllocationEditScope, through: YearMonth?) {
        viewModelScope.launch { allocationRepository.edit(id, amount, scope, through) }
    }

    override suspend fun previewRepeat(request: com.arthurrios.finova.domain.allocation.AllocationRepeatRequest) =
        allocationRepository.previewRepeat(request, today())

    override fun saveRepeat(request: com.arthurrios.finova.domain.allocation.AllocationRepeatRequest) {
        viewModelScope.launch { allocationRepository.saveRepeat(request, today()) }
    }

    override fun onDeleteTransaction(row: TransactionRowUi, option: SeriesDeleteOption) {
        viewModelScope.launch { repository.delete(row.id, option) }
    }

    override fun checkSplit(id: Long, onResult: (Boolean) -> Unit) {
        val service = wallets ?: return onResult(false)
        viewModelScope.launch { onResult(service.splitEntries(id).isNotEmpty()) }
    }

    override fun onDeleteSplitIncome(row: TransactionRowUi, option: SeriesDeleteOption, deleteParts: Boolean) {
        viewModelScope.launch {
            runCatching { wallets?.releaseSplit(row.id, deleteParts) }
            repository.delete(row.id, option)
        }
    }
}
