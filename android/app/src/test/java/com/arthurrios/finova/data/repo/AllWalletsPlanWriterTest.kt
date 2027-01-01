package com.arthurrios.finova.data.repo

import android.content.Context
import androidx.room.Room
import androidx.room.withTransaction
import com.arthurrios.finova.data.AllWalletsPlanWriter
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.domain.wallet.PlanRepeat
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.LocalDate
import java.time.YearMonth

/** What the split form saves, in the real database: each account's rows, and only the months it says. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class, manifest = Config.NONE)
class AllWalletsPlanWriterTest {
    private val today = LocalDate.now()
    private val now = YearMonth.from(today)
    private val groceries = TransactionCategory.fromKey("groceries")
    private val db = Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FinovaDatabase::class.java).allowMainThreadQueries()
        .addCallback(FinovaDatabase.syncClocks("aaaaaaaa")).build().also { it.accountId = "me" }
    private val finance = FinanceRepository(db)
    private val allocations = AllocationRepository(db)
    private val service = WalletService(
        store = RoomWalletStore({ db }, RuntimeEnvironment.getApplication().getSharedPreferences("w", Context.MODE_PRIVATE), { "me" }),
        mainCurrencyProvider = { "BRL" },
    )
    private val writer = AllWalletsPlanWriter(service, finance, allocations, transaction = { block -> db.withTransaction { block() } })
    private lateinit var nu: String
    private val nuKey get() = PlanKey.wallet(nu)

    private fun test(block: suspend () -> Unit) = runBlocking {
        nu = service.createWallet("Nubank", "BRL", 0, today).uuid
        block()
    }

    @After fun close() = db.close()

    private suspend fun amounts(category: TransactionCategory?, month: YearMonth): List<Long> = listOf(AllWallets.MAIN, nuKey, PlanKey.ALL).map { key ->
        when {
            category == null && key == AllWallets.MAIN -> finance.budgets.first().firstOrNull { it.month == month }?.amount ?: 0
            category == null -> service.budgetAmount(key, month) ?: 0
            key == AllWallets.MAIN -> Allocations.live(allocations.all.first()).firstOrNull { it.month == month && it.category == category }?.amount ?: 0
            else -> service.allocationPlan(key, category.key).amount(month)
        }
    }

    /** As the form does: what is there now is "before". */
    private suspend fun save(category: TransactionCategory?, month: YearMonth, main: Long, wallet: Long, total: Long, repeat: PlanRepeat, repeatBefore: PlanRepeat? = null) {
        val (m, w, t) = amounts(category, month)
        val keys = listOf(AllWallets.MAIN, nuKey, PlanKey.ALL)
        writer.save(listOf(AllWalletsPlanWriter.Change(month, category, keys.zip(listOf(main, wallet, total)).toMap(), repeat, keys.zip(listOf(m, w, t)).toMap(), repeatBefore)))
    }

    private val monthly = PlanRepeat.every(1, now)

    @Test fun `every month sets the month and the ones after`() = test {
        save(groceries, now, 120_000, 50_000, 200_000, monthly)
        for (ahead in listOf(0L, 1L, 11L)) assertEquals(listOf(120_000L, 50_000L, 200_000L), amounts(groceries, now.plusMonths(ahead)))
        assertEquals(listOf(0L, 0L, 0L), amounts(groceries, now.minusMonths(1)))
    }

    @Test fun `only this month leaves the others, a repeating amount too`() = test {
        save(groceries, now, 120_000, 50_000, 200_000, monthly)
        val next = now.plusMonths(2)
        save(groceries, next, 90_000, 0, 250_000, PlanRepeat.Once)
        assertEquals(listOf(90_000L, 0L, 250_000L), amounts(groceries, next))
        for (ahead in listOf(1L, 3L, 9L)) assertEquals(listOf(120_000L, 50_000L, 200_000L), amounts(groceries, now.plusMonths(ahead)))
    }

    @Test fun `from a month on changes it and every later one`() = test {
        save(groceries, now, 120_000, 50_000, 200_000, monthly)
        val third = now.plusMonths(2)
        save(groceries, third, 100_000, 100_000, 200_000, PlanRepeat.every(1, third))
        assertEquals(listOf(100_000L, 100_000L, 200_000L), amounts(groceries, third))
        assertEquals(listOf(100_000L, 100_000L, 200_000L), amounts(groceries, now.plusMonths(8)))
        assertEquals(50_000L, amounts(groceries, now.plusMonths(1))[1])
        // And taken away: nothing from there on, the months before stay.
        save(groceries, third, 0, 0, 0, PlanRepeat.every(1, third))
        assertEquals(listOf(0L, 0L, 0L), amounts(groceries, third))
        assertEquals(listOf(0L, 0L, 0L), amounts(groceries, now.plusMonths(8)))
        assertEquals(50_000L, amounts(groceries, now.plusMonths(1))[1])
    }

    @Test fun `an amount for one month can become every month, or every three`() = test {
        save(groceries, now, 10_000, 20_000, 40_000, PlanRepeat.Once)
        assertEquals(listOf(0L, 0L, 0L), amounts(groceries, now.plusMonths(1)))
        save(groceries, now, 10_000, 20_000, 40_000, monthly)
        assertEquals(listOf(10_000L, 20_000L, 40_000L), amounts(groceries, now.plusMonths(5)))
        val quarterly = PlanRepeat.every(3, now)
        save(groceries, now, 10_000, 20_000, 40_000, quarterly)
        assertEquals(listOf(10_000L, 20_000L, 40_000L), amounts(groceries, now))
        assertEquals(listOf(0L, 0L, 0L), amounts(groceries, now.plusMonths(2)))
        assertEquals(listOf(10_000L, 20_000L, 40_000L), amounts(groceries, now.plusMonths(3)))
        for (key in listOf(AllWallets.MAIN, nuKey, PlanKey.ALL)) assertEquals(quarterly, writer.repeatOf(key, groceries, now))
    }

    @Test fun `a limit for every month replaces the later ones, in every account`() = test {
        save(null, now.plusMonths(3), 1, 2, 3, PlanRepeat.Once)
        save(null, now, 400_000, 100_000, 600_000, monthly)
        for (ahead in listOf(0L, 3L, 36L)) assertEquals(listOf(400_000L, 100_000L, 600_000L), amounts(null, now.plusMonths(ahead)))
        assertEquals(0L, amounts(null, now.plusMonths(37))[0])
    }

    @Test fun `a limit for one month gives the old one back after it`() = test {
        save(null, now, 400_000, 100_000, 600_000, monthly)
        val next = now.plusMonths(1)
        save(null, next, 500_000, 150_000, 700_000, PlanRepeat.Once, monthly)
        assertEquals(listOf(500_000L, 150_000L, 700_000L), amounts(null, next))
        assertEquals(listOf(400_000L, 100_000L, 600_000L), amounts(null, now.plusMonths(2)))
        // With none before, there is none after.
        save(null, now.minusMonths(4), 9, 9, 9, monthly)
        assertEquals(listOf(9L, 9L, 9L), amounts(null, now.minusMonths(4)))
        assertEquals(listOf(0L, 0L, 0L), amounts(null, now.minusMonths(3)))
    }

    @Test fun `what did not change is not written`() = test {
        save(groceries, now, 10_000, 20_000, 40_000, monthly)
        val before = db.wallets().allocations(null)
        save(groceries, now, 15_000, 20_000, 40_000, monthly)
        assertEquals(before, db.wallets().allocations(null))
        assertTrue(amounts(groceries, now.plusMonths(4)) == listOf(15_000L, 20_000L, 40_000L))
    }

    @Test fun `a view's total is saved by its own key and goes with the view`() = test {
        val prefs = com.arthurrios.finova.data.AccountPrefs({ db }, RuntimeEnvironment.getApplication().getSharedPreferences("w", Context.MODE_PRIVATE), { "me" }, {})
        assertEquals(null, prefs.createView(null, " ", setOf(nu)))
        assertEquals(null, prefs.createView(null, "Banks", emptySet()))
        val view = prefs.createView(null, "  Banks ", setOf(AllWallets.MAIN, nu))!!
        val second = prefs.createView(null, "Trip", setOf("gone"))!!
        prefs.createView("g", "Group's", setOf(nu))
        assertEquals(listOf("Banks", "Trip"), prefs.views(null).map { it.name })
        assertEquals(listOf("Group's"), prefs.views("g").map { it.name })
        assertEquals(listOf(true, false), prefs.views(null).map { it.isShown(service.wallets()) })
        // The name column does not travel: a row from another device has none.
        db.openHelper.writableDatabase.execSQL("UPDATE SyncSettings SET name = NULL WHERE uuid = ?", arrayOf(second.uuid))
        assertEquals(2, prefs.views(null).size)
        // A new wallet is in no view.
        val later = service.createWallet("Later", "BRL", 0, today)
        assertTrue(prefs.views(null).none { later.uuid in it.accounts })

        setTotal(PlanKey.ALL, 500_000)
        setTotal(view.key, 200_000)
        val line = com.arthurrios.finova.domain.wallet.AllWallets("BRL", service.plans(), com.arthurrios.finova.domain.wallet.RateBook("BRL", now, emptyMap()), view = view)
        assertEquals(200_000L, line.month(now) { null }.limit!!.minor)
        prefs.saveView(view.copy(name = "Daily", accounts = setOf(nu)))
        assertEquals(listOf("Daily" to setOf(nu), "Trip" to setOf("gone")), prefs.views(null).map { it.name to it.accounts })
        val clocks = db.openHelper.readableDatabase.query("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = ?", arrayOf(view.uuid)).use { it.moveToFirst(); it.getInt(0) }
        assertTrue(clocks > 0)

        prefs.deleteView(view)
        assertEquals(listOf("Trip"), prefs.views(null).map { it.name })
        assertEquals(0L, service.budgetAmount(view.key, now) ?: 0)
        assertEquals(0L, service.allocationPlan(view.key, "groceries").amount(now))
        assertEquals(500_000L, service.budgetAmount(PlanKey.ALL, now))
        assertEquals(500_000L, service.allocationPlan(PlanKey.ALL, "groceries").amount(now))
    }

    private suspend fun setTotal(key: String, amount: Long) =
        writer.save(listOf(null, groceries).map { AllWalletsPlanWriter.Change(now, it, mapOf(key to amount), monthly, mapOf(key to 0L), null) })
}
