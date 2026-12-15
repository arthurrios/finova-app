package com.arthurrios.finova.data.db

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Room throws for a table name it does not know, and the sync edit watcher asked for "DeleteActs":
 * the app crashed each time it came to the front with Google Drive on (2026-12-15). Every watched
 * name must be a table of the newest exported Room schema.
 */
class WatchedRoomTablesTest {
    private fun roomTables(): Set<String> {
        val dir = listOf("schemas", "app/schemas").map(::File).first { it.isDirectory }
        val newest = dir.walkTopDown().filter { it.extension == "json" }.maxBy { it.nameWithoutExtension.toInt() }
        return Regex(""""tableName"\s*:\s*"(\w+)"""").findAll(newest.readText()).map { it.groupValues[1] }.toSet()
    }

    @Test fun everyWatchedTableIsARoomTable() {
        val room = roomTables()
        assertTrue("no Room tables read", room.isNotEmpty())
        val unknown = SyncFieldClocks.watchedRoomTables.filter { it !in room }
        assertTrue("not Room tables: $unknown", unknown.isEmpty())
    }

    @Test fun theDeleteNotesAndSettingsAreNotWatched() {
        assertTrue(DeleteAct.LOCAL !in SyncFieldClocks.watchedRoomTables)
        assertTrue(SyncFieldClocks.SETTINGS_TABLE !in SyncFieldClocks.watchedRoomTables)
    }
}
