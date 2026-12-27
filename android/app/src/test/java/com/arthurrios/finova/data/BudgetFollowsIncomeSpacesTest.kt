package com.arthurrios.finova.data

import android.content.SharedPreferences
import com.arthurrios.finova.data.db.GroupWriteDenied
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** "Budget follows income" in a family group: the user's switch, the group's own linked months (iOS `spaceKey`). */
class BudgetFollowsIncomeSpacesTest {
    private val today = LocalDate.of(2026, 12, 10)
    private val month = YearMonth.from(today)
    private val prefs = FakePrefs()
    private val service = BudgetFollowsIncomeService(prefs) { "u1" }

    private fun income(amount: Long) = Transaction(
        title = "Salary", category = TransactionCategory.Salary, type = TransactionType.Income,
        amount = amount, date = month.atDay(5), budgetMonth = month,
    )

    /** One space's budgets, as its database holds them. */
    private inner class Space(val id: String?, val amount: Long, val refuses: Boolean = false) {
        val budgets = mutableMapOf<YearMonth, Long>()
        suspend fun recompute() = service.recompute(id, today, { listOf(income(amount)) }, { budgets.toMap() }) {
            if (refuses) throw GroupWriteDenied(GroupAction.GenerateRows, GroupDenial.NO_PERMISSION, id!!)
            budgets += it
        }
    }

    @Test fun aMonthLinkedInOneSpaceLeavesTheOtherAlone() = runBlocking {
        val personal = Space(null, 100_000)
        val group = Space("g1", 300_000).apply { budgets[month] = 300_000 }
        personal.budgets[month] = 5_000
        group.recompute() // saved from income before: linked once, in the group only
        personal.recompute()
        assertEquals(setOf(month), service.current("g1").linkedMonths)
        assertEquals(emptySet<YearMonth>(), service.current(null).linkedMonths)
        assertEquals(5_000L, personal.budgets[month])
        assertTrue("budgetFollowsIncome.linked.u1.g1" in prefs.all)

        service.optOut(listOf(month), null)
        assertEquals("a personal change keeps the group's link", setOf(month), service.current("g1").linkedMonths)
        assertEquals(setOf(month), service.settings("g1").first().linkedMonths)
    }

    @Test fun theSwitchIsTheUsersInEverySpace() = runBlocking {
        prefs.edit().putBoolean("budgetFollowsIncome.enabled.u1", true).putInt("budgetFollowsIncome.percent.u1", 80).apply()
        val group = Space("g1", 100_000)
        assertEquals(setOf(month), group.recompute())
        assertEquals(80_000L, group.budgets[month])
        service.disable("g1")
        assertFalse(service.current(null).isEnabled)
    }

    @Test fun aRefusedGroupWriteChangesNothing() = runBlocking {
        prefs.edit().putBoolean("budgetFollowsIncome.enabled.u1", true).apply()
        val group = Space("g1", 100_000, refuses = true)
        assertEquals(emptySet<YearMonth>(), group.recompute())
        assertTrue(group.budgets.isEmpty())
        assertTrue(service.current("g1").isEnabled)
    }
}

/** SharedPreferences in memory. */
private class FakePrefs : SharedPreferences {
    private val values = mutableMapOf<String, Any?>()
    override fun getAll(): Map<String, *> = values.toMap()
    override fun getString(key: String, d: String?) = values[key] as String? ?: d
    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String, d: Set<String>?) = values[key] as Set<String>? ?: d
    override fun getInt(key: String, d: Int) = values[key] as Int? ?: d
    override fun getLong(key: String, d: Long) = values[key] as Long? ?: d
    override fun getFloat(key: String, d: Float) = values[key] as Float? ?: d
    override fun getBoolean(key: String, d: Boolean) = values[key] as Boolean? ?: d
    override fun contains(key: String) = key in values
    override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
    override fun edit() = object : SharedPreferences.Editor {
        private fun put(key: String, value: Any?) = apply { values[key] = value }
        override fun putString(key: String, v: String?) = put(key, v)
        override fun putStringSet(key: String, v: Set<String>?) = put(key, v)
        override fun putInt(key: String, v: Int) = put(key, v)
        override fun putLong(key: String, v: Long) = put(key, v)
        override fun putFloat(key: String, v: Float) = put(key, v)
        override fun putBoolean(key: String, v: Boolean) = put(key, v)
        override fun remove(key: String) = apply { values.remove(key) }
        override fun clear() = apply { values.clear() }
        override fun commit() = true
        override fun apply() = Unit
    }
}
