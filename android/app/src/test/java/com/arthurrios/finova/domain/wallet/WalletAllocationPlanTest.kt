package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.wallet.WalletAllocationPlan.Series
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** One-month and repeating allocations in a wallet's currency. iOS: `WalletAllocationPlanTests.swift`, the same cases. */
class WalletAllocationPlanTest {
    private fun m(i: Int): YearMonth = YearMonth.of(2026, 10).plusMonths(i.toLong())

    /** Rows: (month, repeats, amount), oldest first. */
    private fun plan(vararg rows: Triple<Int, Boolean, Long>) =
        WalletAllocationPlan(rows.mapIndexed { i, r -> WalletAllocationPlan.Row(i + 1L, m(r.first), r.second, r.third) })

    private fun check(plan: WalletAllocationPlan, vararg amounts: Long) =
        assertEquals(amounts.toList(), (1..amounts.size).map { plan.amount(m(it)) })

    // ---- Create ----

    @Test fun onceCoversOnlyItsMonth() {
        val p = plan().createOnce(50, m(3))
        check(p, 0, 0, 50, 0, 0, 0, 0, 0)
        assertNull(p.series(m(3)))
    }

    @Test fun repeatingWithAndWithoutAnEnd() {
        var p = plan().createRepeating(50, m(3), null, false)
        check(p, 0, 0, 50, 50, 50, 50, 50, 50)
        assertEquals(Series(m(3), null), p.series(m(5)))

        p = plan().createRepeating(50, m(3), m(5), false)
        check(p, 0, 0, 50, 50, 50, 0, 0, 0)
        assertEquals(Series(m(3), m(6)), p.series(m(5)))
        assertEquals(listOf(m(4), m(5)), p.seriesMonths(m(4), 36))
    }

    @Test fun repeatingMeetsLaterAllocations() {
        val old = plan(Triple(4, false, 10), Triple(6, true, 20))
        assertEquals(listOf(4, 6, 7, 8).map(::m), old.conflicts(m(2), null, 6))
        assertEquals(listOf(m(4)), old.conflicts(m(2), m(5), 6))
        check(old.createRepeating(50, m(2), null, false), 0, 50, 50, 10, 50, 20, 20, 20)
        check(old.createRepeating(50, m(2), null, true), 0, 50, 50, 50, 50, 50, 50, 50)
        // The months after the end stay.
        check(old.createRepeating(50, m(2), m(6), true), 0, 50, 50, 50, 50, 50, 20, 20)
    }

    @Test fun repeatingFillsTheGapsOfOtherSeries() {
        // 20 in months 3-4 (ended at 5), month 4 deleted on its own.
        val old = plan(Triple(3, true, 20), Triple(5, true, 0), Triple(4, false, 0))
        check(old.createRepeating(50, m(1), m(6), false), 50, 50, 20, 50, 50, 50, 0, 0)
    }

    @Test fun createInAMonthDeletedFromASeries() =
        check(plan(Triple(1, true, 20), Triple(3, false, 0)).createOnce(50, m(3)), 20, 20, 50, 20, 20)

    // ---- Edit ----

    @Test fun editScopes() {
        val old = plan(Triple(2, true, 20), Triple(4, false, 30), Triple(5, false, 0), Triple(7, true, 0))
        check(old, 0, 20, 20, 30, 0, 20, 0, 0)
        check(old.edit(90, m(3), AllocationEditScope.ThisOnly), 0, 20, 90, 30, 0, 20, 0, 0)
        // A deleted month stays deleted.
        check(old.edit(90, m(3), AllocationEditScope.ThisAndLater), 0, 20, 90, 90, 0, 90, 0, 0)
        check(old.edit(90, m(3), AllocationEditScope.Through, m(4)), 0, 20, 90, 90, 0, 20, 0, 0)
        check(old.edit(90, m(3), AllocationEditScope.Through, m(6)), 0, 20, 90, 90, 0, 90, 0, 0)
        check(old.edit(90, m(6), AllocationEditScope.All), 0, 90, 90, 90, 0, 90, 0, 0)
    }

