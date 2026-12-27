package com.arthurrios.finova.data

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.core.content.edit
import com.arthurrios.finova.data.db.GroupWriteDenied
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.model.Transaction
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.LocalDate
import java.time.YearMonth

/**
 * "Budget follows income" for the signed-in account: its settings (UserDefaults keyed by uid on
 * iOS, preferences keyed by uid here) and the recompute that keeps the budget rows in step with
 * income. Port of the IO side of BudgetFollowsIncomeService.swift.
 */
class BudgetFollowsIncomeService(private val prefs: SharedPreferences, private val uid: () -> String) {
    constructor(context: Context, uid: () -> String) :
        this(context.getSharedPreferences("finova_follow_income", Context.MODE_PRIVATE), uid)

    private val mutex = Mutex()

    /** Bumped on every write, and on [reload]: the readers below look again. */
    private val version = MutableStateFlow(0)

    /**
     * The settings of the signed-in account in one space; screens redraw when they change. The switch,
     * its percent, its start and the fixed months are the user's in every space. The linked months are
     * kept per space (iOS `spaceKey`): a month linked in a group must not write over the same month of
     * the personal space, or the other way round. [space] is the group id, null for personal.
     */
    fun settings(space: String?): Flow<BudgetFollowsIncome.Settings> = version.map { current(space) }.distinctUntilChanged()

    /** Reads the settings again (another account may have signed in since). */
    fun reload() = version.update { it + 1 }

    private fun key(name: String) = "budgetFollowsIncome.$name.${uid()}"
    private fun spaceKey(name: String, space: String?) = key(name) + (space?.let { ".$it" } ?: "")

    fun current(space: String?): BudgetFollowsIncome.Settings {
        val percent = prefs.getInt(key("percent"), 100)
        fun months(key: String) = prefs.getStringSet(key, emptySet()).orEmpty().mapNotNull { it.toIntOrNull()?.let(::month) }.toSet()
        return BudgetFollowsIncome.Settings(
            isEnabled = prefs.getBoolean(key("enabled"), false),
            percent = if (percent in BudgetFollowsIncome.PERCENT_RANGE) percent else 100,
            startMonth = prefs.getInt(key("startMonth"), 0).takeIf { it > 0 }?.let(::month),
            optedOutMonths = months(key("optedOut")),
            linkedMonths = months(spaceKey("linked", space)),
        )
    }

    private fun month(v: Int): YearMonth = YearMonth.of(v / 100, v % 100)
    private fun number(m: YearMonth): Int = m.year * 100 + m.monthValue

    /** What the last recompute left in a space. Kept as "yyyymm:amount". */
    private fun memory(space: String?) = BudgetFollowsIncome.LinkMemory(
        amounts = prefs.getStringSet(spaceKey("linkedAmounts", space), emptySet()).orEmpty().mapNotNull { entry ->
            val month = entry.substringBefore(':').toIntOrNull() ?: return@mapNotNull null
            val amount = entry.substringAfter(':').toLongOrNull() ?: return@mapNotNull null
            month(month) to amount
        }.toMap(),
        didLinkOlderMonths = prefs.getBoolean(spaceKey("didLinkOlderMonths", space), false),
    )

    private fun remember(value: BudgetFollowsIncome.LinkMemory, space: String?) = prefs.edit {
        putStringSet(spaceKey("linkedAmounts", space), value.amounts.map { (month, amount) -> "${number(month)}:$amount" }.toSet())
        putBoolean(spaceKey("didLinkOlderMonths", space), value.didLinkOlderMonths)
    }

    private fun write(s: BudgetFollowsIncome.Settings, space: String?) {
        prefs.edit {
            putBoolean(key("enabled"), s.isEnabled)
            putInt(key("percent"), s.percent.coerceIn(BudgetFollowsIncome.PERCENT_RANGE))
            putInt(key("startMonth"), s.startMonth?.let(::number) ?: 0)
            putStringSet(key("optedOut"), s.optedOutMonths.map { number(it).toString() }.toSet())
            putStringSet(spaceKey("linked", space), s.linkedMonths.map { number(it).toString() }.toSet())
        }
        reload()
    }

