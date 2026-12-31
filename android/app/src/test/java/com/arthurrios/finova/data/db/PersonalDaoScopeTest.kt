package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * The personal screens must never show a family group's rows (version 12 keeps both on the same
 * tables). Every `@Query` of the app DAOs takes the space (`shared_group_id IS :space`, null =
 * personal) or picks rows by local row id; run with the personal space on a real SQLite that holds
 * one personal and one group row in each table, the reads show personal rows only.
 */
class PersonalDaoScopeTest {
    private val sql = JdbcSupportDb()
    @After fun close() = sql.close()

    private val spaceTables = listOf(
        "transactions", "budgets", "credit_cards", "credit_card_statements", "budget_allocations", "categories",
        "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations",
    )

    private val sources = listOf("Daos.kt", "WalletDaos.kt").map {
        val base = listOf("src/main/java", "app/src/main/java").first { d -> File(d).exists() }
        File(base, "com/arthurrios/finova/data/db/$it").readText()
    }

    /** Every `@Query(...)` text of the DAO sources, string pieces joined. */
    private val queries: List<String> = sources.flatMap { text ->
        Regex("@Query\\(").findAll(text).map { match ->
            val end = text.indexOf(" fun ", match.range.last)
            val span = text.substring(match.range.last, end)
            Regex("\"\"\"(.*?)\"\"\"|\"((?:[^\"\\\\]|\\\\.)*)\"", RegexOption.DOT_MATCHES_ALL).findAll(span)
                .joinToString("") { it.groupValues[1].ifEmpty { it.groupValues[2] } }
                .replace(Regex("\\s+"), " ")
                .replace("\$SPACE_CATEGORIES", CategoryDao.SPACE_CATEGORIES)
        }.toList()
    }

    /** A query as the personal space runs it. */
    private fun personal(q: String) = q.replace(":space", "NULL")

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        val json = SyncJson.parse(File(dir, "14.json").readText()) as Map<String, Any?>
        (json["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
    }

    @Before fun build() {
        for (e in entities) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
        }
    }

    private fun touches(query: String) = spaceTables.filter { Regex("\\b(FROM|UPDATE) $it\\b").containsMatchIn(query) }

    @Test fun theDaoSourcesWereRead() {
        assertTrue("found ${queries.size}", queries.size > 40)
    }

    /** A read or bulk write of a space table takes the space, or picks rows by local row id or uuid. */
    @Test fun everyQueryOnASpaceTableIsPersonalOrByRowId() {
        val byRowId = Regex("\\bWHERE (id|uuid) (= :\\w+|IN \\(:\\w+\\))")
        val open = queries.filter { q ->
            touches(q).isNotEmpty() && !q.contains("shared_group_id IS :space") && !q.contains(":space IS NULL") && !byRowId.containsMatchIn(q)
        }
        assertEquals("queries that can reach group rows", emptyList<String>(), open)
    }

    /** `usageCount` counts every table it reads in personal only. */
    @Test fun aQueryWithSubqueriesScopesEachOne() {
        for (q in queries.filter { it.contains("(SELECT COUNT(*)") }) {
            assertEquals(q, Regex("FROM ").findAll(q).count(), Regex("shared_group_id IS :space").findAll(q).count())
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun insert(table: String, group: String?) {
        val e = entities.first { it["tableName"] == table }
        val fields = e["fields"] as List<Map<String, Any?>>
        val cols = mutableListOf<String>()
        val values = mutableListOf<Any?>()
        for (f in fields) {
            val name = f["columnName"] as String
            if ((e["primaryKey"] as Map<String, Any?>)["autoGenerate"] == true && name == "id") continue
            cols += "`$name`"
            values += when {
                name == "shared_group_id" -> group
                name == "uuid" || name == "key" -> "$table-${group ?: "personal"}"
                f["notNull"] == true -> if (f["affinity"] == "TEXT") "x" else 0
                else -> null
            }
        }
        sql.exec("INSERT INTO $table (${cols.joinToString()}) VALUES (${cols.joinToString { "?" }})", values)
    }

    @Test fun theListReadsHideTheGroupRows() {
        for (t in spaceTables) {
            insert(t, null)
            insert(t, "G1")
        }
        val reads = queries.filter { it.startsWith("SELECT *") && !it.replace(":space", "").contains(":") && touches(it).isNotEmpty() }.map(::personal)
        assertTrue("found ${reads.size}", reads.size >= 12)
        for (q in reads) {
            // The deleted rows of a repeat need rows that are deleted and have a rule.
            if ("repeat_rule" in q) sql.exec("UPDATE transactions SET is_deleted = 1, repeat_rule = 'x'")
            val spaces = sql.rows("SELECT shared_group_id FROM ($q)").map { it[0] }
            if ("repeat_rule" in q) sql.exec("UPDATE transactions SET is_deleted = 0, repeat_rule = NULL")
            assertTrue("$q gave no personal row", spaces.isNotEmpty())
            assertTrue("$q gave a group row", spaces.all { it == null })
        }
    }

    @Test fun usageCountAndTheDefaultCardIgnoreTheGroup() {
        for (t in listOf("transactions", "budget_allocations", "credit_cards")) {
            insert(t, null)
            insert(t, "G1")
        }
        sql.exec("UPDATE transactions SET category = 'market', is_deleted = 0")
        sql.exec("UPDATE budget_allocations SET category = 'market', is_deleted = 0")
        val usage = personal(queries.first { it.contains("(SELECT COUNT(*)") }).replace(":key", "'market'")
        assertEquals(2L, (sql.one(usage) as Number).toLong())

        sql.exec("UPDATE credit_cards SET is_default = 1")
        sql.exec(personal(queries.first { it.contains("SET is_default = 0") }).replace(":now", "1"))
        assertEquals(listOf<Any?>(1), sql.rows("SELECT is_default FROM credit_cards WHERE shared_group_id = 'G1'").map { (it[0] as Number).toInt() })
    }
}