    @Test fun editOfOneMonthNeverRepeats() =
        check(plan(Triple(3, false, 20)).edit(90, m(3), AllocationEditScope.ThisAndLater), 0, 0, 90, 0, 0, 0, 0, 0)

    // ---- Delete ----

    @Test fun deleteScopes() {
        // Two series, 20 in 2-5 with 30 in month 4, and 40 from 7 on.
        val old = plan(Triple(2, true, 20), Triple(4, false, 30), Triple(6, true, 0), Triple(7, true, 40))
        check(old, 0, 20, 20, 30, 20, 0, 40, 40)
        check(old.delete(m(3), AllocationEditScope.ThisOnly), 0, 20, 0, 30, 20, 0, 40, 40)
        check(old.delete(m(4), AllocationEditScope.ThisOnly), 0, 20, 20, 0, 20, 0, 40, 40)
        check(old.delete(m(3), AllocationEditScope.ThisAndLater), 0, 20, 0, 0, 0, 0, 40, 40)
        check(old.delete(m(2), AllocationEditScope.ThisAndLater), 0, 0, 0, 0, 0, 0, 40, 40)
        check(old.delete(m(5), AllocationEditScope.All), 0, 0, 0, 0, 0, 0, 40, 40)
        check(old.delete(m(8), AllocationEditScope.All), 0, 20, 20, 30, 20, 0, 0, 0)
    }

    @Test fun deleteOfOneMonth() {
        assertTrue(plan(Triple(3, false, 20)).delete(m(3), AllocationEditScope.ThisOnly).rows.isEmpty())
        // A series of one month asks nothing and leaves nothing.
        val p = plan(Triple(3, true, 20), Triple(4, true, 0))
        assertNull(p.series(m(3)))
        check(p.delete(m(3), AllocationEditScope.ThisOnly), 0, 0, 0, 0, 0, 0, 0, 0)
    }

    // ---- Rows older builds wrote (one more row for every change) ----

    @Test fun rowsOfOlderBuildsReadAndChangeRight() {
        val old = plan(Triple(1, true, 10), Triple(1, true, 20), Triple(4, true, 30), Triple(4, true, 0))
        check(old, 20, 20, 20, 0, 0)
        check(old.edit(90, m(2), AllocationEditScope.All), 90, 90, 90, 0, 0)
        check(old.delete(m(2), AllocationEditScope.All), 0, 0, 0, 0, 0)
    }

    // ---- Stored ----

    @Test fun theServiceStoresOneMonthAndSeriesChanges() = runBlocking {
        var counter = 0L
        val wallets = WalletService(InMemoryWalletStore(), { "BRL" }, today = { LocalDate.of(2026, 10, 10) }, now = { ++counter })
        suspend fun check(currency: String, vararg amounts: Long) = assertEquals(
            amounts.toList(), amounts.indices.map { wallets.categoryLines(currency, m(it)).firstOrNull()?.allocated ?: 0L },
        )
        wallets.createAllocation("USD", m(1), "travel", 50, repeating = false)
        check("USD", 0, 50, 0, 0, 0)
        wallets.deleteAllocation("USD", m(1), "travel", AllocationEditScope.ThisOnly)
        check("USD", 0, 0, 0, 0, 0)

        wallets.createAllocation("EUR", m(0), "travel", 7, repeating = true)
        wallets.createAllocation("USD", m(0), "travel", 20, repeating = true, through = m(3))
        check("USD", 20, 20, 20, 20, 0)
        wallets.editAllocation("USD", m(1), "travel", 30, AllocationEditScope.ThisOnly)
        wallets.deleteAllocation("USD", m(2), "travel", AllocationEditScope.ThisOnly)
        check("USD", 20, 30, 0, 20, 0)
        wallets.deleteAllocation("USD", m(1), "travel", AllocationEditScope.ThisAndLater)
        check("USD", 20, 0, 0, 0, 0)
        check("EUR", 7, 7, 7, 7, 7)
    }
}
