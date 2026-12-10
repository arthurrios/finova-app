package com.arthurrios.finova.data.db

import androidx.room.testing.MigrationTestHelper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Runs the real 8 → 9 migration on a version-8 file with user data in every kind of row, then
 * checks every row is still there, unchanged, and the new wallet tables work.
 */
@RunWith(AndroidJUnit4::class)
class WalletMigrationTest {
    private val name = "wallet-migration-test.db"

    @get:Rule
    val helper = MigrationTestHelper(InstrumentationRegistry.getInstrumentation(), FinovaDatabase::class.java)

    @Test fun migrate8To9KeepsEveryRow() {
        helper.createDatabase(name, 8).apply {
            execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at)
                VALUES (1, 'Salary', 'salary', 'income', 1000000, 20500, 202603, 0, 0, 'exact', 0, 0, 0, 0, 1)"""
            )
            execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at, fx_currency, fx_amount)
                VALUES (2, 'AWS', 'subscriptions', 'expense', 23900, 20510, 202603, 1, 0, 'exact', 0, 0, 0, 0, 1, 'USD', 4240)"""
            )
            execSQL("INSERT INTO budgets (month, amount) VALUES (202603, 800000)")
            close()
        }

        val db = helper.runMigrationsAndValidate(name, 9, true)

        db.query("SELECT id, title, amount, fx_currency, fx_amount, wallet_transfer_uuid FROM transactions ORDER BY id").use { c ->
            assertEquals(2, c.count)
            c.moveToFirst()
            assertEquals("Salary", c.getString(1)); assertEquals(1_000_000L, c.getLong(2)); assertEquals(true, c.isNull(5))
            c.moveToNext()
            assertEquals("AWS", c.getString(1)); assertEquals(23_900L, c.getLong(2))
            assertEquals("USD", c.getString(3)); assertEquals(4_240L, c.getLong(4)); assertEquals(true, c.isNull(5))
        }
        db.query("SELECT amount FROM budgets WHERE month = 202603").use { c -> c.moveToFirst(); assertEquals(800_000L, c.getLong(0)) }

        db.execSQL(
            """INSERT INTO wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order, is_archived,
            spread_micros, fee_bps, iof_bps, fixed_fee_minor, fixed_fee_currency, is_deleted, created_at)
            VALUES ('W', 'Higlobe', 'USD', 0, 20500, 0, 0, 0, 0, NULL, 0, 'USD', 0, 1)"""
        )
        db.query("SELECT COUNT(*) FROM wallets").use { c -> c.moveToFirst(); assertEquals(1, c.getInt(0)) }
        db.query("SELECT COUNT(*) FROM wallet_entries").use { c -> c.moveToFirst(); assertEquals(0, c.getInt(0)) }
        db.close()
    }
}
