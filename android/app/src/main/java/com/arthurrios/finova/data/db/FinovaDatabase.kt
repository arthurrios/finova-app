package com.arthurrios.finova.data.db

import android.content.Context
import androidx.room.AutoMigration
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.TypeConverters
import java.security.MessageDigest

/**
 * One database file per signed-in user, like iOS keeps `UserData/<uid>/`. Allocations, cards and
 * tags join here in later slices, so nothing leaks between accounts on the same phone.
 *
 * Nothing is released yet, but a debug build may already hold data, so every schema change is a
 * real migration: version 2 adds the card tables, version 3 the budget allocations, version 4 the
 * statement import records (1.6.0), version 5 the foreign-currency
 * columns on transactions (1.7.0, nullable, no backfill), version 6 the user's categories
 * (2.0; a new table, seeded by `CategoryRepository.ensureBuiltIns`), version 7 the rows an import
 * matched or joined (`import_matched_rows`, 2.0 installment import; a new table), version 9 the
 * wallets (2.0: four new tables and the nullable `transactions.wallet_transfer_uuid`; no backfill).
 */
@Database(
    entities = [
        TransactionEntity::class,
        BudgetEntity::class,
        RecurringExclusionEntity::class,
        UserSettingsEntity::class,
        CreditCardEntity::class,
        StatementEntity::class,
        BudgetAllocationEntity::class,
        ImportBatchEntity::class,
        ImportBatchRowEntity::class,
        ImportMatchedRowEntity::class,
        CategoryEntity::class,
        WalletEntity::class,
        WalletEntryEntity::class,
        CurrencyBudgetEntity::class,
        CurrencyBudgetAllocationEntity::class,
    ],
    version = 9,
    exportSchema = true,
    autoMigrations = [AutoMigration(from = 1, to = 2), AutoMigration(from = 2, to = 3), AutoMigration(from = 3, to = 4), AutoMigration(from = 4, to = 5), AutoMigration(from = 5, to = 6), AutoMigration(from = 6, to = 7), AutoMigration(from = 7, to = 8), AutoMigration(from = 8, to = 9)],
)
@TypeConverters(Converters::class)
abstract class FinovaDatabase : RoomDatabase() {
    abstract fun transactions(): TransactionDao
    abstract fun budgets(): BudgetDao
    abstract fun recurringExclusions(): RecurringExclusionDao
    abstract fun userSettings(): UserSettingsDao
    abstract fun creditCards(): CreditCardDao
    abstract fun statements(): StatementDao
    abstract fun allocations(): AllocationDao
    abstract fun imports(): ImportDao
    abstract fun categories(): CategoryDao
    abstract fun wallets(): WalletDao

    companion object {
        fun open(context: Context, uid: String): FinovaDatabase =
            Room.databaseBuilder(context.applicationContext, FinovaDatabase::class.java, fileName(uid)).build()

        /** A hash, so the file name does not expose the account id. */
        fun fileName(uid: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(uid.toByteArray())
            return "finova_" + digest.take(8).joinToString("") { "%02x".format(it) } + ".db"
        }
    }
}
