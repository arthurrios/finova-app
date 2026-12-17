package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import java.time.YearMonth

/**
 * Version 12: family groups (docs/drive-groups-android-port.md step 1). Every user row is kept.
 *
 * - `shared_group_id` and `created_by_uid` (both nullable TEXT) on every synced table, as iOS
 *   (`migrateExistingTablesForSync`, `migrateCreatedByUidColumns`, the wallet tables). Null
 *   `shared_group_id` = personal, so every row here stays personal. `created_by_uid` of the rows
 *   already here is this account (iOS does the same once, `hasBackfilledCreatedByUid_v1`): one
 *   database per account, and no group row exists yet.
 * - `budgets` and `categories` are rebuilt with the uuid as their key: a group's budget can share a
 *   month with the personal one, and a group copy of a category keeps the category's key (iOS
 *   `GroupCategoryCopies`). Every row and every column is copied. The key stays unique per space
 *   ([SpaceIndexes]), like iOS `idx_categories_user_space_key`.
 * - `currency_budgets`: one row per currency and month in each space (iOS `idx_currency_budgets_space_month`).
 * - New tables `FamilyGroups` and `FamilyGroupMembers`, the iOS columns (`createFamilyGroupTables`).
 *
 * No clock is written: the copied rows keep their uuids, so their clocks in `SyncFieldState` still
 * fit them. The rebuilt tables lose their triggers with the old table; `SyncFieldClocks.install`
 * builds them again when the database opens. Every step is guarded, so a step already done is
 * skipped. [CREATE_SQL] is the exported 12.json SQL, word for word (GroupSchemaMigrationTest checks it).
 */
class Migration11To12(private val accountId: String) : Migration(11, 12) {

    override fun migrate(db: SupportSQLiteDatabase) {
        for (table in ADDED_COLUMNS_TO) {
            for (column in listOf("shared_group_id", "created_by_uid")) {
                if (!Migration9To10.hasColumn(db, table, column)) db.execSQL("ALTER TABLE `$table` ADD COLUMN `$column` TEXT")
            }
            db.execSQL("UPDATE `$table` SET created_by_uid = ? WHERE created_by_uid IS NULL", arrayOf(accountId))
        }
        db.execSQL(TRANSACTIONS_INDEX)

        rebuild(db, "budgets", BUDGETS_SQL, BUDGETS_COLUMNS, BUDGETS_INDEX) { fillBudgetUuids(db) }
        rebuild(db, "categories", CATEGORIES_SQL, CATEGORIES_COLUMNS, CATEGORIES_INDEX) {}

        db.execSQL(CURRENCY_BUDGETS_INDEX)
        GROUP_TABLES.forEach(db::execSQL)
        // The old "one per key" indexes become "one per key in the personal space".
        SpaceIndexes.ensure(db)
    }

    /**
     * Copies [table] into a new table keyed by uuid. A table that already has `shared_group_id` was
     * rebuilt before (a migration that stopped after it is run again): left as it is.
     */
    private fun rebuild(db: SupportSQLiteDatabase, table: String, createSql: String, columns: List<String>, index: String, prepare: () -> Unit) {
        if (Migration9To10.hasColumn(db, table, "shared_group_id")) {
            db.execSQL(index.replace("\${TABLE_NAME}", table))
            return
        }
        prepare()
        // Two rows with one uuid can not both be kept under a uuid key: the later one gets a new
        // uuid (never seen on a real phone; this keeps the row if it ever happens).
        db.execSQL(
            "UPDATE `$table` SET uuid = ${SyncFieldClocks.RANDOM_UUID_SQL} " +
                "WHERE rowid NOT IN (SELECT MIN(rowid) FROM `$table` GROUP BY uuid)",
        )
        val temp = "${table}_v12"
        db.execSQL("DROP TABLE IF EXISTS `$temp`")
        db.execSQL(createSql.replace("\${TABLE_NAME}", temp))
        val list = columns.joinToString { "`$it`" }
        db.execSQL("INSERT INTO `$temp` ($list, `created_by_uid`) SELECT $list, ? FROM `$table`", arrayOf(accountId))
        db.execSQL("DROP TABLE `$table`")
        db.execSQL("ALTER TABLE `$temp` RENAME TO `$table`")
        db.execSQL(index.replace("\${TABLE_NAME}", table))
    }

