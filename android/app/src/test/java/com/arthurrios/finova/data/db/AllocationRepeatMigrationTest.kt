package com.arthurrios.finova.data.db

import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** Version 14: the repeat of an allocation, on both tables, and a rule an iPhone sent before it. */
class AllocationRepeatMigrationTest {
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

    @Test fun onlyTheRepeatIsNew() {
        val old = columns(13)
        val new = columns(14)
        assertEquals(old.keys, new.keys)
        for ((table, cols) in new) assertEquals(
            table, old.getValue(table).toSet() + if (table in Migration13To14.TABLES) setOf("repeat_rule") else emptySet(), cols.toSet(),
        )
    }

    @Test fun aWaitingRuleMovesIntoTheColumn() {
        for (e in entities(13)) sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", e["tableName"] as String))
        sql.exec("INSERT INTO budget_allocations (month, category, amount, is_recurring, is_deleted, uuid) VALUES (202701, 'market', 100, 0, 0, 'A-1')")
        sql.exec("INSERT INTO currency_budget_allocations (uuid, currency, month, category_key, amount, is_recurring, is_deleted) VALUES ('C-1', 'USD', 202701, 'market', 100, 0, 0)")
        sql.exec("CREATE TABLE SyncExtraFields (tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID")
        for ((table, uuid) in listOf("budget_allocations" to "A-1", "currency_budget_allocations" to "C-1", "budget_allocations" to "A-9")) {
            sql.exec("INSERT INTO SyncExtraFields VALUES (?, ?, 'repeat_rule', ?)", listOf(table, uuid, RoomSyncStore.encode(SyncValue.Text(RULE))))
        }
        Migration13To14.migrate(sql.db)
        Migration13To14.migrate(sql.db)
        for (table in Migration13To14.TABLES) assertEquals(listOf(listOf(RULE)), sql.rows("SELECT repeat_rule FROM $table"))
        assertEquals(listOf(listOf("A-9")), sql.rows("SELECT uuid FROM SyncExtraFields"))
    }

    private companion object { const val RULE = "1|g|m2|1|20270101||15000" }
}
