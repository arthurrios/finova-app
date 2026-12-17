package com.arthurrios.finova.data.db

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.arthurrios.finova.data.backup.BackupNaming
import com.arthurrios.finova.data.backup.BackupService
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.data.repo.toDomain
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.time.LocalDate
import java.time.YearMonth
import java.util.UUID

/**
 * Sync plan step 3c/3d on a real device: a version 8 database, made from the exported 8.json schema
 * and filled with a small ledger, is opened by the app's own code. Room runs `Migration8To9` and
 * `Migration9To10` (wallets, version 10), then
 * every open installs the clock triggers. Each test uses its own made-up account, so the app's own
 * data on the device is never touched. Nothing is sent anywhere.
 */
@RunWith(AndroidJUnit4::class)
class SyncMigrationDeviceTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val uid = "sync-test-" + UUID.randomUUID()
    private lateinit var provider: UserDatabaseProvider

    @Before fun setUp() {
        provider = UserDatabaseProvider(context)
    }

    @After fun tearDown() {
        provider.close()
        context.deleteDatabase(FinovaDatabase.fileName(uid))
        BackupService.forUser(context, uid).directory.deleteRecursively()
    }

    // ---- A version 8 database, as 2.0 left it --------------------------------------------------

    private var card = 0L
    private var rent = 0L
    private var tv = 0L

    private fun makeVersion8() {
        val file = context.getDatabasePath(FinovaDatabase.fileName(uid))
        file.parentFile?.mkdirs()
        val schema = JSONObject(
            InstrumentationRegistry.getInstrumentation().context.assets
                .open("com.arthurrios.finova.data.db.FinovaDatabase/8.json").bufferedReader().readText()
        ).getJSONObject("database")
        SQLiteDatabase.openOrCreateDatabase(file, null).use { db ->
            val entities = schema.getJSONArray("entities")
            for (i in 0 until entities.length()) {
                val entity = entities.getJSONObject(i)
                val table = entity.getString("tableName")
                db.execSQL(entity.getString("createSql").replace("\${TABLE_NAME}", table))
                val indices = entity.optJSONArray("indices") ?: continue
                for (j in 0 until indices.length()) {
                    db.execSQL(indices.getJSONObject(j).getString("createSql").replace("\${TABLE_NAME}", table))
                }
            }
            val setup = schema.getJSONArray("setupQueries")
            for (i in 0 until setup.length()) db.execSQL(setup.getString(i))

            db.execSQL(
                "INSERT INTO credit_cards (name, last_four_digits, card_brand, closing_day, due_day, card_color, is_deleted, is_default, created_at, updated_at) " +
                    "VALUES ('Visa', '4242', 'visa', 28, 8, 'blue', 0, 0, 1, 1)"
            )
            card = lastId(db)
            statement(db, LocalDate.of(2026, 11, 28), LocalDate.of(2026, 12, 8))
            statement(db, LocalDate.of(2026, 12, 28), LocalDate.of(2027, 1, 8))

            tx(db, "Coffee", LocalDate.of(2026, 11, 3), 202611)
            rent = tx(db, "Rent", LocalDate.of(2026, 10, 5), 202610, recurring = true, slot = 202610)
            db.execSQL("UPDATE transactions SET parent_transaction_id = id WHERE id = $rent")
            tx(db, "Rent", LocalDate.of(2026, 11, 5), 202611, parent = rent, slot = 202611)
            tx(db, "Rent", LocalDate.of(2026, 12, 5), 202612, parent = rent, slot = 202612)
            // January was deleted before step 3: an exclusion, no row. October is the head's own month.
            db.execSQL("INSERT INTO recurring_exclusions (parent_id, series_period) VALUES ($rent, 202701)")
            db.execSQL("INSERT INTO recurring_exclusions (parent_id, series_period) VALUES ($rent, 202610)")

            tv = tx(db, "TV", LocalDate.of(2026, 11, 10), 202611, hasInstallments = true)
            tx(db, "TV", LocalDate.of(2026, 12, 8), 202612, parent = tv, installment = 1)
            tx(db, "TV", LocalDate.of(2027, 1, 8), 202701, parent = tv, installment = 2)

            db.execSQL("INSERT INTO budgets (month, amount) VALUES (202611, 100000)")
            db.execSQL("INSERT INTO budgets (month, amount) VALUES (202612, 120000)")
            db.execSQL("INSERT INTO budget_allocations (month, category, amount, is_recurring, is_deleted) VALUES (202611, 'market', 30000, 1, 0)")
            val head = lastId(db)
            db.execSQL("INSERT INTO budget_allocations (month, category, amount, is_recurring, parent_allocation_id, is_deleted) VALUES (202612, 'market', 30000, 1, $head, 0)")
            db.version = 8
        }
    }

    private fun statement(db: SQLiteDatabase, closing: LocalDate, due: LocalDate) = db.execSQL(
        "INSERT INTO credit_card_statements (credit_card_id, closing_date, due_date, total_amount, is_paid, is_dates_overridden, created_at, updated_at) " +
            "VALUES ($card, ${closing.toEpochDay()}, ${due.toEpochDay()}, 0, 0, 0, 1, 1)"
    )

    private fun tx(
        db: SQLiteDatabase, title: String, date: LocalDate, month: Int, recurring: Boolean = false, hasInstallments: Boolean = false,
        parent: Long? = null, installment: Int? = null, slot: Int? = null,
    ): Long {
        db.execSQL(
            "INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments, parent_transaction_id, " +
                "installment_number, total_installments, series_period, unadjusted_date, is_statement_overridden, is_early_payment, " +
                "is_cancellation_refund, is_statement_payment, business_day_rule, created_at, fx_is_received) " +
                "VALUES (?, 'market', 'expense', 5000, ${date.toEpochDay()}, $month, ${if (recurring) 1 else 0}, ${if (hasInstallments) 1 else 0}, " +
                "${parent ?: "NULL"}, ${installment ?: "NULL"}, ${if (installment != null) 2 else "NULL"}, ${slot ?: month}, ${date.toEpochDay()}, " +
                "0, 0, 0, 0, 'exact', 1, 0)",
            arrayOf(title),
        )
        return lastId(db)
    }

    private fun lastId(db: SQLiteDatabase) = db.rawQuery("SELECT last_insert_rowid()", null).use { it.moveToFirst(); it.getLong(0) }

    // ---- Helpers on the opened database --------------------------------------------------------

    private fun db() = provider.forUser(uid)

    private fun rows(sql: String, vararg args: Any?): List<List<String?>> =
        db().openHelper.readableDatabase.query(sql, args).use { c ->
            buildList { while (c.moveToNext()) add((0 until c.columnCount).map { if (c.isNull(it)) null else c.getString(it) }) }
        }

    private fun one(sql: String, vararg args: Any?): String? = rows(sql, *args).firstOrNull()?.firstOrNull()

    private fun uuidOf(table: String, id: Long) = one("SELECT uuid FROM $table WHERE id = ?", id)!!

    // ---- Tests ----------------------------------------------------------------------------------

    @Test fun aVersion8DatabaseMigratesWithItsRowsAndNoClocks() = runBlocking {
        makeVersion8()

        assertEquals(7, db().transactions().count(null))
        assertEquals("0", one("SELECT COUNT(*) FROM transactions WHERE uuid IS NULL"))
        assertEquals("0", one("SELECT COUNT(*) FROM SyncFieldState"))
        assertEquals(FinovaDatabase.VERSION.toString(), one("PRAGMA user_version")) // 8 → 9 (sync) → 10 (wallets)

        // Derived names, the same ones iOS makes.
        val rentUuid = uuidOf("transactions", rent)
        val tvUuid = uuidOf("transactions", tv)
        assertEquals(DeterministicIdentity.recurringInstance(rentUuid, YearMonth.of(2026, 11)),
            one("SELECT uuid FROM transactions WHERE parent_transaction_id = ? AND series_period = 202611", rent))
        assertEquals(DeterministicIdentity.installment(tvUuid, 2),
            one("SELECT uuid FROM transactions WHERE parent_transaction_id = ? AND installment_number = 2", tv))
        assertEquals(DeterministicIdentity.budget(uid, "", YearMonth.of(2026, 11)), one("SELECT uuid FROM budgets WHERE month = 202611"))
        assertEquals(DeterministicIdentity.statement(uuidOf("credit_cards", card), YearMonth.of(2026, 12)),
            one("SELECT uuid FROM credit_card_statements WHERE closing_date = ?", LocalDate.of(2026, 12, 28).toEpochDay()))
        val head = one("SELECT id FROM budget_allocations WHERE parent_allocation_id IS NULL")!!.toLong()
        assertEquals(DeterministicIdentity.allocationInstance(uuidOf("budget_allocations", head), YearMonth.of(2026, 12)),
            one("SELECT uuid FROM budget_allocations WHERE parent_allocation_id IS NOT NULL"))

        // The January exclusion became a tombstone row; the head's own month did not.
        assertEquals(listOf(listOf(DeterministicIdentity.recurringInstance(rentUuid, YearMonth.of(2027, 1)), "1")),
            rows("SELECT uuid, is_deleted FROM transactions WHERE parent_transaction_id = ? AND series_period = 202701", rent))
        assertEquals("0", one("SELECT COUNT(*) FROM transactions WHERE is_deleted = 1 AND series_period = 202610"))

        // Clock triggers and uuid triggers, and a backup made before the migration.
        val triggers = rows("SELECT name FROM sqlite_master WHERE type = 'trigger'").map { it[0] }.toSet()
        assertTrue(SyncFieldClocks.tables.flatMap(SyncFieldClocks::triggerNames).all { it in triggers })
        assertTrue(BackupService.forUser(context, uid).list().any { it.tag == BackupNaming.PRE_MIGRATION })
        assertEquals(SyncDeviceId.current(context), one("SELECT device FROM SyncClock"))
    }

    @Test fun deletesLeaveTombstonesThatTheAppHidesAndTheSeriesRespects() = runBlocking {
        makeVersion8()
        val finance = FinanceRepository(db())

        val coffee = one("SELECT id FROM transactions WHERE title = 'Coffee'")!!.toLong()
        val coffeeUuid = uuidOf("transactions", coffee)
        finance.delete(coffee, SeriesDeleteOption.ThisOnly)
        assertEquals("1", one("SELECT is_deleted FROM transactions WHERE id = ?", coffee))
        assertEquals(6, db().transactions().count(null))
        assertNotNull(one("SELECT clock FROM SyncFieldState WHERE tbl = 'transactions' AND uuid = ? AND field = '_deleted'", coffeeUuid))

        // The series fills months up to its horizon but never brings January back.
        finance.materializeRecurring(LocalDate.of(2026, 12, 10))
        assertEquals("0", one("SELECT COUNT(*) FROM transactions WHERE parent_transaction_id = ? AND series_period = 202701 AND is_deleted = 0", rent))
        val february = one("SELECT uuid FROM transactions WHERE parent_transaction_id = ? AND series_period = 202702", rent)
        assertEquals(DeterministicIdentity.recurringInstance(uuidOf("transactions", rent), YearMonth.of(2027, 2)), february)
    }

    @Test fun aDeletedBudgetMonthComesBackWithItsUuid() = runBlocking {
        makeVersion8()
        val finance = FinanceRepository(db())
        val uuid = one("SELECT uuid FROM budgets WHERE month = 202611")
        finance.deleteBudget(YearMonth.of(2026, 11))
        assertEquals("1", one("SELECT is_deleted FROM budgets WHERE month = 202611"))
        finance.setBudget(Budget(YearMonth.of(2026, 11), 7_000))
        assertEquals(listOf(listOf(uuid, "7000", "0")), rows("SELECT uuid, amount, is_deleted FROM budgets WHERE month = 202611"))
    }

    @Test fun aStatementMadeAgainTakesItsTombstonesUuidOver() = runBlocking {
        makeVersion8()
        val dao = db().statements()
        val november = dao.forCard(card, null).first { it.closingDate == LocalDate.of(2026, 11, 28) }
        dao.delete(november.id, DataSpace.PERSONAL)
        val again = dao.insert(november.copy(id = 0, uuid = null), DataSpace.PERSONAL)
        assertEquals(november.uuid, uuidOf("credit_card_statements", again))
        assertEquals("1", one("SELECT COUNT(*) FROM credit_card_statements WHERE uuid = ?", november.uuid))
    }

    // Review of step 3d, finding 4: taking a tombstone's uuid over is not a user delete.
    @Test fun aTombstoneTakeoverWritesNoDeleteClock() = runBlocking {
        makeVersion8()
        val dao = db().statements()
        val november = dao.forCard(card, null).first { it.closingDate == LocalDate.of(2026, 11, 28) }
        dao.delete(november.id, DataSpace.PERSONAL)
        val userDelete = rows("SELECT clock, dirty FROM SyncFieldState WHERE uuid = ? AND field = '_deleted'", november.uuid)
        assertEquals(1, userDelete.size)

        dao.insert(november.copy(id = 0, uuid = null), DataSpace.PERSONAL)
        assertEquals(userDelete, rows("SELECT clock, dirty FROM SyncFieldState WHERE uuid = ? AND field = '_deleted'", november.uuid))
        assertEquals("0", one("SELECT applying FROM SyncClock"))

        // The same for a recurring month made again after its tombstone.
        val finance = FinanceRepository(db())
        val december = one("SELECT id FROM transactions WHERE parent_transaction_id = ? AND series_period = 202612", rent)!!.toLong()
        val decemberUuid = uuidOf("transactions", december)
        finance.delete(december, SeriesDeleteOption.ThisOnly)
        val before = rows("SELECT clock FROM SyncFieldState WHERE uuid = ? AND field = '_deleted'", decemberUuid)
        val again = db().transactions().getAll(null).first { it.id == rent }
            .copy(id = 0, uuid = null, parentTransactionId = rent, seriesPeriod = YearMonth.of(2026, 12), isRecurring = false)
        val newId = db().transactions().insert(again, com.arthurrios.finova.data.db.DataSpace.PERSONAL)
        com.arthurrios.finova.data.repo.SyncIdentity(db()).assignTransaction(newId, again.toDomain())
        assertEquals(decemberUuid, uuidOf("transactions", newId))
        assertEquals(before, rows("SELECT clock FROM SyncFieldState WHERE uuid = ? AND field = '_deleted'", decemberUuid))
    }

    // Findings 3 and 5: import history and backup counts leave tombstones out.
    @Test fun importAndBackupCountsLeaveTombstonesOut() = runBlocking {
        makeVersion8()
        val coffee = one("SELECT id FROM transactions WHERE title = 'Coffee'")!!.toLong()
        db().openHelper.writableDatabase.execSQL(
            "INSERT INTO import_batch_rows (batch_uuid, transaction_id, source_line, row_fingerprint, snapshot) VALUES ('B1', ?, 1, 'f', '{}')",
            arrayOf(coffee),
        )
        assertEquals(1, db().imports().liveCount("B1"))
        FinanceRepository(db()).delete(coffee, SeriesDeleteOption.ThisOnly)
        assertEquals(0, db().imports().liveCount("B1"))

        val backup = BackupService.forUser(context, uid).createBackup(db())
        assertEquals(db().transactions().count(null), backup.transactionCount)
    }

    @Test fun anEditStampsOnlyItsFieldAndANullUuidIsKept() = runBlocking {
        makeVersion8()
        val dao = db().transactions()
        val coffee = dao.getAll(null).first { it.title == "Coffee" }
        dao.update(coffee.copy(title = "Espresso"), com.arthurrios.finova.data.db.DataSpace.PERSONAL)
        assertEquals(listOf(listOf("title")), rows("SELECT field FROM SyncFieldState WHERE uuid = ?", coffee.uuid))

        dao.update(coffee.copy(title = "Latte", uuid = null), com.arthurrios.finova.data.db.DataSpace.PERSONAL)
        assertEquals(coffee.uuid, uuidOf("transactions", coffee.id))
    }
}
