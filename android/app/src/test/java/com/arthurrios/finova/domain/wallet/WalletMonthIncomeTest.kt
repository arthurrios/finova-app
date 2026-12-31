package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/**
 * "Income this month" on the Wallets tab: mixed currencies add up in the main currency, transfers
 * are not income, a received income keeps its value of the day, a future one uses today's rate (≈),
 * and a currency with no rate keeps its own figure out of the total.
 */
class WalletMonthIncomeTest {
    private val december = YearMonth.of(2026, 12)
    private val today = LocalDate.of(2026, 12, 10)
    private val usd = Wallet("usd", "Higlobe", "USD", 0, LocalDate.of(2026, 1, 1), sortOrder = 0)
    private val eur = Wallet("eur", "Wise", "EUR", 0, LocalDate.of(2026, 1, 1), sortOrder = 1)
    /** US$ 1 = R$ 5,00 and € 1 = R$ 6,00 today. */
    private val rates = mapOf("USD" to 5_000_000L, "EUR" to 6_000_000L)

    private fun entry(
        uuid: String, wallet: String, amount: Long, date: LocalDate,
        kind: WalletEntryKind = WalletEntryKind.Income, kept: Long? = null, transfer: String? = null,
    ) = WalletEntry(
        uuid, wallet, kind, amount, date, transferUuid = transfer,
        counterCurrency = kept?.let { "BRL" }, counterAmountMinor = kept,
    )

    private fun summary(
        entries: List<WalletEntry>, main: Long = 0, wallets: List<Wallet> = listOf(usd, eur), rates: Map<String, Long> = this.rates,
    ) = WalletMonthIncome.summary(december, "BRL", main, wallets, entries, rates, today)

    @Test fun mixedCurrenciesAddUpInTheMainCurrency() {
        val s = summary(
            listOf(
                entry("a", "usd", 100_000, december.atDay(5), kept = 520_000),
                entry("b", "eur", 20_000, december.atDay(3), kept = 118_000),
            ),
            main = 1_000_000,
        )
        assertEquals(listOf(null, "usd", "eur"), s.rows.map { it.walletUuid })
        assertEquals(listOf(1_000_000L, 100_000L, 20_000L), s.rows.map { it.ownMinor })
        assertEquals(listOf(1_000_000L, 520_000L, 118_000L), s.rows.map { it.mainMinor })
        assertEquals(1_638_000L, s.totalMainMinor)
        assertFalse(s.isEstimate)
        assertEquals(emptyList<String>(), s.missingRateCurrencies)
    }

    @Test fun aFinalValueCountsBeforePaydayWithNoEstimate() {
        val s = summary(listOf(entry("a", "usd", 100_000, december.atDay(20), kept = 545_000).copy(marketRateMicros = 5_000_000)))
        assertEquals(545_000L, s.totalMainMinor)
        assertFalse(s.isEstimate)
    }

    /**
     * A R$ 10.000 salary split: R$ 6.000 sent to the USD wallet (US$ 1.150 arrived) and R$ 1.000 to
     * the EUR wallet. Each part shows in its wallet; Main keeps R$ 3.000; the total is still R$ 10.000.
     */
    @Test fun splitIncomeShowsEachPartInItsWallet() {
        val day = LocalDate.of(2026, 12, 5)
        val toUsd = entry("p1", "usd", 115_000, day, WalletEntryKind.TransferIn, kept = 600_000, transfer = "t1").copy(splitOfTransactionId = 42)
        val toEur = entry("p2", "eur", 16_000, day, WalletEntryKind.TransferIn, kept = 100_000, transfer = "t2").copy(splitOfTransactionId = 42)
        // A part of an income from another month stays out.
        val other = entry("p3", "usd", 9_000, day, WalletEntryKind.TransferIn, kept = 50_000, transfer = "t3").copy(splitOfTransactionId = 99)
        val s = WalletMonthIncome.summary(
            december, "BRL", 1_000_000, listOf(usd, eur), listOf(toUsd, toEur, other), rates, today, mainIncomeIds = setOf(42L),
        )
        assertEquals(listOf(300_000L, 115_000L, 16_000L), s.rows.map { it.ownMinor })
        assertEquals(listOf(300_000L, 600_000L, 100_000L), s.rows.map { it.mainMinor })
        assertEquals(1_000_000L, s.totalMainMinor)
        assertFalse(s.isEstimate)
        // An archived wallet that got a part still shows.
        val archived = eur.copy(isArchived = true)
        assertEquals(listOf("usd", "eur"), WalletMonthIncome.shownWallets(listOf(usd, archived), listOf(toEur), december, setOf(42L)).map { it.uuid })
    }

