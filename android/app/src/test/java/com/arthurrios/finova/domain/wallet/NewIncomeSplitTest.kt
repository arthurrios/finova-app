package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.data.repo.SplitDelete
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import com.arthurrios.finova.ui.addtransaction.SplitAmounts
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDate

/**
 * "Split across wallets" on a NEW income of every kind (Arthur 2026-12-18): a repeating income puts
 * its parts on every month, installments on every installment, months the top-up makes later copy
 * them, and deleting "this and later" takes those months' parts with them.
 *
 * The series rows are made by the same rules the repository uses (`SeriesRules`), in memory.
 */
class NewIncomeSplitTest {
    private lateinit var store: InMemoryWalletStore
    private lateinit var wallets: WalletService
    private val today = LocalDate.of(2026, 3, 15)
    private var counter = 0L

    @Before fun setUp() {
        store = InMemoryWalletStore()
        wallets = WalletService(store, { "BRL" }, today = { today }, now = { ++counter })
    }

    private fun draft(amount: Long) = TransactionDraft(
        title = "Salary", category = TransactionCategory.Salary, type = TransactionType.Income,
        amount = amount, date = LocalDate.of(2026, 3, 5),
    )

    /** `FinanceRepository.addRecurring`: the parent (the first month, linked to itself), then the months ahead. */
    private suspend fun addRecurring(amount: Long, on: LocalDate = today): Long {
        val parentId = store.insertMainRow(SeriesRules.recurringParent(draft(amount)))
        val i = store.main.indexOfFirst { it.id == parentId }
        store.main[i] = store.main[i].copy(parentTransactionId = parentId)
        materialize(on)
        return parentId
    }

    /** `FinanceRepository.materializeRecurring`: the missing months; returns their ids. */
    private suspend fun materialize(on: LocalDate): List<Long> =
        SeriesRules.missingOccurrences(store.main.toList(), emptySet(), on).map { store.insertMainRow(it) }

    private fun incomeMonths(parentId: Long) =
        store.main.filter { (it.parentTransactionId == parentId || it.id == parentId) && it.type == TransactionType.Income }

    /** `FinanceRepository.deleteActed`: the series rows, their parts' main legs, and the wallet side of those transfers. */
    private suspend fun delete(target: Transaction, option: SeriesDeleteOption) {
        val rows = store.main.toList()
        val series = SeriesRules.deletion(target, option, rows)
        val legs = SplitDelete.partLegIds(
            series.deleteIds, store.entryRows.map { SplitDelete.Part(it.splitOfTransactionId, it.transferUuid, it.isDeleted) }, rows,
        )
        val gone = series.deleteIds + legs
        val transfers = rows.filter { it.id in gone }.mapNotNull { it.walletTransferUuid }.toSet()
        store.upsertEntries(store.entryRows.filter { it.transferUuid in transfers }.map { it.copy(isDeleted = true) })
        store.deleteMainRows(gone.toList())
    }

    @Test fun aNewRepeatingIncomeGetsItsPartsInEveryMonth() = runBlocking {
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        val parentId = addRecurring(1_000_000)
        val months = incomeMonths(parentId)
        assertEquals("this month and 36 ahead", 37, months.size)

        // What the dashboard does after addRecurring (DashboardViewModel.saveSeriesSplit).
        wallets.applySplitToSeries(parentId, listOf(IncomeSplitPart(nubank.uuid, 300_000)), futureOnly = false, cachedRate = { null })

        assertTrue("every month has one part", months.all { wallets.splitEntries(it.id).size == 1 })
        assertEquals(37 * 300_000L, wallets.balance(nubank.uuid))
        assertEquals("each income counts once, whole; its part moves money to the wallet",
            37 * 1_000_000L - 37 * 300_000L, store.mainBalance())
    }

    private val failures = com.arthurrios.finova.ui.wallets.SeriesSplitFailures

    /** What DashboardViewModel.saveSeriesSplit calls after the create. */
    private suspend fun saveNewSeriesSplit(firstMonthId: Long?, parts: List<IncomeSplitPart>, log: (Throwable) -> Unit = {}) =
        failures.saveForNewSeries(firstMonthId, log) { id ->
            wallets.applySplitToSeries(id, parts, futureOnly = false, cachedRate = { null })
        }

    /** A part bigger than the income: no month gets parts, and the app shows "split saved for no other month". */
    @Test fun aSplitTooBigForTheIncomeWritesNothingAndTellsTheUser() = runBlocking {
        failures.dismiss()
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        val parentId = addRecurring(1_000_000)
        var logged: Throwable? = null

        val saved = saveNewSeriesSplit(parentId, listOf(IncomeSplitPart(nubank.uuid, 2_000_000))) { logged = it }

        assertEquals(false, saved)
        assertTrue("the failure is logged", logged != null)
        assertTrue("the message waits for the user, even with no screen listening", failures.pending.value)
        assertTrue("no month got a part", incomeMonths(parentId).all { wallets.splitEntries(it.id).isEmpty() })
        assertEquals(0L, wallets.balance(nubank.uuid))
        failures.dismiss()
        assertEquals(false, failures.pending.value)
    }

