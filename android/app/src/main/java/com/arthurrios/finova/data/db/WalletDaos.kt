package com.arthurrios.finova.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.Query
import androidx.room.Upsert

@Dao
interface WalletDao {
    @Query("SELECT * FROM wallets")
    suspend fun wallets(): List<WalletEntity>

    @Upsert
    suspend fun upsertWallet(entity: WalletEntity)

    @Query("SELECT * FROM wallet_entries")
    suspend fun entries(): List<WalletEntryEntity>

    @Upsert
    suspend fun upsertEntries(entities: List<WalletEntryEntity>)

    /** Soft-deletes the wallet side of transfers whose main leg was deleted. */
    @Query("UPDATE wallet_entries SET is_deleted = 1 WHERE transfer_uuid IN (:transferUuids)")
    suspend fun deleteTransferEntries(transferUuids: List<String>)

    /** A split income was deleted: its parts stay as plain transfers. */
    @Query("UPDATE wallet_entries SET split_of_transaction_id = NULL, split_source_minor = NULL WHERE split_of_transaction_id IN (:ids)")
    suspend fun releaseSplits(ids: List<Long>)

    @Query("SELECT * FROM currency_budgets")
    suspend fun budgets(): List<CurrencyBudgetEntity>

    @Upsert
    suspend fun upsertBudget(entity: CurrencyBudgetEntity)

    @Query("SELECT * FROM currency_budget_allocations")
    suspend fun allocations(): List<CurrencyBudgetAllocationEntity>

    @Insert
    suspend fun insertAllocation(entity: CurrencyBudgetAllocationEntity): Long
}
