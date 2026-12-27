package com.arthurrios.finova.data

import android.content.Context
import androidx.core.content.edit
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.LocalDate
import java.time.YearMonth

/**
 * "Budget follows income" for the signed-in account: its settings (UserDefaults keyed by uid on
 * iOS, preferences keyed by uid here) and the recompute that keeps the budget rows in step with
 * income. Port of the IO side of BudgetFollowsIncomeService.swift.
 */
class BudgetFollowsIncomeService(context: Context, private val uid: () -> String) {
    private val prefs = context.getSharedPreferences("finova_follow_income", Context.MODE_PRIVATE)
    private val mutex = Mutex()

    private val _settings = MutableStateFlow(read())

    /** The current account's settings; screens redraw when they change. */
    val settings: StateFlow<BudgetFollowsIncome.Settings> = _settings

    /** Reads the settings again when another account signed in since. */
    fun reload() = refreshIfAccountChanged()

    private var readFor: String? = null

    private fun refreshIfAccountChanged() {
        if (readFor != uid()) _settings.value = read()
    }

    private fun key(name: String) = "budgetFollowsIncome.$name.${uid()}"

    private fun read(): BudgetFollowsIncome.Settings {
        readFor = uid()
        val percent = prefs.getInt(key("percent"), 100)
        fun months(name: String) = prefs.getStringSet(key(name), emptySet()).orEmpty().mapNotNull { it.toIntOrNull()?.let(::month) }.toSet()
        return BudgetFollowsIncome.Settings(
            isEnabled = prefs.getBoolean(key("enabled"), false),
            percent = if (percent in BudgetFollowsIncome.PERCENT_RANGE) percent else 100,
            startMonth = prefs.getInt(key("startMonth"), 0).takeIf { it > 0 }?.let(::month),
            optedOutMonths = months("optedOut"),
            linkedMonths = months("linked"),
        )
    }

    private fun month(v: Int): YearMonth = YearMonth.of(v / 100, v % 100)
    private fun number(m: YearMonth): Int = m.year * 100 + m.monthValue

    /** What the last recompute left, for this account. Kept as "yyyymm:amount". */
    private var memory: BudgetFollowsIncome.LinkMemory
        get() = BudgetFollowsIncome.LinkMemory(
            amounts = prefs.getStringSet(key("linkedAmounts"), emptySet()).orEmpty().mapNotNull { entry ->
                val month = entry.substringBefore(':').toIntOrNull() ?: return@mapNotNull null
                val amount = entry.substringAfter(':').toLongOrNull() ?: return@mapNotNull null
                month(month) to amount
            }.toMap(),
            didLinkOlderMonths = prefs.getBoolean(key("didLinkOlderMonths"), false),
        )
        set(value) = prefs.edit {
            putStringSet(key("linkedAmounts"), value.amounts.map { (month, amount) -> "${number(month)}:$amount" }.toSet())
            putBoolean(key("didLinkOlderMonths"), value.didLinkOlderMonths)
        }

    private fun write(s: BudgetFollowsIncome.Settings) {
        prefs.edit {
            putBoolean(key("enabled"), s.isEnabled)
            putInt(key("percent"), s.percent.coerceIn(BudgetFollowsIncome.PERCENT_RANGE))
            putInt(key("startMonth"), s.startMonth?.let(::number) ?: 0)
            putStringSet(key("optedOut"), s.optedOutMonths.map { number(it).toString() }.toSet())
            putStringSet(key("linked"), s.linkedMonths.map { number(it).toString() }.toSet())
        }
        readFor = uid()
        _settings.value = s
    }

    private fun current(): BudgetFollowsIncome.Settings {
        refreshIfAccountChanged()
        return _settings.value
    }

    /** Turns it on; `includePastMonths` also applies it to every earlier month with income. */
    suspend fun enable(repository: FinanceRepository, percent: Int, includePastMonths: Boolean, today: LocalDate = LocalDate.now()) {
        val rows = repository.storedRows()
        write(BudgetFollowsIncome.enabled(current(), percent, includePastMonths, rows, YearMonth.from(today)))
        memory = memory.copy(didLinkOlderMonths = true)
        recompute(repository, today)
    }

    /** Turns it off. The budgets already written stay, as fixed budgets. */
    fun disable() {
        write(current().copy(isEnabled = false))
        // The rows it leaves equal their income, but the user just asked for fixed budgets.
        memory = memory.copy(didLinkOlderMonths = true)
    }

    suspend fun setPercent(repository: FinanceRepository, percent: Int) {
        write(current().copy(percent = percent))
        recompute(repository)
    }

    /** The months keep a fixed budget (the user typed one, or deleted its budget). */
    fun optOut(months: Collection<YearMonth>) {
        val s = current()
        val fixed = s.fixed(months)
        if (fixed != s) write(fixed)
    }

    /** Links one month to its income: its budget changes each time that income changes. */
    suspend fun link(repository: FinanceRepository, month: YearMonth) {
        write(current().linked(month))
        memory = memory.let { it.copy(amounts = it.amounts - month) } // the user asked for income: nothing older to protect
        recompute(repository)
    }

    /** The month follows income again. */
    suspend fun optIn(repository: FinanceRepository, month: YearMonth) {
        write(current().rejoined(month))
        recompute(repository)
    }

    /** Brings every following month's budget in line with its income. Returns the months changed. */
    suspend fun recompute(repository: FinanceRepository, today: LocalDate = LocalDate.now()): Set<YearMonth> = mutex.withLock {
        val before = current()
        if (!before.isEnabled && before.linkedMonths.isEmpty() && memory.didLinkOlderMonths) return@withLock emptySet()
        val rows = repository.storedRows()
        val existing = repository.budgets.first().associate { it.month to it.amount }
        // Read after the waits above: a month typed or unlinked meanwhile must not be written over.
        val s = current()
        val result = BudgetFollowsIncome.recompute(rows, s, memory, existing, YearMonth.from(today))
        if (result.settings != s) write(result.settings)
        if (result.memory.didLinkOlderMonths != memory.didLinkOlderMonths) memory = memory.copy(didLinkOlderMonths = true)
        if (result.targets.isNotEmpty()) repository.setBudgetAmounts(result.targets)
        if (result.memory != memory) memory = result.memory
        result.targets.keys
    }
}
