package com.arthurrios.finova.data.db

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * `Migration9To10` takes both files that say "version 9" to the same version 10:
 * - the sync 9 (schemas/9.json), the real path;
 * - the wallets-only 9 a wallets-branch test build made (assets/wallets-branch-v9.json).
 *
 * Each test builds the old file from its exported schema, puts user rows in it, and opens it with
 * the app's own migrations and open callback. Room then checks the result against version 10 (it
 * throws "Migration didn't properly handle" on any difference). The file is opened a second time
 * with no migration, so Room also checks the identity hash it wrote, and the hash is 10.json's.
 */
@RunWith(AndroidJUnit4::class)
class WalletsV9GuardTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext

    @Test fun syncV9GetsTheWalletTablesAndKeepsEveryRow() {
        val name = "guard-sync-v9.db"
        build(name, "com.arthurrios.finova.data.db.FinovaDatabase/9.json") { db ->
            db.execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at, uuid, is_deleted)
                VALUES (1, 'Salary', 'salary', 'income', 1000000, 20500, 202603, 0, 0, 'exact', 0, 0, 0, 0, 1, 'TX-1', 0)"""
            )
            db.execSQL("INSERT INTO budgets (month, amount, uuid, is_deleted) VALUES (202603, 800000, 'B-1', 0)")
        }
        openTwice(name) { db ->
            db.query("SELECT title, amount, uuid, wallet_transfer_uuid FROM transactions").use { c ->
                assertEquals(1, c.count); c.moveToFirst()
                assertEquals("Salary", c.getString(0)); assertEquals(1_000_000L, c.getLong(1))
                assertEquals("TX-1", c.getString(2)); assertTrue(c.isNull(3))
            }
            db.query("SELECT amount, uuid FROM budgets WHERE month = 202603").use { c ->
                c.moveToFirst(); assertEquals(800_000L, c.getLong(0)); assertEquals("B-1", c.getString(1))
            }
            for (table in listOf("wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations")) {
                db.query("SELECT COUNT(*) FROM $table").use { c -> c.moveToFirst(); assertEquals(0, c.getInt(0)) }
            }
        }
    }

    @Test fun walletsOnlyV9KeepsItsWalletsAndGetsTheSyncIdentity() {
        val name = "guard-wallets-v9.db"
        build(name, "wallets-branch-v9.json") { db ->
            db.execSQL(
                """INSERT INTO transactions (id, title, category, type, amount, date, budget_month, is_recurring,
                has_installments, business_day_rule, is_statement_overridden, is_early_payment, is_cancellation_refund,
                is_statement_payment, created_at, wallet_transfer_uuid)
                VALUES (1, 'To Higlobe', 'transfer', 'expense', 280000, 20500, 202603, 0, 0, 'exact', 0, 0, 0, 0, 1, 'T-1')"""
            )
            db.execSQL("INSERT INTO budgets (month, amount) VALUES (202603, 800000)")
            db.execSQL(
                """INSERT INTO wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order, is_archived,
                spread_micros, fee_bps, iof_bps, fixed_fee_minor, fixed_fee_currency, is_deleted, created_at)
                VALUES ('W-1', 'Higlobe', 'USD', 120000, 20500, 0, 0, 0, 0, NULL, 0, 'USD', 0, 1)"""
            )
            db.execSQL(
                """INSERT INTO wallet_entries (uuid, wallet_uuid, kind, amount_minor, date, transfer_uuid, has_costs,
                is_deleted, created_at) VALUES ('E-1', 'W-1', 'transferIn', 50000, 20500, 'T-1', 0, 0, 1)"""
            )
            db.execSQL(
                "INSERT INTO currency_budgets (uuid, currency, month, amount, is_deleted) VALUES ('CB-1', 'USD', 202603, 90000, 0)"
            )
        }
        openTwice(name) { db ->
            db.query("SELECT title, amount, uuid, is_deleted, wallet_transfer_uuid FROM transactions").use { c ->
                assertEquals(1, c.count); c.moveToFirst()
                assertEquals("To Higlobe", c.getString(0)); assertEquals(280_000L, c.getLong(1))
                assertNotNull(c.getString(2)); assertEquals(0, c.getInt(3)); assertEquals("T-1", c.getString(4))
            }
            db.query("SELECT amount, uuid FROM budgets WHERE month = 202603").use { c ->
                c.moveToFirst(); assertEquals(800_000L, c.getLong(0)); assertFalse(c.isNull(1))
            }
            db.query("SELECT name, opening_balance_minor FROM wallets WHERE uuid = 'W-1'").use { c ->
                assertEquals(1, c.count); c.moveToFirst()
                assertEquals("Higlobe", c.getString(0)); assertEquals(120_000L, c.getLong(1))
            }
            db.query("SELECT amount_minor, transfer_uuid FROM wallet_entries WHERE uuid = 'E-1'").use { c ->
                assertEquals(1, c.count); c.moveToFirst()
                assertEquals(50_000L, c.getLong(0)); assertEquals("T-1", c.getString(1))
            }
            db.query("SELECT amount FROM currency_budgets WHERE uuid = 'CB-1'").use { c ->
                c.moveToFirst(); assertEquals(90_000L, c.getLong(0))
            }
        }
    }

    /** Creates [name] from an exported schema at version 9, then lets [fill] add user rows. */
    private fun build(name: String, schemaAsset: String, fill: (SQLiteDatabase) -> Unit) {
        context.deleteDatabase(name)
        // The test APK's assets: the exported schemas, plus wallets-branch-v9.json.
        val schema = instrumentation.context.assets.open(schemaAsset).bufferedReader().use { JSONObject(it.readText()).getJSONObject("database") }
        assertEquals(9, schema.getInt("version"))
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
            db.version = 9
            fill(db)
        }
    }

    /** Opens with the app's migrations (Room checks the schema), then again with none (Room checks the hash). */
    private fun openTwice(name: String, check: (androidx.sqlite.db.SupportSQLiteDatabase) -> Unit) {
        try {
            open(name).also { room ->
                val db = room.openHelper.writableDatabase
                assertEquals(FinovaDatabase.VERSION, db.version)
                check(db)
                room.close()
            }
            open(name).also { room ->
                val db = room.openHelper.writableDatabase
                db.query("SELECT identity_hash FROM room_master_table WHERE id = 42").use { c ->
                    c.moveToFirst(); assertEquals(v10Hash(), c.getString(0))
                }
                check(db)
                room.close()
            }
        } finally {
            context.deleteDatabase(name)
        }
    }

    private fun open(name: String) = Room.databaseBuilder(context, FinovaDatabase::class.java, name)
        .addMigrations(Migration8To9("guard-test"), Migration9To10("guard-test"), Migration10To11)
        .addCallback(FinovaDatabase.syncClocks("guard-test-device"))
        .build()

    private fun v10Hash(): String = instrumentation.context.assets
        .open("com.arthurrios.finova.data.db.FinovaDatabase/${FinovaDatabase.VERSION}.json")
        .bufferedReader().use { JSONObject(it.readText()).getJSONObject("database").getString("identityHash") }
}
