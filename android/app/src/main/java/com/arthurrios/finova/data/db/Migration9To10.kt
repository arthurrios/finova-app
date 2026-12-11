package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Version 10: the wallets (2.0). Hand-written, because two different files say "version 9":
 *
 * - (a) The sync 9 (`Migration8To9`: uuids and tombstones). This is the real path. It gets the four
 *   wallet tables and the nullable `transactions.wallet_transfer_uuid`.
 * - (b) The wallets-only 9, from a test build of the wallets branch made before the branches met.
 *   It already has the wallet tables and the column, but not the sync parts. It keeps every wallet
 *   row and gets what `Migration8To9` adds.
 *
 * Both paths end with the same schema; Room checks it against version 10 after the migration.
 * Every step is guarded (`IF NOT EXISTS`, a column check), so a step that is already done is skipped.
 * [WALLET_TABLES] is the exported 10.json SQL, word for word (WalletSchemaMigrationTest checks it).
 */
class Migration9To10(private val accountId: String) : Migration(9, 10) {

    override fun migrate(db: SupportSQLiteDatabase) {
        // (b): a wallets-only 9 has no sync identity yet. The sync migration only adds columns and
        // fills them, so it runs the same on this file as on a version-8 one.
        if (!hasColumn(db, "transactions", "uuid")) Migration8To9(accountId).migrate(db)

        WALLET_TABLES.forEach(db::execSQL)
        if (!hasColumn(db, "transactions", "wallet_transfer_uuid")) {
            db.execSQL("ALTER TABLE transactions ADD COLUMN wallet_transfer_uuid TEXT")
        }
        db.execSQL(TRANSACTIONS_INDEX)
    }

    companion object {
        /** The four wallet tables and their indices, as Room exported them for version 10. */
        val WALLET_TABLES: List<String> = listOf(
            "CREATE TABLE IF NOT EXISTS `wallets` (`uuid` TEXT NOT NULL, `name` TEXT NOT NULL, `currency` TEXT NOT NULL, `opening_balance_minor` INTEGER NOT NULL, `opening_date` INTEGER NOT NULL, `sort_order` INTEGER NOT NULL, `is_archived` INTEGER NOT NULL, `spread_micros` INTEGER NOT NULL, `fee_bps` INTEGER NOT NULL, `iof_bps` INTEGER, `fixed_fee_minor` INTEGER NOT NULL, `fixed_fee_currency` TEXT, `is_deleted` INTEGER NOT NULL, `created_at` INTEGER NOT NULL, PRIMARY KEY(`uuid`))",
            "CREATE TABLE IF NOT EXISTS `wallet_entries` (`uuid` TEXT NOT NULL, `wallet_uuid` TEXT NOT NULL, `kind` TEXT NOT NULL, `amount_minor` INTEGER NOT NULL, `date` INTEGER NOT NULL, `title` TEXT, `category` TEXT, `transfer_uuid` TEXT, `rate_micros` INTEGER, `counter_currency` TEXT, `counter_amount_minor` INTEGER, `market_rate_micros` INTEGER, `has_costs` INTEGER NOT NULL, `spread_micros` INTEGER, `fee_bps` INTEGER, `iof_bps` INTEGER, `fixed_fee_minor` INTEGER, `fixed_fee_currency` TEXT, `fee_main_minor` INTEGER, `iof_main_minor` INTEGER, `split_of_transaction_id` INTEGER, `split_source_minor` INTEGER, `series_uuid` TEXT, `series_kind` TEXT, `series_period` INTEGER, `installment_number` INTEGER, `total_installments` INTEGER, `original_amount_minor` INTEGER, `series_end_period` INTEGER, `business_day_rule` TEXT, `unadjusted_date` INTEGER, `credit_card_uuid` TEXT, `statement_uuid` TEXT, `is_deleted` INTEGER NOT NULL, `created_at` INTEGER NOT NULL, PRIMARY KEY(`uuid`))",
            "CREATE INDEX IF NOT EXISTS `index_wallet_entries_wallet_uuid` ON `wallet_entries` (`wallet_uuid`)",
            "CREATE INDEX IF NOT EXISTS `index_wallet_entries_transfer_uuid` ON `wallet_entries` (`transfer_uuid`)",
            "CREATE INDEX IF NOT EXISTS `index_wallet_entries_series_uuid` ON `wallet_entries` (`series_uuid`)",
            "CREATE INDEX IF NOT EXISTS `index_wallet_entries_split_of_transaction_id` ON `wallet_entries` (`split_of_transaction_id`)",
            "CREATE TABLE IF NOT EXISTS `currency_budgets` (`uuid` TEXT NOT NULL, `currency` TEXT NOT NULL, `month` INTEGER NOT NULL, `amount` INTEGER NOT NULL, `is_deleted` INTEGER NOT NULL, PRIMARY KEY(`uuid`))",
            "CREATE UNIQUE INDEX IF NOT EXISTS `index_currency_budgets_currency_month` ON `currency_budgets` (`currency`, `month`)",
            "CREATE TABLE IF NOT EXISTS `currency_budget_allocations` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `uuid` TEXT NOT NULL, `currency` TEXT NOT NULL, `month` INTEGER NOT NULL, `category_key` TEXT NOT NULL, `amount` INTEGER NOT NULL, `is_recurring` INTEGER NOT NULL, `is_deleted` INTEGER NOT NULL)",
            "CREATE INDEX IF NOT EXISTS `index_currency_budget_allocations_currency_month` ON `currency_budget_allocations` (`currency`, `month`)",
        )

        /** The index Room keeps on the new transactions column (a wallets-only 9 already has it). */
        const val TRANSACTIONS_INDEX =
            "CREATE INDEX IF NOT EXISTS `index_transactions_wallet_transfer_uuid` ON `transactions` (`wallet_transfer_uuid`)"

        fun hasColumn(db: SupportSQLiteDatabase, table: String, column: String): Boolean =
            db.query("PRAGMA table_info(`$table`)").use { c ->
                val name = c.getColumnIndex("name")
                generateSequence { if (c.moveToNext()) c.getString(name) else null }.any { it == column }
            }
    }
}
