package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.sql.SQLException

/**
 * Version 12 (family groups, `Migration11To12`): every user row is kept, the new columns and tables
 * match iOS, and the keys are unique per space. Runs the real migration on a real SQLite
 * ([JdbcSupportDb]) built from Room's exported 11.json, then checks the result against 12.json the
 * way Room does after a migration (columns, keys, indexes).
 */
class GroupSchemaMigrationTest {
    private val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
    private val sql = JdbcSupportDb()

    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private fun entities(version: Int): List<Map<String, Any?>> {
        val json = SyncJson.parse(File(dir, "$version.json").readText()) as Map<String, Any?>
        return (json["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
    }

    @Suppress("UNCHECKED_CAST")
    private fun entity(version: Int, table: String) = entities(version).first { it["tableName"] == table }

    @Suppress("UNCHECKED_CAST")
    private fun columns(entity: Map<String, Any?>) = (entity["fields"] as List<Map<String, Any?>>).map { it["columnName"] as String }

    @Suppress("UNCHECKED_CAST")
    private fun indexSql(entity: Map<String, Any?>) =
        (entity["indices"] as? List<Map<String, Any?>>).orEmpty().map { it["createSql"] as String }

    /** Builds the version-11 database Room would have made, with the clock tables and triggers. */
    private fun buildVersion11() {
        for (e in entities(11)) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            indexSql(e).forEach { sql.exec(it.replace("\${TABLE_NAME}", t)) }
        }
        SyncFieldClocks.install(sql.db, "0000abcd")
    }

    private val account = "acct-1"

    private fun seedVersion11() {
        sql.exec(
            "INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments, " +
                "is_statement_overridden, is_early_payment, is_cancellation_refund, is_statement_payment, business_day_rule, created_at, uuid) " +
                "VALUES ('Market', 'market', 'expense', 1500, 20400, 202512, 0, 0, 0, 0, 0, 0, 'exact', 1, 'TX-1')",
        )
        sql.exec("INSERT INTO budgets (month, amount, uuid, is_deleted) VALUES (202512, 500000, 'B-DEC', 0)")
        sql.exec("INSERT INTO budgets (month, amount, uuid, is_deleted) VALUES (202601, 600000, 'B-JAN', 1)")
        sql.exec(
            "INSERT INTO categories (`key`, uuid, name, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev) VALUES " +
                "('market', 'builtin.market', NULL, 0, 1, 0, 10, 11, 'pending', 2), " +
                "('custom_c1', 'c1', 'Pets', 27, 0, 0, 12, 13, 'synced', 4)",
        )
        sql.exec("INSERT INTO currency_budgets (uuid, currency, month, amount, is_deleted) VALUES ('CB-1', 'USD', 202512, 9000, 0)")
        sql.exec("INSERT INTO wallets (uuid, name, currency, opening_balance_minor, opening_date, sort_order, is_archived, spread_micros, fee_bps, fixed_fee_minor, is_deleted, created_at) VALUES ('W-1', 'USD', 'USD', 0, 20400, 0, 0, 0, 0, 0, 0, 5)")
    }

    private fun clocks() = sql.rows("SELECT tbl, uuid, field, clock, dirty FROM SyncFieldState ORDER BY tbl, uuid, field")

    // Schema files

    @Test fun everyOldTableAndColumnIsKept() {
        val old = entities(11).associate { it["tableName"] as String to columns(it) }
        val new = entities(12).associate { it["tableName"] as String to columns(it) }
        for ((table, cols) in old) {
            val now = new[table] ?: error("table $table was dropped")
            assertEquals("columns of $table", cols, now.take(cols.size))
        }
        assertEquals(setOf("FamilyGroups", "FamilyGroupMembers"), new.keys - old.keys)
        for (table in SYNCED) assertEquals(table, listOf("shared_group_id", "created_by_uid"), new.getValue(table).takeLast(2))
        for (table in old.keys - SYNCED) assertEquals(table, old.getValue(table), new.getValue(table))
    }

    @Test fun budgetsAndCategoriesAreKeyedByUuid() {
        for (table in listOf("budgets", "categories")) {
            @Suppress("UNCHECKED_CAST")
            val key = (entity(12, table)["primaryKey"] as Map<String, Any?>)["columnNames"]
            assertEquals(table, listOf("uuid"), key)
        }
    }

    @Test fun theMigrationUsesTheExportedSql() {
        assertEquals((entity(12, "budgets")["createSql"]), Migration11To12.BUDGETS_SQL)
        assertEquals((entity(12, "categories")["createSql"]), Migration11To12.CATEGORIES_SQL)
        assertTrue(indexSql(entity(12, "budgets")).contains(Migration11To12.BUDGETS_INDEX))
        assertTrue(indexSql(entity(12, "categories")).contains(Migration11To12.CATEGORIES_INDEX))
        val made = (listOf("FamilyGroups", "FamilyGroupMembers").flatMap { t ->
            listOf((entity(12, t)["createSql"] as String).replace("\${TABLE_NAME}", t)) + indexSql(entity(12, t)).map { it.replace("\${TABLE_NAME}", t) }
        } + listOf("transactions", "currency_budgets").flatMap { t -> indexSql(entity(12, t)).map { it.replace("\${TABLE_NAME}", t) } })
        assertEquals(Migration11To12.GROUP_TABLES.toSet(), made.filter { it.contains("FamilyGroup") || it.contains("family_group") }.toSet())
        assertTrue(made.contains(Migration11To12.TRANSACTIONS_INDEX))
        assertTrue(made.contains(Migration11To12.CURRENCY_BUDGETS_INDEX))
        assertTrue(Migration11To12.BUDGETS_COLUMNS.all { it in columns(entity(11, "budgets")) })
        assertEquals(columns(entity(11, "categories")), Migration11To12.CATEGORIES_COLUMNS)
    }

    @Test fun theMigrationIsDeclared() {
        val source = listOf("src/main/java", "app/src/main/java").map { File(it, "com/arthurrios/finova/data/db/FinovaDatabase.kt") }.first { it.exists() }.readText()
        assertTrue(source.contains("Migration11To12(uid)"))
        assertTrue(source.contains("const val VERSION = 12"))
        assertTrue(source.contains("SpaceIndexes.ensure(db)"))
    }

    /** The group tables have the iOS columns (`DBHelper.createFamilyGroupTables`), less `user_id`. */
    @Test fun groupTablesHaveTheIphoneColumns() {
        val ios = listOf("../../Finova", "../Finova", "Finova").map { File(it, "Sources/Core/Database/DBHelper.swift") }.first { it.exists() }.readText()
        val body = ios.substringAfter("private func createFamilyGroupTables()").substringBefore("private func adoptKeptGroupBalances")
        fun iosColumns(table: String): Set<String> {
            val create = body.substringAfter("CREATE TABLE IF NOT EXISTS $table (").substringBefore(");")
            val made = create.lines().map { it.trim() }.filter { it.isNotEmpty() }.map { it.substringBefore(' ') }
            val added = Regex("""addColumnIfNotExists\(table: "$table", column: "(\w+)"""").findAll(body).map { it.groupValues[1] }
            val loop = Regex("""\("$table", "\w+", "(\w+)"\)""").findAll(body).map { it.groupValues[1] }
            return (made + added + loop + if (table == "FamilyGroups") listOf("balance_offset") else emptyList()).toSet()
        }
        for (table in listOf("FamilyGroups", "FamilyGroupMembers")) {
            assertEquals(table, iosColumns(table) - "user_id", columns(entity(12, table)).toSet())
        }
        assertTrue("notice_key" in columns(entity(12, "FamilyGroups")))
        assertTrue(listOf("push_tokens", "device_keys", "device_ids").all { it in columns(entity(12, "FamilyGroupMembers")) })
    }

    // The real migration

    @Test fun theMigrationKeepsEveryRowAndItsClocks() {
        buildVersion11()
        seedVersion11()
        val clocksBefore = clocks()
        val txBefore = sql.rows("SELECT * FROM transactions")
        assertEquals(7, clocksBefore.count { it[2] == SyncFieldClocks.ALL_FIELDS })

        Migration11To12(account).migrate(sql.db)

        assertEquals(clocksBefore, clocks())
        // Columns appended at the end: the old values are untouched.
        assertEquals(txBefore.single(), sql.rows("SELECT * FROM transactions").single().dropLast(2))
        assertEquals(listOf(null, account), sql.rows("SELECT shared_group_id, created_by_uid FROM transactions").single())
        assertEquals(
            listOf(listOf(202512L, 500000L, "B-DEC", 0L, null, account), listOf(202601L, 600000L, "B-JAN", 1L, null, account)),
            sql.rows("SELECT month, amount, uuid, is_deleted, shared_group_id, created_by_uid FROM budgets ORDER BY month"),
        )
        assertEquals(
            listOf(
                listOf("custom_c1", "c1", "Pets", 27L, 0L, 0L, 12L, 13L, "synced", 4L, null, account),
                listOf("market", "builtin.market", null, 0L, 1L, 0L, 10L, 11L, "pending", 2L, null, account),
            ),
            sql.rows("SELECT `key`, uuid, name, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev, shared_group_id, created_by_uid FROM categories ORDER BY `key`"),
        )
        assertEquals(listOf("CB-1", null, account), sql.rows("SELECT uuid, shared_group_id, created_by_uid FROM currency_budgets").single())
        assertEquals(0L, sql.one("SELECT COUNT(*) FROM FamilyGroups"))
        assertEquals(0L, sql.one("SELECT COUNT(*) FROM FamilyGroupMembers"))
    }

    @Test fun afterTheMigrationTheSchemaIsWhatRoomExpects() {
        buildVersion11()
        seedVersion11()
        Migration11To12(account).migrate(sql.db)
        assertMatchesVersion12()
    }

    @Test fun theTriggersComeBackOnTheNextOpenAndStampTheRebuiltTables() {
        buildVersion11()
        Migration11To12(account).migrate(sql.db)
        SyncFieldClocks.install(sql.db, "0000abcd")
        sql.exec("INSERT INTO budgets (month, amount, uuid) VALUES (202603, 1, 'B-MAR')")
        sql.exec("UPDATE categories SET is_hidden = 0 WHERE uuid = 'nothing'")
        assertEquals(1L, sql.one("SELECT COUNT(*) FROM SyncFieldState WHERE tbl = 'budgets' AND uuid = 'B-MAR' AND field = '*'"))
        sql.exec("INSERT INTO categories (`key`, uuid, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev) VALUES ('custom_x', 'X', 1, 0, 0, 1, 1, 'pending', 0)")
        sql.exec("UPDATE categories SET name = 'New' WHERE uuid = 'X'")
        assertEquals(1L, sql.one("SELECT COUNT(*) FROM SyncFieldState WHERE tbl = 'categories' AND uuid = 'X' AND field = 'name'"))
    }

    @Test fun keysAreUniquePerSpace() {
        buildVersion11()
        seedVersion11()
        Migration11To12(account).migrate(sql.db)
        assertUniquePerSpace()
    }

    @Test fun aRunThatStoppedHalfWayIsSafeToRunAgain() {
        buildVersion11()
        seedVersion11()
        Migration11To12(account).migrate(sql.db)
        Migration11To12(account).migrate(sql.db)
        assertEquals(2L, sql.one("SELECT COUNT(*) FROM budgets"))
        assertEquals(2L, sql.one("SELECT COUNT(*) FROM categories"))
        assertMatchesVersion12()
    }

    @Test fun aBudgetWithNoUuidGetsItsFixedOneAndTwoRowsWithOneUuidAreBothKept() {
        buildVersion11()
        // A row from before the uuid triggers (they would fill it at once).
        sql.exec("DROP TRIGGER trg_budgets_uuid_fill")
        sql.exec("UPDATE SyncClock SET applying = 1")
        sql.exec("INSERT INTO budgets (month, amount, uuid) VALUES (202512, 1, NULL)")
        sql.exec(
            "INSERT INTO categories (`key`, uuid, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev) VALUES " +
                "('custom_a', 'SAME', 1, 0, 0, 1, 1, 'pending', 0), ('custom_b', 'SAME', 2, 0, 0, 1, 1, 'pending', 0)",
        )
        sql.exec("UPDATE SyncClock SET applying = 0")
        Migration11To12(account).migrate(sql.db)
        assertEquals(
            com.arthurrios.finova.domain.importer.DeterministicIdentity.budget(account, "", java.time.YearMonth.of(2025, 12)),
            sql.one("SELECT uuid FROM budgets"),
        )
        assertEquals(listOf("custom_a", "custom_b"), sql.rows("SELECT `key` FROM categories ORDER BY `key`").map { it[0] })
        assertEquals("SAME", sql.one("SELECT uuid FROM categories WHERE `key` = 'custom_a'"))
        assertFalse(sql.one("SELECT uuid FROM categories WHERE `key` = 'custom_b'") == "SAME")
    }

    /** A fresh install gets Room's plain unique index; [SpaceIndexes.ensure] makes it per space. */
    @Test fun aFreshDatabaseGetsThePerSpaceKeysOnOpen() {
        for (e in entities(12)) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            indexSql(e).forEach { sql.exec(it.replace("\${TABLE_NAME}", t)) }
        }
        SpaceIndexes.ensure(sql.db)
        SpaceIndexes.ensure(sql.db)
        assertMatchesVersion12()
        assertUniquePerSpace()
    }

    /**
     * iOS `CategoriesIndexReopenTests`: once a group copy shares a personal category's key, the next
     * open must still work (iOS re-made the old unique index, it failed, and the app opened empty).
     */
    @Test fun theDatabaseStillOpensWhenAGroupCopySharesAPersonalCategoryKey() {
        buildVersion11()
        Migration11To12(account).migrate(sql.db)
        SyncFieldClocks.install(sql.db, "0000abcd")
        sql.exec(
            "INSERT INTO categories (`key`, uuid, name, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev, shared_group_id) VALUES " +
                "('custom_pets', 'cat-personal', 'Pets', 1, 0, 0, 1, 1, 'pending', 0, NULL), " +
                "('custom_pets', 'cat-group', 'Pets', 1, 0, 0, 1, 1, 'pending', 0, 'group-1')",
        )
        // The next open: the same callback steps a phone runs.
        SpaceIndexes.ensure(sql.db)
        SyncFieldClocks.install(sql.db, "0000abcd")
        assertEquals(2L, sql.one("SELECT COUNT(*) FROM categories WHERE `key` = 'custom_pets'"))
        assertMatchesVersion12()
    }

    private fun assertUniquePerSpace() {
        sql.exec("INSERT INTO budgets (month, amount, uuid) VALUES (202701, 1, 'B-P')")
        sql.exec("INSERT INTO budgets (month, amount, uuid, shared_group_id) VALUES (202701, 2, 'B-G1', 'g1')")
        sql.exec("INSERT INTO budgets (month, amount, uuid, shared_group_id) VALUES (202701, 3, 'B-G2', 'g2')")
        assertFails { sql.exec("INSERT INTO budgets (month, amount, uuid) VALUES (202701, 4, 'B-P2')") }
        assertFails { sql.exec("INSERT INTO budgets (month, amount, uuid, shared_group_id) VALUES (202701, 5, 'B-G1b', 'g1')") }

        val cat = "INSERT INTO categories (`key`, uuid, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev, shared_group_id) VALUES "
        sql.exec("$cat ('custom_k', 'K-P', 1, 0, 0, 1, 1, 'pending', 0, NULL)")
        sql.exec("$cat ('custom_k', 'K-G1', 1, 0, 0, 1, 1, 'pending', 0, 'g1')")
        assertFails { sql.exec("$cat ('custom_k', 'K-P2', 1, 0, 0, 1, 1, 'pending', 0, NULL)") }
        assertFails { sql.exec("$cat ('custom_k', 'K-G1b', 1, 0, 0, 1, 1, 'pending', 0, 'g1')") }

        val cb = "INSERT INTO currency_budgets (uuid, currency, month, amount, is_deleted, shared_group_id) VALUES "
        sql.exec("$cb ('C-P', 'EUR', 202701, 1, 0, NULL)")
        sql.exec("$cb ('C-G1', 'EUR', 202701, 1, 0, 'g1')")
        assertFails { sql.exec("$cb ('C-P2', 'EUR', 202701, 1, 0, NULL)") }
        assertFails { sql.exec("$cb ('C-G1b', 'EUR', 202701, 1, 0, 'g1')") }
        // INSERT OR IGNORE (the category seed) still sees the personal key as taken.
        sql.exec("INSERT OR IGNORE INTO categories (`key`, uuid, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev) VALUES ('custom_k', 'K-P3', 1, 0, 0, 1, 1, 'pending', 0)")
        assertNull(sql.rows("SELECT 1 FROM categories WHERE uuid = 'K-P3'").firstOrNull())
    }

    /** What Room checks after a migration: per table, the columns (type, not null, key) and the indexes. */
    @Suppress("UNCHECKED_CAST")
    private fun assertMatchesVersion12() {
        for (e in entities(12)) {
            val table = e["tableName"] as String
            val fields = (e["fields"] as List<Map<String, Any?>>).associate {
                it["columnName"] as String to Triple(it["affinity"] as String, it["notNull"] == true, it["defaultValue"] as String?)
            }
            val pk = ((e["primaryKey"] as Map<String, Any?>)["columnNames"] as List<String>)
            val actual = sql.rows("SELECT name, type, \"notnull\", dflt_value, pk FROM pragma_table_info('$table')")
            assertEquals(table, fields.keys, actual.map { it[0] as String }.toSet())
            for (row in actual) {
                val expected = fields.getValue(row[0] as String)
                assertEquals("$table.${row[0]}", expected.first, row[1])
                assertEquals("$table.${row[0]} not null", expected.second, row[2] == 1L)
                assertEquals("$table.${row[0]} default", expected.third, row[3])
            }
            assertEquals("$table key", pk, actual.filter { (it[4] as Long) > 0 }.sortedBy { it[4] as Long }.map { it[0] })
            val wanted = (e["indices"] as? List<Map<String, Any?>>).orEmpty().map {
                Triple(it["name"] as String, it["unique"] == true, it["columnNames"] as List<String>)
            }.toSet()
            val present = sql.rows("SELECT name, \"unique\" FROM pragma_index_list('$table') WHERE origin = 'c'").map { idx ->
                val cols = sql.rows("SELECT name FROM pragma_index_info('${idx[0]}') ORDER BY seqno").map { it[0] as String }
                Triple(idx[0] as String, idx[1] == 1L, cols)
            }.toSet()
            assertEquals("indexes of $table", wanted, present)
        }
        for ((name, _) in listOf(SpaceIndexes.BUDGETS_PERSONAL to 0, SpaceIndexes.CATEGORIES_PERSONAL to 0, SpaceIndexes.CURRENCY_BUDGETS_PERSONAL to 0)) {
            assertTrue(name, (sql.one("SELECT sql FROM sqlite_master WHERE name = ?", name) as String).contains("WHERE shared_group_id IS NULL"))
        }
    }

    private fun assertFails(block: () -> Unit) {
        try {
            block()
        } catch (_: SQLException) {
            return
        }
        error("expected a unique key to refuse the row")
    }

    private companion object {
        val SYNCED = setOf(
            "transactions", "budgets", "credit_cards", "credit_card_statements", "budget_allocations", "categories",
            "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations",
        )
    }
}
