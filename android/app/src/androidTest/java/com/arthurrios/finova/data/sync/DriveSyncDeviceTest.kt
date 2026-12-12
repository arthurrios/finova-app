package com.arthurrios.finova.data.sync

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.arthurrios.finova.data.db.BudgetEntity
import com.arthurrios.finova.data.db.CreditCardEntity
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.TransactionEntity
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.UUID

/**
 * Google Drive sync on a real Android database (Room, the clock triggers) with a fake Drive folder:
 * Android ↔ Android, and Android reading a file written the way the iPhone writes it (iOS values:
 * epoch seconds, month anchors, uuids for links, fields and tables Android does not have).
 * Made-up accounts only; nothing is sent anywhere.
 */
@RunWith(AndroidJUnit4::class)
class DriveSyncDeviceTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val account = "sync-test-" + UUID.randomUUID()
    private val zone = ZoneId.of("America/Sao_Paulo")
    private val folder = Folder()
    private val opened = mutableListOf<Pair<FinovaDatabase, String>>()

    private class Folder : DriveApi {
        val files = mutableListOf<DriveFile>()
        val contents = mutableMapOf<String, ByteArray>()
        @Synchronized override fun list(properties: Map<String, String>) =
            files.filter { f -> properties.all { (k, v) -> f.appProperties?.get(k) == v } }
        @Synchronized override fun download(id: String) = contents[id] ?: throw DriveSyncException("missing", 404)
        @Synchronized override fun create(name: String, properties: Map<String, String>, data: ByteArray) =
            DriveFile(UUID.randomUUID().toString(), name, properties).also { files += it; contents[it.id] = data }
        @Synchronized override fun delete(id: String) { files.removeAll { it.id == id }; contents.remove(id) }
        fun text(name: String) = String(contents.getValue(files.first { it.name == name }.id))
    }

    private inner class Device(val id: String) {
        val name = "drive-test-$id-${UUID.randomUUID()}.db"
        val db: FinovaDatabase = Room.databaseBuilder(context, FinovaDatabase::class.java, name)
            .addCallback(FinovaDatabase.syncClocks(id))
            .build()
            .also { it.accountId = account; opened += it to name }
        val store = RoomSyncStore(db, account, zone)
        val cloud = DriveSyncCloud(folder, account, id)

        fun sync(): com.arthurrios.finova.domain.sync.SyncRunReport {
            val clock = HybridLogicalClockGenerator(id)
            store.currentLocalClock()?.let(clock::observe)
            return SyncSession(store, cloud, clock).run()
        }

        fun long(sql: String, vararg args: Any?): Long? =
            db.openHelper.writableDatabase.query(sql, args).use { if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else null }

        fun text(sql: String, vararg args: Any?): String? =
            db.openHelper.writableDatabase.query(sql, args).use { if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null }
    }

    @After fun tearDown() {
        for ((db, name) in opened) { db.close(); context.deleteDatabase(name) }
    }

    @Test fun rowsTravelBetweenTwoAndroidPhones() = runBlocking {
        val a = Device("aaaaaaaa"); val b = Device("bbbbbbbb")
        val cardId = a.db.creditCards().insert(CreditCardEntity(name = "Nubank", lastFourDigits = "1234", cardBrand = "visa", closingDay = 5, dueDay = 12))
        a.db.transactions().insert(
            TransactionEntity(title = "Market", category = "market", type = "expense", amount = 12_345,
                date = LocalDate.of(2026, 12, 10), budgetMonth = YearMonth.of(2026, 12), creditCardId = cardId),
        )
        a.db.budgets().upsert(BudgetEntity(YearMonth.of(2026, 12), 500_000, uuid = "B-" + UUID.randomUUID()))
        assertTrue(a.sync().pushedChanges > 0)

        assertEquals(SyncRunStatus.Ok, b.sync().status)
        val day = b.long("SELECT date FROM transactions WHERE title = 'Market'")
        assertEquals(LocalDate.of(2026, 12, 10).toEpochDay(), day)
        assertEquals(202612L, b.long("SELECT budget_month FROM transactions WHERE title = 'Market'"))
        assertEquals(b.long("SELECT id FROM credit_cards WHERE name = 'Nubank'"), b.long("SELECT credit_card_id FROM transactions WHERE title = 'Market'"))
        assertEquals(500_000L, b.long("SELECT amount FROM budgets WHERE month = 202612"))
        assertEquals(0L, b.long("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1"))

        // An edit on B reaches A, and only the edited field travels.
        b.db.openHelper.writableDatabase.execSQL("UPDATE transactions SET amount = 999 WHERE title = 'Market'")
        val sent = b.sync()
        assertEquals(1, sent.pushedChanges)
        a.sync()
        assertEquals(999L, a.long("SELECT amount FROM transactions WHERE title = 'Market'"))
        val lastFile = folder.files.filter { it.appProperties?.get("device") == "bbbbbbbb" }.maxBy { it.appProperties!!.getValue("seq").toInt() }
        val line = folder.text(lastFile.name)
        assertTrue(line, line.contains("\"v\":{\"amount\":999}"))
    }

    @Test fun androidReadsAFileWrittenLikeTheIphone() {
        val b = Device("bbbbbbbb")
        val late = ZonedDateTime.of(2026, 12, 10, 22, 30, 0, 0, zone).toEpochSecond()
        val anchor = ZonedDateTime.of(2026, 12, 1, 0, 0, 0, 0, zone).toEpochSecond()
        val clock = "0001765400000000-0000-1c05aaaa"
        // The transaction comes BEFORE its card in the file: its link waits, then is set.
        val lines = listOf(
            """{"c":{"amount":"$clock","budget_month_date":"$clock","category":"$clock","credit_card_uuid":"$clock","date":"$clock","import_batch_uuid":"$clock","is_recurring":"$clock","title":"$clock","type":"$clock"},"id":"T-1","s":1,"t":"transactions","v":{"amount":4200,"budget_month_date":$anchor,"category":"market","credit_card_uuid":"C-1","date":$late,"import_batch_uuid":"IB-9","is_recurring":false,"title":"Padaria \/ Café","type":"expense"}}""",
            """{"c":{"card_brand":"$clock","closing_day":"$clock","created_at":"$clock","due_day":"$clock","last_four_digits":"$clock","name":"$clock"},"id":"C-1","s":1,"t":"credit_cards","v":{"card_brand":"mastercard","closing_day":3,"created_at":1765400000,"due_day":10,"last_four_digits":"9876","name":"Inter"}}""",
            """{"c":{"currency":"$clock","name":"$clock","opening_date":"$clock","cost_spread_micros":"$clock"},"id":"W-1","s":1,"t":"wallets","v":{"currency":"USD","name":"Dollars","opening_date":$late,"cost_spread_micros":5000}}""",
            """{"c":{"wallet_uuid":"$clock","kind":"$clock","amount_minor":"$clock","date":"$clock","cost_fee_bps":"$clock","split_of_tx_uuid":"$clock","series_period":"$clock","created_at":"$clock"},"id":"WE-1","s":1,"t":"wallet_entries","v":{"wallet_uuid":"W-1","kind":"income","amount_minor":1500,"date":$late,"cost_fee_bps":25,"split_of_tx_uuid":"T-1","series_period":$anchor,"created_at":1765400000}}""",
            """{"c":{"currency":"$clock","month_date":"$clock","amount":"$clock","created_at":"$clock"},"id":"CB-1","s":1,"t":"currency_budgets","v":{"currency":"USD","month_date":$anchor,"amount":30000,"created_at":1765400000}}""",
        )
        folder.create("$account.owner.json", mapOf("space" to account, "kind" to "owner", "account" to account), """{"account":"$account"}""".toByteArray())
        folder.create("$account.1c05aaaa.changes.0000000001.jsonl",
            mapOf("space" to account, "kind" to "changes", "device" to "1c05aaaa", "seq" to "1"), lines.joinToString("\n").toByteArray())

        val report = b.sync()
        assertEquals(SyncRunStatus.Ok, report.status)
        assertEquals(LocalDate.of(2026, 12, 10).toEpochDay(), b.long("SELECT date FROM transactions WHERE uuid = 'T-1'"))
        assertEquals(202612L, b.long("SELECT budget_month FROM transactions WHERE uuid = 'T-1'"))
        assertEquals("Padaria / Café", b.text("SELECT title FROM transactions WHERE uuid = 'T-1'"))
        val cardId = b.long("SELECT id FROM credit_cards WHERE uuid = 'C-1'")
        assertNotNull(cardId)
        assertEquals(cardId, b.long("SELECT credit_card_id FROM transactions WHERE uuid = 'T-1'"))
        assertEquals(1_765_400_000_000L, b.long("SELECT created_at FROM credit_cards WHERE uuid = 'C-1'"))
        // Fields and tables Android does not have are kept.
        assertEquals("[\"IB-9\"]", b.text("SELECT value FROM SyncExtraFields WHERE uuid = 'T-1' AND field = 'import_batch_uuid'"))
        // Wallets sync (2.0): real rows in the iPhone's units.
        assertEquals("Dollars", b.text("SELECT name FROM wallets WHERE uuid = 'W-1'"))
        assertEquals(LocalDate.of(2026, 12, 10).toEpochDay(), b.long("SELECT opening_date FROM wallets WHERE uuid = 'W-1'"))
        assertEquals(5000L, b.long("SELECT spread_micros FROM wallets WHERE uuid = 'W-1'"))
        assertEquals(1500L, b.long("SELECT amount_minor FROM wallet_entries WHERE uuid = 'WE-1'"))
        assertEquals(1L, b.long("SELECT has_costs FROM wallet_entries WHERE uuid = 'WE-1'"))
        assertEquals(202612L, b.long("SELECT series_period FROM wallet_entries WHERE uuid = 'WE-1'"))
        assertEquals(b.long("SELECT id FROM transactions WHERE uuid = 'T-1'"), b.long("SELECT split_of_transaction_id FROM wallet_entries WHERE uuid = 'WE-1'"))
        assertEquals(202612L, b.long("SELECT month FROM currency_budgets WHERE uuid = 'CB-1'"))
        assertEquals("[1765400000]", b.text("SELECT value FROM SyncExtraFields WHERE uuid = 'CB-1' AND field = 'created_at'"))
        assertFalse("the link is set: no pending copy", (b.long("SELECT COUNT(*) FROM SyncExtraFields WHERE field = 'credit_card_uuid'") ?: 0L) > 0)

        // The row as Android would send it holds the iPhone's units and every field it got.
        val row = b.store.row(com.arthurrios.finova.domain.sync.SyncRowKey("transactions", "T-1"))!!
        assertEquals(com.arthurrios.finova.domain.sync.SyncValue.Int(anchor), row.values["budget_month_date"])
        assertEquals(com.arthurrios.finova.domain.sync.SyncValue.Text("C-1"), row.values["credit_card_uuid"])
        assertEquals(com.arthurrios.finova.domain.sync.SyncValue.Text("IB-9"), row.values["import_batch_uuid"])
        assertEquals(com.arthurrios.finova.domain.sync.SyncValue.Bool(false), row.values["is_recurring"])

        // Nothing was edited here: nothing goes back.
        val sentLines = folder.files.filter { it.appProperties?.get("device") == "bbbbbbbb" }.joinToString("\n") { folder.text(it.name) }
        assertEquals("sent: $sentLines", 0, report.pushedChanges)
        assertEquals("dirty: " + b.text("SELECT group_concat(tbl || '.' || uuid || '.' || field || '=' || clock, ' | ') FROM SyncFieldState WHERE dirty = 1"),
            0L, b.long("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1"))
    }

    /** A wallet that arrived before Android synced wallets was kept in SyncExtraFields: it becomes a real row, unsent. */
    @Test fun aWalletKeptBeforeWalletSyncBecomesARealRow() {
        val b = Device("bbbbbbbb")
        val w = b.db.openHelper.writableDatabase
        val clock = "0001765400000000-0000-1c05aaaa"
        val opening = ZonedDateTime.of(2026, 12, 10, 12, 0, 0, 0, zone).toEpochSecond()
        val old = mapOf("name" to "[\"Euros\"]", "currency" to "[\"EUR\"]", "opening_date" to "[$opening]", "cost_spread_micros" to "[700]")
        for ((field, value) in old) {
            w.execSQL("INSERT INTO SyncExtraFields (tbl, uuid, field, value) VALUES ('wallets', 'W-OLD', ?, ?)", arrayOf(field, value))
            w.execSQL("INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES ('wallets', 'W-OLD', ?, ?, 0)", arrayOf(field, clock))
        }
        w.execSQL("INSERT INTO SyncExtraFields (tbl, uuid, field, value) VALUES ('wallets', 'W-OLD', 'ios_only', '[1]')")

        RoomSyncStore(b.db, account, zone) // the next open promotes it

        assertEquals("Euros", b.text("SELECT name FROM wallets WHERE uuid = 'W-OLD'"))
        assertEquals(LocalDate.of(2026, 12, 10).toEpochDay(), b.long("SELECT opening_date FROM wallets WHERE uuid = 'W-OLD'"))
        assertEquals(700L, b.long("SELECT spread_micros FROM wallets WHERE uuid = 'W-OLD'"))
        assertEquals("only the field without a column stays kept", 1L,
            b.long("SELECT COUNT(*) FROM SyncExtraFields WHERE uuid = 'W-OLD'"))
        assertEquals("a promotion is not a local edit", 0L,
            b.long("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = 'W-OLD' AND dirty = 1"))
        assertEquals(clock, b.text("SELECT clock FROM SyncFieldState WHERE uuid = 'W-OLD' AND field = 'name'"))
    }
}
