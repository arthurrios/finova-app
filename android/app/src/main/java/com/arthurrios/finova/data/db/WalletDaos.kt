package com.arthurrios.finova.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.Query
import androidx.room.Upsert

/**
 * Reads take the space (`shared_group_id IS :space`, null = personal); `RoomWalletStore` stamps and
 * checks the writes (see `DataSpace`).
 */
@Dao
interface WalletDao {
    @Query("SELECT * FROM wallets WHERE shared_group_id IS :space")
    suspend fun wallets(space: String?): List<WalletEntity>

    @Query("SELECT * FROM wallets WHERE shared_group_id IS :space")
    fun observeWallets(space: String?): kotlinx.coroutines.flow.Flow<List<WalletEntity>>

    @Upsert
    suspend fun upsertWallet(entity: WalletEntity)

    @Query("SELECT * FROM wallet_entries WHERE shared_group_id IS :space")
    suspend fun entries(space: String?): List<WalletEntryEntity>

    @Upsert
    suspend fun upsertEntries(entities: List<WalletEntryEntity>)

    /** Soft-deletes the wallet side of transfers whose main leg was deleted. */
    @Query("UPDATE wallet_entries SET is_deleted = 1 WHERE transfer_uuid IN (:transferUuids) AND shared_group_id IS :space")
    suspend fun deleteTransferEntries(transferUuids: List<String>, space: String?)

    /** A split income was deleted: its parts stay as plain transfers. */
    @Query("UPDATE wallet_entries SET split_of_transaction_id = NULL, split_source_minor = NULL WHERE split_of_transaction_id IN (:ids) AND shared_group_id IS :space")
    suspend fun releaseSplits(ids: List<Long>, space: String?)

    @Query("SELECT * FROM currency_budgets WHERE shared_group_id IS :space")
    suspend fun budgets(space: String?): List<CurrencyBudgetEntity>

    @Upsert
    suspend fun upsertBudget(entity: CurrencyBudgetEntity)

    @Query("SELECT * FROM currency_budget_allocations WHERE shared_group_id IS :space")
    suspend fun allocations(space: String?): List<CurrencyBudgetAllocationEntity>

    /** A wallet row's space and maker, by uuid. */
    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM wallets WHERE uuid = :uuid")
    suspend fun walletOwner(uuid: String): RowOwner?

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM wallet_entries WHERE uuid = :uuid")
    suspend fun entryOwner(uuid: String): RowOwner?

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM currency_budgets WHERE uuid = :uuid")
    suspend fun budgetOwner(uuid: String): RowOwner?

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM currency_budget_allocations WHERE id = :id")
    suspend fun allocationOwner(id: Long): RowOwner?

    @Query("UPDATE currency_budget_allocations SET amount = :amount, is_deleted = :deleted, repeat_rule = :rule WHERE id = :id")
    suspend fun setAllocation(id: Long, amount: Long, deleted: Boolean, rule: String?)

    @Query("SELECT COUNT(*) FROM currency_budget_allocations WHERE uuid = :uuid")
    suspend fun allocationsWithUuid(uuid: String): Int

    @Insert
    suspend fun insertAllocation(entity: CurrencyBudgetAllocationEntity): Long
}
