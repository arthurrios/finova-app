package com.arthurrios.finova.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Update
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow
import java.time.YearMonth

/*
 * Every DAO here serves the personal screens: reads and bulk writes see only personal rows
 * (`shared_group_id IS NULL`). A family group's rows live on the same tables (version 12) and are
 * read through the group's own store. Writes by local row id need no filter: the ids come from
 * these personal reads.
 */
@Dao
interface TransactionDao {
    // Every read hides tombstones (`is_deleted = 1`, sync plan step 3d). Only the sync code and the
    // series rules below read them.
    @Query("SELECT * FROM transactions WHERE is_deleted = 0 AND shared_group_id IS NULL ORDER BY date DESC, id DESC")
    fun observeAll(): Flow<List<TransactionEntity>>

    @Query("SELECT * FROM transactions WHERE is_deleted = 0 AND shared_group_id IS NULL")
    suspend fun getAll(): List<TransactionEntity>

    @Query("SELECT * FROM transactions WHERE id = :id AND is_deleted = 0 AND shared_group_id IS NULL")
    suspend fun getById(id: Long): TransactionEntity?

    /** The (series, slot) of every deleted occurrence: the series must not generate it again. */
    @Query("SELECT parent_transaction_id AS parentId, COALESCE(series_period, budget_month) AS slot FROM transactions WHERE is_deleted = 1 AND parent_transaction_id IS NOT NULL AND shared_group_id IS NULL")
    suspend fun deletedSlots(): List<DeletedSlot>

    /** A row's uuid, tombstones too. */
    @Query("SELECT uuid FROM transactions WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    /** Gives a row the derived uuid every device computes for it (see `SyncIdentity.claim`). */
    @Query("UPDATE transactions SET uuid = :uuid WHERE id = :id AND NOT EXISTS (SELECT 1 FROM transactions WHERE uuid = :uuid AND id <> :id)")
    suspend fun setUuid(id: Long, uuid: String)

    @Insert
    suspend fun insert(entity: TransactionEntity): Long

    @Insert
    suspend fun insertAll(entities: List<TransactionEntity>): List<Long>

    @Update
    suspend fun update(entity: TransactionEntity)

    @Update
    suspend fun updateAll(entities: List<TransactionEntity>)

    /** Deletes by leaving tombstones: the row stays, hidden, so the delete can reach other devices. */
    @Query("UPDATE transactions SET is_deleted = 1 WHERE id IN (:ids)")
    suspend fun deleteByIds(ids: List<Long>)

    @Query("UPDATE transactions SET parent_transaction_id = :parentId WHERE id = :id")
    suspend fun setParent(id: Long, parentId: Long)

    @Query("UPDATE transactions SET is_recurring = :recurring WHERE id IN (:ids)")
    suspend fun setRecurring(ids: List<Long>, recurring: Boolean)

    /** Writes a row's conversion and the app-currency amount it gives, nothing else. */
    @Query(
        """UPDATE transactions SET amount = :amount, fx_currency = :currency, fx_amount = :fxAmount,
        fx_rate_micros = :rateMicros, fx_rate_date = :rateDate, fx_locked_at = :lockedAt,
        fx_entry_rate_micros = :entryRateMicros, fx_entry_rate_date = :entryRateDate,
        fx_is_received = :isReceived, fx_rate_source = :rateSource, fx_fee_bps = :feeBps,
        fx_spread_micros = :spreadMicros WHERE id = :id"""
    )
    suspend fun updateForeign(
        id: Long, amount: Long, currency: String?, fxAmount: Long?, rateMicros: Long?, rateDate: Long?,
        lockedAt: Long?, entryRateMicros: Long?, entryRateDate: Long?, isReceived: Boolean,
        rateSource: String?, feeBps: Long?, spreadMicros: Long?,
    ): Int

    /** A transfer leg's main amount, nothing else (a repriced split part keeps its row). */
    @Query("UPDATE transactions SET amount = :amount WHERE id = :id AND amount <> :amount")
    suspend fun setAmount(id: Long, amount: Long)

    @Query("SELECT COUNT(*) FROM transactions WHERE is_deleted = 0 AND shared_group_id IS NULL")
    suspend fun count(): Int
}

@Dao
interface BudgetDao {
    /** Personal budgets only: a group's budgets live in its own space (version 12). */
    @Query("SELECT * FROM budgets WHERE is_deleted = 0 AND shared_group_id IS NULL")
    fun observeAll(): Flow<List<BudgetEntity>>

