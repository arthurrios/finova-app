package com.arthurrios.finova.data.db

import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Runs the real 8 → 9 (sync) → 10 (wallets) migrations on a version-8 file with user data in it, then checks every row is
 * still there, unchanged, and the new wallet tables work.
 *
 * The version-8 file is built straight from the exported schema (8.json), and the app's own Room
 * database opens it, so the migration that runs is the one users get. Room's MigrationTestHelper is
 * not used: its schema reader needs a newer kotlinx-serialization than the app ships.
 */
@RunWith(AndroidJUnit4::class)
class WalletMigrationTest {
    private val name = "wallet-migration-test.db"

    @Test fun migrate8To10KeepsEveryRow() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        context.deleteDatabase(name)
        val schema = instrumentation.context.assets.open("com.arthurrios.finova.data.db.FinovaDatabase/8.json")
            .bufferedReader().use { JSONObject(it.readText()).getJSONObject("database") }

        SQLiteDatabase.openOrCreateDatabase(context.getDatabasePath(name).apply { parentFile?.mkdirs() }, null).use { db ->
            val entities = schema.getJSONArray("entities")
            for (i in 0 until entities.length()) {
                val entity = entities.getJSONObject(i)
                val table = entity.getString("tableName")
                db.execSQL(entity.getString("createSql").replace("\${TABLE_NAME}", table))
                val indices = entity.optJSONArray("indices") ?: continue
                for (j in 0 until indices.length()) db.execSQL(indices.getJSONObject(j).getString("createSql").replace("\${TABLE_NAME}", table))
            }
            val setup = schema.getJSONArray("setupQueries")
            for (i in 0 until setup.length()) db.execSQL(setup.getString(i))
            db.version = 8

            db.execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at)
                VALUES (1, 'Salary', 'salary', 'income', 1000000, 20500, 202603, 0, 0, 'exact', 0, 0, 0, 0, 1)"""
            )
            db.execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at, fx_currency, fx_amount)
                VALUES (2, 'AWS', 'subscriptions', 'expense', 23900, 20510, 202603, 1, 0, 'exact', 0, 0, 0, 0, 1, 'USD', 4240)"""
            )
            db.execSQL("INSERT INTO budgets (month, amount) VALUES (202603, 800000)")
        }

        // The same migrations and open callback as FinovaDatabase.open: 8 → 9 is the hand-written sync
        // migration, 9 → 10 the wallets auto-migration.
        val room = Room.databaseBuilder(context, FinovaDatabase::class.java, name)
            .addMigrations(Migration8To9("migration-test"))
            .addCallback(FinovaDatabase.syncClocks("migration-test-device"))
            .build()
        try {
            val db = room.openHelper.writableDatabase
            assertEquals(FinovaDatabase.VERSION, db.version)
            db.query("SELECT id, title, amount, fx_currency, fx_amount, wallet_transfer_uuid FROM transactions ORDER BY id").use { c ->
                assertEquals(2, c.count)
                c.moveToFirst()
                assertEquals("Salary", c.getString(1)); assertEquals(1_000_000L, c.getLong(2)); assertTrue(c.isNull(5))
                c.moveToNext()
                assertEquals("AWS", c.getString(1)); assertEquals(23_900L, c.getLong(2))
                assertEquals("USD", c.getString(3)); assertEquals(4_240L, c.getLong(4)); assertTrue(c.isNull(5))
            }
            db.query("SELECT amount FROM budgets WHERE month = 202603").use { c -> c.moveToFirst(); assertEquals(800_000L, c.getLong(0)) }

            db.execSQL(
                """INSERT INTO wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order, is_archived,
                spread_micros, fee_bps, iof_bps, fixed_fee_minor, fixed_fee_currency, is_deleted, created_at)
                VALUES ('W', 'Higlobe', 'USD', 0, 20500, 0, 0, 0, 0, NULL, 0, 'USD', 0, 1)"""
            )
            db.query("SELECT COUNT(*) FROM wallets").use { c -> c.moveToFirst(); assertEquals(1, c.getInt(0)) }
            db.query("SELECT COUNT(*) FROM wallet_entries").use { c -> c.moveToFirst(); assertEquals(0, c.getInt(0)) }
        } finally {
            room.close()
            context.deleteDatabase(name)
        }
    }
}
