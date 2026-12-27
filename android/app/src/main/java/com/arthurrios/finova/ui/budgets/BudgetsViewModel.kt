package com.arthurrios.finova.ui.budgets

import com.arthurrios.finova.domain.budget.BudgetRange
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.coachmarks.BudgetSuggestion
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.model.Budget
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.YearMonth

/** Port of BudgetsViewModel.swift plus the confirmations BudgetsViewController asks for. */
class BudgetsViewModel(
    /** The main account, or one wallet currency (2.0: a wallet's budgets use this same screen). */
    private val source: BudgetsSource,
    private val settings: UserSettingsStore,
    initialMonth: YearMonth?,
) : ViewModel() {

    constructor(
        repository: FinanceRepository,
        settings: UserSettingsStore,
        initialMonth: YearMonth?,
        /** "Budget follows income"; null in previews and tests. */
        followIncome: com.arthurrios.finova.data.BudgetFollowsIncomeService? = null,
    ) : this(
        // "Budget follows income" is a personal setting: never in a family group.
        MainBudgetsSource(repository, settings, followIncome?.takeIf { !repository.space.isGroup }), settings, initialMonth,
    )

    val followSettings: StateFlow<BudgetFollowsIncome.Settings> =
        source.followSettings.stateIn(viewModelScope, SharingStarted.Eagerly, source.currentFollow())

    /** Counted income per month, for each row's "80% of income" note. */
    val incomeByMonth: StateFlow<Map<YearMonth, Long>> = source.incomeByMonth
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyMap())

    init {
        viewModelScope.launch { source.start() }
    }

    /** Whether [month]'s budget is set from income right now. */
    fun follows(month: YearMonth): Boolean =
        BudgetFollowsIncome.follows(month, followSettings.value, incomeByMonth.value, YearMonth.now())

    fun enableFollow(includePastMonths: Boolean) {
        viewModelScope.launch { source.enableFollow(followSettings.value.percent, includePastMonths) }
    }

    fun disableFollow() = source.disableFollow()

    fun setFollowPercent(percent: Int) {
        viewModelScope.launch { source.setFollowPercent(percent) }
    }

    /** A fixed month inside the range follows income again. */
    fun rejoin(month: YearMonth) {
        viewModelScope.launch { source.optIn(month) }
    }

    /** A month opted out while the switch is on, inside its range: it can rejoin instead of being deleted. */
    fun isFixedInRange(month: YearMonth): Boolean {
        val s = followSettings.value
        return s.isEnabled && month >= (s.startMonth ?: YearMonth.now()) && month in s.optedOutMonths
    }

    /** A budget typed by hand keeps that month fixed: the switch and an earlier link let go of it. */
    private fun keepFixed(months: Collection<YearMonth>) = source.optOut(months)

    /**
     * Saves the months as typed. When the amount came from "Use this amount", the picked month
     * ([linkedMonth]) then stays linked to its income.
     */
    private fun write(months: List<YearMonth>, amount: Long, linkedMonth: YearMonth?) {
        keepFixed(months)
        viewModelScope.launch {
            if (months.size == 1) source.setBudget(months.single(), amount) else source.setBudgets(months, amount)
            if (linkedMonth != null && linkedMonth in months) source.link(linkedMonth)
        }
    }

    /** Newest month first, as the iOS table lists them. */
    val budgets: StateFlow<List<Budget>> = source.budgets
        .map { list -> list.sortedByDescending { it.month } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    val currencyCode: String get() = source.currencyCode

    private val _valuesHidden = MutableStateFlow(settings.hideValues)
    val valuesHidden: StateFlow<Boolean> = _valuesHidden.asStateFlow()

    /** Opening from a month's "Set budget" pre-fills that month. */
    val initialMonth: YearMonth? = initialMonth

    /** A save that would overwrite a month's budget, waiting for "Update". */
    private val _pendingOverwrite = MutableStateFlow<Budget?>(null)
    private var overwriteUsesIncome = false
    val pendingOverwrite: StateFlow<Budget?> = _pendingOverwrite.asStateFlow()

    /** Returns true when saved straight away (the form can clear). */
    fun save(month: YearMonth, amount: Long, usesIncome: Boolean = false): Boolean {
        if (budgets.value.any { it.month == month }) {
            overwriteUsesIncome = usesIncome
            _pendingOverwrite.value = Budget(month, amount)
            return false
        }
        write(listOf(month), amount, month.takeIf { usesIncome })
        return true
    }

    fun confirmOverwrite() {
        val budget = _pendingOverwrite.value ?: return
        _pendingOverwrite.value = null
        write(listOf(budget.month), budget.amount, budget.month.takeIf { overwriteUsesIncome })
    }

    fun cancelOverwrite() {
        _pendingOverwrite.value = null
    }

    /** A many-month save that meets months with a budget, waiting for "Replace" or "Keep". */
    data class PendingRange(val start: YearMonth, val end: YearMonth, val amount: Long, val existing: List<YearMonth>, val usesIncome: Boolean = false)

    private val _pendingRange = MutableStateFlow<PendingRange?>(null)
    val pendingRange: StateFlow<PendingRange?> = _pendingRange.asStateFlow()

    /**
     * Saves [amount] for every month from [start] through [end]. Returns true when saved straight
     * away (the form can clear); false when some months already have a budget and the user must
     * pick "Replace them" or "Keep existing" first.
     */
    fun saveRange(start: YearMonth, end: YearMonth, amount: Long, usesIncome: Boolean = false): Boolean {
        val existing = BudgetRange.existingIn(budgets.value.map { it.month }, start, end)
        if (existing.isNotEmpty()) {
            _pendingRange.value = PendingRange(start, end, amount, existing, usesIncome)
            return false
        }
        writeRange(start, end, amount, replaceExisting = true, usesIncome)
        return true
    }

    /**
     * Answers the conflict question: true replaces those months, false fills only the empty ones.
     * Takes the question itself: the dialog dismisses (clearing [pendingRange]) before it answers.
     */
    fun resolveRange(pending: PendingRange, replaceExisting: Boolean) {
        _pendingRange.value = null
        writeRange(pending.start, pending.end, pending.amount, replaceExisting, pending.usesIncome)
    }

    fun cancelRange() {
        _pendingRange.value = null
    }

    private fun writeRange(start: YearMonth, end: YearMonth, amount: Long, replaceExisting: Boolean, usesIncome: Boolean) {
        val months = BudgetRange.monthsToWrite(budgets.value.map { it.month }, start, end, replaceExisting)
        write(months, amount, start.takeIf { usesIncome })
    }

    // Adding months while the budget follows income: the amount is not typed (Arthur, 2026-12-11).

    /** An "Add" with the switch on that meets months with a different budget, waiting for an answer. */
    data class PendingFollow(val plan: BudgetFollowsIncome.AddPlan, val isRange: Boolean)

    private val _pendingFollow = MutableStateFlow<PendingFollow?>(null)
    val pendingFollow: StateFlow<PendingFollow?> = _pendingFollow.asStateFlow()

    /**
     * Saves income × percent from [start] through [end] (or [start] alone). Returns true when saved
     * straight away (the form can clear); false when the picked month has no income (nothing saved)
     * or when some months already hold a different budget and the user must answer first.
     */
    fun saveFollowingIncome(start: YearMonth, end: YearMonth?): Boolean {
        val months = if (end != null && end > start) BudgetRange.months(start, end) else listOf(start)
        val plan = BudgetFollowsIncome.addPlan(
            months, followSettings.value.percent, incomeByMonth.value, budgets.value.associate { it.month to it.amount },
        )
        if (!plan.firstMonthHasIncome) return false
        if (plan.conflicts.isNotEmpty()) {
            _pendingFollow.value = PendingFollow(plan, isRange = months.size > 1)
            return false
        }
        writeFollowing(plan, replaceExisting = true)
        return true
    }

    /** Takes the question itself: the dialog dismisses (clearing [pendingFollow]) before it answers. */
    fun resolveFollowing(pending: PendingFollow, replaceExisting: Boolean) {
        _pendingFollow.value = null
        writeFollowing(pending.plan, replaceExisting)
    }

    fun cancelFollowing() {
        _pendingFollow.value = null
    }

    private fun writeFollowing(plan: BudgetFollowsIncome.AddPlan, replaceExisting: Boolean) {
        viewModelScope.launch { source.saveFollowingIncome(plan, replaceExisting, YearMonth.now()) }
    }

    /** What comes in during a month, which the guide offers as its budget. Zero with no month. */
    fun incomeOf(month: YearMonth?): kotlinx.coroutines.flow.Flow<Long> = source.incomeOf(month)

    fun delete(month: YearMonth) {
        // Deleting a month that follows income keeps it empty: without the opt-out the next
        // recompute would write it straight back.
        if (follows(month) || month in followSettings.value.linkedMonths) keepFixed(listOf(month))
        viewModelScope.launch { source.deleteBudget(month) }
    }

    fun toggleValues() {
        val hidden = !_valuesHidden.value
        settings.hideValues = hidden
        _valuesHidden.value = hidden
    }
}
