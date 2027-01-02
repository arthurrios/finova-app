package com.arthurrios.finova.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Update
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow
import com.arthurrios.finova.domain.groups.GroupDataKind
import java.time.YearMonth

/*
 * Every read takes the space it reads (`space`: null = personal, else a family group's id; the
 * filter is `shared_group_id IS :space`, so personal reads are the old `IS NULL` reads). Every write
 * takes the whole [DataSpace]: new rows are stamped with the group and their maker, a stored row
 * keeps its own space and maker, and in a group every write asks `GroupRules` first. The `...Row`
 * methods are the raw Room writes: only the wrappers here call them.
 */
@Dao
interface TransactionDao {
    // Every read hides tombstones (`is_deleted = 1`, sync plan step 3d). Only the sync code and the
    // series rules below read them.
    @Query("SELECT * FROM transactions WHERE is_deleted = 0 AND shared_group_id IS :space ORDER BY date DESC, id DESC")
    fun observeAll(space: String?): Flow<List<TransactionEntity>>

    @Query("SELECT * FROM transactions WHERE is_deleted = 0 AND shared_group_id IS :space")
    suspend fun getAll(space: String?): List<TransactionEntity>

    @Query("SELECT * FROM transactions WHERE id = :id AND is_deleted = 0 AND shared_group_id IS :space")
    suspend fun getById(id: Long, space: String?): TransactionEntity?

    /** The (series, slot) of every deleted occurrence: the series must not generate it again. */
    @Query("SELECT parent_transaction_id AS parentId, COALESCE(series_period, budget_month) AS slot FROM transactions WHERE is_deleted = 1 AND parent_transaction_id IS NOT NULL AND shared_group_id IS :space")
    suspend fun deletedSlots(space: String?): List<DeletedSlot>

    /** Deleted rows of repeats with their own rule: the top-up never goes past one of them. */
    @Query("SELECT * FROM transactions WHERE is_deleted = 1 AND repeat_rule IS NOT NULL AND shared_group_id IS :space")
    suspend fun deletedWithRule(space: String?): List<TransactionEntity>

    /** Rows about to be deleted leave their series first (`SeriesDeletion.detach`). Ask [requireRows] before. */
    @Query("UPDATE transactions SET parent_transaction_id = id, repeat_rule = NULL WHERE id IN (:ids)")
    suspend fun detachRows(ids: List<Long>)

    /** The app's own follow-up of a delete, as on iOS: no permission question of its own. */
    @Query("UPDATE transactions SET repeat_rule = :rule WHERE id = :id")
    suspend fun setRepeatRuleRow(id: Long, rule: String?)

