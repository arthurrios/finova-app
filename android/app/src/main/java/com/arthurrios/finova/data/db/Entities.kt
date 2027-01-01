package com.arthurrios.finova.data.db

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import java.time.LocalDate
import java.time.YearMonth

/**
 * The iOS `Transactions` table (docs/data-layer-spec.md 1.1), in one table instead of iOS's SQLite
 * plus JSON copy. No foreign keys, like iOS in practice; every index iOS meant to create is here.
 */
@Entity(
    tableName = "transactions",
    indices = [
        Index("date"),
        Index("category"),
        Index("budget_month"),
        Index("parent_transaction_id"),
        Index("is_recurring"),
        Index("credit_card_id"),
        Index("statement_id"),
        Index("settled_by_transaction_id"),
        Index("cancelled_by_transaction_id"),
        Index("statement_payment_id"),
        Index("wallet_transfer_uuid"),
        Index("shared_group_id"),
    ],
)
data class TransactionEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val title: String,
    /** TransactionCategory.key, e.g. "market". */
    val category: String,
    /** "income" or "expense". */
    val type: String,
    val amount: Long,
    val date: LocalDate,
    @ColumnInfo(name = "budget_month") val budgetMonth: YearMonth,
    @ColumnInfo(name = "is_recurring") val isRecurring: Boolean = false,
    @ColumnInfo(name = "has_installments") val hasInstallments: Boolean = false,
    @ColumnInfo(name = "parent_transaction_id") val parentTransactionId: Long? = null,
    @ColumnInfo(name = "installment_number") val installmentNumber: Int? = null,
    @ColumnInfo(name = "total_installments") val totalInstallments: Int? = null,
    @ColumnInfo(name = "original_amount") val originalAmount: Long? = null,
    @ColumnInfo(name = "credit_card_id") val creditCardId: Long? = null,
    @ColumnInfo(name = "statement_id") val statementId: Long? = null,
    @ColumnInfo(name = "is_statement_overridden") val isStatementOverridden: Boolean = false,
    @ColumnInfo(name = "settled_by_transaction_id") val settledByTransactionId: Long? = null,
    @ColumnInfo(name = "is_early_payment") val isEarlyPayment: Boolean = false,
    @ColumnInfo(name = "cancelled_by_transaction_id") val cancelledByTransactionId: Long? = null,
    @ColumnInfo(name = "is_cancellation_refund") val isCancellationRefund: Boolean = false,
    @ColumnInfo(name = "statement_payment_id") val statementPaymentId: Long? = null,
    @ColumnInfo(name = "is_statement_payment") val isStatementPayment: Boolean = false,
    /** exact / nextBusinessDay / previousBusinessDay. */
    @ColumnInfo(name = "business_day_rule") val businessDayRule: String = "exact",
    @ColumnInfo(name = "unadjusted_date") val unadjustedDate: LocalDate? = null,
    @ColumnInfo(name = "series_period") val seriesPeriod: YearMonth? = null,
    @ColumnInfo(name = "created_at") val createdAt: Long = System.currentTimeMillis(),
    // Foreign-currency income (1.7.0). All nullable: a null `fx_currency` is an ordinary row,
    // which every row before 1.7.0 is. `amount` stays in the app currency, so no reader changes.
    @ColumnInfo(name = "fx_currency") val fxCurrency: String? = null,
    @ColumnInfo(name = "fx_amount") val fxAmount: Long? = null,
    @ColumnInfo(name = "fx_rate_micros") val fxRateMicros: Long? = null,
    @ColumnInfo(name = "fx_rate_date") val fxRateDate: Long? = null,
    @ColumnInfo(name = "fx_locked_at") val fxLockedAt: Long? = null,
    @ColumnInfo(name = "fx_entry_rate_micros") val fxEntryRateMicros: Long? = null,
    @ColumnInfo(name = "fx_entry_rate_date") val fxEntryRateDate: Long? = null,
    @ColumnInfo(name = "fx_is_received", defaultValue = "0") val fxIsReceived: Boolean = false,
    @ColumnInfo(name = "fx_rate_source") val fxRateSource: String? = null,
    @ColumnInfo(name = "fx_fee_bps") val fxFeeBps: Long? = null,
    @ColumnInfo(name = "fx_spread_micros") val fxSpreadMicros: Long? = null,
    /** The row's identity on every device (sync plan step 3c). Null only until the insert trigger fills it. */
    val uuid: String? = null,
    /** A tombstone: deleted, kept so the delete can reach other devices (sync plan step 3d). */
    @ColumnInfo(name = "is_deleted", defaultValue = "0") val isDeleted: Boolean = false,
    /** The main leg of a wallet transfer (2.0). Null on every other row, and on every row before 2.0. */
    @ColumnInfo(name = "wallet_transfer_uuid") val walletTransferUuid: String? = null,
    /** One row of money between a family group and a person (`FamilyTransferLink` JSON, version 16). */
    @ColumnInfo(name = "family_transfer") val familyTransfer: String? = null,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
    /** How the series repeats (version 13, iOS `repeat_rule`): `RepeatRule` text. Null on every older row. */
    @ColumnInfo(name = "repeat_rule") val repeatRule: String? = null,
)

