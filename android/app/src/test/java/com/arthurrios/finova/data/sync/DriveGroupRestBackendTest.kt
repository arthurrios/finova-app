package com.arthurrios.finova.data.sync

import com.arthurrios.finova.domain.groups.DriveGroupFolder
import com.arthurrios.finova.domain.groups.DriveShareRole
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.FakeDriveFolder
import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URLDecoder

/** The Drive group web calls: the same requests as iOS `DriveGroupRESTBackend`, Google's answers read right. */
class DriveGroupRestBackendTest {
    private data class Call(val method: String, val url: String, val body: Map<*, *>?)

    private val calls = mutableListOf<Call>()
    private val answers = ArrayDeque<() -> String>()

    private val backend = DriveGroupRestBackend(
        send = { method, url, _, body ->
            calls += Call(method, URLDecoder.decode(url, "UTF-8"), body?.let { SyncJson.parse(String(it)) as Map<*, *> })
            answers.removeFirst()().toByteArray()
        },
        folderClient = { FakeDriveFolder() },
    )

    private fun answer(json: String) { answers += { json } }
    private fun fail(code: Int) { answers += { throw DriveSyncException("x", code) } }

    @Test fun theAccountIdIsAskedOnce() {
        answer("""{"user":{"permissionId":"g-ana"}}""")
        assertEquals("g-ana", backend.myPermissionId())
        assertEquals("g-ana", backend.myPermissionId())
        assertEquals(1, calls.size)
        assertEquals("https://www.googleapis.com/drive/v3/about?fields=user(permissionId)", calls[0].url)
    }

    @Test fun aFolderIsMadeWithTheGroupMarks() {
        answer("""{"id":"f1"}""")
        assertEquals("f1", backend.createFolder("Nituva – Casa", "g1"))
        val call = calls.single()
        assertEquals("POST", call.method)
        assertEquals("https://www.googleapis.com/drive/v3/files?fields=id", call.url)
        assertEquals("application/vnd.google-apps.folder", call.body?.get("mimeType"))
        assertEquals(mapOf("nituvaGroup" to "1", "groupId" to "g1"), call.body?.get("appProperties"))
        assertEquals("Nituva – Casa", call.body?.get("name"))
    }

    @Test fun theFolderOwnerIsNullOnlyWhenTheFolderIsGone() {
        answer("""{"id":"f1","trashed":false,"owners":[{"permissionId":"g-ana"}]}""")
        assertEquals("g-ana", backend.folderOwner("f1"))
        assertTrue(calls.last().url.endsWith("files/f1?fields=id,trashed,owners(permissionId)"))
        answer("""{"id":"f1","trashed":true,"owners":[{"permissionId":"g-ana"}]}""")
        assertNull(backend.folderOwner("f1"))
        fail(404)
        assertNull(backend.folderOwner("f1"))
        fail(503)
        assertEquals(503, (runCatching { backend.folderOwner("f1") }.exceptionOrNull() as DriveSyncException).code)
        fail(403)
        assertEquals(403, (runCatching { backend.folderOwner("f1") }.exceptionOrNull() as DriveSyncException).code)
    }

    @Test fun groupFoldersReadEveryPage() {
        answer("""{"nextPageToken":"p2","files":[{"id":"f1","appProperties":{"nituvaGroup":"1","groupId":"g1"},"owners":[{"permissionId":"g-ana"}]},{"id":"x"}]}""")
        answer("""{"files":[{"id":"f2","appProperties":{"groupId":"g2"}}]}""")
        assertEquals(listOf(DriveGroupFolder("f1", "g1", "g-ana"), DriveGroupFolder("f2", "g2", null)), backend.groupFolders())
        assertTrue(calls[0].url.contains("q=mimeType = 'application/vnd.google-apps.folder' and appProperties has { key='nituvaGroup' and value='1' } and trashed = false"))
        assertTrue(calls[0].url.contains("spaces=drive"))
        assertTrue(calls[1].url.contains("pageToken=p2"))
    }

    @Test fun sharingSendsNoGoogleMailAndRolesMatchIos() {
        answer("""{"id":"g-bruno"}""")
        assertEquals("g-bruno", backend.share("f1", "bruno@gmail.com", DriveShareRole.WRITER))
        val call = calls.single()
        assertTrue(call.url.endsWith("files/f1/permissions?sendNotificationEmail=false&fields=id"))
        assertEquals(mapOf("type" to "user", "role" to "writer", "emailAddress" to "bruno@gmail.com"), call.body)

        answer("""{}""")
        backend.setRole("f1", "g-bruno", DriveShareRole.READER)
        assertEquals("PATCH", calls.last().method)
        assertEquals(mapOf("role" to "reader"), calls.last().body)

        answer("""{"permissions":[{"id":"g-ana","role":"owner"},{"id":"g-bruno","role":"reader"},{"role":"x"}]}""")
        assertEquals(listOf("g-ana" to "owner", "g-bruno" to "reader"), backend.permissions("f1").map { it.id to it.role })
    }

    @Test fun removingAccessOrTheFolderTwiceIsFine() {
        answer("")
        backend.removePermission("f1", "g-bruno")
        assertEquals("DELETE", calls.last().method)
        fail(404)
        backend.removePermission("f1", "g-bruno")
        fail(403)
        assertTrue(runCatching { backend.removePermission("f1", "g-bruno") }.isFailure)

        answer("""{}""")
        backend.trashFolder("f1")
        assertEquals(mapOf("trashed" to true), calls.last().body)
        fail(404)
        backend.trashFolder("f1")
    }

    @Test fun aFolderFileListGivesTheOwner() {
        val client = DriveRestClient({ "t" }, folderId = "f1")
        val file = client.file(mapOf("id" to "a", "name" to "n", "owners" to listOf(mapOf("permissionId" to "g-ana"))))
        assertEquals("g-ana", file.ownerId)
        assertNull(client.file(mapOf("id" to "a")).ownerId)
    }
}
