package com.arthurrios.finova.ui.budgets

import com.arthurrios.finova.data.BudgetFollowsIncomeService
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.budget.BudgetRange
import com.arthurrios.finova.domain.coachmarks.BudgetSuggestion
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.wallet.WalletMath
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map
import java.time.LocalDate
import java.time.YearMonth

/**
 * Where the Budgets screen reads and writes: the main account, or one wallet currency (2.0). Port
 * of iOS BudgetsStoring + FollowIncomeControlling, so a wallet currency gets the same screen.
 */
interface BudgetsSource {
    val currencyCode: String
    val budgets: Flow<List<Budget>>
    /** Money in per month, for each row's "80% of income" note and the follows-income rule. */
    val incomeByMonth: Flow<Map<YearMonth, Long>>
    /** What came in during [month], which the guide offers as its budget. Zero with no month. */
    fun incomeOf(month: YearMonth?): Flow<Long>
    val followSettings: Flow<BudgetFollowsIncome.Settings>
    fun currentFollow(): BudgetFollowsIncome.Settings

    /** Brings the follows-income months up to date when the screen opens. */
    suspend fun start()
    suspend fun setBudget(month: YearMonth, amount: Long)
    suspend fun setBudgets(months: List<YearMonth>, amount: Long)
    suspend fun deleteBudget(month: YearMonth)
    suspend fun enableFollow(percent: Int, includePastMonths: Boolean)
    fun disableFollow()
    suspend fun setFollowPercent(percent: Int)
    suspend fun optIn(month: YearMonth)
    fun optOut(months: Collection<YearMonth>)
    /** The month's budget follows its income from now on, whatever the switch says. */
    suspend fun link(month: YearMonth)
}

/**
 * Writes an "Add" made while the budget follows income. `replaceExisting` false keeps the
 * conflicting months as they are. A written month inside the switch's range follows income again,
 * so it keeps up with later income. Returns the months written.
 */
suspend fun BudgetsSource.saveFollowingIncome(
    plan: BudgetFollowsIncome.AddPlan,
    replaceExisting: Boolean,
    currentMonth: YearMonth,
): List<YearMonth> {
    val skipped = if (replaceExisting) emptySet() else plan.conflicts.toSet()
    val months = plan.amounts.keys.filter { it !in skipped }.sorted()
    for (month in months) setBudget(month, plan.amounts.getValue(month))
    val s = currentFollow()
    val start = s.startMonth ?: currentMonth
    for (month in months) if (month >= start && month in s.optedOutMonths) optIn(month)
    return months
}

/** The main account's budgets (unchanged behaviour). */
class MainBudgetsSource(
    private val repository: FinanceRepository,
    private val settings: UserSettingsStore,
    /** "Budget follows income"; null in previews and tests. */
    private val followIncome: BudgetFollowsIncomeService? = null,
) : BudgetsSource {
    private val space: String? = repository.space.groupId
    private val noFollow = MutableStateFlow(BudgetFollowsIncome.Settings())
    override val currencyCode: String get() = settings.currencyCode
    override val budgets: Flow<List<Budget>> = repository.budgets
    override val incomeByMonth: Flow<Map<YearMonth, Long>> = repository.transactions.map(BudgetFollowsIncome::availableByMonth)
    override fun incomeOf(month: YearMonth?): Flow<Long> =
        repository.transactions.map { rows ->
            // Money sent to wallets is not the main account's to spend, as for "follows income".
            month?.let { (BudgetSuggestion.monthlyIncome(rows, it) - (WalletMath.mainTransfersOutByMonth(rows)[it] ?: 0L)).coerceAtLeast(0) } ?: 0L
        }
    override val followSettings: Flow<BudgetFollowsIncome.Settings> = followIncome?.settings(space) ?: noFollow
    override fun currentFollow(): BudgetFollowsIncome.Settings = followIncome?.current(space) ?: noFollow.value

    override suspend fun start() {
        followIncome?.reload()
        followIncome?.recompute(repository)
    }
    override suspend fun setBudget(month: YearMonth, amount: Long) { repository.setBudget(Budget(month, amount)) }
    override suspend fun setBudgets(months: List<YearMonth>, amount: Long) { repository.setBudgets(months, amount) }
    override suspend fun deleteBudget(month: YearMonth) { repository.deleteBudget(month) }
    override suspend fun enableFollow(percent: Int, includePastMonths: Boolean) {
        followIncome?.enable(repository, percent, includePastMonths)
    }
    override fun disableFollow() { followIncome?.disable(space) }
    override suspend fun setFollowPercent(percent: Int) { followIncome?.setPercent(repository, percent) }
    override suspend fun optIn(month: YearMonth) { followIncome?.optIn(repository, month) }
    override fun optOut(months: Collection<YearMonth>) { followIncome?.optOut(months, space) }
    override suspend fun link(month: YearMonth) { followIncome?.link(repository, month) }
}

