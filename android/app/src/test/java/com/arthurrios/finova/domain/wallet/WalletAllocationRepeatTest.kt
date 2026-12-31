package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Repeats with a rule in a wallet's currency: the main account's rules over rows that hold "from here on". */
class WalletAllocationRepeatTest {
    private var today = LocalDate.of(2027, 1, 20)
    private val store = InMemoryWalletStore()
    private val wallets = WalletService(store, { "BRL" }, today = { today }, now = { 0L })
    private val key = TransactionCategory.Market.key
    private fun m(i: Int): YearMonth = YearMonth.of(2026, 12).plusMonths(i.toLong())
    private fun every(n: Int, until: Int? = null) = RepeatPattern(every = n, days = listOf(RepeatDay.day(1)), until = until?.let { m(it).atEndOfMonth() })
    private fun request(pattern: RepeatPattern, month: Int = 1, amount: Long = 100, editing: Long? = null, overwrite: Boolean = true) =
        AllocationRepeatRequest(TransactionCategory.Market, m(month), amount, pattern, m(month).atDay(1), editing, overwrite)
    private suspend fun check(vararg amounts: Long, from: Int = 1) {
        val plan = wallets.allocationPlan("USD", key)
        assertEquals(amounts.toList(), amounts.indices.map { plan.amount(m(from + it)) })
    }

    @Test fun aRepeatWithARule() = runBlocking {
        wallets.saveRepeat("USD", request(every(2)))
        check(100, 0, 100, 0, 100)
        assertTrue(wallets.allocationPlan("USD", key).repeats(m(3)))
        wallets.editAllocation("USD", m(3), key, 70, AllocationEditScope.ThisAndLater)
        check(100, 0, 70, 0, 70)
        wallets.deleteAllocation("USD", m(3), key, AllocationEditScope.ThisOnly)
        check(100, 0, 0, 0, 70)
        assertEquals(0, wallets.topUpAllocations())
        today = today.plusMonths(2)
        assertEquals(1, wallets.topUpAllocations())
        check(70, from = 39)
        check(100, 0, 0, 0, 70)
    }

    @Test fun itOverridesAPlanThatHoldsFromHereOn() = runBlocking {
        wallets.createAllocation("USD", m(0), key, 50, repeating = true)
        val preview = wallets.previewRepeat("USD", request(every(2)))
        assertEquals(m(1), preview.replaced.first())
        assertEquals(m(2), preview.erased.first())
        wallets.saveRepeat("USD", request(every(2)))
        check(50, 100, 0, 100, 0, from = 0)
        check(0, 0, from = 60)
    }

    @Test fun monthsAfterTheEndGetTheirPlanBack() = runBlocking {
        wallets.createAllocation("USD", m(0), key, 50, repeating = true)
        wallets.saveRepeat("USD", request(every(2, until = 3)))
        check(50, 100, 0, 100, 50, 50, from = 0)
    }

    @Test fun changingAPlainPlanToARepeatEndsIt() = runBlocking {
        wallets.createAllocation("USD", m(0), key, 50, repeating = true)
        val id = store.allocationRows.single().id
        wallets.saveRepeat("USD", request(every(2, until = 3), editing = id))
        check(50, 100, 0, 100, 0, 0, from = 0)
    }

    @Test fun keepExistingFillsOnlyEmptyMonths() = runBlocking {
        wallets.createAllocation("USD", m(3), key, 50, repeating = false)
        wallets.saveRepeat("USD", request(every(2), overwrite = false))
        check(100, 0, 50, 0, 100)
    }

    @Test fun plainMonthlyOverridesARule() = runBlocking {
        wallets.saveRepeat("USD", request(every(2)))
        wallets.saveRepeat("USD", request(every(1), month = 2, amount = 30))
        check(100, 30, 30, 30, 30)
        today = today.plusMonths(6)
        assertEquals(0, wallets.topUpAllocations())
        check(30, 30, 30, from = 40)
    }

    @Test fun onlyASingleDeletedMonthKeepsItsRule() = runBlocking {
        wallets.saveRepeat("USD", request(every(2)))
        wallets.deleteAllocation("USD", m(3), key, AllocationEditScope.ThisOnly)
        wallets.deleteAllocation("USD", m(5), key, AllocationEditScope.ThisAndLater)
        check(100, 0, 0, 0, 0, 0, 0)
        assertEquals(listOf(m(3)), store.allocationRows.filter { it.isDeleted && it.repeatRule != null }.map { it.month })
        today = today.plusMonths(3)
        assertEquals(0, wallets.topUpAllocations())
    }
}