    @Test fun transfersAndUnlinkedSplitPartsAreNotIncome() {
        val s = summary(
            listOf(
                entry("in", "usd", 50_000, december.atDay(2), WalletEntryKind.TransferIn, kept = 250_000, transfer = "t1"),
                entry("out", "eur", 10_000, december.atDay(2), WalletEntryKind.TransferOut, transfer = "t2"),
                entry("x", "usd", 5_000, december.atDay(2), WalletEntryKind.Expense),
                entry("adj", "usd", 1_000, december.atDay(2), WalletEntryKind.Adjustment),
                entry("split", "usd", 30_000, december.atDay(2), WalletEntryKind.TransferIn, transfer = "t3").copy(splitOfTransactionId = 7),
                entry("gone", "usd", 70_000, december.atDay(2), kept = 350_000).copy(isDeleted = true),
            ),
        )
        assertEquals(listOf(0L, 0L, 0L), s.rows.map { it.ownMinor })
        assertEquals(0L, s.totalMainMinor)
        assertTrue(s.isEmpty)
    }

    @Test fun receivedIncomeKeepsItsDayValueAndFutureIncomeUsesTodaysRate() {
        val s = summary(
            listOf(
                entry("past", "usd", 100_000, december.atDay(5), kept = 520_000),
                // Arrives on the 20th: today's R$ 5,00, even though a value was kept at save.
                entry("future", "usd", 100_000, december.atDay(20), kept = 530_000),
            ),
        )
        assertEquals(520_000L + 500_000L, s.rows[1].mainMinor)
        assertTrue(s.rows[1].isEstimate)
        assertTrue(s.isEstimate)
        assertFalse(s.rows[2].isEstimate)
    }

    @Test fun receivedIncomeWithNoKeptValueUsesTodaysRate() {
        val s = summary(listOf(entry("repeat", "eur", 10_000, december.atDay(1))))
        assertEquals(60_000L, s.rows[2].mainMinor)
        assertTrue(s.rows[2].isEstimate)
    }

    @Test fun missingRateKeepsOwnFigureOutOfTheTotal() {
        val s = summary(
            listOf(
                entry("a", "usd", 100_000, december.atDay(5), kept = 520_000),
                entry("b", "eur", 20_000, december.atDay(15)),
            ),
            main = 200_000, rates = mapOf("USD" to 5_000_000L),
        )
        assertEquals(20_000L, s.rows[2].ownMinor)
        assertNull(s.rows[2].mainMinor)
        assertFalse(s.rows[2].isEstimate)
        assertEquals(listOf("EUR"), s.missingRateCurrencies)
        assertEquals(720_000L, s.totalMainMinor)
    }

    @Test fun otherMonthsAndUnlistedWalletsAreLeftOut() {
        val s = summary(
            listOf(
                entry("nov", "usd", 100_000, LocalDate.of(2026, 11, 28), kept = 500_000),
                entry("jan", "usd", 100_000, LocalDate.of(2027, 1, 5), kept = 500_000),
                entry("eur", "eur", 100_000, december.atDay(5), kept = 600_000),
            ),
            wallets = listOf(usd),
        )
        assertEquals(2, s.rows.size)
        assertEquals(0L, s.rows[1].ownMinor)
        assertEquals(0L, s.totalMainMinor)
    }

    @Test fun emptyMonthStillListsEveryAccountAndNeedsNoRate() {
        val s = summary(emptyList(), rates = emptyMap())
        assertEquals(listOf(null, "usd", "eur"), s.rows.map { it.walletUuid })
        assertEquals(listOf(0L, 0L, 0L), s.rows.map { it.mainMinor })
        assertTrue(s.isEmpty)
        assertFalse(s.isEstimate)
        assertEquals(emptyList<String>(), s.missingRateCurrencies)
    }

    @Test fun archivedWalletShowsOnlyWithIncome() {
        val old = Wallet("old", "Old", "USD", 0, LocalDate.of(2026, 1, 1), isArchived = true)
        val other = Wallet("old2", "Older", "USD", 0, LocalDate.of(2026, 1, 1), isArchived = true)
        val shown = WalletMonthIncome.shownWallets(
            listOf(usd, old, other), listOf(entry("a", "old", 1_000, december.atDay(2))), december,
        )
        assertEquals(listOf("usd", "old"), shown.map { it.uuid })
    }

    @Test fun mainIncomeSkipsTransferLegsAndCountsFxSalaryInReais() = runBlocking {
        val store = InMemoryWalletStore()
        val wallets = WalletService(store, { "BRL" }, today = { today })
        val w = wallets.createWallet("Higlobe", "USD", 0)
        store.insertMainRow(
            Transaction(
                title = "Salary", category = TransactionCategory.Salary, type = TransactionType.Income,
                amount = 1_000_000, date = december.atDay(1), budgetMonth = december,
            )
        )
        store.insertMainRow(
            Transaction(
                title = "US salary", category = TransactionCategory.Salary, type = TransactionType.Income,
                amount = 520_000, date = december.atDay(5), budgetMonth = december,
                foreign = com.arthurrios.finova.domain.fx.ForeignAmount("USD", 100_000),
            )
        )
        // Wallet → main: an income row on the main side, but only money moving between accounts.
        wallets.transfer(WalletTransferSide.Of(w.uuid), WalletTransferSide.Main, 10_000, 56_500, december.atDay(9))
        assertEquals(1_520_000L, WalletMonthIncome.mainIncome(store.main, december))
        assertEquals(0L, WalletMonthIncome.mainIncome(store.main, december.plusMonths(1)))
    }
}