    /** A row's uuid, tombstones too. */
    @Query("SELECT uuid FROM transactions WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    /** Gives a row the derived uuid every device computes for it (see `SyncIdentity.claim`). */
    @Query("UPDATE transactions SET uuid = :uuid WHERE id = :id AND NOT EXISTS (SELECT 1 FROM transactions WHERE uuid = :uuid AND id <> :id)")
    suspend fun setUuid(id: Long, uuid: String)

    /** A row's space and maker. */
    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM transactions WHERE id = :id")
    suspend fun ownerOf(id: Long): RowOwner?

    @Insert
    suspend fun insertRow(entity: TransactionEntity): Long

    @Update
    suspend fun updateRow(entity: TransactionEntity)

    suspend fun insert(entity: TransactionEntity, space: DataSpace): Long {
        space.requireCreate(GroupDataKind.TRANSACTIONS)
        return insertRow(entity.copy(sharedGroupId = space.groupId ?: entity.sharedGroupId, createdByUid = space.creator(entity.createdByUid)))
    }

    suspend fun insertAll(entities: List<TransactionEntity>, space: DataSpace): List<Long> = entities.map { insert(it, space) }

    /** Writes the row's fields; its space and maker stay as stored. */
    suspend fun update(entity: TransactionEntity, space: DataSpace) {
        val owner = ownerOf(entity.id)
        space.requireRow(owner, GroupDataKind.TRANSACTIONS, delete = false)
        updateRow(if (owner == null) entity else entity.copy(sharedGroupId = owner.groupId, createdByUid = owner.createdBy))
    }

    suspend fun updateAll(entities: List<TransactionEntity>, space: DataSpace) = entities.forEach { update(it, space) }

    /** Checks every row before the first write, so a refused batch writes nothing. */
    suspend fun requireRows(ids: List<Long>, space: DataSpace, delete: Boolean) {
        if (!space.isGroup && ids.isEmpty()) return
        ids.forEach { space.requireRow(ownerOf(it), GroupDataKind.TRANSACTIONS, delete) }
    }

    /** Deletes by leaving tombstones: the row stays, hidden, so the delete can reach other devices. */
    suspend fun deleteByIds(ids: List<Long>, space: DataSpace) {
        requireRows(ids, space, delete = true)
        // In parts: a long repeat has more rows than an old SQLite takes in one statement.
        ids.chunked(500).forEach { deleteRows(it) }
    }

    @Query("UPDATE transactions SET is_deleted = 1 WHERE id IN (:ids)")
    suspend fun deleteRows(ids: List<Long>)

    suspend fun setParent(id: Long, parentId: Long, space: DataSpace) {
        requireRows(listOf(id), space, delete = false)
        setParentRow(id, parentId)
    }

    @Query("UPDATE transactions SET parent_transaction_id = :parentId WHERE id = :id")
    suspend fun setParentRow(id: Long, parentId: Long)

    /** The deleted months of a series follow it to its new first row, or that one would make them again. */
    @Query("UPDATE transactions SET parent_transaction_id = :to WHERE parent_transaction_id = :from AND id <> :from AND is_deleted = 1 AND shared_group_id IS :space")
    suspend fun moveDeletedMonths(from: Long, to: Long, space: String?)

    suspend fun setRecurring(ids: List<Long>, recurring: Boolean, space: DataSpace) {
        requireRows(ids, space, delete = false)
        setRecurringRows(ids, recurring)
    }

    @Query("UPDATE transactions SET is_recurring = :recurring WHERE id IN (:ids)")
    suspend fun setRecurringRows(ids: List<Long>, recurring: Boolean)

    /** Writes a row's conversion and the app-currency amount it gives, nothing else. */
    @Query(
        """UPDATE transactions SET amount = :amount, fx_currency = :currency, fx_amount = :fxAmount,
        fx_rate_micros = :rateMicros, fx_rate_date = :rateDate, fx_locked_at = :lockedAt,
        fx_entry_rate_micros = :entryRateMicros, fx_entry_rate_date = :entryRateDate,
        fx_is_received = :isReceived, fx_rate_source = :rateSource, fx_fee_bps = :feeBps,
        fx_spread_micros = :spreadMicros WHERE id = :id"""
    )
    suspend fun updateForeignRow(
        id: Long, amount: Long, currency: String?, fxAmount: Long?, rateMicros: Long?, rateDate: Long?,
        lockedAt: Long?, entryRateMicros: Long?, entryRateDate: Long?, isReceived: Boolean,
        rateSource: String?, feeBps: Long?, spreadMicros: Long?,
    ): Int

    suspend fun updateForeign(
        id: Long, amount: Long, currency: String?, fxAmount: Long?, rateMicros: Long?, rateDate: Long?,
        lockedAt: Long?, entryRateMicros: Long?, entryRateDate: Long?, isReceived: Boolean,
        rateSource: String?, feeBps: Long?, spreadMicros: Long?, space: DataSpace,
    ): Int {
        requireRows(listOf(id), space, delete = false)
        return updateForeignRow(id, amount, currency, fxAmount, rateMicros, rateDate, lockedAt, entryRateMicros, entryRateDate, isReceived, rateSource, feeBps, spreadMicros)
    }

    /** A transfer leg's main amount, nothing else (a repriced split part keeps its row). */
    suspend fun setAmount(id: Long, amount: Long, space: DataSpace) {
        requireRows(listOf(id), space, delete = false)
        setAmountRow(id, amount)
    }

    @Query("UPDATE transactions SET amount = :amount WHERE id = :id AND amount <> :amount")
    suspend fun setAmountRow(id: Long, amount: Long)

    @Query("SELECT COUNT(*) FROM transactions WHERE is_deleted = 0 AND shared_group_id IS :space")
    suspend fun count(space: String?): Int
}

@Dao
interface BudgetDao {
    /** Personal budgets only: a group's budgets live in its own space (version 12). */
    @Query("SELECT * FROM budgets WHERE is_deleted = 0 AND shared_group_id IS :space")
    fun observeAll(space: String?): Flow<List<BudgetEntity>>