    /** A budget with no uuid gets its fixed one (`Migration8To9` gave every row one; this is a safety net). */
    private fun fillBudgetUuids(db: SupportSQLiteDatabase) {
        val months = db.query("SELECT month FROM budgets WHERE uuid IS NULL").use { c ->
            buildList { while (c.moveToNext()) add(c.getInt(0)) }
        }
        for (month in months) {
            val uuid = DeterministicIdentity.budget(accountId, "", YearMonth.of(month / 100, month % 100))
            db.execSQL("UPDATE budgets SET uuid = ? WHERE month = ?", arrayOf(uuid, month))
        }
    }

    companion object {
        /** Tables that only get the two columns (budgets and categories get them in their rebuild). */
        val ADDED_COLUMNS_TO = listOf(
            "transactions", "credit_cards", "credit_card_statements", "budget_allocations",
            "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations",
        )

        // The SQL below is Room's export for version 12 (schemas/.../12.json), word for word.

        const val TRANSACTIONS_INDEX =
            "CREATE INDEX IF NOT EXISTS `index_transactions_shared_group_id` ON `transactions` (`shared_group_id`)"

        const val BUDGETS_SQL =
            "CREATE TABLE IF NOT EXISTS `\${TABLE_NAME}` (`month` INTEGER NOT NULL, `amount` INTEGER NOT NULL, `uuid` TEXT NOT NULL, `is_deleted` INTEGER NOT NULL DEFAULT 0, `shared_group_id` TEXT, `created_by_uid` TEXT, PRIMARY KEY(`uuid`))"
        val BUDGETS_COLUMNS = listOf("month", "amount", "uuid", "is_deleted")
        const val BUDGETS_INDEX =
            "CREATE UNIQUE INDEX IF NOT EXISTS `index_budgets_month_shared_group_id` ON `\${TABLE_NAME}` (`month`, `shared_group_id`)"

        const val CATEGORIES_SQL =
            "CREATE TABLE IF NOT EXISTS `\${TABLE_NAME}` (`key` TEXT NOT NULL, `uuid` TEXT NOT NULL, `name` TEXT, `name_language` TEXT, `icon_asset` TEXT, `color_index` INTEGER, `sort_order` INTEGER NOT NULL, `is_hidden` INTEGER NOT NULL, `is_deleted` INTEGER NOT NULL, `created_at` INTEGER NOT NULL, `updated_at` INTEGER NOT NULL, `sync_status` TEXT NOT NULL, `rev` INTEGER NOT NULL, `shared_group_id` TEXT, `created_by_uid` TEXT, PRIMARY KEY(`uuid`))"
        val CATEGORIES_COLUMNS = listOf(
            "key", "uuid", "name", "name_language", "icon_asset", "color_index", "sort_order", "is_hidden",
            "is_deleted", "created_at", "updated_at", "sync_status", "rev",
        )
        const val CATEGORIES_INDEX =
            "CREATE UNIQUE INDEX IF NOT EXISTS `index_categories_key_shared_group_id` ON `\${TABLE_NAME}` (`key`, `shared_group_id`)"

        const val CURRENCY_BUDGETS_INDEX =
            "CREATE UNIQUE INDEX IF NOT EXISTS `index_currency_budgets_currency_month_shared_group_id` ON `currency_budgets` (`currency`, `month`, `shared_group_id`)"

        val GROUP_TABLES: List<String> = listOf(
            "CREATE TABLE IF NOT EXISTS `FamilyGroups` (`uuid` TEXT NOT NULL, `name` TEXT, `currency` TEXT, `owner_uid` TEXT, `created_at` INTEGER, `is_deleted` INTEGER NOT NULL DEFAULT 0, `shared_group_id` TEXT, `ck_zone_owner` TEXT, `balance_offset` INTEGER, `moved_to` TEXT, `notice_key` TEXT, PRIMARY KEY(`uuid`))",
            "CREATE TABLE IF NOT EXISTS `FamilyGroupMembers` (`uuid` TEXT NOT NULL, `uid` TEXT, `name` TEXT, `role` TEXT, `permissions` TEXT, `publishes` INTEGER NOT NULL DEFAULT 0, `device_ids` TEXT, `cloud_id` TEXT, `is_removed` INTEGER NOT NULL DEFAULT 0, `joined_at` INTEGER, `is_deleted` INTEGER NOT NULL DEFAULT 0, `shared_group_id` TEXT, `move_account` TEXT, `moved_for` TEXT, `push_tokens` TEXT, `device_keys` TEXT, PRIMARY KEY(`uuid`))",
            "CREATE INDEX IF NOT EXISTS `idx_family_group_members_group` ON `FamilyGroupMembers` (`shared_group_id`)",
        )
    }
}
