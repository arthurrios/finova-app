package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.FakeDriveFolder
import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GroupWebAccessTest {
    private val group = "11111111-2222-4333-8444-555555555555"
    private val folder = FakeDriveFolder()
    private val keys = MemoryGroupKeyStore().apply { save(GroupKeyChain(ByteArray(32) { -1 }), group) }
    private val target = GroupZoneTarget.drive(group, "slots:FOLDER,SLOT1", "1001")
    private fun access(files: () -> DriveApi? = { folder }) = GroupWebAccess({ "Casa" }, keys, files = files)
    private fun files() = folder.list(mapOf("space" to "me", "kind" to "group-access", "group" to group))

    @Test fun `one record with the place, the owner and the keys, written again only when it changed`() {
        val access = access()
        access.publish(target, "me", "2002")
        val first = files().single()
        val record = SyncJson.parse(String(folder.download(first.id))) as Map<*, *>
        assertEquals(setOf("v", "group", "name", "place", "owner", "keys", "current"), record.keys)
        assertEquals("slots:FOLDER,SLOT1", record["place"])
        assertEquals("1001", record["owner"])
        // Another phone of the same person sees the same one.
        access().publish(target, "me", "2002")
        assertEquals(first.id, files().single().id)
        keys.save(keys.load(group)!!.adding(ByteArray(32) { 1 }, 1), group)
        access.publish(target, "me", "2002")
        assertTrue(files().single().id != first.id)
        access.remove(group, "me")
        assertEquals(0, files().size)
    }

    @Test fun `the bytes are the ones Swift writes`() {
        val text = String(GroupWebAccess.record("g", "Casa", "slots:A", "1", GroupKeyChain(ByteArray(3) { -1 })))
        assertEquals("""{"current":0,"group":"g","keys":{"0":"\/\/\/\/"},"name":"Casa","owner":"1","place":"slots:A","v":1}""", text)
    }

    @Test fun `nothing when Personal is not in Google Drive`() {
        access { null }.publish(target, "me", "2002")
        assertEquals(0, files().size)
    }
}
