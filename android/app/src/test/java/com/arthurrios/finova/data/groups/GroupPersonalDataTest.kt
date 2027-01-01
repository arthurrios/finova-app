package com.arthurrios.finova.data.groups

import com.arthurrios.finova.data.db.JdbcSupportDb
import com.arthurrios.finova.data.db.SpaceIndexes
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.SyncJson
import java.io.File
import java.time.YearMonth
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Personal data into a group and back (iOS `GroupPersonalCopyTests`), on a real SQLite of version 12. Made-up rows only. */
class GroupPersonalDataTest {
    private val sql = JdbcSupportDb()
    @After fun close() = sql.close()

    private val me = "uid-me"
    private val group = "G1"
    private val month = 202612

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        ((SyncJson.parse(File(dir, "17.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
    }

    @Suppress("UNCHECKED_CAST")
    @Before fun build() {
        for (e in entities) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            (e["indices"] as? List<Map<String, Any?>>).orEmpty().forEach { sql.exec((it["createSql"] as String).replace("\${TABLE_NAME}", t)) }
        }
        SpaceIndexes.ensure(sql.db)
        SyncFieldClocks.install(sql.db, "0000000a")
        GroupChangeLogStore.install(sql.db)
        sql.exec("INSERT INTO FamilyGroups (uuid, name, owner_uid, shared_group_id) VALUES (?, 'Casa', ?, ?)", listOf(group, me, group))
    }

    /** One row with every NOT NULL column filled; returns its rowid. */
    @Suppress("UNCHECKED_CAST")
    private fun insert(table: String, uuid: String, vararg extra: Pair<String, Any?>): Long {
        val e = entities.first { it["tableName"] == table }
        val values = linkedMapOf<String, Any?>()
        for (f in e["fields"] as List<Map<String, Any?>>) {
            val name = f["columnName"] as String
            if (name != "id" && f["notNull"] == true) values[name] = if (f["affinity"] == "TEXT") "x" else 0
        }
        values["uuid"] = uuid
        values += extra
        sql.exec("INSERT INTO $table (${values.keys.joinToString { "`$it`" }}) VALUES (${values.keys.joinToString { "?" }})", values.values.toList())
        return sql.one("SELECT rowid FROM $table WHERE uuid = ?", uuid) as Long
    }

    private fun tx(title: String, vararg extra: Pair<String, Any?>) =
        insert("transactions", "p-$title", "title" to title, "category" to "market", "type" to "expense", "amount" to 1000, "budget_month" to month, *extra)

    private fun count(table: String, space: String?, where: String = "1") =
        (sql.one("SELECT COUNT(*) FROM $table WHERE shared_group_id IS ? AND $where", space) as Long).toInt()

    private fun <T> inTransaction(block: () -> T): T {
        sql.db.beginTransaction()
        try { return block().also { sql.db.setTransactionSuccessful() } } finally { sql.db.endTransaction() }
    }
    private fun copy(account: String = me) = inTransaction { GroupPersonalCopy.copyRows(sql.db, group, account) }
    private fun merge() = inTransaction { GroupPersonalMerge.mergeRows(sql.db, group, me) }

    /** Everything stored in one space, to prove that a space was not written. */
    private fun dump(space: String?) = GroupPersonalCopy.tables.associateWith { sql.rows("SELECT * FROM $it WHERE shared_group_id IS ? ORDER BY uuid", space) }

    @Test fun `a copy keeps personal and points its links at the copies`() {
        val card = insert("credit_cards", "p-card", "is_deleted" to 1)
        val statement = insert("credit_card_statements", "p-statement", "credit_card_id" to card)
        val head = tx("head", "credit_card_id" to card, "statement_id" to statement)
        tx("part", "parent_transaction_id" to head)
        insert("budgets", "p-budget", "month" to month, "amount" to 100)
        sql.exec("INSERT INTO recurring_exclusions (parent_id, series_period) VALUES (?, ?)", listOf(head, month))
        val before = dump(null)

        val done = copy()

        // The deleted card comes along, still deleted, and is not counted.
        assertEquals(GroupPersonalCopy.Summary(transactions = 2, budgets = 1), done)
        assertEquals(before, dump(null))
        val row = sql.rows(
            """SELECT c.uuid, h.title, h.shared_group_id, k.shared_group_id, k.is_deleted, s.shared_group_id, s.credit_card_id = k.id, c.created_by_uid
                 FROM transactions c JOIN transactions h ON h.id = c.parent_transaction_id JOIN credit_cards k ON k.id = h.credit_card_id
                 JOIN credit_card_statements s ON s.id = h.statement_id WHERE c.shared_group_id = ?""",
            group,
        ).single()
        assertNotEquals("p-part", row[0])
        assertEquals(listOf("head", group, group, 1L, group, 1L, me), row.drop(1))
        assertEquals(DeterministicIdentity.budget("", group, YearMonth.of(2026, 12)), sql.one("SELECT uuid FROM budgets WHERE shared_group_id = ?", group))
        assertEquals(1L, sql.one("SELECT COUNT(*) FROM recurring_exclusions e JOIN transactions t ON t.id = e.parent_id WHERE t.shared_group_id = ?", group))
    }

    @Test fun `a wallet's card and its own plan follow the copied wallet`() {
        insert("wallets", "p-w", "currency" to "BRL")
        insert("credit_cards", "p-card", "accounts" to "000000=p-w,202702=gone")
        insert("currency_budgets", "p-own", "month" to month, "currency" to "wallet:p-w", "amount" to 5)
        insert("currency_budgets", "p-lost", "month" to month, "currency" to "wallet:gone", "amount" to 6)
        insert("currency_budget_allocations", "p-oa", "month" to month, "currency" to "wallet:p-w")
        insert("currency_budgets", "p-all", "month" to month, "currency" to "all", "amount" to 7)
        // A person's own view: its total stays in Personal.
        insert("currency_budgets", "p-view", "month" to month, "currency" to "view:v", "amount" to 8)
        insert("currency_budget_allocations", "p-va", "month" to month, "currency" to "view:v")
        copy()
        val wallet = sql.one("SELECT uuid FROM wallets WHERE shared_group_id = ?", group)
        assertEquals("000000=$wallet,202702=main", sql.one("SELECT accounts FROM credit_cards WHERE shared_group_id = ?", group))
        assertEquals(
            listOf(listOf("all", 7L), listOf("wallet:$wallet", 5L)),
            sql.rows("SELECT currency, amount FROM currency_budgets WHERE shared_group_id = ? AND is_deleted = 0 ORDER BY currency", group),
        )
        assertEquals("wallet:$wallet", sql.rows("SELECT currency FROM currency_budget_allocations WHERE shared_group_id = ? AND is_deleted = 0", group).single().single())
        assertEquals(8L, sql.one("SELECT amount FROM currency_budgets WHERE uuid = 'p-view' AND is_deleted = 0"))
    }

    @Test fun `every copy is stamped for sync`() {
        val card = insert("credit_cards", "p-card")
        insert("credit_card_statements", "p-statement", "credit_card_id" to card)
        tx("one")
        insert("budgets", "p-b", "month" to month)
        insert("budget_allocations", "p-a", "month" to month, "category" to "market")
        insert("wallets", "p-w", "currency" to "USD")
        insert("wallet_entries", "p-e", "wallet_uuid" to "p-w", "kind" to "income")
        insert("currency_budgets", "p-cb", "month" to month, "currency" to "USD")
        insert("currency_budget_allocations", "p-ca", "month" to month, "currency" to "USD")
        copy()
        for (table in GroupPersonalCopy.tables) {
            assertEquals(table, 1L, sql.one("SELECT COUNT(DISTINCT t.uuid) FROM $table t JOIN SyncFieldState f ON f.uuid = t.uuid AND f.dirty = 1 WHERE t.shared_group_id = ?", group))
        }
    }

    @Test fun `only the owner copies and only into an empty group`() {
        tx("one")
        assertThrows(GroupCopyException::class.java) { copy("uid-other") }
        assertEquals(0, count("transactions", group))
        assertTrue(GroupPersonalCopy.isAvailable(sql.db, group))
        copy()
        assertFalse(GroupPersonalCopy.isAvailable(sql.db, group))
        assertThrows(GroupCopyException::class.java) { copy() }
        assertEquals(1, count("transactions", group))
    }

    @Test fun `a deleted month comes along and stays deleted`() {
        val head = tx("rent", "is_recurring" to 1)
        tx("gone", "parent_transaction_id" to head, "is_deleted" to 1)
        assertEquals(1, copy().transactions)
        assertEquals(1, count("transactions", group, "is_deleted = 1"))
    }

    @Test fun `a month the group already budgeted keeps the group's budget`() {
        insert("budgets", "p-b", "month" to month, "amount" to 100)
        insert("budgets", "g-b", "month" to month, "amount" to 999, "shared_group_id" to group)
        assertEquals(0, copy().budgets)
        assertEquals(999L, sql.one("SELECT amount FROM budgets WHERE shared_group_id = ?", group))
        // And back: personal keeps its own.
        assertEquals(GroupPersonalMerge.Summary(0, 0), merge())
        assertEquals(100L, sql.one("SELECT amount FROM budgets WHERE shared_group_id IS NULL"))
    }

    @Test fun `wallet links never cross spaces`() {
        val salary = tx("salary", "type" to "income")
        tx("leg", "wallet_transfer_uuid" to "T1")
        insert("wallets", "p-w", "currency" to "USD")
        insert("wallet_entries", "p-in", "wallet_uuid" to "p-w", "transfer_uuid" to "T1", "split_of_transaction_id" to salary)
        insert("wallet_entries", "p-s1", "wallet_uuid" to "p-w", "series_uuid" to "p-s1", "credit_card_uuid" to "no-such-card")
        insert("wallet_entries", "p-s2", "wallet_uuid" to "p-w", "series_uuid" to "p-s1")

        assertEquals(1, copy().wallets)

        val transfer = sql.one("SELECT wallet_transfer_uuid FROM transactions WHERE shared_group_id = ? AND title = 'leg'", group)
        assertNotEquals("T1", transfer)
        assertEquals(
            listOf(transfer, "salary", group, group),
            sql.rows(
                """SELECT e.transfer_uuid, t.title, t.shared_group_id, w.shared_group_id FROM wallet_entries e
                     JOIN transactions t ON t.id = e.split_of_transaction_id JOIN wallets w ON w.uuid = e.wallet_uuid
                    WHERE e.shared_group_id = ? AND e.transfer_uuid IS NOT NULL""",
                group,
            ).single(),
        )
        val series = sql.rows("SELECT series_uuid, uuid, credit_card_uuid FROM wallet_entries WHERE shared_group_id = ? AND series_uuid IS NOT NULL ORDER BY rowid", group)
        assertEquals(series[0][1], series[0][0])
        assertEquals(series[0][1], series[1][0])
        assertNull(series[0][2])
    }

    @Test fun `the copy back updates, adds, and deletes nothing`() {
        val head = tx("head")
        tx("part", "parent_transaction_id" to head)
        tx("gone")
        copy()
        sql.exec("UPDATE transactions SET amount = 2500 WHERE shared_group_id = ? AND title = 'head'", listOf(group))
        sql.exec("UPDATE transactions SET is_deleted = 1 WHERE shared_group_id = ? AND title = 'gone'", listOf(group))
        val groupHead = sql.one("SELECT id FROM transactions WHERE shared_group_id = ? AND title = 'head'", group)
        insert("transactions", "g-new", "title" to "new", "category" to "market", "type" to "expense", "budget_month" to month,
            "parent_transaction_id" to groupHead, "shared_group_id" to group, "created_by_uid" to "uid-other")
        val before = dump(group)

        assertEquals(GroupPersonalMerge.Summary(updated = 2, added = 1), merge())

        assertEquals(before, dump(group))
        assertEquals(4, count("transactions", null, "is_deleted = 0"))
        assertEquals(2500L, sql.one("SELECT amount FROM transactions WHERE uuid = 'p-head'"))
        assertEquals(head, sql.one("SELECT parent_transaction_id FROM transactions WHERE uuid = 'p-part'"))
        assertEquals(listOf(head, null), sql.rows("SELECT parent_transaction_id, created_by_uid FROM transactions WHERE shared_group_id IS NULL AND title = 'new'").single())
        // Again: the added row is known now.
        assertEquals(GroupPersonalMerge.Summary(updated = 3, added = 0), merge())
        assertEquals(4, count("transactions", null))
        // The links are gone with the group: rows are added, never matched.
        GroupCopyLinks.forget(sql.db, group)
        assertEquals(GroupPersonalMerge.Summary(updated = 0, added = 3), merge())
    }

    @Test fun `a transfer half known in personal keeps its personal id`() {
        tx("leg", "wallet_transfer_uuid" to "T1")
        copy()
        val id = sql.one("SELECT wallet_transfer_uuid FROM transactions WHERE shared_group_id = ?", group)
        insert("wallet_entries", "g-e", "shared_group_id" to group, "transfer_uuid" to id)
        merge()
        assertEquals("T1", sql.one("SELECT transfer_uuid FROM wallet_entries WHERE shared_group_id IS NULL"))
        assertEquals("T1", sql.one("SELECT wallet_transfer_uuid FROM transactions WHERE uuid = 'p-leg'"))
    }

    @Test fun `custom categories go with their rows, both ways`() {
        insert("categories", "p-c", "key" to "custom_pets", "name" to "Pets")
        tx("vet", "category" to "custom_pets")
        assertEquals(1, copy().categories)
        assertEquals(listOf(DeterministicIdentity.v5("groupcategory|$group|custom_pets"), "Pets", me),
            sql.rows("SELECT uuid, name, created_by_uid FROM categories WHERE shared_group_id = ?", group).single())

        insert("categories", "g-c", "key" to "custom_boat", "name" to "Boat", "shared_group_id" to group)
        insert("transactions", "g-t", "category" to "custom_boat", "shared_group_id" to group)
        merge()
        assertEquals("Boat", sql.one("SELECT name FROM categories WHERE shared_group_id IS NULL AND `key` = 'custom_boat'"))
        assertEquals(2, count("categories", null))
    }

    // Who changed a row (iOS `GroupRowHistoryTests`, `GroupChangeLogTests`)

    private val casa = com.arthurrios.finova.domain.groups.FamilyGroup(id = group, name = "Casa", ownerUid = me, ownerName = "Ana", createdAtMillis = 0).let {
        it.copy(members = listOf(
            it.members[0].copy(deviceIds = setOf("0000000a")),
            com.arthurrios.finova.domain.groups.GroupMember(uid = "uid-bruno", name = "Bruno", deviceIds = setOf("bbbbbbbb")),
        ))
    }
    private fun history(uuid: String) = GroupChangeLogStore.load(sql.db, "transactions", uuid, me) { casa }

    @Test fun `a copy starts with who added it and no changes`() {
        val card = insert("credit_cards", "p-card")
        tx("head", "credit_card_id" to card)
        copy()
        val history = history(sql.one("SELECT uuid FROM transactions WHERE shared_group_id = ?", group) as String)!!
        assertEquals("Ana", history.addedBy?.name)
        assertEquals(emptyList<Any>(), history.changes)
        assertNull(history("p-head"))
    }

    @Test fun `edits here and from another phone show who, old and new`() {
        val card = insert("credit_cards", "g-card", "shared_group_id" to group)
        insert("transactions", "g-1", "title" to "Mercado", "amount" to 1000, "date" to 20449, "category" to "market", "type" to "expense",
            "budget_month" to month, "shared_group_id" to group, "created_by_uid" to "uid-bruno")
        sql.exec("UPDATE transactions SET amount = 2500, credit_card_id = ?, budget_month = 202701 WHERE uuid = 'g-1'", listOf(card))
        val key = com.arthurrios.finova.domain.sync.SyncRowKey("transactions", "g-1")
        fun state(title: String) = com.arthurrios.finova.domain.sync.SyncRowState(
            values = mapOf("title" to com.arthurrios.finova.domain.sync.SyncValue.Text(title)),
            clocks = mapOf("title" to com.arthurrios.finova.domain.sync.HybridLogicalClock(9_000_000_000_000, 0, "bbbbbbbb")),
        )
        GroupChangeLogStore.record(sql.db, com.arthurrios.finova.domain.groups.GroupRunChanges(
            group, me, setOf(key), mapOf(key to "uid-bruno"), wasFirstPull = false, before = mapOf(key to state("Mercado")), after = mapOf(key to state("Feira")),
        ))

        val history = history("g-1")!!

        assertEquals("Bruno", history.addedBy?.name)
        assertEquals(listOf("Bruno", "Ana"), history.changes.map { it.who.name })
        assertEquals(listOf(com.arthurrios.finova.domain.groups.GroupRowHistory.ValueChange("title", "Mercado", "Feira")), history.changes[0].values)
        assertEquals(listOf("amount", "credit_card_uuid"), history.changes[1].fields)
        assertEquals(listOf(listOf("1000", "2500"), listOf(null, "g-card")), history.changes[1].values.map { listOf(it.old, it.new) })
        assertEquals("1000", history.firstValues["amount"])
    }

    @Test fun `a day reads the same from this phone and from the cloud`() {
        val zone = java.time.ZoneId.of("America/Sao_Paulo")
        val day = java.time.LocalDate.of(2026, 12, 27)
        assertEquals(day, GroupChangeLogStore.epochDayOrSeconds(day.toEpochDay(), zone))
        assertEquals(day, GroupChangeLogStore.epochDayOrSeconds(day.atTime(22, 0).atZone(zone).toEpochSecond(), zone))
    }
}
