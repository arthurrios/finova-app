package com.arthurrios.finova.data.sync

import android.app.Application
import androidx.room.Room
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.ZoneId
import java.util.UUID

/**
 * A settings row from a newer app, whose uuid and text this app does not know (a person's own view of
 * wallets, `view:` + JSON): it is kept as it came and goes on, also to an empty place. Made-up data only.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, manifest = Config.NONE)
class UnknownSettingTest {
    private val opened = mutableListOf<FinovaDatabase>()
    private val db = database("aaaaaaaa")

    private fun database(device: String): FinovaDatabase =
        Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FinovaDatabase::class.java)
            .allowMainThreadQueries().addCallback(FinovaDatabase.syncClocks(device)).build()
            .also { it.accountId = "me"; opened += it }

    @After fun close() = opened.forEach { it.close() }

    private val uuid = "0b9f3c52-7a51-4a3e-9d55-0a4f1f0d7c11"
    private val text = """view:{"accounts":["main","w-1"],"name":"Viagem","order":0}"""

    private class Folder : DriveApi {
        private val files = mutableListOf<DriveFile>()
        private val contents = mutableMapOf<String, ByteArray>()
        override fun list(properties: Map<String, String>) = files.filter { f -> properties.all { (k, v) -> f.appProperties?.get(k) == v } }
        override fun download(id: String) = contents.getValue(id)
        override fun create(name: String, properties: Map<String, String>, data: ByteArray) =
            DriveFile(UUID.randomUUID().toString(), name, properties).also { files += it; contents[it.id] = data }
        override fun delete(id: String) { files.removeAll { it.id == id } }
    }

    private fun sync(on: FinovaDatabase, device: String, folder: Folder) {
        val store = RoomSyncStore(on, "me", ZoneId.of("America/Sao_Paulo"))
        val clock = HybridLogicalClockGenerator(device)
        store.currentLocalClock()?.let(clock::observe)
        assertEquals(SyncRunStatus.Ok, SyncSession(store, DriveSyncCloud(folder, "me", device), clock).run().status)
    }

    private fun held(on: FinovaDatabase): Triple<String, String, Int>? =
        on.openHelper.writableDatabase.query("SELECT value, typeof(value), is_deleted FROM SyncSettings WHERE uuid = ?", arrayOf(uuid)).use {
            if (it.moveToFirst()) Triple(it.getString(0), it.getString(1), it.getInt(2)) else null
        }

    @Test fun aSettingThisAppDoesNotKnowIsKeptAndSentOn() = runBlocking {
        val newer = db
        val this33 = database("bbbbbbbb")
        val folder = Folder()
        newer.openHelper.writableDatabase.execSQL("INSERT INTO SyncSettings (uuid, name, value) VALUES (?, 'view', ?)", arrayOf(uuid, text))
        sync(newer, "aaaaaaaa", folder); sync(this33, "bbbbbbbb", folder)
        assertEquals(Triple(text, "text", 0), held(this33))

        // An edit here of a setting it knows leaves the row alone.
        SyncedSettings.recordText(this33.openHelper.writableDatabase, SyncedSettings.MAIN_ACCOUNT_NAME, "Itau")
        sync(this33, "bbbbbbbb", folder); sync(newer, "aaaaaaaa", folder)
        assertEquals(Triple(text, "text", 0), held(newer))

        // The data moves to an empty place: this phone carries the row there, and a new phone gets it.
        val moved = Folder()
        val clock = HybridLogicalClockGenerator("bbbbbbbb")
        val store = RoomSyncStore(this33, "me", ZoneId.of("America/Sao_Paulo"))
        store.currentLocalClock()?.let(clock::observe)
        store.restampAll(clock::next)
        val third = database("cccccccc")
        sync(this33, "bbbbbbbb", moved); sync(third, "cccccccc", moved)
        assertEquals(Triple(text, "text", 0), held(third))

        // Deleting it travels too.
        third.openHelper.writableDatabase.execSQL("UPDATE SyncSettings SET is_deleted = 1 WHERE uuid = ?", arrayOf(uuid))
        sync(third, "cccccccc", moved); sync(this33, "bbbbbbbb", moved)
        assertEquals(1, held(this33)?.third)
    }
}
