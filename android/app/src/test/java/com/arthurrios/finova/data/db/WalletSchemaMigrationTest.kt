package com.arthurrios.finova.data.db

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The 9 → 10 (wallets) migration keeps every user row: it only adds. Read from the exported Room schemas, so a
 * change that rewrites or drops an old table or column fails here before it reaches a phone. The
 * on-device test (androidTest `WalletMigrationTest`) runs the real migration on real rows.
 */
class WalletSchemaMigrationTest {
    private val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }

    /** table → its column definitions ("`name` TYPE [NOT NULL]"), in order. */
    private fun tables(version: Int): Map<String, List<String>> {
        val json = File(dir, "$version.json").readText()
        val re = Regex("\"tableName\":\\s*\"([^\"]+)\",\\s*\"createSql\":\\s*\"([^\"]+)\"")
        return re.findAll(json).associate { m ->
            val sql = m.groupValues[2]
            val body = sql.substringAfter("(").substringBeforeLast(")")
            m.groupValues[1] to body.split(Regex(",\\s*(?=`)")).map { it.trim() }.filter { it.startsWith("`") }
                .map { it.substringBefore(", PRIMARY KEY").substringBefore(", FOREIGN KEY").trim() }
        }
    }

    @Test fun everyOldTableAndColumnIsKeptUnchanged() {
        val old = tables(9)
        val new = tables(10)
        assertTrue(old.isNotEmpty())
        for ((table, columns) in old) {
            val now = new[table] ?: error("table $table was dropped")
            assertEquals("columns of $table", columns, now.take(columns.size))
        }
    }

    @Test fun onlyNullableColumnsAndNewTablesAreAdded() {
        val old = tables(9)
        val new = tables(10)
        val added = new.getValue("transactions").drop(old.getValue("transactions").size)
        assertEquals(listOf("`wallet_transfer_uuid` TEXT"), added)
        for ((table, columns) in old) if (table != "transactions") assertEquals(columns.size, new.getValue(table).size)
        assertEquals(
            setOf("wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations"),
            new.keys - old.keys,
        )
    }

    @Test fun theMigrationIsDeclared() {
        val source = listOf("src/main/java", "app/src/main/java").map { File(it, "com/arthurrios/finova/data/db/FinovaDatabase.kt") }.first { it.exists() }.readText()
        assertTrue(source.contains("Migration9To10(uid)"))
        assertTrue(source.contains("const val VERSION = 10"))
    }

    /** The guard migration creates the wallet tables with exactly the SQL Room exported for 10. */
    @Test fun theGuardMigrationUsesTheExportedSql() {
        val json = File(dir, "10.json").readText()
        val exported = Regex("\"tableName\":\\s*\"([^\"]+)\",\\s*\"createSql\":\\s*\"([^\"]+)\"").findAll(json)
            .filter { it.groupValues[1] in setOf("wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations") }
            .map { it.groupValues[2].replace("\${TABLE_NAME}", it.groupValues[1]) }.toList()
        val indices = Regex("\"createSql\":\\s*\"(CREATE (?:UNIQUE )?INDEX[^\"]+)\"").findAll(json)
            .map { it.groupValues[1] }
            .filter { s -> listOf("wallet_entries", "currency_budgets", "currency_budget_allocations").any { s.contains("index_${it}_") } }
            .toList()
        assertEquals(4, exported.size)
        val made = Migration9To10.WALLET_TABLES
        for (sql in exported) assertTrue("missing: $sql", sql in made)
        for (sql in indices) {
            val table = Regex("`index_(wallet_entries|currency_budgets|currency_budget_allocations)_").find(sql)!!.groupValues[1]
            assertTrue("missing: $sql", sql.replace("\${TABLE_NAME}", table) in made)
        }
        assertEquals(exported.size + indices.size, made.size)
    }
}
