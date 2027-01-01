package com.arthurrios.finova.data.db

import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File
import java.time.YearMonth

/** Version 16: what each person of a group sees, transfers, and the lost links of repeating months. */
class FamilyMigrationTest {
    private val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
    private val sql = JdbcSupportDb()

    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private fun entities(version: Int) =
        ((SyncJson.parse(File(dir, "$version.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>

    @Suppress("UNCHECKED_CAST")
    private fun columns(version: Int) = entities(version).associate { e ->
        e["tableName"] as String to (e["fields"] as List<Map<String, Any?>>).associate { it["columnName"] as String to (it["affinity"] to (it["notNull"] == true)) }
    }

    private fun build(version: Int) {
        for (e in entities(version)) sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", e["tableName"] as String))
    }

    private fun tableColumns(table: String) = sql.rows("PRAGMA table_info(`$table`)").associate { it[1] as String to (it[2] to (it[3] == 1 || it[3] == 1L)) }

    @Test fun theMigrationMakesTheNewSchema() {
        build(15)
        Migration15To16.migrate(sql.db)
        for ((table, columns) in columns(16)) assertEquals(table, columns, tableColumns(table))
    }

    @Test fun aCardGetsItsAccount() {
        build(16)
        Migration16To17.migrate(sql.db)
        for ((table, columns) in columns(17)) assertEquals(table, columns, tableColumns(table))
    }

    @Test fun waitingValuesMoveIntoTheirColumns() {
        build(15)
        sql.exec("INSERT INTO FamilyGroupMembers (uuid, uid) VALUES ('M-1', 'ana'), ('M-2', 'bia')")
        sql.exec("CREATE TABLE SyncExtraFields (tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID")
        for ((uuid, field) in listOf("M-1" to "access", "M-1" to "later", "M-9" to "access")) {
            sql.exec("INSERT INTO SyncExtraFields VALUES ('group_members', ?, ?, ?)", listOf(uuid, field, RoomSyncStore.encode(SyncValue.Text("A"))))
        }
        Migration15To16.migrate(sql.db)
        assertEquals(listOf(listOf("A"), listOf(null)), sql.rows("SELECT access FROM FamilyGroupMembers ORDER BY uuid"))
        // A field this version does not know, and one whose row is not here yet, wait on.
        assertEquals(listOf(listOf("M-1", "later"), listOf("M-9", "access")), sql.rows("SELECT uuid, field FROM SyncExtraFields ORDER BY uuid"))
    }

    // Repeating months that came without their link

    private fun allocation(id: Int, uuid: String, month: Int, group: String? = "G", parent: Int? = null, recurring: Int = 1) {
        @Suppress("UNCHECKED_CAST")
        val fields = entities(16).first { it["tableName"] == "budget_allocations" }["fields"] as List<Map<String, Any?>>
        val values = fields.filter { it["notNull"] == true }.associate { it["columnName"] as String to (if (it["affinity"] == "TEXT") "x" else 0) as Any? } + mapOf(
            "id" to id, "uuid" to uuid, "month" to month, "category" to "food", "shared_group_id" to group, "parent_allocation_id" to parent, "is_recurring" to recurring, "is_deleted" to 0,
        )
        sql.exec("INSERT INTO budget_allocations (${values.keys.joinToString { "`$it`" }}) VALUES (${values.keys.joinToString { "?" }})", values.values.toList())
    }

    private fun month(parent: String, month: Int) = DeterministicIdentity.allocationInstance(parent, YearMonth.of(month / 100, month % 100))

    @Test fun looseMonthsGoBackToTheirSeries() {
        build(16)
        SyncFieldClocks.install(sql.db, "0000000a")
        allocation(1, "HEAD", 202701)
        allocation(2, month("HEAD", 202702), 202702)
        // Made on a phone that took the loose February for a series of its own.
        allocation(3, month(month("HEAD", 202702), 202703), 202703)
        allocation(4, "OTHER", 202704)
        allocation(5, month("HEAD", 202705), 202705, recurring = 0)
        allocation(6, month("HEAD", 202706), 202706, group = null)
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        assertEquals(2, GroupAllocationLinks.relink(sql.db, "G"))
        assertEquals(listOf(null, 1, 1, null, null, null), sql.rows("SELECT parent_allocation_id FROM budget_allocations ORDER BY id").map { (it[0] as Number?)?.toInt() })
        assertEquals("nothing to send", 0, (sql.one("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1") as Number).toInt())
        assertEquals(0, GroupAllocationLinks.relink(sql.db, "G"))
    }
}