    /**
     * Also brings a deleted month back: the entity's `is_deleted` is false. Matched by month, as
     * before version 12 (when the month was the key), so a row whose uuid came from another device
     * is still updated, not doubled.
     */
    @Transaction
    suspend fun upsert(entity: BudgetEntity) {
        if (updatePersonal(entity.month, entity.amount, entity.uuid, entity.isDeleted) == 0) insert(entity)
    }

    @Query("UPDATE budgets SET amount = :amount, uuid = :uuid, is_deleted = :isDeleted WHERE month = :month AND shared_group_id IS NULL")
    suspend fun updatePersonal(month: YearMonth, amount: Long, uuid: String, isDeleted: Boolean): Int

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insert(entity: BudgetEntity)

    @Query("UPDATE budgets SET is_deleted = 1 WHERE month = :month AND shared_group_id IS NULL")
    suspend fun delete(month: YearMonth)
}

@Dao
interface RecurringExclusionDao {
    @Query("SELECT * FROM recurring_exclusions")
    suspend fun getAll(): List<RecurringExclusionEntity>

    @Query("SELECT * FROM recurring_exclusions")
    fun observeAll(): Flow<List<RecurringExclusionEntity>>

    @Upsert
    suspend fun add(entity: RecurringExclusionEntity)

    @Query("UPDATE recurring_exclusions SET parent_id = :toParent WHERE parent_id = :fromParent AND series_period >= :fromSlot")
    suspend fun move(fromParent: Long, toParent: Long, fromSlot: YearMonth)

    @Query("DELETE FROM recurring_exclusions WHERE parent_id IN (:parentIds)")
    suspend fun deleteForParents(parentIds: List<Long>)
}

@Dao
interface UserSettingsDao {
    @Query("SELECT * FROM user_settings WHERE id = 0")
    fun observe(): Flow<UserSettingsEntity?>

    @Upsert
    suspend fun save(entity: UserSettingsEntity)
}

@Dao
interface CreditCardDao {
    /** Live cards, newest first, as iOS `getCreditCards` orders them. */
    @Query("SELECT * FROM credit_cards WHERE is_deleted = 0 AND shared_group_id IS NULL ORDER BY created_at DESC, id DESC")
    fun observeActive(): Flow<List<CreditCardEntity>>

    /** Every card, deleted ones too: their statements still charge the balance. */
    @Query("SELECT * FROM credit_cards WHERE shared_group_id IS NULL")
    suspend fun getAll(): List<CreditCardEntity>

    @Query("SELECT * FROM credit_cards WHERE shared_group_id IS NULL")
    fun observeAll(): Flow<List<CreditCardEntity>>

    @Query("SELECT * FROM credit_cards WHERE id = :id AND shared_group_id IS NULL")
    suspend fun getById(id: Long): CreditCardEntity?

    @Query("SELECT uuid FROM credit_cards WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    @Insert
    suspend fun insert(card: CreditCardEntity): Long

    @Update
    suspend fun update(card: CreditCardEntity)

    @Query("UPDATE credit_cards SET is_default = 0, updated_at = :now WHERE is_default = 1 AND shared_group_id IS NULL")
    suspend fun clearDefault(now: Long = System.currentTimeMillis())

    @Query("UPDATE credit_cards SET is_deleted = 1, is_default = 0, updated_at = :now WHERE id = :id")
    suspend fun softDelete(id: Long, now: Long = System.currentTimeMillis())
}

@Dao
abstract class StatementDao(private val database: androidx.room.RoomDatabase) {
    @Query("SELECT * FROM credit_card_statements WHERE is_deleted = 0 AND shared_group_id IS NULL")
    abstract fun observeAll(): Flow<List<StatementEntity>>

    @Query("SELECT * FROM credit_card_statements WHERE is_deleted = 0 AND shared_group_id IS NULL")
    abstract suspend fun getAll(): List<StatementEntity>

    @Query("SELECT * FROM credit_card_statements WHERE credit_card_id = :cardId AND is_deleted = 0 AND shared_group_id IS NULL ORDER BY closing_date")
    abstract suspend fun forCard(cardId: Long): List<StatementEntity>

    @Query("SELECT * FROM credit_card_statements WHERE id = :id AND is_deleted = 0 AND shared_group_id IS NULL")
    abstract suspend fun getById(id: Long): StatementEntity?