    /**
     * Also brings a deleted month back: the entity's `is_deleted` is false. Matched by month, as
     * before version 12 (when the month was the key), so a row whose uuid came from another device
     * is still updated, not doubled.
     */
    @Transaction
    suspend fun upsert(entity: BudgetEntity, space: DataSpace) {
        val owner = ownerOf(entity.month, space.groupId)
        if (owner == null) space.requireCreate(GroupDataKind.BUDGETS)
        else space.requireRow(owner, GroupDataKind.BUDGETS, delete = false)
        if (updateIn(entity.month, entity.amount, entity.uuid, entity.isDeleted, space.groupId) == 0) {
            insertRow(entity.copy(sharedGroupId = space.groupId ?: entity.sharedGroupId, createdByUid = space.creator(entity.createdByUid)))
        }
    }

    /** The maker of one month's budget in a space (a deleted one too: an upsert brings it back). */
    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM budgets WHERE month = :month AND shared_group_id IS :space ORDER BY is_deleted LIMIT 1")
    suspend fun ownerOf(month: YearMonth, space: String?): RowOwner?

    @Query("UPDATE budgets SET amount = :amount, uuid = :uuid, is_deleted = :isDeleted WHERE month = :month AND shared_group_id IS :space")
    suspend fun updateIn(month: YearMonth, amount: Long, uuid: String, isDeleted: Boolean, space: String?): Int

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertRow(entity: BudgetEntity)

    suspend fun delete(month: YearMonth, space: DataSpace) {
        space.requireRow(ownerOf(month, space.groupId), GroupDataKind.BUDGETS, delete = true)
        deleteIn(month, space.groupId)
    }

    @Query("UPDATE budgets SET is_deleted = 1 WHERE month = :month AND shared_group_id IS :space")
    suspend fun deleteIn(month: YearMonth, space: String?)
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

/** A group's own starting balance, set by its owner (iOS `GroupSpaceStore.balanceOffset`). Synced with the group. */
@Dao
interface GroupBalanceDao {
    @Query(OFFSET)
    fun observeOffset(groupId: String): Flow<Long?>

    @Query(SET_OFFSET)
    suspend fun setOffset(groupId: String, value: Long): Int

    companion object {
        const val OFFSET = "SELECT balance_offset FROM FamilyGroups WHERE uuid = :groupId AND is_deleted = 0"
        const val SET_OFFSET = "UPDATE FamilyGroups SET balance_offset = :value WHERE uuid = :groupId AND is_deleted = 0"
    }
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
    @Query("SELECT * FROM credit_cards WHERE is_deleted = 0 AND shared_group_id IS :space ORDER BY created_at DESC, id DESC")
    fun observeActive(space: String?): Flow<List<CreditCardEntity>>

    /** Every card, deleted ones too: their statements still charge the balance. */
    @Query("SELECT * FROM credit_cards WHERE shared_group_id IS :space")
    suspend fun getAll(space: String?): List<CreditCardEntity>

    @Query("SELECT * FROM credit_cards WHERE shared_group_id IS :space")
    fun observeAll(space: String?): Flow<List<CreditCardEntity>>

    @Query("SELECT * FROM credit_cards WHERE id = :id AND shared_group_id IS :space")
    suspend fun getById(id: Long, space: String?): CreditCardEntity?

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM credit_cards WHERE id = :id")
    suspend fun ownerOf(id: Long): RowOwner?