/**
 * One wallet currency's budgets. Port of iOS WalletBudgetsStore: "income" is the money that came
 * into the currency (income and transfers in, less transfers out), and following months get their
 * budget written, like the main switch does, so they show in the list.
 */
class WalletBudgetsSource(
    /** The plan's key: a currency, or one wallet's own plan. */
    private val currency: String,
    private val service: WalletService,
    private val today: () -> LocalDate = LocalDate::now,
    /** The currency its money is in. */
    override val currencyCode: String = currency,
) : BudgetsSource {
    override val budgets: Flow<List<Budget>> =
        service.changes.map { service.budgetRows(currency).map { Budget(it.month, it.amount) } }
    override val incomeByMonth: Flow<Map<YearMonth, Long>> = service.changes.map { service.availableByMonth(currency) }
    override fun incomeOf(month: YearMonth?): Flow<Long> =
        service.changes.map { month?.let { (service.availableByMonth(currency)[it] ?: 0L).coerceAtLeast(0) } ?: 0L }
    override val followSettings: Flow<BudgetFollowsIncome.Settings> = service.changes.map { currentFollow() }
    override fun currentFollow(): BudgetFollowsIncome.Settings = service.followSettings(currency).let {
        BudgetFollowsIncome.Settings(it.isEnabled, it.percent, it.startMonth, it.optedOutMonths, it.linkedMonths)
    }

    override suspend fun start() { recompute() }
    override suspend fun setBudget(month: YearMonth, amount: Long) = service.setBudget(currency, month, amount)
    override suspend fun setBudgets(months: List<YearMonth>, amount: Long) {
        for (month in months) service.setBudget(currency, month, amount)
    }
    override suspend fun deleteBudget(month: YearMonth) = service.deleteBudget(currency, month)

    override suspend fun enableFollow(percent: Int, includePastMonths: Boolean) {
        val current = YearMonth.from(today())
        val first = service.availableByMonth(currency).filterValues { it > 0 }.keys.minOrNull() ?: current
        val start = if (includePastMonths) minOf(current, first) else current
        val s = service.followSettings(currency)
        val fixed = s.optedOutMonths.filter { it >= start }.toSet()
        service.setFollowSettings(
            currency,
            s.copy(
                isEnabled = true, percent = percent, startMonth = start, optedOutMonths = fixed,
                // The switch, with its percent, takes over the months it covers.
                linkedMonths = s.linkedMonths.filter { it < start || it in fixed }.toSet(),
            ),
        )
        recompute()
    }
    override fun disableFollow() = service.setFollowSettings(currency, service.followSettings(currency).copy(isEnabled = false))
    override suspend fun setFollowPercent(percent: Int) {
        service.setFollowSettings(currency, service.followSettings(currency).copy(percent = percent))
        recompute()
    }
    override suspend fun optIn(month: YearMonth) {
        val s = service.followSettings(currency)
        service.setFollowSettings(currency, s.copy(optedOutMonths = s.optedOutMonths - month, linkedMonths = s.linkedMonths - month))
        recompute()
    }
    override suspend fun link(month: YearMonth) {
        val s = service.followSettings(currency)
        service.setFollowSettings(currency, s.copy(optedOutMonths = s.optedOutMonths - month, linkedMonths = s.linkedMonths + month))
        recompute()
    }
    override fun optOut(months: Collection<YearMonth>) {
        val s = service.followSettings(currency)
        val fixed = s.copy(
            linkedMonths = s.linkedMonths - months.toSet(),
            optedOutMonths = if (s.isEnabled) s.optedOutMonths + months else s.optedOutMonths,
        )
        if (fixed != s) service.setFollowSettings(currency, fixed)
    }

    /** Writes each following month's budget (percent × money in). Returns the months changed. */
    suspend fun recompute(): List<YearMonth> {
        val s = currentFollow()
        if (!s.isEnabled && s.linkedMonths.isEmpty()) return emptyList()
        val available = service.availableByMonth(currency)
        val current = YearMonth.from(today())
        val last = maxOf(current, available.keys.maxOrNull() ?: current)
        val stored = service.budgetRows(currency).associate { it.month to it.amount }
        val changed = mutableListOf<YearMonth>()
        val covered = if (s.isEnabled) BudgetRange.months(s.startMonth ?: current, last) else emptyList()
        for (month in (s.linkedMonths + covered).sorted()) {
            if (BudgetFollowsIncome.follows(month, s, available, current)) {
                val amount = BudgetFollowsIncome.budget(available[month] ?: 0L, s.percentFor(month))
                if (stored[month] != amount) {
                    service.setBudget(currency, month, amount)
                    changed += month
                }
            }
        }
        return changed
    }
}