    /** The first installment could not be found: nothing is written, and the user is told. */
    @Test fun noFirstMonthTellsTheUser() = runBlocking {
        failures.dismiss()
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        var logged: Throwable? = null
        val saved = saveNewSeriesSplit(null, listOf(IncomeSplitPart(nubank.uuid, 1_000))) { logged = it }
        assertEquals(false, saved)
        assertTrue(logged != null)
        assertTrue(failures.pending.value)
        failures.dismiss()
    }

    @Test fun aSplitThatFitsIsSavedWithoutAMessage() = runBlocking {
        failures.dismiss()
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        val parentId = addRecurring(1_000_000)
        val saved = saveNewSeriesSplit(parentId, listOf(IncomeSplitPart(nubank.uuid, 300_000)))
        assertEquals(true, saved)
        assertEquals(false, failures.pending.value)
        assertEquals(37 * 300_000L, wallets.balance(nubank.uuid))
    }

    @Test fun deletingThisAndLaterTakesThoseMonthsParts() = runBlocking {
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        val parentId = addRecurring(1_000_000)
        wallets.applySplitToSeries(parentId, listOf(IncomeSplitPart(nubank.uuid, 300_000)), futureOnly = false, cachedRate = { null })

        val months = incomeMonths(parentId).sortedBy { it.seriesPeriod ?: it.budgetMonth }
        delete(months[3], SeriesDeleteOption.ThisAndLater)

        val left = incomeMonths(parentId)
        assertEquals("the first three months stay", 3, left.size)
        assertEquals("only their parts stay", 3 * 300_000L, wallets.balance(nubank.uuid))
        assertEquals(3, store.entryRows.count { !it.isDeleted })
        assertEquals("no leftover 'To Nubank' leg in the main account", 3 * 700_000L, store.mainBalance())
    }

    @Test fun monthsTheTopUpMakesLaterCopyTheParts() = runBlocking {
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        val parentId = addRecurring(1_000_000)
        wallets.applySplitToSeries(parentId, listOf(IncomeSplitPart(nubank.uuid, 300_000)), futureOnly = false, cachedRate = { null })

        // Two months later the rolling top-up makes two more months.
        val made = materialize(today.plusMonths(2))
        assertEquals(2, made.size)
        assertEquals(made, wallets.copySplitToNewMonths(made, cachedRate = { null }))
        assertTrue(made.all { wallets.splitEntries(it).size == 1 })
        assertEquals(39 * 300_000L, wallets.balance(nubank.uuid))

        // Running it again changes nothing (a month with parts is left alone).
        assertEquals(emptyList<Long>(), wallets.copySplitToNewMonths(made, cachedRate = { null }))
        assertEquals(39 * 300_000L, wallets.balance(nubank.uuid))
    }

    @Test fun aSeriesWithoutPartsStaysWithoutParts() = runBlocking {
        wallets.createWallet("Nubank", "BRL", 0)
        addRecurring(1_000_000)
        val made = materialize(today.plusMonths(1))
        assertEquals(emptyList<Long>(), wallets.copySplitToNewMonths(made, cachedRate = { null }))
        assertTrue(store.entryRows.isEmpty())
    }

    @Test fun aNewInstallmentIncomeGetsItsPartsInEveryInstallment() = runBlocking {
        val nubank = wallets.createWallet("Nubank", "BRL", 0)
        // `FinanceRepository.addInstallments`: a hidden parent of amount 0, then the installments.
        val (parent, children) = SeriesRules.installmentSeries(draft(1_000_001), 3)
        val parentId = store.insertMainRow(parent)
        val ids = children.map { store.insertMainRow(it.copy(parentTransactionId = parentId)) }

        // The sheet offers the split on the smallest installment.
        val each = SplitAmounts.perMonth(1_000_001, 3)
        assertEquals(333_333L, each)
        wallets.applySplitToSeries(ids.first(), listOf(IncomeSplitPart(nubank.uuid, each)), futureOnly = false, cachedRate = { null })

        assertTrue(ids.all { wallets.splitEntries(it).size == 1 })
        assertTrue("the hidden parent never gets parts", wallets.splitEntries(parentId).isEmpty())
        assertEquals(3 * 333_333L, wallets.balance(nubank.uuid))
    }

    @Test fun theSplitAmountOfOneMonth() {
        assertEquals(1_000L, SplitAmounts.perMonth(1_000, null))
        assertEquals("one installment is the whole amount", 1_000L, SplitAmounts.perMonth(1_000, 1))
        assertEquals(333L, SplitAmounts.perMonth(1_000, 3))
    }
}