    @Query("SELECT uuid FROM credit_cards WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    @Insert
    suspend fun insertRow(card: CreditCardEntity): Long

    @Update
    suspend fun updateRow(card: CreditCardEntity)

    suspend fun insert(card: CreditCardEntity, space: DataSpace): Long {
        space.requireCreate(GroupDataKind.CARDS)
        return insertRow(card.copy(sharedGroupId = space.groupId ?: card.sharedGroupId, createdByUid = space.creator(card.createdByUid)))
    }

    suspend fun update(card: CreditCardEntity, space: DataSpace) {
        val owner = ownerOf(card.id)
        space.requireRow(owner, GroupDataKind.CARDS, delete = false)
        updateRow(if (owner == null) card else card.copy(sharedGroupId = owner.groupId, createdByUid = owner.createdBy))
    }

    @Query("SELECT id FROM credit_cards WHERE is_default = 1 AND shared_group_id IS :space")
    suspend fun defaultIds(space: String?): List<Long>

    suspend fun clearDefault(space: DataSpace, now: Long = System.currentTimeMillis()) {
        if (space.isGroup) defaultIds(space.groupId).forEach { space.requireRow(ownerOf(it), GroupDataKind.CARDS, delete = false) }
        clearDefaultIn(space.groupId, now)
    }

    @Query("UPDATE credit_cards SET is_default = 0, updated_at = :now WHERE is_default = 1 AND shared_group_id IS :space")
    suspend fun clearDefaultIn(space: String?, now: Long)

    suspend fun softDelete(id: Long, space: DataSpace, now: Long = System.currentTimeMillis()) {
        space.requireRow(ownerOf(id), GroupDataKind.CARDS, delete = true)
        softDeleteRow(id, now)
    }

    suspend fun setAccounts(id: Long, accounts: String?, space: DataSpace, now: Long = System.currentTimeMillis()) {
        space.requireRow(ownerOf(id), GroupDataKind.CARDS, delete = false)
        setAccountsOf(id, accounts, now)
    }

    @Query("UPDATE credit_cards SET accounts = :accounts, updated_at = :now WHERE id = :id")
    suspend fun setAccountsOf(id: Long, accounts: String?, now: Long)

    @Query("UPDATE credit_cards SET is_deleted = 1, is_default = 0, updated_at = :now WHERE id = :id")
    suspend fun softDeleteRow(id: Long, now: Long)
}

@Dao
abstract class StatementDao(private val database: androidx.room.RoomDatabase) {
    @Query("SELECT * FROM credit_card_statements WHERE is_deleted = 0 AND shared_group_id IS :space")
    abstract fun observeAll(space: String?): Flow<List<StatementEntity>>

    @Query("SELECT * FROM credit_card_statements WHERE is_deleted = 0 AND shared_group_id IS :space")
    abstract suspend fun getAll(space: String?): List<StatementEntity>

    @Query("SELECT * FROM credit_card_statements WHERE credit_card_id = :cardId AND is_deleted = 0 AND shared_group_id IS :space ORDER BY closing_date")
    abstract suspend fun forCard(cardId: Long, space: String?): List<StatementEntity>

    @Query("SELECT * FROM credit_card_statements WHERE id = :id AND is_deleted = 0 AND shared_group_id IS :space")
    abstract suspend fun getById(id: Long, space: String?): StatementEntity?

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM credit_card_statements WHERE id = :id")
    abstract suspend fun ownerOf(id: Long): RowOwner?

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
    open suspend fun insert(statement: StatementEntity, space: DataSpace): Long {
        space.requireCreate(GroupDataKind.CARDS)
        val id = insertRow(statement.copy(sharedGroupId = space.groupId ?: statement.sharedGroupId, createdByUid = space.creator(statement.createdByUid)))
        val card = cardUuid(statement.creditCardId) ?: return id
        val derived = com.arthurrios.finova.domain.importer.DeterministicIdentity.statement(card, YearMonth.from(statement.closingDate))
        SyncFieldClocks.dropTombstone(database.openHelper.writableDatabase, "credit_card_statements", derived, id)
        setUuid(id, derived)
        return id
    }

