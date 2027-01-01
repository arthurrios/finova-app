package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.model.Transaction

/** A [WalletStore] in memory. [inTransaction] rolls every list back when its block throws. */
class InMemoryWalletStore : WalletStore {
    val walletRows = mutableListOf<Wallet>()
    val entryRows = mutableListOf<WalletEntry>()
    val budgetRows = mutableListOf<CurrencyBudgetRow>()
    val allocationRows = mutableListOf<CurrencyAllocationRow>()
    val main = mutableListOf<Transaction>()
    val cards = mutableListOf<com.arthurrios.finova.domain.model.CreditCard>()
    val statements = mutableListOf<com.arthurrios.finova.domain.model.CreditCardStatement>()
    val follow = mutableMapOf<String, WalletFollowSettings>()
    private var nextId = 1L
    private var depth = 0

    override suspend fun <T> inTransaction(block: suspend () -> T): T {
        if (depth > 0) return block()
        val snapshot = listOf(walletRows.toList(), entryRows.toList(), budgetRows.toList(), allocationRows.toList(), main.toList())
        depth++
        try {
            return block()
        } catch (e: Throwable) {
            @Suppress("UNCHECKED_CAST")
            run {
                walletRows.clear(); walletRows.addAll(snapshot[0] as List<Wallet>)
                entryRows.clear(); entryRows.addAll(snapshot[1] as List<WalletEntry>)
                budgetRows.clear(); budgetRows.addAll(snapshot[2] as List<CurrencyBudgetRow>)
                allocationRows.clear(); allocationRows.addAll(snapshot[3] as List<CurrencyAllocationRow>)
                main.clear(); main.addAll(snapshot[4] as List<Transaction>)
            }
            throw e
        } finally {
            depth--
        }
    }

    override suspend fun wallets() = walletRows.toList()
    override suspend fun upsertWallet(wallet: Wallet) {
        walletRows.removeAll { it.uuid == wallet.uuid }; walletRows += wallet
    }

    override suspend fun entries() = entryRows.toList()
    override suspend fun upsertEntries(entries: List<WalletEntry>) {
        for (e in entries) {
            val i = entryRows.indexOfFirst { it.uuid == e.uuid }
            if (i >= 0) entryRows[i] = e else entryRows += e
        }
    }

    override suspend fun currencyBudgets() = budgetRows.toList()
    override suspend fun upsertCurrencyBudget(row: CurrencyBudgetRow) {
        budgetRows.removeAll { it.currency == row.currency && it.month == row.month }; budgetRows += row
    }

    override suspend fun currencyAllocations() = allocationRows.toList()
    override suspend fun insertCurrencyAllocation(row: CurrencyAllocationRow) {
        allocationRows += row.copy(id = nextId++)
    }
    override suspend fun updateCurrencyAllocation(row: CurrencyAllocationRow) {
        allocationRows[allocationRows.indexOfFirst { it.id == row.id }] = row
    }

    override suspend fun insertMainRow(row: Transaction): Long {
        val id = nextId++
        main += row.copy(id = id)
        return id
    }

    override suspend fun creditCards() = cards.toList()
    override suspend fun cardStatements() = statements.toList()
    override suspend fun setCardAccounts(cardId: Long, accounts: String?) = cards.replaceAll { if (it.id == cardId) it.copy(accounts = accounts) else it }

    override suspend fun mainRows() = main.toList()
    override suspend fun deleteMainRows(ids: List<Long>) { main.removeAll { it.id in ids } }
    override suspend fun setMainRowAmount(id: Long, amount: Long) {
        val i = main.indexOfFirst { it.id == id }
        if (i >= 0) main[i] = main[i].copy(amount = amount)
    }

    override fun followSettings(currency: String) = follow[currency] ?: WalletFollowSettings()
    override fun setFollowSettings(currency: String, settings: WalletFollowSettings) { follow[currency] = settings }

    fun mainBalance(): Long = main.sumOf { it.signedAmount }
}
