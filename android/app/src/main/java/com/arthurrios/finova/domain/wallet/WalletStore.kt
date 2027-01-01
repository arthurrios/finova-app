package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.model.Transaction
import java.time.YearMonth

/** One currency's budget for a month on (iOS `CurrencyBudgets`). A month with none uses the last one set before it. */
data class CurrencyBudgetRow(
    val currency: String,
    val month: YearMonth,
    val amount: Long,
    val uuid: String = "",
    val isDeleted: Boolean = false,
)

/**
 * One category's allocation in a wallet currency (iOS `CurrencyBudgetAllocations`): from [month] on
 * when it repeats, else for [month] only. [WalletAllocationPlan] has the rules.
 */
data class CurrencyAllocationRow(
    val id: Long = 0,
    val uuid: String = "",
    val currency: String,
    val month: YearMonth,
    val categoryKey: String,
    val amount: Long,
    val isRecurring: Boolean = true,
    val isDeleted: Boolean = false,
    /** How it repeats (`RepeatRule` text), on a row for its own month only. See `AllocationRepeats`. */
    val repeatRule: String? = null,
)

/** "Budget follows income" for one wallet currency (keyed per currency and account). */
data class WalletFollowSettings(
    val isEnabled: Boolean = false,
    val percent: Int = 100,
    val startMonth: YearMonth? = null,
    /** Months that keep a fixed budget while the switch is on. */
    val optedOutMonths: Set<YearMonth> = emptySet(),
    /** Months linked to their income one by one (at 100%), whatever the switch says. */
    val linkedMonths: Set<YearMonth> = emptySet(),
)

/**
 * Where [WalletService] reads and writes. The app uses Room ([com.arthurrios.finova.data.repo.RoomWalletStore]);
 * the tests use an in-memory copy, so every wallet rule runs as a plain JVM test.
 *
 * Reads return every row, soft-deleted ones too; the service filters. Writes are upserts by uuid.
 */
interface WalletStore {
    /** All or nothing: a failure inside [block] writes none of it. */
    suspend fun <T> inTransaction(block: suspend () -> T): T

    /** One delete act (`DeleteAct` on Android's database): a big delete sends a delete note. */
    suspend fun <T> deleteAct(block: suspend () -> T): T = block()

    suspend fun wallets(): List<Wallet>
    suspend fun upsertWallet(wallet: Wallet)

    suspend fun entries(): List<WalletEntry>
    suspend fun upsertEntries(entries: List<WalletEntry>)

    suspend fun currencyBudgets(): List<CurrencyBudgetRow>

    /**
     * The uuid every device derives for this space's (currency, month) budget, or null when another
     * row already holds it (that month then keeps a random uuid, as on iOS).
     */
    suspend fun derivedCurrencyBudgetUuid(currency: String, month: java.time.YearMonth): String? = null
    suspend fun upsertCurrencyBudget(row: CurrencyBudgetRow)

    suspend fun currencyAllocations(): List<CurrencyAllocationRow>
    suspend fun insertCurrencyAllocation(row: CurrencyAllocationRow)
    /** Writes the amount, the rule and the deleted mark of a stored row, by its id. */
    suspend fun updateCurrencyAllocation(row: CurrencyAllocationRow)
    /** Throws when this login may not edit or delete [row] (family groups). */
    suspend fun requireAllocationRight(row: CurrencyAllocationRow, delete: Boolean) {}

    /** The main ledger: a transfer's main-currency leg is an ordinary `transactions` row. */
    suspend fun insertMainRow(row: Transaction): Long
    suspend fun mainRows(): List<Transaction>
    suspend fun deleteMainRows(ids: List<Long>)
    /** Sets a main row's amount in place (sync sends only that field). */
    suspend fun setMainRowAmount(id: Long, amount: Long)

    /** The cards of the space, deleted ones too, their statements, and the rows they are read with. */
    suspend fun creditCards(): List<com.arthurrios.finova.domain.model.CreditCard> = emptyList()
    suspend fun cardStatements(): List<com.arthurrios.finova.domain.model.CreditCardStatement> = emptyList()
    suspend fun cardRows(): List<Transaction> = mainRows()
    suspend fun setCardAccounts(cardId: Long, accounts: String?) {}

    fun followSettings(currency: String): WalletFollowSettings
    fun setFollowSettings(currency: String, settings: WalletFollowSettings)
}