    @Update
    abstract suspend fun updateRow(statement: StatementEntity)

    open suspend fun update(statement: StatementEntity, space: DataSpace) {
        val owner = ownerOf(statement.id)
        space.requireRow(owner, GroupDataKind.CARDS, delete = false)
        updateRow(if (owner == null) statement else statement.copy(sharedGroupId = owner.groupId, createdByUid = owner.createdBy))
    }

    /** Deletes by leaving a tombstone. */
    open suspend fun delete(id: Long, space: DataSpace, now: Long = System.currentTimeMillis()) {
        space.requireRow(ownerOf(id), GroupDataKind.CARDS, delete = true)
        deleteRow(id, now)
    }

    @Query("UPDATE credit_card_statements SET is_deleted = 1, updated_at = :now WHERE id = :id")
    abstract suspend fun deleteRow(id: Long, now: Long)
}

@Dao
interface AllocationDao {
    @Query("SELECT * FROM budget_allocations WHERE shared_group_id IS :space")
    fun observeAll(space: String?): Flow<List<BudgetAllocationEntity>>

    @Query("SELECT * FROM budget_allocations WHERE shared_group_id IS :space")
    suspend fun getAll(space: String?): List<BudgetAllocationEntity>

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM budget_allocations WHERE id = :id")
    suspend fun ownerOf(id: Long): RowOwner?

    @Insert
    suspend fun insertRow(allocation: BudgetAllocationEntity): Long

    suspend fun insert(allocation: BudgetAllocationEntity, space: DataSpace): Long {
        space.requireCreate(GroupDataKind.BUDGETS)
        return insertRow(allocation.copy(sharedGroupId = space.groupId ?: allocation.sharedGroupId, createdByUid = space.creator(allocation.createdByUid)))
    }

    suspend fun insertAll(allocations: List<BudgetAllocationEntity>, space: DataSpace): List<Long> = allocations.map { insert(it, space) }

    suspend fun requireRows(ids: List<Long>, space: DataSpace, delete: Boolean) =
        ids.forEach { space.requireRow(ownerOf(it), GroupDataKind.BUDGETS, delete) }

    @Query("SELECT uuid FROM budget_allocations WHERE id = :id")
    suspend fun uuidOf(id: Long): String?

    @Query("UPDATE budget_allocations SET uuid = :uuid WHERE id = :id AND NOT EXISTS (SELECT 1 FROM budget_allocations WHERE uuid = :uuid AND id <> :id)")
    suspend fun setUuid(id: Long, uuid: String)

    suspend fun setAmount(ids: List<Long>, amount: Long, space: DataSpace) {
        requireRows(ids, space, delete = false)
        setAmountRows(ids, amount)
    }

    @Query("UPDATE budget_allocations SET amount = :amount WHERE id IN (:ids)")
    suspend fun setAmountRows(ids: List<Long>, amount: Long)

    suspend fun tombstone(ids: List<Long>, space: DataSpace) = delete(ids, space)

    suspend fun setRecurring(id: Long, recurring: Boolean, space: DataSpace) {
        requireRows(listOf(id), space, delete = false)
        setRecurringRow(id, recurring)
    }

    @Query("UPDATE budget_allocations SET is_recurring = :recurring WHERE id = :id")
    suspend fun setRecurringRow(id: Long, recurring: Boolean)

    /** Writes a row whose repeat changed (`AllocationRepeats`). */
    suspend fun setRepeat(row: BudgetAllocationEntity, space: DataSpace) {
        requireRows(listOf(row.id), space, delete = false)
        setRepeatRow(row.id, row.amount, row.isRecurring, row.parentAllocationId, row.repeatRule)
    }

    @Query("UPDATE budget_allocations SET amount = :amount, is_recurring = :recurring, parent_allocation_id = :parent, repeat_rule = :rule WHERE id = :id")
    suspend fun setRepeatRow(id: Long, amount: Long, recurring: Boolean, parent: Long?, rule: String?)

