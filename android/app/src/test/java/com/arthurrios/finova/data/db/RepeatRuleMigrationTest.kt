package com.arthurrios.finova.data.db

import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** Version 13: the column of the repeat, and a rule an iPhone sent before this version knew it. */
class RepeatRuleMigrationTest {
    private val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
    private val sql = JdbcSupportDb()

    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private fun entities(version: Int) =
        ((SyncJson.parse(File(dir, "$version.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>

    @Suppress("UNCHECKED_CAST")
    private fun columns(version: Int) = entities(version).associate { e ->
        e["tableName"] as String to (e["fields"] as List<Map<String, Any?>>).map { it["columnName"] as String }
    }

    private fun build(extras: Boolean) {
        for (e in entities(12)) sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", e["tableName"] as String))
        SyncFieldClocks.install(sql.db, "0000abcd")
        for (uuid in listOf("TX-1", "TX-2")) sql.exec(
            "INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments, is_statement_overridden, " +
                "is_early_payment, is_cancellation_refund, is_statement_payment, business_day_rule, created_at, uuid) " +
                "VALUES ('Pay', 'salary', 'income', 1500, 20400, 202512, 0, 0, 0, 0, 0, 0, 'exact', 1, ?)", listOf(uuid),
        )
        if (!extras) return
        sql.exec("CREATE TABLE SyncExtraFields (tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID")
        for ((uuid, field, value) in listOf(
            Triple("TX-1", "repeat_rule", RoomSyncStore.encode(SyncValue.Text(RULE))),
            Triple("TX-2", "repeat_rule", RoomSyncStore.encode(SyncValue.Null)),
            Triple("TX-2", "other", "[1]"),
            Triple("TX-9", "repeat_rule", RoomSyncStore.encode(SyncValue.Text(RULE))),
        )) sql.exec("INSERT INTO SyncExtraFields VALUES ('transactions', ?, ?, ?)", listOf(uuid, field, value))
    }

    @Test fun onlyOneColumnIsNew() {
        val old = columns(12)
        val new = columns(13)
        assertEquals(old.keys, new.keys)
        for ((table, cols) in new) assertEquals(table, if (table == "transactions") old.getValue(table) + "repeat_rule" else old.getValue(table), cols)
    }

    @Test fun aWaitingRuleMovesIntoTheColumn() {
        build(extras = true)
        val clocks = sql.rows("SELECT * FROM SyncFieldState ORDER BY uuid, field")
        Migration12To13.migrate(sql.db)
        assertEquals(listOf(listOf("TX-1", RULE), listOf("TX-2", null)), sql.rows("SELECT uuid, repeat_rule FROM transactions ORDER BY uuid"))
        assertEquals(clocks, sql.rows("SELECT * FROM SyncFieldState ORDER BY uuid, field"))
        // A rule whose row has not arrived yet, and other fields, still wait.
        assertEquals(listOf(listOf("TX-2", "other"), listOf("TX-9", "repeat_rule")), sql.rows("SELECT uuid, field FROM SyncExtraFields ORDER BY uuid"))
        Migration12To13.migrate(sql.db)
    }

    @Test fun aFileThatNeverSyncedGetsTheColumn() {
        build(extras = false)
        Migration12To13.migrate(sql.db)
        assertEquals(2L, sql.one("SELECT COUNT(*) FROM transactions WHERE repeat_rule IS NULL"))
    }

    private companion object { const val RULE = "1|g|m1|15,W|20270115||W" }
}