/**
 * The iOS `Budgets` table: one cap per month in each space (version 12). The key is the uuid, so a
 * group's budget can share a month with the personal one. One month per space: see [SpaceIndexes].
 */
@Entity(
    tableName = "budgets",
    indices = [
        Index(value = ["month"], unique = true, name = SpaceIndexes.BUDGETS_PERSONAL),
        Index(value = ["month", "shared_group_id"], unique = true),
    ],
)
data class BudgetEntity(
    val month: YearMonth,
    val amount: Long,
    /** Derived from (account, group, month), the same on every device: `DeterministicIdentity.budget`. */
    @PrimaryKey val uuid: String,
    /** A tombstone: deleted, kept so the delete can reach other devices (sync plan step 3d). */
    @ColumnInfo(name = "is_deleted", defaultValue = "0") val isDeleted: Boolean = false,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

/**
 * A recurring occurrence the user deleted on its own. iOS keeps this only in memory, so the
 * month comes back after a relaunch; here it is stored.
 */
@Entity(tableName = "recurring_exclusions", primaryKeys = ["parent_id", "series_period"])
data class RecurringExclusionEntity(
    @ColumnInfo(name = "parent_id") val parentId: Long,
    @ColumnInfo(name = "series_period") val seriesPeriod: YearMonth,
)

/** Per-user values iOS keeps in UserDefaults under `<key>_<uid>`. A single row. */
@Entity(tableName = "user_settings")
data class UserSettingsEntity(
    @PrimaryKey val id: Int = 0,
    /** Starting balance that every running balance begins from (balanceOffset_<uid>). */
    @ColumnInfo(name = "balance_offset") val balanceOffset: Long = 0,
    /**
     * The first month (yyyymm) whose transactions count toward the balance, or null when all of
     * them do (iOS `BalanceHistoryStart`). Android never decides one itself: it comes with sync
     * from an iPhone whose offset was set against a fixed start (version 11).
     */
    @ColumnInfo(name = "balance_history_start") val balanceHistoryStart: Int? = null,
)

/**
 * The iOS `CreditCards` table (docs/data-layer-spec.md 1.3). Deleting is soft, as on iOS: the
 * row stays so its purchases and statements keep a card to point at.
 */
@Entity(tableName = "credit_cards")
data class CreditCardEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val name: String,
    @ColumnInfo(name = "last_four_digits") val lastFourDigits: String,
    /** CardBrand.key, e.g. "visa". */
    @ColumnInfo(name = "card_brand") val cardBrand: String,
    /** 1…28, like the iOS CHECK constraint. */
    @ColumnInfo(name = "closing_day") val closingDay: Int,
    @ColumnInfo(name = "due_day") val dueDay: Int,
    @ColumnInfo(name = "credit_limit") val creditLimit: Long? = null,
    /** CardColor.key, e.g. "blue". */
    @ColumnInfo(name = "card_color") val cardColor: String = "blue",
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean = false,
    @ColumnInfo(name = "is_default") val isDefault: Boolean = false,
    @ColumnInfo(name = "created_at") val createdAt: Long = System.currentTimeMillis(),
    @ColumnInfo(name = "updated_at") val updatedAt: Long = System.currentTimeMillis(),
    /** The row's identity on every device (sync plan step 3c). Null only until the insert trigger fills it. */
    val uuid: String? = null,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
    /** Which account the card belongs to, by statement (`CardAccountHistory`, version 17). Null: the main one. */
    val accounts: String? = null,
)

/**
 * The iOS `CreditCardStatements` table (docs/data-layer-spec.md 1.4): one billing cycle of a card.
 * `total_amount` is a cached signed sum; the rows pointing at the statement are the truth.
 */
