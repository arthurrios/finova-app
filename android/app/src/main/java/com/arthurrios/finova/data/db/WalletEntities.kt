package com.arthurrios.finova.data.db

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import java.time.LocalDate
import java.time.YearMonth

/**
 * Wallet tables (2.0, Room version 9). New tables only, so the 8 → 9 migration adds and never
 * rewrites: every existing row stays as it is. Same columns as the iOS `Wallets`, `WalletEntries`,
 * `CurrencyBudgets` and `CurrencyBudgetAllocations` tables.
 */
@Entity(tableName = "wallets")
data class WalletEntity(
    @PrimaryKey val uuid: String,
    val name: String,
    val currency: String,
    @ColumnInfo(name = "opening_balance_minor") val openingBalanceMinor: Long,
    @ColumnInfo(name = "opening_date") val openingDate: LocalDate,
    @ColumnInfo(name = "sort_order") val sortOrder: Int,
    @ColumnInfo(name = "is_archived") val isArchived: Boolean,
    @ColumnInfo(name = "spread_micros") val spreadMicros: Long,
    @ColumnInfo(name = "fee_bps") val feeBps: Long,
    @ColumnInfo(name = "iof_bps") val iofBps: Long?,
    @ColumnInfo(name = "fixed_fee_minor") val fixedFeeMinor: Long,
    @ColumnInfo(name = "fixed_fee_currency") val fixedFeeCurrency: String?,
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean,
    @ColumnInfo(name = "created_at") val createdAt: Long,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

@Entity(
    tableName = "wallet_entries",
    indices = [Index("wallet_uuid"), Index("transfer_uuid"), Index("series_uuid"), Index("split_of_transaction_id")],
)
data class WalletEntryEntity(
    @PrimaryKey val uuid: String,
    @ColumnInfo(name = "wallet_uuid") val walletUuid: String,
    val kind: String,
    @ColumnInfo(name = "amount_minor") val amountMinor: Long,
    val date: LocalDate,
    val title: String?,
    val category: String?,
    @ColumnInfo(name = "transfer_uuid") val transferUuid: String?,
    @ColumnInfo(name = "rate_micros") val rateMicros: Long?,
    @ColumnInfo(name = "counter_currency") val counterCurrency: String?,
    @ColumnInfo(name = "counter_amount_minor") val counterAmountMinor: Long?,
    @ColumnInfo(name = "market_rate_micros") val marketRateMicros: Long?,
    @ColumnInfo(name = "has_costs") val hasCosts: Boolean,
    @ColumnInfo(name = "spread_micros") val spreadMicros: Long?,
    @ColumnInfo(name = "fee_bps") val feeBps: Long?,
    @ColumnInfo(name = "iof_bps") val iofBps: Long?,
    @ColumnInfo(name = "fixed_fee_minor") val fixedFeeMinor: Long?,
    @ColumnInfo(name = "fixed_fee_currency") val fixedFeeCurrency: String?,
    @ColumnInfo(name = "fee_main_minor") val feeMainMinor: Long?,
    @ColumnInfo(name = "iof_main_minor") val iofMainMinor: Long?,
    @ColumnInfo(name = "split_of_transaction_id") val splitOfTransactionId: Long?,
    @ColumnInfo(name = "split_source_minor") val splitSourceMinor: Long?,
    @ColumnInfo(name = "series_uuid") val seriesUuid: String?,
    @ColumnInfo(name = "series_kind") val seriesKind: String?,
    @ColumnInfo(name = "series_period") val seriesPeriod: YearMonth?,
    @ColumnInfo(name = "installment_number") val installmentNumber: Int?,
    @ColumnInfo(name = "total_installments") val totalInstallments: Int?,
    @ColumnInfo(name = "original_amount_minor") val originalAmountMinor: Long?,
    @ColumnInfo(name = "series_end_period") val seriesEndPeriod: YearMonth?,
    @ColumnInfo(name = "business_day_rule") val businessDayRule: String?,
    @ColumnInfo(name = "unadjusted_date") val unadjustedDate: LocalDate?,
    @ColumnInfo(name = "credit_card_uuid") val creditCardUuid: String?,
    @ColumnInfo(name = "statement_uuid") val statementUuid: String?,
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean,
    @ColumnInfo(name = "created_at") val createdAt: Long,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

/** One currency's budget from [month] on. One row per currency and month in each space ([SpaceIndexes]). */
@Entity(
    tableName = "currency_budgets",
    indices = [
        Index(value = ["currency", "month"], unique = true, name = SpaceIndexes.CURRENCY_BUDGETS_PERSONAL),
        Index(value = ["currency", "month", "shared_group_id"], unique = true),
    ],
)
data class CurrencyBudgetEntity(
    @PrimaryKey val uuid: String,
    val currency: String,
    val month: YearMonth,
    val amount: Long,
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)

@Entity(tableName = "currency_budget_allocations", indices = [Index(value = ["currency", "month"])])
data class CurrencyBudgetAllocationEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val uuid: String,
    val currency: String,
    val month: YearMonth,
    @ColumnInfo(name = "category_key") val categoryKey: String,
    val amount: Long,
    @ColumnInfo(name = "is_recurring") val isRecurring: Boolean,
    @ColumnInfo(name = "is_deleted") val isDeleted: Boolean,
    /** How it repeats (version 14, iOS `repeat_rule`): `RepeatRule` text with an empty lane. */
    @ColumnInfo(name = "repeat_rule") val repeatRule: String? = null,
    /** Family groups (2.0): null = personal, else the group this row belongs to (iOS `shared_group_id`). */
    @ColumnInfo(name = "shared_group_id") val sharedGroupId: String? = null,
    /** Who made the row (iOS `created_by_uid`). Travels in a group space only (`GroupChangeGuard`). */
    @ColumnInfo(name = "created_by_uid") val createdByUid: String? = null,
)
