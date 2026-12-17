package com.arthurrios.finova.data.groups

import com.arthurrios.finova.data.db.JdbcSupportDb
import com.arthurrios.finova.data.db.SpaceIndexes
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** Which local writes start a group run, on a real SQLite of version 12. */
class GroupEditTriggerTest {
    private val sql = JdbcSupportDb()
    @After fun close() = sql.close()

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        ((SyncJson.parse(File(dir, "12.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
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
    }

    @Suppress("UNCHECKED_CAST")
    private fun insert(table: String, uuid: String, group: String?) {
        val e = entities.first { it["tableName"] == table }
        val values = linkedMapOf<String, Any?>()
        for (f in e["fields"] as List<Map<String, Any?>>) {
            val name = f["columnName"] as String
            if (name == "id" && (e["primaryKey"] as Map<String, Any?>)["autoGenerate"] == true) continue
            values[name] = when {
                name == "uuid" || name == "key" -> uuid
                name == "shared_group_id" -> group
                f["notNull"] == true -> if (f["affinity"] == "TEXT") "x" else 0
                else -> null
            }
        }
        sql.exec("INSERT INTO $table (${values.keys.joinToString { "`$it`" }}) VALUES (${values.keys.joinToString { "?" }})", values.values.toList())
    }

    private fun sendAll() = sql.exec("UPDATE SyncFieldState SET dirty = 0")
    private fun clockNow() = sql.one("SELECT printf('%016d-%04x-%s', last_ms, counter, device) FROM SyncClock WHERE id = 1") as String

    @Test fun aGroupEditStartsAGroupRunAndAPersonalOneDoesNot() {
        insert("transactions", "T-personal", null)
        assertFalse("a personal edit", GroupEditTrigger.edited(sql.db, null))
        insert("transactions", "T-group", "G1")
        assertTrue("a group edit", GroupEditTrigger.edited(sql.db, null))
        sendAll()
        assertFalse("sent: nothing left", GroupEditTrigger.edited(sql.db, null))
        insert("FamilyGroups", "G2", null)
        assertTrue("a group's own row", GroupEditTrigger.edited(sql.db, null))
    }

    @Test fun duringARunOnlyANewerEditCounts() {
        insert("credit_cards", "C-group", "G1")
        val runStart = clockNow()
        assertFalse("written before the run started: this run sends it", GroupEditTrigger.edited(sql.db, runStart))
        insert("credit_cards", "C-group-2", "G1")
        assertTrue(GroupEditTrigger.edited(sql.db, runStart))
    }
}