    /** Turns it on; `includePastMonths` also applies it to every earlier month with income. */
    suspend fun enable(repository: FinanceRepository, percent: Int, includePastMonths: Boolean, today: LocalDate = LocalDate.now()) {
        val space = repository.space.groupId
        val rows = repository.storedRows()
        write(BudgetFollowsIncome.enabled(current(space), percent, includePastMonths, rows, YearMonth.from(today)), space)
        remember(memory(space).copy(didLinkOlderMonths = true), space)
        recompute(repository, today)
    }

    /** Turns it off. The budgets already written stay, as fixed budgets. */
    fun disable(space: String?) {
        write(current(space).copy(isEnabled = false), space)
        // The rows it leaves equal their income, but the user just asked for fixed budgets.
        remember(memory(space).copy(didLinkOlderMonths = true), space)
    }

    suspend fun setPercent(repository: FinanceRepository, percent: Int) {
        val space = repository.space.groupId
        write(current(space).copy(percent = percent), space)
        recompute(repository)
    }

    /** The months keep a fixed budget (the user typed one, or deleted its budget). */
    fun optOut(months: Collection<YearMonth>, space: String?) {
        val s = current(space)
        val fixed = s.fixed(months)
        if (fixed != s) write(fixed, space)
    }

    /** Links one month to its income: its budget changes each time that income changes. */
    suspend fun link(repository: FinanceRepository, month: YearMonth) {
        val space = repository.space.groupId
        write(current(space).linked(month), space)
        remember(memory(space).let { it.copy(amounts = it.amounts - month) }, space) // the user asked for income: nothing older to protect
        recompute(repository)
    }

    /** The month follows income again. */
    suspend fun optIn(repository: FinanceRepository, month: YearMonth) {
        val space = repository.space.groupId
        write(current(space).rejoined(month), space)
        recompute(repository)
    }

    /** Brings every following month's budget in line with its income. Returns the months changed. */
    suspend fun recompute(repository: FinanceRepository, today: LocalDate = LocalDate.now()): Set<YearMonth> = recompute(
        repository.space.groupId, today,
        storedRows = repository::storedRows,
        storedBudgets = { repository.budgets.first().associate { it.month to it.amount } },
        writeBudgets = { repository.setBudgetAmounts(it) },
    )

    internal suspend fun recompute(
        space: String?,
        today: LocalDate,
        storedRows: suspend () -> List<Transaction>,
        storedBudgets: suspend () -> Map<YearMonth, Long>,
        writeBudgets: suspend (Map<YearMonth, Long>) -> Unit,
    ): Set<YearMonth> = mutex.withLock {
        val before = current(space)
        if (!before.isEnabled && before.linkedMonths.isEmpty() && memory(space).didLinkOlderMonths) return@withLock emptySet()
        val rows = storedRows()
        val existing = storedBudgets()
        // Read after the waits above: a month typed or unlinked meanwhile must not be written over.
        val s = current(space)
        val memory = memory(space)
        val result = BudgetFollowsIncome.recompute(rows, s, memory, existing, YearMonth.from(today))
        if (result.settings != s) write(result.settings, space)
        if (result.memory.didLinkOlderMonths != memory.didLinkOlderMonths) remember(memory.copy(didLinkOlderMonths = true), space)
        if (result.targets.isNotEmpty()) {
            // A group can refuse the write (no right to budgets, or not downloaded yet). It is one
            // transaction, so nothing was written: like iOS, the budgets stay and nobody is asked.
            try {
                writeBudgets(result.targets)
            } catch (e: GroupWriteDenied) {
                Log.i("FollowsIncome", "The group refused the budgets: ${e.denial}")
                return@withLock emptySet()
            }
        }
        if (result.memory != memory) remember(result.memory, space)
        result.targets.keys
    }
}
