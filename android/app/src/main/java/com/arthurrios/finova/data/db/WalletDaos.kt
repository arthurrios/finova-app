package com.arthurrios.finova.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.Query
import androidx.room.Upsert

/**
 * Personal space only: a family group's rows (`shared_group_id` set) never reach the personal
 * screens. Group screens read through their own store.
 */
@Dao
interface WalletDao {
    @Query("SELECT * FROM wallets WHERE shared_group_id IS NULL")
    suspend fun wallets(): List<WalletEntity>

    @Upsert
    suspend fun upsertWallet(entity: WalletEntity)

    @Query("SELECT * FROM wallet_entries WHERE shared_group_id IS NULL")
    suspend fun entries(): List<WalletEntryEntity>

    @Upsert
    suspend fun upsertEntries(entities: List<WalletEntryEntity>)

    /** Soft-deletes the wallet side of transfers whose main leg was deleted. */
    @Query("UPDATE wallet_entries SET is_deleted = 1 WHERE transfer_uuid IN (:transferUuids) AND shared_group_id IS NULL")
    suspend fun deleteTransferEntries(transferUuids: List<String>)

    /** A split income was deleted: its parts stay as plain transfers. */
    @Query("UPDATE wallet_entries SET split_of_transaction_id = NULL, split_source_minor = NULL WHERE split_of_transaction_id IN (:ids) AND shared_group_id IS NULL")
    suspend fun releaseSplits(ids: List<Long>)

    @Query("SELECT * FROM currency_budgets WHERE shared_group_id IS NULL")
    suspend fun budgets(): List<CurrencyBudgetEntity>

    @Upsert
    suspend fun upsertBudget(entity: CurrencyBudgetEntity)

    @Query("SELECT * FROM currency_budget_allocations WHERE shared_group_id IS NULL")
    suspend fun allocations(): List<CurrencyBudgetAllocationEntity>

    @Insert
    suspend fun insertAllocation(entity: CurrencyBudgetAllocationEntity): Long
}
