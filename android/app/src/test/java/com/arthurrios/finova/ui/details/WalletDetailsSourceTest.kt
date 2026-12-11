package com.arthurrios.finova.ui.details

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesEditOption
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import com.arthurrios.finova.domain.wallet.InMemoryWalletStore
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

/** A wallet entry read and changed through the main Transaction Details screen (iOS WalletLedger.transaction). */
class WalletDetailsSourceTest {
    private val today = LocalDate.of(2026, 12, 10)
    private var counter = 0L
    private val store = InMemoryWalletStore()
    private val service = WalletService(store, { "BRL" }, today = { today }, now = { ++counter })

    @Test fun aPlainExpenseIsOneRowInItsWalletAndSavesBack() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        val e = service.addEntry(w.uuid, WalletEntryKind.Expense, 4_500, today, null, "market")
        val source = WalletDetailsSource(service, e.uuid, categoryName = { "Food" })
        val row = source.rows.first().single()
        assertEquals(source.openedId, row.id)
        assertEquals("Food", row.title)
        assertEquals(TransactionType.Expense, row.type)
        assertEquals(TransactionMode.Normal, row.mode)
        assertEquals("USD", source.currency)

        source.saveOneOff(row, TransactionDraft("Lunch", TransactionCategory.Market, TransactionType.Expense, 5_000, today, BusinessDayRule.Exact))
        val saved = service.entry(e.uuid)!!
        assertEquals(5_000L, saved.amountMinor)
        assertEquals("Lunch", saved.title)

        source.delete(source.rows.first().single(), SeriesDeleteOption.ThisOnly)
        assertNull(service.entry(e.uuid))
        assertTrue(source.rows.first().isEmpty())
    }

    @Test fun installmentsShowAsAMainSeriesAndEditAsAWhole() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        val rows = service.addInstallments(WalletService.SeriesDraft(w.uuid, WalletEntryKind.Expense, 9_000, today), 3)
        val source = WalletDetailsSource(service, rows[1].uuid)
        val family = source.rows.first()
        assertEquals(3, family.size)
        val opened = family.single { it.id == source.openedId }
        assertEquals(TransactionMode.Installments, opened.mode)
        assertEquals(2, opened.installmentNumber)
        assertEquals(setOf(SeriesRules.seriesId(opened)), family.map { SeriesRules.seriesId(it) }.toSet())

        source.saveSeries(opened, TransactionDraft("Phone", TransactionCategory.Miscellaneous, TransactionType.Expense, 10_000, today), SeriesEditOption.All, installmentCount = 2)
        assertEquals(listOf(5_000L, 5_000L), service.seriesEntries(rows[0].uuid).map { it.amountMinor })
    }

    @Test fun transfersAreNotRows() = runBlocking {
        val w = service.createWallet("Higlobe", "USD", 0)
        val e = service.addEntry(w.uuid, WalletEntryKind.Adjustment, 1_000, today, null, null)
        assertNull(WalletDetailsSource(service, e.uuid).transaction(e))
    }
}