    /** A guarded write: a uuid another live statement holds is never given twice. */
    @Query("UPDATE credit_card_statements SET uuid = :uuid WHERE id = :id AND NOT EXISTS (SELECT 1 FROM credit_card_statements WHERE uuid = :uuid AND id <> :id)")
    abstract suspend fun setUuid(id: Long, uuid: String)

    @Query("SELECT uuid FROM credit_cards WHERE id = :cardId")
    abstract suspend fun cardUuid(cardId: Long): String?

    @Insert
    abstract suspend fun insertRow(statement: StatementEntity): Long

    /**
     * Every statement insert goes through here, so every statement gets the uuid all devices derive
     * for (card, closing month) (sync plan step 3d). A statement made again for a month whose old
     * one became a tombstone takes that tombstone's uuid over.
     */
    @Transaction
    open suspend fun insert(statement: StatementEntity): Long {
        val id = insertRow(statement)
        val card = cardUuid(statement.creditCardId) ?: return id
        val derived = com.arthurrios.finova.domain.importer.DeterministicIdentity.statement(card, YearMonth.from(statement.closingDate))
        SyncFieldClocks.dropTombstone(database.openHelper.writableDatabase, "credit_card_statements", derived, id)
        setUuid(id, derived)
        return id
    }

    @Update
    abstract suspend fun update(statement: StatementEntity)

    /** Deletes by leaving a tombstone. */
    @Query("UPDATE credit_card_statements SET is_deleted = 1, updated_at = :now WHERE id = :id")
    abstract suspend fun delete(id: Long, now: Long = System.currentTimeMillis())
}

@Dao
interface AllocationDao {
    @Query("SELECT * FROM budget_allocations WHERE shared_group_id IS NULL")
    fun observeAll(): Flow<List<BudgetAllocationEntity>>

    @Query("SELECT * FROM budget_allocations WHERE shared_group_id IS NULL")
    suspend fun getAll(): List<BudgetAllocationEntity>

    @Insert
    suspend fun insert(allocation: BudgetAllocationEntity): Long

    @Insert
    suspend fun insertAll(allocations: List<BudgetAllocationEntity>): List<Long>

    @Query("SELECT uuid FROM budget_allocations WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    @Query("UPDATE budget_allocations SET uuid = :uuid WHERE id = :id AND NOT EXISTS (SELECT 1 FROM budget_allocations WHERE uuid = :uuid AND id <> :id)")
    suspend fun setUuid(id: Long, uuid: String)

    @Query("UPDATE budget_allocations SET amount = :amount WHERE id IN (:ids)")
    suspend fun setAmount(ids: List<Long>, amount: Long)

    @Query("UPDATE budget_allocations SET is_deleted = 1 WHERE id IN (:ids)")
    suspend fun tombstone(ids: List<Long>)

    @Query("UPDATE budget_allocations SET is_recurring = :recurring WHERE id = :id")
    suspend fun setRecurring(id: Long, recurring: Boolean)

    /** A one-off is a tombstone too (sync plan step 3d); every rule reads `Allocations.live`. */
    @Query("UPDATE budget_allocations SET is_deleted = 1 WHERE id IN (:ids)")
    suspend fun delete(ids: List<Long>)
}

@Dao
interface CategoryDao {
    /** Personal categories only: a group's copies live in its own space (version 12). */
    @Query("SELECT * FROM categories WHERE shared_group_id IS NULL ORDER BY sort_order, `key`")
    fun observeAll(): Flow<List<CategoryEntity>>

    @Query("SELECT * FROM categories WHERE shared_group_id IS NULL ORDER BY sort_order, `key`")
    suspend fun getAll(): List<CategoryEntity>

    /** The seed: never overwrites a row that is already there (a rename, a hide, a new order). */
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIfMissing(rows: List<CategoryEntity>): List<Long>

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insert(row: CategoryEntity)

    @Update
    suspend fun update(row: CategoryEntity)

    @Update
    suspend fun updateAll(rows: List<CategoryEntity>)

    /** Live rows that point at a key, across every table that stores one. */
    @Query(
        "SELECT (SELECT COUNT(*) FROM transactions WHERE category = :key AND is_deleted = 0 AND shared_group_id IS NULL) + " +
            "(SELECT COUNT(*) FROM budget_allocations WHERE category = :key AND is_deleted = 0 AND shared_group_id IS NULL)"
    )
    suspend fun usageCount(key: String): Int
}

/** A deleted occurrence of a series (see `TransactionDao.deletedSlots`). */
data class DeletedSlot(val parentId: Long, val slot: YearMonth)
