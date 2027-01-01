package com.arthurrios.finova.data.db

import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.data.sync.SyncSpaceSql
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncFieldMerge
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncSpace
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** Version 15: the members' photos, a photo that came before it, and the group read once more. */
class MemberPhotoMigrationTest {
    private val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
    private val sql = JdbcSupportDb()

    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private fun entities(version: Int) =
        ((SyncJson.parse(File(dir, "$version.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>

    @Suppress("UNCHECKED_CAST")
    private fun columns(version: Int) = entities(version).associate { e ->
        e["tableName"] as String to (e["fields"] as List<Map<String, Any?>>).map { it["columnName"] as String }.toSet()
    }

    @Test fun onlyThePhotoIsNew() {
        val old = columns(14)
        val new = columns(15)
        assertEquals(old + ("FamilyGroupMembers" to old.getValue("FamilyGroupMembers") + "photo"), new)
    }

    @Test fun aWaitingPhotoMovesIntoTheColumnAndTheGroupIsReadAgain() {
        for (e in entities(14)) sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", e["tableName"] as String))
        sql.exec("INSERT INTO FamilyGroupMembers (uuid, uid) VALUES ('M-1', 'ana'), ('M-2', 'bia')")
        sql.exec("CREATE TABLE SyncExtraFields (tbl TEXT NOT NULL, uuid TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (tbl, uuid, field)) WITHOUT ROWID")
        sql.exec("INSERT INTO SyncExtraFields VALUES (?, ?, 'photo', ?)", listOf("group_members", "M-1", RoomSyncStore.encode(SyncValue.Text(PHOTO))))
        sql.exec("CREATE TABLE SyncState (key TEXT PRIMARY KEY, value TEXT)")
        val personal = SyncSpaceSql.stateKey(SyncSpace.Personal, "pull_token", "acct")
        val group = SyncSpaceSql.stateKey(SyncSpace.Group("G1"), "pull_token", "acct")
        val done = SyncSpaceSql.stateKey(SyncSpace.Group("G1"), "first_pull_done", "acct")
        for (key in listOf(personal, group, done)) sql.exec("INSERT INTO SyncState VALUES (?, '1')", listOf(key))
        Migration14To15.migrate(sql.db)
        assertEquals(listOf(listOf(PHOTO), listOf(null)), sql.rows("SELECT photo FROM FamilyGroupMembers ORDER BY uuid"))
        assertEquals(emptyList<Any>(), sql.rows("SELECT uuid FROM SyncExtraFields"))
        assertEquals(setOf(personal, done), sql.rows("SELECT key FROM SyncState").map { it[0] }.toSet())
    }

    /** Two people who only updated: the new empty column must not erase the other person's photo. */
    @Test fun theNewEmptyColumnTakesTheOthersPhoto() {
        val name = HybridLogicalClock(1_000, 0, "0000000a")
        val sent = HybridLogicalClock(2_000, 0, "0000000a")
        val clocks = mapOf("name" to name)
        val after = SyncFieldClocks.withoutUnknownLateFields("group_members", mapOf("name" to SyncValue.Text("Ana"), "photo" to SyncValue.Null), clocks)
        val inbound = SyncChange("group_members", "M-1", mapOf("photo" to SyncValue.Text(PHOTO)), mapOf("photo" to sent))
        val outcome = SyncFieldMerge.merge(SyncRowState(after, clocks), inbound)
        assertEquals(mapOf("photo" to (SyncValue.Text(PHOTO) to sent)), outcome.apply)
        assertEquals(emptySet<String>(), outcome.stampAndResend)
        // A photo its owner removed has a clock: that emptiness still travels.
        val removed = mapOf("photo" to SyncValue.Null)
        assertEquals(removed, SyncFieldClocks.withoutUnknownLateFields("group_members", removed, mapOf("photo" to sent)))
    }

    private companion object { const val PHOTO = "/9j/4AAQ+k==" }
}