    /** Rows that leave their repeat for good: a deleted row that still has a rule is never made again. */
    suspend fun remove(ids: List<Long>, space: DataSpace) {
        requireRows(ids, space, delete = true)
        clearRuleRows(ids)
        deleteRows(ids)
    }

    @Query("UPDATE budget_allocations SET repeat_rule = NULL WHERE id IN (:ids)")
    suspend fun clearRuleRows(ids: List<Long>)

    /** A one-off is a tombstone too (sync plan step 3d); every rule reads `Allocations.live`. */
    suspend fun delete(ids: List<Long>, space: DataSpace) {
        requireRows(ids, space, delete = true)
        deleteRows(ids)
    }

    @Query("UPDATE budget_allocations SET is_deleted = 1 WHERE id IN (:ids)")
    suspend fun deleteRows(ids: List<Long>)
}

@Dao
interface CategoryDao {
    /**
     * Personal: the personal rows, as before. A group (iOS `CategoryCatalog.entries`): this phone's
     * built-ins (every member has them) and the group's own custom categories; personal custom
     * categories are not offered in a group.
     */
    @Query("SELECT * FROM categories WHERE $SPACE_CATEGORIES ORDER BY sort_order, `key`")
    fun observeAll(space: String?): Flow<List<CategoryEntity>>

    @Query("SELECT * FROM categories WHERE $SPACE_CATEGORIES ORDER BY sort_order, `key`")
    suspend fun getAll(space: String?): List<CategoryEntity>

    @Query("SELECT shared_group_id AS groupId, created_by_uid AS createdBy FROM categories WHERE uuid = :uuid")
    suspend fun ownerOf(uuid: String): RowOwner?

    /** The seed: never overwrites a row that is already there (a rename, a hide, a new order). */
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIfMissing(rows: List<CategoryEntity>): List<Long>

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertRow(row: CategoryEntity)

    @Update
    suspend fun updateRow(row: CategoryEntity)

    /** A new category of the space (a group's custom one is a group row). */
    suspend fun insert(row: CategoryEntity, space: DataSpace) {
        space.requireCreate(GroupDataKind.TRANSACTIONS)
        insertRow(row.copy(sharedGroupId = space.groupId ?: row.sharedGroupId, createdByUid = space.creator(row.createdByUid)))
    }

    /** A built-in is personal: in a group it can not be renamed, hidden or moved from here. */
    suspend fun update(row: CategoryEntity, space: DataSpace) {
        val owner = ownerOf(row.uuid)
        space.requireRow(owner, GroupDataKind.TRANSACTIONS, delete = false)
        updateRow(if (owner == null) row else row.copy(sharedGroupId = owner.groupId, createdByUid = owner.createdBy))
    }

    suspend fun updateAll(rows: List<CategoryEntity>, space: DataSpace) {
        rows.forEach { space.requireRow(ownerOf(it.uuid), GroupDataKind.TRANSACTIONS, delete = false) }
        rows.forEach { update(it, space) }
    }

    /** Live rows that point at a key, across every table that stores one. */
    @Query(
        "SELECT (SELECT COUNT(*) FROM transactions WHERE category = :key AND is_deleted = 0 AND shared_group_id IS :space) + " +
            "(SELECT COUNT(*) FROM budget_allocations WHERE category = :key AND is_deleted = 0 AND shared_group_id IS :space)"
    )
    suspend fun usageCount(key: String, space: String?): Int

    companion object {
        const val SPACE_CATEGORIES =
            "((:space IS NULL AND shared_group_id IS NULL) OR " +
                "(:space IS NOT NULL AND ((shared_group_id IS NULL AND `key` NOT LIKE 'custom_%') OR shared_group_id = :space)))"
    }
}

/** A deleted occurrence of a series (see `TransactionDao.deletedSlots`). */
data class DeletedSlot(val parentId: Long, val slot: YearMonth)
