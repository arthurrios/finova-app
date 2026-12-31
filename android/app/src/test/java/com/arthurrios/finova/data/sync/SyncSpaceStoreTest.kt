package com.arthurrios.finova.data.sync

import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.JdbcSupportDb
import com.arthurrios.finova.data.db.SpaceIndexes
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncSpace
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * One sync store per space (docs/drive-groups-android-port.md step 2): the personal store never
 * reads or sends a group row, a group store only its own rows, each space has its own state keys and
 * delete notes. Runs the store's SQL ([SyncSpaceSql], the clock triggers, `DeleteAct`) on a real
 * SQLite built from Room's exported 14.json.
 */
class SyncSpaceStoreTest {
    private val sql = JdbcSupportDb()
    private val g1 = SyncSpace.Group("g1")
    private val g2 = SyncSpace.Group("g2")

    @Before fun build() {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        @Suppress("UNCHECKED_CAST")
        val entities = ((SyncJson.parse(File(dir, "14.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
        for (e in entities) {
            val t = e["tableName"] as String
            sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            @Suppress("UNCHECKED_CAST")
            (e["indices"] as? List<Map<String, Any?>>).orEmpty().forEach { sql.exec((it["createSql"] as String).replace("\${TABLE_NAME}", t)) }
        }
        SpaceIndexes.ensure(sql.db)
        SyncFieldClocks.install(sql.db, "0000abcd")
    }

    @After fun close() = sql.close()

    private fun tx(uuid: String, group: String?, maker: String? = null) = sql.exec(
        "INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments, " +
            "is_statement_overridden, is_early_payment, is_cancellation_refund, is_statement_payment, business_day_rule, created_at, uuid, " +
            "shared_group_id, created_by_uid) VALUES ('t', 'market', 'expense', 100, 20400, 202512, 0, 0, 0, 0, 0, 0, 'exact', 1, ?, ?, ?)",
        listOf(uuid, group, maker),
    )

    private fun group(id: String) {
        sql.exec("INSERT INTO FamilyGroups (uuid, name, currency, owner_uid, created_at, shared_group_id) VALUES (?, 'Home', 'BRL', 'owner', 1700000000, ?)", listOf(id, id))
        sql.exec(
            "INSERT INTO FamilyGroupMembers (uuid, uid, name, role, permissions, joined_at, shared_group_id) VALUES (?, 'owner', 'Ana', 'owner', '{}', 1700000000, ?)",
            listOf("M-$id", id),
        )
    }

    private fun tables() = SyncFieldClocks.tables.map { SyncSpaceSql.Table(it.wire, it.local, "shared_group_id" in SyncFieldClocks.columnNames(sql.db, it.local)) }

    private fun spaceTables(space: SyncSpace) = tables().filter { space.includes(it.wire) }

    /** The rows (table/uuid) whose clocks the store of [space] would send. */
    private fun unsent(space: SyncSpace): Set<String> {
        val f = SyncSpaceSql.clockFilter(space, spaceTables(space))
        return sql.rows("SELECT DISTINCT s.tbl || '/' || s.uuid FROM SyncFieldState s WHERE s.dirty = 1 AND ${f.sql}", *f.args.toTypedArray())
            .map { it[0] as String }.toSet()
    }

    private fun live(space: SyncSpace, local: String): Set<String> {
        val f = SyncSpaceSql.rowScope(space, "shared_group_id" in SyncFieldClocks.columnNames(sql.db, local))
        return sql.rows("SELECT uuid FROM $local WHERE is_deleted = 0 AND ${f.sql}", *f.args.toTypedArray()).map { it[0] as String }.toSet()
    }

    private fun seed() {
        tx("P1", null)
        tx("G1", "g1", "ana")
        tx("G2", "g2", "bia")
        group("g1")
        group("g2")
    }

    @Test fun thePersonalStoreNeverSendsAGroupRow() {
        seed()
        assertEquals(setOf("transactions/P1"), unsent(SyncSpace.Personal))
    }

    @Test fun aGroupStoreSendsOnlyItsOwnRowsAndItsGroupTables() {
        seed()
        assertEquals(setOf("transactions/G1", "groups/g1", "group_members/M-g1"), unsent(g1))
        assertEquals(setOf("transactions/G2", "groups/g2", "group_members/M-g2"), unsent(g2))
    }

    /** iOS `GroupCategoriesTests.testThePersonalStoreNeverSendsAGroupCategory`. */
    @Test fun thePersonalStoreNeverSendsAGroupCategory() {
        val cat = "INSERT INTO categories (`key`, uuid, name, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev, shared_group_id) VALUES "
        sql.exec("$cat ('custom_pets', 'cat-personal', 'Pets', 1, 0, 0, 1, 1, 'pending', 0, NULL)")
        sql.exec("$cat ('custom_pets', 'cat-group', 'Pets', 1, 0, 0, 1, 1, 'pending', 0, 'g1')")
        assertEquals(setOf("categories/cat-personal"), unsent(SyncSpace.Personal))
        assertEquals(setOf("categories/cat-group"), unsent(g1))
        assertEquals(setOf("cat-personal"), live(SyncSpace.Personal, "categories"))
    }

    @Test fun rowsAreReadOnlyInTheirOwnSpace() {
        seed()
        assertEquals(setOf("P1"), live(SyncSpace.Personal, "transactions"))
        assertEquals(setOf("G1"), live(g1, "transactions"))
        assertEquals(setOf("g1"), live(g1, "FamilyGroups"))
        assertTrue(SyncSpaceSql.inSpace(SyncSpace.Personal, null))
        assertFalse(SyncSpaceSql.inSpace(SyncSpace.Personal, "g1"))
        assertTrue(SyncSpaceSql.inSpace(g1, "g1"))
        assertFalse(SyncSpaceSql.inSpace(g1, null))
        assertFalse(SyncSpaceSql.inSpace(g1, "g2"))
    }

    /** As iOS: a group row removed for good leaves no row to tell its space; groups delete with tombstones. */
    @Test fun aGroupTombstoneStaysInItsGroup() {
        seed()
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        sql.exec("UPDATE transactions SET is_deleted = 1 WHERE uuid = 'G1'")
        assertEquals(setOf("transactions/G1"), unsent(g1))
        assertEquals(emptySet<String>(), unsent(SyncSpace.Personal))
    }

    @Test fun eachSpaceHasItsOwnStateKeys() {
        assertEquals("sync_first_pull_done@drive:acct", SyncSpaceSql.stateKey(SyncSpace.Personal, "first_pull_done", "acct"))
        assertEquals("sync_pull_token@drive:acct", SyncSpaceSql.stateKey(SyncSpace.Personal, "pull_token", "acct"))
        assertEquals("sync_first_pull_done@drive:group:g1:acct", SyncSpaceSql.stateKey(g1, "first_pull_done", "acct"))
        assertEquals("sync_space_generation@drive:group:g1:acct", SyncSpaceSql.stateKey(g1, "space_generation", "acct"))
        // The hydration mark of one space is not another's.
        sql.exec("INSERT INTO SyncState (key, value) VALUES (?, '1')", listOf(SyncSpaceSql.stateKey(g1, "first_pull_done", "acct")))
        val keys = listOf(SyncSpace.Personal, g1, g2).map { SyncSpaceSql.stateKey(it, "first_pull_done", "acct") }
        assertEquals(listOf(null, "1", null), keys.map { k -> sql.one("SELECT value FROM SyncState WHERE key = ?", k) })
    }

    /** iOS: `stateKey` = "sync_<name><suffix>:<account>", name = "<name>@<place>", suffix ":group:<id>". */
    @Test fun theStateKeysAreTheIphoneOnes() {
        val ios = iosFile("Sources/Core/Sync/DatabaseSyncStore.swift")
        assertTrue(ios.contains("\"sync_\\(name)\\(space.stateSuffix):\\(account)\""))
        // `variant` is empty but for slot files on iOS; Android starts the group's keys again on a move (`movePlace`).
        assertTrue(ios.contains("\"\\(name)@\\(place.rawValue)\\(variant)\""))
        assertTrue(iosFile("Sources/Core/Groups/FamilyGroup.swift").contains("case .group(let id): return \":group:\\(id)\""))
    }

    @Test fun theSpacesSyncTheIphoneTables() {
        val ios = iosFile("Sources/Core/Groups/FamilyGroup.swift")
        val block = ios.substringAfter("static let groupTables: Set<String> = [").substringBefore("]")
        val names = Regex("\"(\\w+)\"").findAll(block).map { it.groupValues[1] }.toSet() +
            setOf(SyncSpace.GROUPS_TABLE, SyncSpace.MEMBERS_TABLE, DeleteAct.WIRE)
        assertEquals(names, SyncSpace.GROUP_TABLES)
        assertFalse(SyncSpace.Personal.includes(SyncSpace.GROUPS_TABLE))
        assertFalse(SyncSpace.Personal.includes(SyncSpace.MEMBERS_TABLE))
        assertFalse(g1.includes(SyncFieldClocks.SETTINGS))
        assertTrue(SyncSpace.Personal.includes("transactions") && g1.includes("transactions"))
        assertEquals("drive:group:g1", g1.sentTag("drive"))
        assertEquals("drive", SyncSpace.Personal.sentTag("drive"))
    }

    @Test fun groupTablesTravelWithTheIphoneFields() {
        val ios = iosFile("Sources/Core/Database/SyncFieldClocks.swift")
        val table = Regex("""SyncedTable\(wire: "(\w+)", local: "(\w+)", columns: \[(.*?)\]\)""", RegexOption.DOT_MATCHES_ALL)
        val iosTables = table.findAll(ios).associate { m ->
            m.groupValues[1] to (m.groupValues[2] to Regex("\"(\\w+)\"").findAll(m.groupValues[3]).map { it.groupValues[1] }.toSet())
        }
        for (wire in listOf(SyncSpace.GROUPS_TABLE, SyncSpace.MEMBERS_TABLE)) {
            val android = SyncFieldClocks.tables.first { it.wire == wire }
            assertEquals(wire, iosTables.getValue(wire).first, android.local)
            assertEquals(wire, iosTables.getValue(wire).second, android.columns.values.map { if (it == SyncFieldClocks.DELETED_FIELD) "is_deleted" else it }.toSet())
        }
        // Times of the group tables are seconds on both apps.
        assertEquals(WireValues.Kind.PLAIN, WireValues.kind("FamilyGroups", "created_at"))
        assertEquals(WireValues.Kind.PLAIN, WireValues.kind("FamilyGroupMembers", "joined_at"))
        assertEquals(WireValues.Kind.BOOL, WireValues.kind("FamilyGroupMembers", "is_removed"))
        assertEquals(WireValues.Kind.PLAIN, WireValues.kind("FamilyGroupMembers", "publishes"))
        assertEquals(WireValues.Kind.MILLIS, WireValues.kind("transactions", "created_at"))
    }

    @Test fun theGroupTablesGetClocksLikeEveryOtherTable() {
        group("g1")
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        sql.exec("UPDATE FamilyGroupMembers SET push_tokens = '{\"d1\":\"t\"}' WHERE uuid = 'M-g1'")
        assertEquals(listOf(listOf("group_members", "M-g1", "push_tokens", 1L)),
            sql.rows("SELECT tbl, uuid, field, dirty FROM SyncFieldState WHERE dirty = 1"))
    }

    @Test fun deleteNotesAreCountedAndKeptPerSpace() {
        for (i in 1..10) tx("P$i", null)
        for (i in 1..11) tx("A$i", "g1")
        for (i in 1..3) tx("B$i", "g2")
        group("g1")
        assertTrue(DeleteAct.open(sql.db))
        assertFalse(DeleteAct.open(sql.db)) // a nested call joins the act
        sql.exec("UPDATE transactions SET is_deleted = 1")
        sql.exec("UPDATE FamilyGroupMembers SET is_deleted = 1") // the group tables are never counted
        assertEquals(2, DeleteAct.close(sql.db, "acct", 1_000L))

        assertEquals(
            listOf(listOf(null, 10L, "acct"), listOf("g1", 11L, "acct")),
            sql.rows("SELECT shared_group_id, rows, created_by_uid FROM DeleteActs ORDER BY shared_group_id IS NOT NULL, shared_group_id"),
        )
        assertEquals(1, DeleteAct.covers(sql.db, SyncSpace.Personal).size)
        assertEquals(1, DeleteAct.covers(sql.db, g1).size)
        assertEquals(0, DeleteAct.covers(sql.db, g2).size)
        // Each note travels in its own space only.
        assertEquals(setOf("delete_acts"), unsent(g1).map { it.substringBefore('/') }.filter { it == "delete_acts" }.toSet())
        val personalNotes = unsent(SyncSpace.Personal).filter { it.startsWith("delete_acts/") }
        assertEquals(1, personalNotes.size)
    }

    @Test fun anOldNoteTableGetsItsSpaceColumns() {
        sql.exec("DROP TABLE DeleteActs")
        sql.exec(
            "CREATE TABLE DeleteActs (id INTEGER PRIMARY KEY AUTOINCREMENT, uuid TEXT UNIQUE, rows INTEGER NOT NULL DEFAULT 0, " +
                "made_ms INTEGER NOT NULL DEFAULT 0, device TEXT, first_clock TEXT, last_clock TEXT, is_deleted INTEGER NOT NULL DEFAULT 0)",
        )
        sql.exec("INSERT INTO DeleteActs (uuid, rows, device, first_clock, last_clock) VALUES ('N1', 12, '0000abcd', 'a', 'b')")
        SyncFieldClocks.install(sql.db, "0000abcd")
        assertTrue(listOf("shared_group_id", "created_by_uid").all { it in SyncFieldClocks.columnNames(sql.db, "DeleteActs") })
        assertEquals(1, DeleteAct.covers(sql.db, SyncSpace.Personal).size) // the old note is personal
    }

    private fun iosFile(path: String) = listOf("../../Finova", "../Finova", "Finova").map { File(it, path) }.first { it.exists() }.readText()

    /** iOS `dropLocalDataForCloud`: the personal rows and all that is kept beside them go; groups stay. */
    @Test fun droppingLocalDataForTheCloudKeepsGroupsBuiltInCategoriesAndSettings() {
        seed()
        for (side in listOf("SyncExtraFields (tbl TEXT, uuid TEXT, field TEXT, value TEXT)", "SyncWireOriginals (tbl TEXT, uuid TEXT, field TEXT, wire INTEGER, local INTEGER)")) sql.exec("CREATE TABLE $side")
        val cat = "INSERT INTO categories (`key`, uuid, name, sort_order, is_hidden, is_deleted, created_at, updated_at, sync_status, rev, shared_group_id) VALUES "
        sql.exec("$cat ('market', 'builtin.market', 'M', 1, 0, 0, 1, 1, 'pending', 0, NULL)")
        sql.exec("$cat ('custom_pets', 'cat-personal', 'Pets', 1, 0, 0, 1, 1, 'pending', 0, NULL)")
        sql.exec("INSERT INTO SyncExtraFields VALUES ('transactions', 'P1', 'x', '[1]'), ('transactions', 'G1', 'x', '[1]'), ('from_the_future', 'F1', 'x', '[1]')")
        sql.exec("INSERT INTO SyncWireOriginals VALUES ('transactions', 'P1', 'date', 1, 1)")
        assertTrue(LocalDataDrop.hasOwnData(sql.db))

        val dropped = LocalDataDrop.drop(sql.db, tables())

        assertEquals(setOf("transactions/P1", "categories/cat-personal"), dropped.map { "${it.table}/${it.id}" }.toSet())
        assertFalse(LocalDataDrop.hasOwnData(sql.db))
        assertEquals(emptySet<String>(), live(SyncSpace.Personal, "transactions"))
        assertEquals(setOf("builtin.market"), live(SyncSpace.Personal, "categories"))
        assertEquals(setOf("G1"), live(g1, "transactions"))
        assertEquals("no delete is sent", setOf("categories/builtin.market"), unsent(SyncSpace.Personal))
        assertEquals(setOf("transactions/G1", "groups/g1", "group_members/M-g1"), unsent(g1))
        assertEquals(listOf("G1"), sql.rows("SELECT uuid FROM SyncExtraFields").map { it[0] })
        assertEquals(0, sql.rows("SELECT uuid FROM SyncWireOriginals").size)
        assertEquals(0L, (sql.one("SELECT applying FROM SyncClock WHERE id = 1") as Number).toLong())
    }
}