@Entity(
    tableName = "credit_card_statements",
    indices = [Index("credit_card_id"), Index("due_date"), Index(value = ["credit_card_id", "closing_date"])],
)
data class StatementEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    @ColumnInfo(name = "credit_card_id") val creditCardId: Long,
    @ColumnInfo(name = "closing_date") val closingDate: LocalDate,
    @ColumnInfo(name = "due_date") val dueDate: LocalDate,
    @ColumnInfo(name = "total_amount") val totalAmount: Long = 0,
    @ColumnInfo(name = "is_paid") val isPaid: Boolean = false,
    @ColumnInfo(name = "paid_date") val paidDate: LocalDate? = null,
    @ColumnInfo(name = "paid_amount") val paidAmount: Long? = null,
    /** The user edited the dates by hand; card-cycle repairs leave them alone. */
    @ColumnInfo(name = "is_dates_overridden") val isDatesOverridden: Boolean = false,
    @ColumnInfo(name = "created_at") val createdAt: Long = System.currentTimeMillis(),
    @ColumnInfo(name = "updated_at") val updatedAt: Long = System.currentTimeMillis(),
    /** The row's identity on every device (sync plan step 3c). Null only until the insert trigger fills it. */
    val uuid: String? = null,
    /** A tombstone: deleted, kept so the delete can reach other devices (sync plan step 3d). */
    @ColumnInfo(name = "is_deleted", defaultValue = "0") val isDeleted: Boolean = false,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

/**
 * A budget allocation (docs/data-layer-spec.md 1.5). iOS keeps these in one UserDefaults blob
 * shared by every account on the phone; here they live in the account's own database.
 */
@Entity(tableName = "budget_allocations", indices = [Index("month"), Index("parent_allocation_id")])
data class BudgetAllocationEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val month: YearMonth,
    /** TransactionCategory.key. */
    val category: String,
    val amount: Long,
    @ColumnInfo(name = "is_recurring") val isRecurring: Boolean = false,
    @ColumnInfo(name = "parent_allocation_id") val parentAllocationId: Long? = null,
    /** How it repeats (version 14, iOS `repeat_rule`): `RepeatRule` text with an empty lane. Null on every older row. */
    @ColumnInfo(name = "repeat_rule") val repeatRule: String? = null,
    /** A deleted month of a series, kept so the series does not recreate it. */
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean = false,
    /** The row's identity on every device (sync plan step 3c). Null only until the insert trigger fills it. */
    val uuid: String? = null,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

/**
 * The user's categories (custom categories, 2.0): the 27 defaults, seeded once, plus the ones the
 * user made. Same columns as the iOS `Categories` table, without `user_id` (one database per user
 * here). A group's custom category is a copy with the same key (iOS `GroupCategoryCopies`), so the
 * key is unique per space, like iOS `idx_categories_user_space_key`. Rows are never hard-deleted: `is_deleted` keeps them for a future sync.
 */
@Entity(
    tableName = "categories",
    indices = [
        Index(value = ["key"], unique = true, name = SpaceIndexes.CATEGORIES_PERSONAL),
        Index(value = ["key", "shared_group_id"], unique = true),
    ],
)
data class CategoryEntity(
    /** TransactionCategory.key: a built-in key or `custom_<uuid>`. Unique in each space (version 12). */
    val key: String,
    /** The key since version 12: a group copy keeps the category's key but has a uuid of its own. */
    @PrimaryKey val uuid: String,
    /** A rename of a built-in, or a custom category's name. Null = the built-in's own name. */
    val name: String? = null,
    @ColumnInfo(name = "name_language") val nameLanguage: String? = null,
    /** iOS asset name, e.g. "lucide_iconMarket". Null = the default icon. */
    @ColumnInfo(name = "icon_asset") val iconAsset: String? = null,
    @ColumnInfo(name = "color_index") val colorIndex: Int? = null,
    @ColumnInfo(name = "sort_order") val sortOrder: Int,
    @ColumnInfo(name = "is_hidden") val isHidden: Boolean = false,
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean = false,
    @ColumnInfo(name = "created_at") val createdAt: Long,
    @ColumnInfo(name = "updated_at") val updatedAt: Long,
    @ColumnInfo(name = "sync_status") val syncStatus: String = "pending",
    val rev: Int = 0,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)
