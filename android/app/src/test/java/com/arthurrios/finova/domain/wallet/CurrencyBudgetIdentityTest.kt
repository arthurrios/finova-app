package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import java.time.LocalDate
import java.time.YearMonth
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/**
 * A currency budget month gets the uuid iOS derives (`DeterministicIdentity.currencyBudget`), so an
 * iPhone and an Android phone that set the same group month write one row, not two.
 */
class CurrencyBudgetIdentityTest {
    @Test fun theNameAndTheUuidMatchIos() {
        // Expected values: RFC 4122 v5 over the shared namespace (Python uuid.uuid5), the same as iOS.
        assertEquals("CA97B08B-1F56-5AC4-A888-EFBBBAA2A285", DeterministicIdentity.currencyBudget("group:G-1", "USD", YearMonth.of(2027, 7)))
        assertEquals("529EE17E-DDAE-59CA-926C-7E3466500037", DeterministicIdentity.currencyBudget("uid-arthur", "USD", YearMonth.of(2027, 7)))
    }

    private class DerivingStore(private val owner: String) : WalletStore by InMemoryWalletStore() {
        override suspend fun derivedCurrencyBudgetUuid(currency: String, month: YearMonth): String? {
            val uuid = DeterministicIdentity.currencyBudget(owner, currency, month)
            return uuid.takeIf { id -> currencyBudgets().none { it.uuid == id } }
        }
    }

    @Test fun twoPhonesInOneGroupDeriveOneRowAndAHeldUuidFallsBackToRandom() = runBlocking {
        val today = LocalDate.of(2027, 7, 10)
        val a = DerivingStore("group:G-1")
        val b = DerivingStore("group:G-1")
        WalletService(a, { "BRL" }, today = { today }).setBudget("USD", YearMonth.of(2027, 7), 40_000)
        WalletService(b, { "BRL" }, today = { today }).setBudget("USD", YearMonth.of(2027, 7), 50_000)
        assertEquals(a.currencyBudgets().single().uuid, b.currencyBudgets().single().uuid)
        assertEquals("CA97B08B-1F56-5AC4-A888-EFBBBAA2A285", a.currencyBudgets().single().uuid)

        // Another month already holds the derived uuid (an older row): this month gets a random one.
        val c = DerivingStore("group:G-1")
        c.upsertCurrencyBudget(CurrencyBudgetRow("USD", YearMonth.of(2027, 6), 1, "CA97B08B-1F56-5AC4-A888-EFBBBAA2A285", false))
        WalletService(c, { "BRL" }, today = { today }).setBudget("USD", YearMonth.of(2027, 7), 40_000)
        val july = c.currencyBudgets().single { it.month == YearMonth.of(2027, 7) }
        assertNotEquals("CA97B08B-1F56-5AC4-A888-EFBBBAA2A285", july.uuid)
    }
}
