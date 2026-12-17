package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Every Room query that takes a space, read from the DAO sources and run on a real SQLite of
 * version 12 that holds personal rows and the rows of two groups:
 * - the personal space (`:space` = null) returns exactly what the old `shared_group_id IS NULL`
 *   query returned, so nothing changes for people who have no group;
 * - a group returns only its own rows (categories: its own plus the built-ins).
 */
class SpaceQueriesTest {
    private val sql = JdbcSupportDb()
    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        ((SyncJson.parse(File(dir, "12.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
    }

    private val tables = listOf(
        "transactions", "budgets", "credit_cards", "credit_card_statements", "budget_allocations", "categories",
        "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations",
    )

    @Suppress("UNCHECKED_CAST")
    @Before fun build() {
        for (e in entities) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            (e["indices"] as? List<Map<String, Any?>>).orEmpty().forEach { sql.exec((it["createSql"] as String).replace("\${TABLE_NAME}", t)) }
        }
        SpaceIndexes.ensure(sql.db)
        SyncFieldClocks.install(sql.db, "0000000a")
        var n = 0
        for (table in tables) for (group in listOf(null, null, "G1", "G1", "G2")) insert(table, ++n, group)
        // A personal custom category: never offered in a group.
        insert("categories", ++n, null, key = "custom_mine")
    }

    @Suppress("UNCHECKED_CAST")
    private fun insert(table: String, n: Int, group: String?, key: String? = null) {
        val e = entities.first { it["tableName"] == table }
        val values = linkedMapOf<String, Any?>()
        for (f in e["fields"] as List<Map<String, Any?>>) {
            val name = f["columnName"] as String
            if (name == "id" && (e["primaryKey"] as Map<String, Any?>)["autoGenerate"] == true) continue
            values[name] = when {
                name == "uuid" -> "U$n"
                name == "key" -> key ?: "builtin$n"
                name == "shared_group_id" -> group
                name == "is_deleted" -> 0
                f["notNull"] == true -> if (f["affinity"] == "TEXT") "x$n" else n
                else -> null
            }
        }
        sql.exec("INSERT INTO $table (${values.keys.joinToString { "`$it`" }}) VALUES (${values.keys.joinToString { "?" }})", values.values.toList())
    }

    /** The @Query strings of a DAO source that take a space. */
    private fun spaceQueries(file: String): List<String> {
        val src = listOf("src/main/java", "app/src/main/java").map { File(it, "com/arthurrios/finova/data/db/$file") }.first { it.exists() }.readText()
        val strings = Regex("""@Query\(\s*((?:"(?:[^"\\]|\\.)*"\s*\+?\s*)+)\)""").findAll(src).map { m ->
            Regex(""""((?:[^"\\]|\\.)*)"""").findAll(m.groupValues[1]).joinToString("") { it.groupValues[1] }
        }
        return strings.map { it.replace("\$SPACE_CATEGORIES", CategoryDao.SPACE_CATEGORIES) }.filter { ":space" in it }.toList()
    }

    /** The rows a query touches, as a sorted list (an UPDATE is read as the SELECT of its rows). */
    private fun run(query: String, space: String?): List<String> {
        var q = query.trim()
        Regex("""^UPDATE (\w+) SET .*? WHERE (.*)$""", RegexOption.DOT_MATCHES_ALL).find(q)?.let { q = "SELECT rowid FROM ${it.groupValues[1]} WHERE ${it.groupValues[2]}" }
        val args = mutableListOf<Any?>()
        q = Regex("""\(:(\w+)\)""").replace(q) { args.add(it.groupValues[1]); "(\u0000)" }
        val ordered = mutableListOf<Any?>()
        var listArgs = 0
        q = Regex(""":(\w+)|\u0000""").replace(q) { m ->
            val name = if (m.value == "\u0000") args[listArgs++] as String else m.groupValues[1]
            ordered.add(if (name == "space") space else 1)
            "?"
        }
        return sql.rows(q, *ordered.toTypedArray()).map { it.toString() }.sorted()
    }

    private fun oldPersonal(query: String) = query
        .replace(CategoryDao.SPACE_CATEGORIES, "shared_group_id IS NULL")
        .replace("shared_group_id IS :space", "shared_group_id IS NULL")

    @Test fun thePersonalSpaceReturnsExactlyTheOldRows() {
        val queries = spaceQueries("Daos.kt") + spaceQueries("WalletDaos.kt")
        assertTrue("found the queries (${queries.size})", queries.size >= 30)
        var withRows = 0
        for (q in queries) {
            val now = run(q, null)
            assertEquals("personal: $q", run(oldPersonal(q), null), now)
            if (now.isNotEmpty()) withRows++
        }
        assertTrue("the check read real rows ($withRows queries)", withRows >= 15)
    }

    @Test fun aGroupSpaceReturnsOnlyItsOwnRows() {
        for (table in tables) {
            val q = spaceQueries(if (table.startsWith("wallet") || table.startsWith("currency")) "WalletDaos.kt" else "Daos.kt")
                .firstOrNull { Regex("""^SELECT \* FROM $table WHERE""").containsMatchIn(it) } ?: continue
            val groups = sql.rows(q.replace(Regex(""":space"""), "?").replace("SELECT *", "SELECT shared_group_id, `${if (table == "categories") "key" else "uuid"}`"),
                *Array(Regex(""":space""").findAll(q).count()) { "G1" }).map { it[0] to it[1] }
            assertTrue("$table: G1 has rows", groups.any { it.first == "G1" })
            if (table == "categories") {
                assertTrue("categories: G1 or a built-in", groups.all { it.first == "G1" || (it.first == null && !(it.second as String).startsWith("custom_")) })
                assertTrue("categories: no personal custom category", groups.none { it.second == "custom_mine" })
            } else {
                assertTrue("$table: only G1 (got $groups)", groups.all { it.first == "G1" })
            }
        }
    }
}
