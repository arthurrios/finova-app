package com.arthurrios.finova.data.groups

import com.arthurrios.finova.data.db.JdbcSupportDb
import com.arthurrios.finova.data.db.SpaceIndexes
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.data.sync.SyncSpaceSql
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupIdentity
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupPermissions
import com.arthurrios.finova.domain.groups.GroupWire
import com.arthurrios.finova.domain.groups.GroupZoneTarget
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.InMemorySyncStore
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncSpace
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** The Room side of groups (iOS `GroupSpaceStore` + `GroupLocalStore`) on a real SQLite of version 12. */
class RoomGroupLocalSpaceTest {
    private val sql = JdbcSupportDb()
    @After fun close() = sql.close()

    private val account = "uid-ana"
    private val space = RoomGroupLocalSpace(
        db = { sql.db },
        transaction = { block -> sql.db.beginTransaction(); try { block(); sql.db.setTransactionSuccessful() } finally { sql.db.endTransaction() } },
        deviceId = "0000000a",
        storeFor = { _, _, _ -> InMemorySyncStore(account, false, null) },
    )

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        ((SyncJson.parse(File(dir, "16.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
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
    }

    /** One row with every NOT NULL column filled. */
    @Suppress("UNCHECKED_CAST")
    private fun insert(table: String, uuid: String, group: String?, extra: Map<String, Any?> = emptyMap()) {
        val e = entities.first { it["tableName"] == table }
        val values = linkedMapOf<String, Any?>()
        for (f in e["fields"] as List<Map<String, Any?>>) {
            val name = f["columnName"] as String
            if (name == "id" && (e["primaryKey"] as Map<String, Any?>)["autoGenerate"] == true) continue
            values[name] = when {
                name == "uuid" -> uuid
                name == "key" -> uuid
                name == "shared_group_id" -> group
                f["notNull"] == true -> if (f["affinity"] == "TEXT") "x" else 0
                else -> null
            }
        }
        values += extra
        sql.exec("INSERT INTO $table (${values.keys.joinToString { "`$it`" }}) VALUES (${values.keys.joinToString { "?" }})", values.values.toList())
    }

    private fun clocks(uuid: String) = sql.rows("SELECT field, clock, dirty FROM SyncFieldState WHERE uuid = ? ORDER BY field", uuid)
    private fun count(query: String, vararg args: Any?) = (sql.one(query, *args) as Number).toInt()

    private fun casa(): FamilyGroup {
        val made = FamilyGroup(id = "G1", name = "Casa", ownerUid = account, ownerName = "Ana", createdAtMillis = 1_765_000_000_000)
        val owner = made.members[0].copy(deviceIds = setOf("0000000a"), cloudId = "g-ana")
        val bruno = GroupMember.create(
            uid = "uid-bruno", name = "Bruno", permissions = GroupPermissions.viewOnly.copy(publishesPersonalLedger = true),
            joinedAtMillis = 1_765_000_100_000, deviceIds = setOf("0000000b", "0000000c"), cloudId = "g-bruno",
        )
        return made.copy(members = listOf(owner, bruno))
    }

    @Test fun aGroupAndItsMembersRoundTripAndGetClocks() {
        assertTrue(space.save(casa(), account, "drive|f1|__defaultOwner__"))
        val loaded = space.load("G1")!!
        assertEquals(casa(), loaded)
        assertEquals("Ana", loaded.activeMember(account)?.name)
        assertTrue(loaded.activeMember("uid-bruno")!!.isViewOnly)
        assertEquals(1_765_000_000L, sql.one("SELECT created_at FROM FamilyGroups WHERE uuid = 'G1'"))
        assertEquals("drive|f1|__defaultOwner__", sql.one("SELECT ck_zone_owner FROM FamilyGroups WHERE uuid = 'G1'"))
        assertEquals("[\"0000000b\",\"0000000c\"]", sql.one("SELECT device_ids FROM FamilyGroupMembers WHERE uid = 'uid-bruno'"))
        // The triggers stamp them, so the group store sends them.
        assertTrue(clocks("G1").isNotEmpty())
        assertTrue(clocks(GroupWire.memberRowUuid("G1", "uid-bruno")).all { it[2] == 1L })
        assertNull(space.load("G2"))
    }

    @Test fun savingTheSameValuesGivesNoNewClockAndACloudIdIsNeverReplaced() {
        space.save(casa(), account)
        val row = GroupWire.memberRowUuid("G1", "uid-bruno")
        val before = clocks(row)
        space.save(casa(), account)
        assertEquals(before, clocks(row))

        val bruno = casa().members[1]
        space.saveMember(bruno.copy(cloudId = "g-mallory", isRemoved = true), "G1", account)
        val saved = space.loadMembers("G1").first { it.uid == "uid-bruno" }
        assertEquals("g-bruno", saved.cloudId)
        assertTrue(saved.isRemoved)
        // A new row has one whole-row clock; an edit stamps only the field that changed.
        val fields = clocks(row).map { it[0] }
        assertTrue(GroupWire.IS_REMOVED in fields)
        assertTrue(GroupWire.CLOUD_ID !in fields)
        assertEquals(before.size + 1, fields.size)
    }

    @Test fun theZoneRegistryIsPerLoginAndFillsTheGroupRow() {
        val target = GroupZoneTarget.drive("G1", "f1", "g-bruno")
        space.registerZone(target, account)
        space.registerZone(GroupZoneTarget.drive("G9", "f9", null), "uid-other")
        assertEquals(target, space.zone("G1", account))
        assertEquals(listOf(target), space.registeredZones(account))
        space.save(casa(), account)
        space.registerZone(target, account)
        assertEquals(target.zoneOwner, sql.one("SELECT ck_zone_owner FROM FamilyGroups WHERE uuid = 'G1'"))
    }

    @Test fun removingAGroupTouchesOnlyThatGroupOnThisDevice() {
        space.save(casa(), account)
        space.registerZone(GroupZoneTarget.drive("G1", "f1", null), account)
        insert("transactions", "TX-P", null)
        insert("transactions", "TX-G1", "G1")
        insert("transactions", "TX-G2", "G2")
        insert("categories", "CAT-G1", "G1")
        insert("wallets", "W-G1", "G1")
        val g1Key = SyncSpaceSql.stateKey(SyncSpace.Group("G1"), "pull_token", account)
        val g2Key = SyncSpaceSql.stateKey(SyncSpace.Group("G2"), "pull_token", account)
        val personalKey = SyncSpaceSql.stateKey(SyncSpace.Personal, "pull_token", account)
        for (key in listOf(g1Key, g2Key, personalKey)) sql.exec("INSERT INTO SyncState (key, value) VALUES (?, '{}')", listOf(key))
        val clocksBefore = count("SELECT COUNT(*) FROM SyncFieldState")
        val g1Clocks = count("SELECT COUNT(*) FROM SyncFieldState WHERE uuid IN ('TX-G1','CAT-G1','W-G1','G1', ?, ?)",
            GroupWire.memberRowUuid("G1", account), GroupWire.memberRowUuid("G1", "uid-bruno"))

        val reasons = mutableListOf<String>()
        val removed = space.removeGroupLocally("G1", account, { reasons += it; true }, "gone")

        assertEquals(listOf("pre-group-gone"), reasons)
        assertTrue(removed.containsAll(listOf(SyncRowKey("transactions", "TX-G1"), SyncRowKey("categories", "CAT-G1"), SyncRowKey("wallets", "W-G1"), SyncRowKey("groups", "G1"))))
        assertEquals(0, count("SELECT COUNT(*) FROM transactions WHERE shared_group_id = 'G1'"))
        assertEquals(0, count("SELECT COUNT(*) FROM FamilyGroupMembers"))
        assertEquals(listOf(listOf<Any?>("TX-G2"), listOf<Any?>("TX-P")), sql.rows("SELECT uuid FROM transactions ORDER BY uuid"))
        assertEquals("no delete clocks, nothing to send", clocksBefore - g1Clocks, count("SELECT COUNT(*) FROM SyncFieldState"))
        assertEquals(0, count("SELECT COUNT(*) FROM SyncFieldState WHERE field = '_deleted'"))
        assertEquals(0L, sql.one("SELECT applying FROM SyncClock WHERE id = 1"))
        assertNull(sql.one("SELECT value FROM SyncState WHERE key = ?", g1Key))
        assertEquals("{}", sql.one("SELECT value FROM SyncState WHERE key = ?", g2Key))
        assertEquals("{}", sql.one("SELECT value FROM SyncState WHERE key = ?", personalKey))
        assertNull(space.zone("G1", account))
    }

    @Test fun aFailedBackupRemovesNothing() {
        insert("transactions", "TX-G1", "G1")
        assertTrue(runCatching { space.removeGroupLocally("G1", account, { false }, "leave") }.isFailure)
        assertEquals(1, count("SELECT COUNT(*) FROM transactions WHERE shared_group_id = 'G1'"))
    }

    @Test fun publishedCopiesAreTombstonedAndSent() {
        insert("transactions", "TX-P", null)
        insert("transactions", GroupIdentity.publishedCopyUuid("G1", "TX-P"), "G1")
        insert("transactions", "TX-OTHER", "G1")
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        assertEquals(1, space.tombstonePublishedCopies("G1", account))
        val copy = GroupIdentity.publishedCopyUuid("G1", "TX-P")
        assertEquals(1L, sql.one("SELECT is_deleted FROM transactions WHERE uuid = ?", copy))
        assertEquals(0L, sql.one("SELECT is_deleted FROM transactions WHERE uuid = 'TX-OTHER'"))
        assertEquals(0L, sql.one("SELECT is_deleted FROM transactions WHERE uuid = 'TX-P'"))
        assertEquals("the delete is sent", 1L, sql.one("SELECT dirty FROM SyncFieldState WHERE uuid = ? AND field = '_deleted'", copy))
    }

    @Test fun restampGivesNewDirtyClocksAndThePullPositionCanBeForgotten() {
        space.save(casa(), account)
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        val row = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid("G1", "uid-bruno"))
        val old = sql.one("SELECT clock FROM SyncFieldState WHERE uuid = ? AND field = ?", row.id, GroupWire.DEVICE_IDS)
        space.restamp(row, setOf(GroupWire.DEVICE_IDS), HybridLogicalClockGenerator("0000000a"))
        assertEquals(1L, sql.one("SELECT dirty FROM SyncFieldState WHERE uuid = ? AND field = ?", row.id, GroupWire.DEVICE_IDS))
        assertTrue(old != sql.one("SELECT clock FROM SyncFieldState WHERE uuid = ? AND field = ?", row.id, GroupWire.DEVICE_IDS))

        val key = SyncSpaceSql.stateKey(SyncSpace.Group("G1"), "pull_token", account)
        sql.exec("INSERT INTO SyncState (key, value) VALUES (?, '{}')", listOf(key))
        space.forgetPullPosition("G1", account)
        assertNull(sql.one("SELECT value FROM SyncState WHERE key = ?", key))
    }

    @Test fun noticeFieldsAreLocalEditsThatGetClocks() {
        space.save(casa(), account)
        sql.exec("UPDATE SyncFieldState SET dirty = 0")
        val data = com.arthurrios.finova.domain.groups.GroupNoticeData(space) { ByteArray(32) { 5 } }
        assertTrue(data.ensureNoticeKey("G1"))
        assertEquals(1L, sql.one("SELECT dirty FROM SyncFieldState WHERE uuid = 'G1' AND field = 'notice_key'"))
        assertTrue(data.setMyToken("token-a-0000000000000000", "G1", account, "0000000a"))
        val row = GroupWire.memberRowUuid("G1", account)
        assertEquals("{\"0000000a\":\"token-a-0000000000000000\"}", sql.one("SELECT push_tokens FROM FamilyGroupMembers WHERE uuid = ?", row))
        assertEquals(1L, sql.one("SELECT dirty FROM SyncFieldState WHERE uuid = ? AND field = 'push_tokens'", row))
        assertTrue(space.setMemberText("G1", "uid-bruno", GroupWire.DEVICE_KEYS, "{}"))
        assertTrue(runCatching { space.setMemberText("G1", "uid-bruno", "name", "x") }.isFailure)
        space.setState("notice_address:G1", "a|1")
        assertEquals(listOf("notice_address:G1"), space.stateKeys("notice_address:"))
        space.setState("notice_address:G1", null)
        assertNull(space.state("notice_address:G1"))
    }

    // The older folder of a group that moves: its own sent marks

    private val g1 = SyncSpace.Group("G1")
    private fun filter() = SyncSpaceSql.clockFilter(
        g1, SyncFieldClocks.tables.filter { g1.includes(it.wire) && "shared_group_id" in SyncFieldClocks.columnNames(sql.db, it.local) }
            .map { SyncSpaceSql.Table(it.wire, it.local, true) },
    )

    @Test fun aMoveKeepsTheOlderMarksAndCountsNothingAsSentToTheNewFiles() {
        space.save(casa(), account)
        insert("transactions", "T1", "G1"); insert("transactions", "T2", "G1"); insert("transactions", "P1", null)
        space.registerZone(GroupZoneTarget.drive("G1", "f1", null), account)
        for (name in listOf("pull_token" to "7", "first_pull_done" to "1")) space.setState(SyncSpaceSql.stateKey(g1, name.first, account), name.second)
        sql.exec("UPDATE SyncFieldState SET dirty = 0 WHERE uuid <> 'T2'")

        val slots = GroupZoneTarget.drive("G1", "slots:f2,s1,s2", null)
        space.movePlace(slots, account, keepOlder = true)
        assertEquals(slots, space.zone("G1", account))
        assertEquals("all of the group", 0, count("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 0 AND uuid <> 'P1'"))
        assertEquals("personal rows are not touched", 0, count("SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1 AND uuid = 'P1'"))
        assertNull(space.state(SyncSpaceSql.stateKey(g1, "first_pull_done", account)))
        assertEquals("7", space.state(SyncSpaceSql.stateKey(g1, "bridge_pull_token", account)))

        val marks = com.arthurrios.finova.data.sync.GroupBridgeMarks(sql.db, "G1")
        assertEquals("only the row the older folder does not hold", setOf("T2"), marks.unsent(filter()).keys.map { it.id }.toSet())
        sql.exec("UPDATE transactions SET title = 'new' WHERE uuid = 'T1'")
        assertEquals(setOf("title"), marks.unsent(filter())[SyncRowKey("transactions", "T1")])
        val clock = com.arthurrios.finova.domain.sync.HybridLogicalClock(4_000_000_000_000, 0, "0000000a")
        marks.markSent(listOf("T1", "T2").map { com.arthurrios.finova.domain.sync.SyncChange("transactions", it, emptyMap(), mapOf("title" to clock)) })
        assertTrue(marks.unsent(filter()).isEmpty())

        space.forgetBridge("G1", account)
        assertEquals(0, count("SELECT COUNT(*) FROM GroupBridgeSent"))
        assertNull(space.state(SyncSpaceSql.stateKey(g1, "bridge_pull_token", account)))
    }

    @Test fun whatTheNewFilesHoldAlreadyIsNotSentBack() {
        insert("transactions", "T1", "G1"); insert("transactions", "T2", "G1")
        fun clock(at: Long) = com.arthurrios.finova.domain.sync.HybridLogicalClock(at, 0, "0000000b")
        for (uuid in listOf("T1", "T2")) {
            sql.exec("DELETE FROM SyncFieldState WHERE uuid = ?", listOf(uuid))
            for ((field, at) in listOf("*" to 10L, "title" to 20L)) {
                sql.exec("INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES ('transactions', ?, ?, ?, 1)", listOf(uuid, field, clock(at).toString()))
            }
        }
        val mine = mapOf("amount" to clock(10), "title" to clock(20))
        com.arthurrios.finova.data.sync.GroupHeldMarks.note(
            sql.db,
            mapOf(
                SyncRowKey("transactions", "T1") to mine,
                // The cloud holds an older title of T2: the row stays to send.
                SyncRowKey("transactions", "T2") to mine + ("title" to clock(15)),
            ),
        ) { mine }
        assertEquals(0, count("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = 'T1' AND dirty = 1"))
        assertEquals(2, count("SELECT COUNT(*) FROM SyncFieldState WHERE uuid = 'T2' AND dirty = 1"))
    }

    /** The photo goes with the member: cleared when they are removed, kept by any other save. */
    @Test fun aRemovedMemberLosesTheirPhoto() {
        val group = FamilyGroup(id = "G1", name = "Casa", ownerUid = account, ownerName = "Ana")
        assertTrue(space.save(group, account, null))
        val bia = GroupMember.create("uid-bia", "Bia", deviceIds = setOf("0000000b"))
        space.saveMember(bia, "G1", account)
        assertTrue(space.setMemberText("G1", "uid-bia", GroupWire.PHOTO, "AQID"))
        space.saveMember(bia.copy(name = "Beatriz"), "G1", account)
        assertEquals("AQID", space.memberText("G1", "uid-bia", GroupWire.PHOTO))
        space.saveMember(bia.copy(isRemoved = true), "G1", account)
        assertNull(space.memberText("G1", "uid-bia", GroupWire.PHOTO))
    }
}
