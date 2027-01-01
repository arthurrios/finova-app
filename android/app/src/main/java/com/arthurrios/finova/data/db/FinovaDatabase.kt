package com.arthurrios.finova.data.db

import android.content.Context
import androidx.room.AutoMigration
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.TypeConverters
import androidx.sqlite.db.SupportSQLiteDatabase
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
 * sync identity: uuids and tombstones (`Migration8To9`, cloud sync plan step 3), plus the clock
 * tables and triggers every open installs (`SyncFieldClocks`), version 10 the wallets (2.0: four new
 * tables and the nullable `transactions.wallet_transfer_uuid`; no backfill). The wallets were built
 * as a second "version 9" on their own branch; they moved to 10 when the branches met. The
 * hand-written `Migration9To10` takes either 9 (sync's, or a wallets test build's) to the same 10.
 * Version 11 adds `user_settings.balance_history_start` (`Migration10To11`, nullable, no backfill):
 * the balance start month that syncs from an iPhone. Version 12 is family groups (`Migration11To12`):
 * `shared_group_id` + `created_by_uid` on every synced table, the `FamilyGroups` and
 * `FamilyGroupMembers` tables, and budgets and categories keyed by uuid, one month or key per space.
 * Version 13 adds `transactions.repeat_rule` (`Migration12To13`): how a series repeats.
 * Version 14 adds the same column to both allocation tables (`Migration13To14`).
 * Version 15 adds `FamilyGroupMembers.photo`, the members' profile photos (`Migration14To15`).
 * Version 16 adds what each person of a group sees, and money between Personal and a group (`Migration15To16`).
 * Version 17 adds `credit_cards.accounts`, which account a card belongs to (`Migration16To17`).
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
        FamilyGroupEntity::class,
        FamilyGroupMemberEntity::class,
    ],
    version = FinovaDatabase.VERSION,
    exportSchema = true,
    autoMigrations = [AutoMigration(from = 1, to = 2), AutoMigration(from = 2, to = 3), AutoMigration(from = 3, to = 4), AutoMigration(from = 4, to = 5), AutoMigration(from = 5, to = 6), AutoMigration(from = 6, to = 7), AutoMigration(from = 7, to = 8)],
)
@TypeConverters(Converters::class)
abstract class FinovaDatabase : RoomDatabase() {
    abstract fun transactions(): TransactionDao
    abstract fun budgets(): BudgetDao
    abstract fun recurringExclusions(): RecurringExclusionDao
    abstract fun userSettings(): UserSettingsDao
    abstract fun groupBalances(): GroupBalanceDao
    abstract fun creditCards(): CreditCardDao
    abstract fun statements(): StatementDao
    abstract fun allocations(): AllocationDao
    abstract fun imports(): ImportDao
    abstract fun categories(): CategoryDao
    abstract fun wallets(): WalletDao

    /**
     * The signed-in account this file belongs to. Budgets derive their uuid from it, the same way on
     * every device (`DeterministicIdentity.budget`). Set by [open].
     */
    @Volatile
    var accountId: String = ""
        internal set

    companion object {
        /** The schema version. A backup made by a newer schema is refused (BackupService.validate). */
        const val VERSION = 17

        fun open(context: Context, uid: String): FinovaDatabase {
            val deviceId = SyncDeviceId.current(context.applicationContext)
            return Room.databaseBuilder(context.applicationContext, FinovaDatabase::class.java, fileName(uid))
                .addMigrations(Migration8To9(uid), Migration9To10(uid), Migration10To11, Migration11To12(uid), Migration12To13, Migration13To14, Migration14To15, Migration15To16, Migration16To17)
                .addCallback(syncClocks(deviceId))
                .build()
                .also { it.accountId = uid }
        }

        /**
         * On every open, after any migration: the per-space unique keys ([SpaceIndexes]), then the
         * clock tables and triggers (sync plan step 3c).
         */
        fun syncClocks(deviceId: String) = object : Callback() {
            override fun onOpen(db: SupportSQLiteDatabase) {
                SpaceIndexes.ensure(db)
                SyncFieldClocks.install(db, deviceId)
                com.arthurrios.finova.data.groups.GroupChangeLogStore.install(db)
            }
        }

        /** A hash, so the file name does not expose the account id. */
        fun fileName(uid: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(uid.toByteArray())
            return "finova_" + digest.take(8).joinToString("") { "%02x".format(it) } + ".db"
        }
    }
}
