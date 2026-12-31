package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Port of FinovaTests/WalletTests.swift (the rules, with the same numbers). */
class WalletServiceTest {
    private lateinit var store: InMemoryWalletStore
    private lateinit var wallets: WalletService
    private val today = LocalDate.of(2026, 3, 15)
    private fun month(offset: Int): YearMonth = YearMonth.from(today).plusMonths(offset.toLong())
    private fun day(offset: Int, d: Int = 10): LocalDate = month(offset).atDay(d)
    private var counter = 0L

    @Before fun setUp() {
        store = InMemoryWalletStore()
        wallets = WalletService(store, { "BRL" }, today = { today }, now = { ++counter })
    }

    private inline fun expectReason(reason: WalletException.Reason, block: () -> Unit) {
        try { block(); fail("expected $reason") } catch (e: WalletException) { assertEquals(reason, e.reason) }
    }

    private suspend fun addMainIncome(amount: Long, on: LocalDate) = store.insertMainRow(
        com.arthurrios.finova.domain.model.Transaction(
            title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
            type = TransactionType.Income, amount = amount, date = on, budgetMonth = YearMonth.from(on),
        )
    )

    // ---- Cost quotes ----

    @Test fun costsQuoteBuyingDollars() {
        val q = WalletCostMath.quote(
            560_000, true, 5_600_000,
            WalletCosts(spreadMicros = 50_000, feeBps = 100, iofBps = 110, fixedFeeMinor = 200, fixedFeeCurrency = "USD"),
            "USD", "BRL",
        )
        assertEquals(5_650_000, q.providerRateMicros)
        assertEquals(5_600, q.feeMainMinor)
        assertEquals(6_160, q.iofMainMinor)
        assertEquals(97_034L - 200, q.netReceivedMinor)
    }

    @Test fun costsQuoteSellingDollars() {
        val q = WalletCostMath.quote(
            100_000, false, 5_600_000,
            WalletCosts(spreadMicros = 50_000, feeBps = 50, iofBps = null, fixedFeeMinor = 1_000, fixedFeeCurrency = "BRL"),
            "USD", "BRL",
        )
        assertEquals(2_775, q.feeMainMinor)
        assertEquals(0, q.iofMainMinor)
        assertEquals(555_000L - 2_775 - 1_000, q.netReceivedMinor)
    }

    // ---- Wallets and balance ----

    // ---- Wallets in any currency (2.0, Arthur 2026-12-14) ----

    @Test fun walletsInTheMainCurrencyAndTwoOfOneCurrencyAreAllowed() = runBlocking {
        val nubank = wallets.createWallet("Nubank", "brl", 10_000)
        val caixa = wallets.createWallet("Caixa", "BRL", 20_000)
        wallets.createWallet("Wise", "USD", 0)
        wallets.createWallet("Higlobe", "USD", 0)

        assertEquals("BRL", nubank.currency)
        assertEquals(WalletCosts(0, 0, null, 0, "BRL"), nubank.costs)
        assertEquals(4, wallets.wallets().size)
        val groups = wallets.balancesByCurrency()
        assertEquals(listOf("BRL", "USD"), groups.map { it.currency })
        assertEquals(30_000L, groups.first().totalMinor)
        assertEquals(listOf(nubank.uuid, caixa.uuid), groups.first().wallets.map { it.uuid })
    }

    @Test fun sameCurrencyTransferIsOneToOneWithNoConversionCosts() = runBlocking {
        val w = wallets.createWallet("Nubank", "BRL", 0)
        addMainIncome(1_000_000, day(0, 1))
        val before = store.mainBalance()
        val typed = WalletCosts(spreadMicros = 50_000, feeBps = 100, iofBps = 38, fixedFeeMinor = 0, fixedFeeCurrency = "BRL")

        wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 300_000, 300_000, day(0, 6), 5_000_000, typed)

