package com.arthurrios.finova.ui.allocation

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.wallets.WalletBudgetFace
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** A wallet currency's budget side (iOS updateBudgetFace) and its plan on Allocation Details. */
class WalletAllocationSourceTest {
    private val today = LocalDate.of(2026, 12, 10)
    private val month = YearMonth.from(today)
    private var counter = 0L
    private val service = WalletService(InMemoryWalletStore(), { "BRL" }, today = { today }, now = { ++counter })

    @Test fun theBudgetSideSplitsPlannedAndUnplannedSpending() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        service.setBudget("USD", month, 100_000)
        service.createAllocation("USD", month, "market", 30_000, repeating = true)
        service.addEntry(w.uuid, WalletEntryKind.Expense, 12_000, today, null, "market")
        service.addEntry(w.uuid, WalletEntryKind.Expense, 5_000, today, null, "travel")
        val face = WalletBudgetFace.of(month, service.categoryLines("USD", month), service.budgetAmount("USD", month))
        val plan = face.allocations.single()
        assertEquals(TransactionCategory.Market, plan.category)
        assertEquals(30_000L, plan.allocated)
        assertEquals(12_000L, plan.used)
        assertEquals(listOf(TransactionCategory.Travel), face.offPlan.map { it.category })
        assertEquals(70_000L, face.unallocated.unallocated)
        assertEquals(5_000L, face.unallocated.usedInUnallocatedCategories)
        assertFalse(TransactionCategory.Market in WalletBudgetFace.available(service.categoryLines("USD", month)))
    }

    @Test fun aPlanHasTheMainAccountsMonthChoices() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        service.addEntry(w.uuid, WalletEntryKind.Expense, 12_000, today, "Lunch", "market")
        val source = WalletAllocationSource(service, "USD", TransactionCategory.Market, month)
        var snap = source.snapshots.first()
        assertNull(snap.allocation)
        assertEquals(12_000L, snap.used)
        assertEquals(listOf("Lunch"), snap.rows.map { it.title })
        assertEquals("Lunch", source.entry(snap.rows.single().id)?.title)

        fun allocated(ahead: Long) = runBlocking {
            WalletAllocationSource(service, "USD", TransactionCategory.Market, month.plusMonths(ahead)).snapshots.first().allocation?.allocated
        }
        source.create(40_000, repeating = false, through = null, overwrite = false)
        snap = source.snapshots.first()
        assertEquals(40_000L, snap.allocation?.allocated)
        assertFalse("one month asks no scope", snap.allocation!!.isPartOfSeries)
        assertNull(allocated(1))
        source.deletePlan(AllocationEditScope.ThisOnly)
        assertNull(source.snapshots.first().allocation)

        source.create(40_000, repeating = true, through = null, overwrite = false)
        assertTrue(source.snapshots.first().allocation!!.isPartOfSeries)
        source.edit(50_000, AllocationEditScope.ThisOnly, null)
        assertEquals(listOf(50_000L, 40_000L), listOf(allocated(0), allocated(1)))
        source.deletePlan(AllocationEditScope.ThisOnly)
        assertEquals(listOf(null, 40_000L), listOf(allocated(0), allocated(1)))
    }
}