        assertEquals(before - 300_000, store.mainBalance())
        assertEquals(300_000L, wallets.balance(w.uuid))
        val entry = wallets.entries(w.uuid).first()
        assertEquals(1_000_000L, entry.rateMicros)
        assertEquals(1_000_000L, entry.marketRateMicros)
        assertEquals(0L, entry.costs?.spreadMicros)
        assertEquals(0L, entry.costs?.feeBps)
        assertNull(entry.costs?.iofBps)
        assertNull(entry.feeMainMinor)
        assertNull(entry.iofMainMinor)

        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 100_000, 100_000, day(0, 9))
        assertEquals(200_000L, wallets.balance(w.uuid))
        assertEquals(before - 200_000, store.mainBalance())
    }

    @Test fun sameCurrencyQuoteTakesOnlyTheFixedFee() {
        val costs = WalletCosts(spreadMicros = 50_000, feeBps = 100, iofBps = 38, fixedFeeMinor = 850, fixedFeeCurrency = "BRL")
        for (mainToWallet in listOf(true, false)) {
            val q = WalletCostMath.quote(100_000, mainToWallet, 5_400_000, costs, "BRL", "BRL")
            assertEquals(1_000_000L, q.marketRateMicros)
            assertEquals(1_000_000L, q.providerRateMicros)
            assertEquals(0L, q.feeMainMinor)
            assertEquals(0L, q.iofMainMinor)
            assertEquals(100_000L - 850, q.netReceivedMinor)
        }
    }

    @Test fun mainCurrencyWalletsHaveTheirOwnBudget() = runBlocking {
        val w = wallets.createWallet("Viagem", "BRL", 500_000)
        wallets.createWallet("Wise", "USD", 0)
        wallets.addEntry(w.uuid, WalletEntryKind.Expense, 12_000, day(0, 4), "Hotel", "travel")
        wallets.setBudget("BRL", month(0), 100_000)

        assertEquals(listOf(BudgetKey.mainWallets("BRL"), "USD"), wallets.budgetCurrencies(month(-5)))
        assertEquals(100_000L, wallets.budgetAmount("BRL", month(0)))
        assertEquals(12_000L, wallets.usedTotal("BRL", month(0)))
        assertTrue("spending in an R$ wallet stays out of the main balance", store.main.isEmpty())
    }

    @Test fun balanceCountsOpeningEachKindAndSkipsDeletedAndLaterEntries() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 10_000)
        wallets.addEntry(w.uuid, WalletEntryKind.Income, 100_000, day(0, 5), "Salary", "salary")
        val lunch = wallets.addEntry(w.uuid, WalletEntryKind.Expense, 1_500, day(0, 6), "Lunch", "meals")
        wallets.addEntry(w.uuid, WalletEntryKind.Adjustment, -250, day(0, 7), null, null)
        wallets.addEntry(w.uuid, WalletEntryKind.Expense, 4_240, day(1, 3), "AWS", "subscriptions")

        assertEquals(10_000L + 100_000 - 1_500 - 250, wallets.balance(w.uuid, day(0, 20)))
        assertEquals(10_000L + 100_000 - 1_500 - 250 - 4_240, wallets.balance(w.uuid))
        wallets.deleteEntry(lunch.uuid)
        assertEquals(10_000L + 100_000 - 250 - 4_240, wallets.balance(w.uuid))
    }

    @Test fun balancesByCurrencySumWalletsOfOneCurrency() = runBlocking {
        val a = wallets.createWallet("Higlobe", "USD", 100_000)
        wallets.createWallet("Wise", "USD", 24_000)
        wallets.createWallet("Euro", "EUR", 5_000)
        val rows = wallets.balancesByCurrency()
        assertEquals(listOf("USD", "EUR"), rows.map { it.currency })
        assertEquals(124_000L, rows.first().totalMinor)
        assertEquals(2, rows.first().wallets.size)
        wallets.setArchived(a.uuid, true)
        assertEquals(24_000L, wallets.balancesByCurrency().first().totalMinor)
    }

    @Test fun deletingAWalletRemovesItsTransfersFromTheMainBalance() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        addMainIncome(1_000_000, day(0, 1))
        wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        assertEquals(1 to 1, wallets.deleteImpact(w.uuid))
        wallets.deleteWallet(w.uuid)
        assertEquals(1_000_000L, store.mainBalance())
        assertTrue(wallets.wallets(includeArchived = true).isEmpty())
    }

    // ---- Transfers ----

    @Test fun transferWritesBothLegsWithTheImpliedRate() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        addMainIncome(1_000_000, day(0, 1))
        val before = store.mainBalance()

        val id = wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))

        assertEquals(before - 560_000, store.mainBalance())
        assertEquals(100_000L, wallets.balance(w.uuid))
        val entry = wallets.entries(w.uuid).first()
        assertEquals(WalletEntryKind.TransferIn, entry.kind)
        assertEquals(id, entry.transferUuid)
        assertEquals(5_600_000L, entry.rateMicros)
        assertEquals(560_000L, entry.counterAmountMinor)
        assertEquals(1, store.main.count { it.isWalletTransfer })

        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 50_000, 280_000, day(0, 9))
        assertEquals(50_000L, wallets.balance(w.uuid))
        assertEquals(before - 560_000 + 280_000, store.mainBalance())
    }

    @Test fun deletingEitherLegDeletesTheWholeTransfer() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val before = store.mainBalance()
        val id = wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        wallets.deleteEntry(wallets.entries(w.uuid).first().uuid)
        assertEquals(0L, wallets.balance(w.uuid))
        assertEquals(before, store.mainBalance())
        assertTrue(store.main.none { it.isWalletTransfer })

        // And from the main side.
        val id2 = wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        assertTrue(id != id2)
        wallets.deleteTransfer(wallets.mainLeg(id2)!!.let { store.main.first { r -> r.id == it.id }.walletTransferUuid!! })
        assertEquals(0L, wallets.balance(w.uuid))
    }

    @Test fun aFailedTransferWritesNeitherLeg() = runBlocking {
        val before = store.mainBalance()
        expectReason(WalletException.Reason.NotFound) {
            wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of("no-such-wallet"), 1, 1, day(0))
        }
        expectReason(WalletException.Reason.InvalidSides) {
            wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Main, 1, 1, day(0))
        }
        assertEquals(before, store.mainBalance())
        assertTrue(store.entryRows.isEmpty())
    }

    @Test fun replaceTransferKeepsOnePairWithTheNewAmounts() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val id = wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        wallets.replaceTransfer(id, WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 290_000, 50_000, day(0, 7), null, null, null)
        assertEquals(50_000L, wallets.balance(w.uuid))
        assertEquals(-290_000L, store.mainBalance())
        assertEquals(1, store.main.count { it.isWalletTransfer })
        assertEquals(5_800_000L, wallets.entries(w.uuid).single().rateMicros)
    }

    @Test fun transferEntryIsFoundFromTheMainLeg() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val id = wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        val leg = wallets.mainLeg(id)!!
        assertEquals(560_000L, leg.amount)
        assertEquals(false, leg.isIncome)
        assertEquals(id, wallets.transferEntry(leg.id)!!.transferUuid)
    }

    // ---- One budget per currency ----

    @Test fun walletExpensesFeedOnlyTheirCurrencyBudget() = runBlocking {
        val a = wallets.createWallet("Higlobe", "USD", 100_000)
        val b = wallets.createWallet("Wise", "USD", 100_000)
        wallets.setBudget("USD", month(0), 40_000)
        wallets.createAllocation("USD", month(0), "travel", 25_000, repeating = true)
        wallets.addEntry(a.uuid, WalletEntryKind.Expense, 5_000, day(0, 4), "Hotel", "travel")
        wallets.addEntry(b.uuid, WalletEntryKind.Expense, 20_500, day(0, 5), "Hotel 2", "travel")

        assertEquals(25_500L, wallets.usedTotal("USD", month(0)))
        assertEquals(40_000L, wallets.budgetAmount("USD", month(0)))
        assertEquals(40_000L, wallets.budgetAmount("USD", month(2)))
        val travel = wallets.categoryLines("USD", month(1)).first()
        assertEquals(25_000L, travel.allocated)
        assertEquals(0L, travel.used)
        assertTrue(store.main.isEmpty())
    }

    @Test fun transfersInAndOutAreNotWalletSpending() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        wallets.transfer(WalletTransferSide.Main, WalletTransferSide.Of(w.uuid), 560_000, 100_000, day(0, 6))
        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 10_000, 56_500, day(0, 7))
        assertEquals(0L, wallets.usedTotal("USD", month(0)))
    }

    @Test fun deletingAMonthsBudgetFallsBackToTheLastOneBefore() = runBlocking {
        wallets.createWallet("Higlobe", "USD", 0)
        wallets.setBudget("USD", month(0), 40_000)
        wallets.setBudget("USD", month(1), 50_000)
        assertEquals(50_000L, wallets.budgetAmount("USD", month(1)))
        wallets.deleteBudget("USD", month(1))
        assertEquals(40_000L, wallets.budgetAmount("USD", month(1)))
        assertNull(wallets.budgetAmount("USD", month(-1)))
    }

    @Test fun deletingLaterMonthsRemovesTheCategoryFromThatMonthOn() = runBlocking {
        wallets.createWallet("Higlobe", "USD", 0)
        wallets.createAllocation("USD", month(0), "travel", 25_000, repeating = true)
        wallets.deleteAllocation("USD", month(2), "travel", com.arthurrios.finova.domain.allocation.AllocationEditScope.ThisAndLater)
        assertEquals(25_000L, wallets.categoryLines("USD", month(1)).single().allocated)
        assertTrue(wallets.categoryLines("USD", month(2)).isEmpty())
    }

    @Test fun budgetCurrenciesListsLiveWalletsAndArchivedOnesWithABudget() = runBlocking {
        wallets.createWallet("Higlobe", "USD", 0)
        val eur = wallets.createWallet("Euro", "EUR", 0)
        val gbp = wallets.createWallet("Pound", "GBP", 0)
        wallets.setBudget("EUR", month(0), 1_000)
        wallets.setArchived(eur.uuid, true)
        wallets.setArchived(gbp.uuid, true)
        assertEquals(listOf("EUR", "USD"), wallets.budgetCurrencies(month(-12)))
    }

    // ---- Follows income per currency, Q4 = (b) ----

    @Test fun netAvailableCarriesANegativeMonth() {
        val jan = YearMonth.of(2026, 1)
        val out = WalletMath.netAvailable(mapOf(jan to 1_000_000L, jan.plusMonths(2) to 1_000_000L), mapOf(jan.plusMonths(1) to 560_000L))
        assertEquals(1_000_000L, out[jan])
        assertEquals(0L, out[jan.plusMonths(1)])
        assertEquals(440_000L, out[jan.plusMonths(2)])
        assertEquals(mapOf(jan to 5L), WalletMath.netAvailable(mapOf(jan to 5L), emptyMap()))
    }

    @Test fun usdFollowsIncomeIsNetOfTransfersOut() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        wallets.addEntry(w.uuid, WalletEntryKind.Income, 100_000, day(0, 5), "Salary", "salary")
        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 50_000, 280_000, day(0, 6))
        wallets.setFollowSettings("USD", WalletFollowSettings(isEnabled = true, percent = 80, startMonth = month(0)))
        assertEquals(50_000L, wallets.availableByMonth("USD")[month(0)])
        assertEquals(40_000L, wallets.budgetAmount("USD", month(0)))
    }

    // ---- Repeat and installments ----

    @Test fun recurringMakesEveryMonthToTheHorizonWithStableIds() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addRecurring(
            WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 4_240, day(0, 31), title = "AWS", category = "subscriptions")
        )
        assertTrue(rows.size > 12)
        val seriesUuid = rows.first().uuid
        assertEquals(DeterministicIdentity.walletRecurringInstance(seriesUuid, month(1)), rows[1].uuid)
        // March 31 → April 30.
        assertEquals(month(1).atEndOfMonth(), rows[1].date)
        assertEquals(4_240L, wallets.usedTotal("USD", month(5)))
        assertEquals(0, wallets.topUpSeries())
    }

    @Test fun installmentsPutTheRemainderOnTheFirst() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addInstallments(
            WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 10_000, day(0, 5), title = "Laptop"), 3,
        )
        assertEquals(listOf(3_334L, 3_333L, 3_333L), rows.map { it.amountMinor })
        assertEquals(listOf(1, 2, 3), rows.map { it.series!!.installmentNumber })
        assertEquals(10_000L, rows.sumOf { it.amountMinor })
    }

    @Test fun deletingOneRepeatMonthKeepsATombstoneSoTopUpNeverRemakesIt() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addRecurring(WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 1_000, day(0, 5)))
        wallets.deleteSeries(rows[2].uuid, SeriesDeleteOption.ThisOnly)
        assertEquals(0, wallets.topUpSeries())
        assertEquals(0L, wallets.usedTotal("USD", month(2)))
        assertEquals(1_000L, wallets.usedTotal("USD", month(3)))
    }

    @Test fun deletingThisAndLaterStopsTheSeries() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addRecurring(WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 1_000, day(0, 5)))
        wallets.deleteSeries(rows[2].uuid, SeriesDeleteOption.ThisAndLater)
        assertEquals(2, wallets.seriesEntries(rows[0].uuid).size)
        assertEquals(0, wallets.topUpSeries())
        assertEquals(month(1), store.entryRows.first().series!!.endPeriod)
    }

    @Test fun editThisAndNextChangesOnlyLaterMonthsAndTopUpCopiesIt() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addRecurring(WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 1_000, day(0, 5)))
        wallets.editSeries(rows[2].uuid, WalletEditScope.ThisAndNext, 2_000, day(2, 5), BusinessDayRule.Exact, "New", null, WalletEntryKind.Expense)
        assertEquals(1_000L, wallets.usedTotal("USD", month(1)))
        assertEquals(2_000L, wallets.usedTotal("USD", month(2)))
        assertEquals(2_000L, wallets.usedTotal("USD", month(10)))
    }

    @Test fun editingInstallmentsToFewerDeletesTheExtraOnes() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val rows = wallets.addInstallments(WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 9_000, day(0, 5)), 3)
        wallets.editSeries(rows[1].uuid, WalletEditScope.All, 10_000, day(0, 5), BusinessDayRule.Exact, null, null, WalletEntryKind.Expense, installmentCount = 2)
        val live = wallets.seriesEntries(rows[0].uuid)
        assertEquals(listOf(5_000L, 5_000L), live.map { it.amountMinor })
        assertEquals(0L, wallets.usedTotal("USD", month(2)))
    }

    // ---- Split ----

    @Test fun splittingAReaisIncomeSendsPartsToWalletsAndReleaseKeepsThem() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val income = addMainIncome(1_000_000, day(0, 1))
        wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 560_000, rateMicros = 5_600_000))) { null }
        assertEquals(100_000L, wallets.balance(w.uuid))
        assertEquals(setOf(income), wallets.splitIncomeIds())
        assertEquals(1, wallets.splitLegTransactionIds().size)
        assertEquals(1_000_000L - 560_000, store.mainBalance())

        wallets.releaseSplit(income, deleteParts = false)
        assertTrue(wallets.splitIncomeIds().isEmpty())
        assertEquals(100_000L, wallets.balance(w.uuid))
    }

    /** The main list hides the leg and shows only what stayed, foreign amount too (iOS rule). */
    @Test fun theMainListShowsOnlyWhatStayedOfASplitIncome() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val income = store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = TransactionType.Income, amount = 500_000, date = day(0, 1), budgetMonth = month(0),
                foreign = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 100_000),
            )
        )
        val other = addMainIncome(70_000, day(0, 2))
        wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 40_000))) { null }

        val listed = wallets.splitListed(store.mainRows())
        assertEquals("the leg is not a row", setOf(income, other), listed.map { it.id }.toSet())
        val shown = listed.single { it.id == income }
        assertEquals(500_000L - 200_000, shown.amount)
        assertEquals(60_000L, shown.foreign?.amount)
        assertEquals("other rows are untouched", 70_000L, listed.single { it.id == other }.amount)
        assertEquals("stored rows keep the whole income", 500_000L, store.mainRows().single { it.id == income }.amount)
        // The split mark: the dashboard marks rows whose id is in splitTotals (only the split income);
        // the wallet screen marks entries that point at an income splitIncome finds.
        assertEquals(setOf(income), wallets.splitTotals().keys)
        val part = wallets.splitEntries(income).single()
        assertTrue(part.splitOfTransactionId?.let { wallets.splitIncome(it) } != null)
    }

    @Test fun withNoSplitsTheMainListIsUnchanged() = runBlocking {
        val income = addMainIncome(70_000, day(0, 2))
        val rows = store.mainRows()
        assertEquals(rows, wallets.splitListed(rows))
        assertEquals(setOf(income), rows.map { it.id }.toSet())
    }

    /**
     * Arthur's bug (TestFlight 58): US$ 5.000 locked at R$ 5,60, US$ 2.000 to a USD wallet, US$ 3.000
     * stayed and the bank paid R$ 16.350,00. The amount received is for that share only: the
     * US$ 5.000 and the wallet's US$ 2.000 stay, and the main account keeps exactly R$ 16.350,00.
     */
    @Test fun amountReceivedOnASplitIncomeIsOnlyForTheShareThatStayed() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val locked = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 500_000, rateMicros = 5_600_000, lockedAt = 1)
        val income = store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = TransactionType.Income, amount = 2_800_000, date = day(0, 1), budgetMonth = month(0),
                foreign = locked,
            )
        )
        wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 200_000))) { null }
        assertEquals(1_680_000L, store.mainBalance())

        val parts = wallets.splitParts(income).map { it.sourceMinor }
        assertEquals(listOf(200_000L), parts)
        val r = com.arthurrios.finova.domain.fx.FxEditPlanner.received(locked, 1_635_000, "BRL", parts)!!
        assertEquals("the whole US$ amount never changes", 500_000L, r.foreign!!.amount)
        assertEquals("R$ 16.350 / US$ 3.000", 5_450_000L, r.foreign!!.rateMicros)
        assertTrue(r.foreign!!.isReceivedAmount)
        val i = store.main.indexOfFirst { it.id == income }
        store.main[i] = store.main[i].copy(amount = r.amount, foreign = r.foreign)
        wallets.resyncSplits(listOf(income)) { null }

        assertEquals("the main account keeps exactly what the bank paid", 1_635_000L, store.mainBalance())
        assertEquals("the wallet still has its US$ 2.000", 200_000L, wallets.balance(w.uuid))
        assertEquals(listOf(200_000L), wallets.splitParts(income).map { it.sourceMinor })
        assertEquals(500_000L, store.main.first { it.id == income }.foreign!!.amount)
    }

    /** Two USD wallets: the typed amount is for what stayed; both parts keep their dollars. */
    @Test fun amountReceivedWithTwoWalletsIsOnlyForTheShareThatStayed() = runBlocking {
        val a = wallets.createWallet("Higlobe", "USD", 0)
        val b = wallets.createWallet("Wise", "USD", 0)
        val locked = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 500_000, rateMicros = 5_600_000, lockedAt = 1)
        val income = store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = TransactionType.Income, amount = 2_800_000, date = day(0, 1), budgetMonth = month(0),
                foreign = locked,
            )
        )
        wallets.saveSplit(income, listOf(IncomeSplitPart(a.uuid, 150_000), IncomeSplitPart(b.uuid, 123_457))) { null }
        val parts = wallets.splitParts(income).map { it.sourceMinor }
        val r = com.arthurrios.finova.domain.fx.FxEditPlanner.received(locked, 1_234_567, "BRL", parts)!!
        val i = store.main.indexOfFirst { it.id == income }
        store.main[i] = store.main[i].copy(amount = r.amount, foreign = r.foreign)
        wallets.resyncSplits(listOf(income)) { null }

        assertEquals(1_234_567L, store.mainBalance())
        assertEquals(150_000L, wallets.balance(a.uuid))
        assertEquals(123_457L, wallets.balance(b.uuid))
    }

    /** Arthur's real row (TestFlight 58): US$ 12.647,96, US$ 10.300 to BTG, R$ 13.393,54 typed for the rest. */
    @Test fun repairOfAReceivedAmountSavedOnTheWholeSplitIncome() = runBlocking {
        val btg = wallets.createWallet("BTG Internacional", "USD", 0)
        val P = com.arthurrios.finova.domain.fx.FxEditPlanner
        val wholeRate = com.arthurrios.finova.domain.fx.FxMath.impliedRateMicros(1_339_354, 1_264_796, 2, 2)!!
        val bad = com.arthurrios.finova.domain.fx.ForeignAmount(
            "USD", 1_264_796, rateMicros = wholeRate, lockedAt = 1, entryRateMicros = 5_760_000, isReceivedAmount = true,
        )
        val income = store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = TransactionType.Income, amount = 1_339_354, date = day(0, 1), budgetMonth = month(0),
                foreign = bad,
            )
        )
        wallets.saveSplit(income, listOf(IncomeSplitPart(btg.uuid, 1_030_000))) { null }
        assertEquals("the bug: R$ 2.486,37 in the list", 248_637L, store.mainBalance())

        val parts = wallets.splitParts(income).map { it.sourceMinor }
        val fixed = P.repairReceivedOnSplit(bad, 1_339_354, parts, "BRL")!!
        assertEquals(1_264_796L, fixed.foreign!!.amount)
        assertEquals(5.7044, fixed.foreign!!.rateMicros!! / 1_000_000.0, 0.0001)
        val i = store.main.indexOfFirst { it.id == income }
        store.main[i] = store.main[i].copy(amount = fixed.amount, foreign = fixed.foreign)
        wallets.resyncSplits(listOf(income)) { null }

        assertEquals("the list shows R$ 13.393,54", 1_339_354L, store.mainBalance())
        assertEquals("BTG keeps US$ 10.300", 1_030_000L, wallets.balance(btg.uuid))
        assertNull("running it again changes nothing", P.repairReceivedOnSplit(fixed.foreign!!, fixed.amount, parts, "BRL"))
        assertNull("no split: never touched", P.repairReceivedOnSplit(bad, 1_339_354, emptyList(), "BRL"))
    }

    /** No split: the whole income is the share, so the typed amount is the whole row (as before). */
    @Test fun amountReceivedWithoutASplitIsTheWholeIncome() {
        val locked = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 500_000, rateMicros = 5_600_000, lockedAt = 1)
        val r = com.arthurrios.finova.domain.fx.FxEditPlanner.received(locked, 2_725_000, "BRL")!!
        assertEquals(2_725_000L, r.amount)
        assertEquals(500_000L, r.foreign!!.amount)
        assertEquals(5_450_000L, r.foreign!!.rateMicros)
        val all = com.arthurrios.finova.domain.fx.FxEditPlanner.received(locked, 2_725_000, "BRL", listOf(500_000L))!!
        assertEquals("everything went to wallets: the value is for the whole income", 2_725_000L, all.amount)
        assertNull(com.arthurrios.finova.domain.fx.FxEditPlanner.received(locked, 2_725_000, "BRL", listOf(600_000L)))
    }

    /** "Enter final value" on an income kept in a wallet of another currency (Arthur 2026-12-31). */
    @Test fun aFinalValueOnAWalletIncome() = runBlocking {
        val w = wallets.createWallet("Wise", "EUR", 0)
        val day = month(0).atDay(9)
        val e = wallets.addEntry(w.uuid, WalletEntryKind.Income, 100_000, day, "Pay", null, 6_000_000, 600_000)
        assertFalse(e.hasFinalValue)
        wallets.setFinalValue(e.uuid, 580_000)
        val typed = wallets.entry(e.uuid)!!
        assertTrue(typed.hasFinalValue)
        assertEquals(580_000L, typed.counterAmountMinor)
        assertEquals(100_000L, typed.amountMinor)
        wallets.updateEntry(e.uuid, 100_000, day.plusDays(2), "Pay 2", null)
        assertEquals(580_000L, wallets.entry(e.uuid)!!.counterAmountMinor)
        wallets.updateEntry(e.uuid, 200_000, day, "Pay 2", null)
        assertEquals("a new amount keeps its rate", 1_160_000L, wallets.entry(e.uuid)!!.counterAmountMinor)
        wallets.setFinalValue(e.uuid, null)
        val back = wallets.entry(e.uuid)!!
        assertFalse(back.hasFinalValue)
        assertEquals(1_200_000L, back.counterAmountMinor)
    }

    /** US$ 1.000 at R$ 5 = R$ 5.000; half goes to the USD wallet. The rate moves to R$ 6: the part follows. */
    @Test fun resyncMovesASplitPartWithItsIncomesRate() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val income = store.insertMainRow(
            com.arthurrios.finova.domain.model.Transaction(
                title = "Salary", category = com.arthurrios.finova.domain.model.TransactionCategory.Salary,
                type = TransactionType.Income, amount = 500_000, date = day(0, 1), budgetMonth = month(0),
                foreign = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 100_000),
            )
        )
        wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 50_000))) { null }
        val part = wallets.splitEntries(income).single()
        assertEquals(250_000L, wallets.mainLeg(part.transferUuid!!)?.amount)
        assertEquals(50_000L, wallets.balance(w.uuid))

        val i = store.main.indexOfFirst { it.id == income }
        store.main[i] = store.main[i].copy(amount = 600_000)
        wallets.resyncSplits(listOf(income)) { null }
        val after = wallets.splitEntries(income).single()
        assertEquals(300_000L, wallets.mainLeg(after.transferUuid!!)?.amount)
        assertEquals(50_000L, wallets.balance(w.uuid))
        assertEquals(600_000L - 300_000, store.mainBalance())
        // Updated where it is (iOS 3e5c0c9c): two devices that both reprice edit the same rows, so
        // sync keeps one value and the part never counts twice.
        assertEquals(part.transferUuid, after.transferUuid)
        assertEquals(part.uuid, after.uuid)
        assertTrue("no deleted copy left behind", store.entryRows.none { it.isDeleted })
        assertEquals(1, store.main.count { it.walletTransferUuid == part.transferUuid })
        assertEquals("the wallet side knows the new main amount", 300_000L, after.counterAmountMinor)
    }

    @Test fun aSplitPartThatCannotBePricedStopsTheSave() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val income = addMainIncome(1_000_000, day(0, 1))
        expectReason(WalletException.Reason.InvalidAmount) {
            wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 560_000))) { null }
        }
        assertTrue(store.entryRows.isEmpty())
    }

    // ---- Split: a moved income, and a split for a whole series (iOS applySplitToSeries) ----

    @Test fun aMovedIncomeTakesTheNewDaysRate() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val income = addMainIncome(1_000_000, day(0, 1))
        wallets.saveSplit(income, listOf(IncomeSplitPart(w.uuid, 560_000, 5_600_000))) { null }
        assertEquals(100_000L, wallets.balance(w.uuid))
        val i = store.main.indexOfFirst { it.id == income }
        store.main[i] = store.main[i].copy(date = day(0, 5))
        val parts = wallets.splitParts(income)
        wallets.saveSplit(income, parts, previousDate = day(0, 1), dayRate = { _, d -> if (d == day(0, 5)) 7_000_000L else null }) { null }
        assertEquals(80_000L, wallets.balance(w.uuid))
        assertEquals(day(0, 5), wallets.splitEntries(income).single().date)
    }

    private suspend fun addSeries(amounts: List<Long>): List<Long> {
        val ids = amounts.mapIndexed { n, amount -> addMainIncome(amount, day(n, 5)) }
        for ((n, id) in ids.withIndex()) {
            val i = store.main.indexOfFirst { it.id == id }
            store.main[i] = store.main[i].copy(parentTransactionId = ids.first(), seriesPeriod = month(n), isRecurring = n == 0)
        }
        return ids
    }

    @Test fun aSeriesSplitReachesThisAndLaterMonths() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val ids = addSeries(listOf(1_000_000, 1_000_000, 1_000_000))
        wallets.applySplitToSeries(ids[1], listOf(IncomeSplitPart(w.uuid, 500_000, 5_000_000)), futureOnly = true, cachedRate = { null })
        assertTrue(wallets.splitEntries(ids[0]).isEmpty())
        assertEquals(1, wallets.splitEntries(ids[1]).size)
        assertEquals(1, wallets.splitEntries(ids[2]).size)
        assertEquals(200_000L, wallets.balance(w.uuid))

        // "All" again: every month has one part, the old ones replaced.
        wallets.applySplitToSeries(ids[1], wallets.splitParts(ids[1]), futureOnly = false, cachedRate = { null })
        assertEquals(listOf(1, 1, 1), ids.map { wallets.splitEntries(it).size })
        assertEquals(300_000L, wallets.balance(w.uuid))
    }

    @Test fun aMonthTooSmallStopsTheWholeSeriesSplit() = runBlocking {
        val w = wallets.createWallet("Higlobe", "USD", 0)
        val ids = addSeries(listOf(1_000_000, 1_000_000, 300_000))
        expectReason(WalletException.Reason.InvalidAmount) {
            wallets.applySplitToSeries(ids[0], listOf(IncomeSplitPart(w.uuid, 500_000, 5_000_000)), futureOnly = false, cachedRate = { null })
        }
        assertTrue(store.entryRows.isEmpty())
    }
}
