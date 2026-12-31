package com.arthurrios.finova.data.sync

import com.arthurrios.finova.data.groups.DriveSlotAccess
import com.arthurrios.finova.domain.groups.DriveGroupFolder
import com.arthurrios.finova.domain.groups.DriveGroupInvite
import com.arthurrios.finova.domain.groups.DriveShareRole
import com.arthurrios.finova.domain.groups.DriveSlotContent
import com.arthurrios.finova.domain.groups.DriveSlotEntry
import com.arthurrios.finova.domain.groups.DriveSlotException
import com.arthurrios.finova.domain.groups.DriveSlotFileJournal
import com.arthurrios.finova.domain.groups.DriveSlotPlace
import com.arthurrios.finova.domain.groups.SlotDriveFolder
import com.arthurrios.finova.domain.sync.DriveSyncException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

/** Groups made of slot files, through the real web calls (twins of the iOS slot tests). */
class DriveSlotGroupTest {
    private val google = FakeGoogleDrive().apply { for (n in listOf("ana", "bruno", "carla", "p1", "p2", "p3", "p4", "p5")) emails["$n@gmail.com"] = "g-$n" }
    private val ana = google.backend("g-ana")
    private val brunoAccess = DriveSlotAccess(MemoryStrings())
    private val bruno = google.backend("g-bruno", brunoAccess)
    private val changes = mapOf("kind" to "changes")

    private fun error(work: () -> Unit): Throwable? = runCatching(work).exceptionOrNull()
    private fun texts(files: com.arthurrios.finova.domain.sync.DriveApi) =
        files.list(changes).map { String(files.download(it.id)) to it.ownerId }.sortedBy { it.first }

    /** Ana's group with Bruno, who picked every file. */
    private fun shared(): String {
        val place = ana.createFolder("Nituva – Casa", "g1")
        ana.share(place, "bruno@gmail.com", DriveShareRole.WRITER)
        google.pick("g-bruno", DriveSlotPlace.parse(place)!!.slots)
        assertEquals("g-ana", bruno.folderOwner(place))
        return place
    }

    @Test fun theOwnerMakesSixFilesAndTheFirstIsTheirs() {
        val place = DriveSlotPlace.parse(ana.createFolder("Nituva – Casa", "g1"))!!
        assertEquals(6, place.slots.size)
        assertEquals(listOf("g-ana", "", "", "", "", ""), place.slots.map { google.items[it]!!.properties["person"] })
        assertTrue(place.slots.all { google.items[it]!!.parent == place.folder })
        assertEquals("g-ana", ana.folderOwner(place.text))
        assertEquals("the owner's second phone finds the group", listOf(DriveGroupFolder(place.text, "g1", "g-ana")), ana.groupFolders())
    }

    @Test fun aHalfMadeGroupIsNeverFoundAndNotTakenForAnOlderOne() {
        val place = DriveSlotPlace.parse(ana.createFolder("Nituva – Casa", "g1"))!!
        google.items[place.slots[2]]!!.trashed = true
        assertEquals(emptyList<DriveGroupFolder>(), ana.groupFolders())
        place.slots.forEach { google.items[it]!!.trashed = true }
        assertEquals("the search does not show the files yet", emptyList<DriveGroupFolder>(), ana.groupFolders())
    }

    @Test fun aMemberMustPickAndThenReadsAndWrites() {
        val place = ana.createFolder("Nituva – Casa", "g1")
        ana.files(place).create("a", changes, "from ana".toByteArray())
        ana.share(place, "bruno@gmail.com", DriveShareRole.WRITER)
        val slots = DriveSlotPlace.parse(place)!!.slots

        assertTrue(error { bruno.folderOwner(place) } is DriveSlotException.NotAllPicked)
        assertEquals(slots, bruno.filesToPick(place))
        google.pick("g-bruno", slots.take(4))
        assertTrue("part of the files", error { bruno.folderOwner(place) } is DriveSlotException.NotAllPicked)
        assertEquals("only the missing ones", slots.drop(4), bruno.filesToPick(place))
        assertTrue(brunoAccess.needsPick(DriveSlotPlace.folderId(place)))
        google.pick("g-bruno", slots)
        assertEquals("g-ana", bruno.folderOwner(place))
        assertFalse(brunoAccess.needsPick(DriveSlotPlace.folderId(place)))

        bruno.files(place).create("b", changes, "from bruno".toByteArray())
        val both = listOf("from ana" to "g-ana", "from bruno" to "g-bruno")
        assertEquals(both, texts(ana.files(place)))
        assertEquals(both, texts(bruno.files(place)))
    }

    @Test fun removedMeansGoneButAccessTakenBackMeansPickAgain() {
        val place = shared()
        brunoAccess.accessTakenBack() // Bruno removed Nituva in the Google Account, then connected again
        google.picked.clear()
        assertTrue(error { bruno.folderOwner(place) } is DriveSlotException.NotAllPicked)
        google.pick("g-bruno", DriveSlotPlace.parse(place)!!.slots)
        assertEquals("g-ana", bruno.folderOwner(place))
        ana.removePermission(place, "g-bruno")
        assertNull("removed by the owner: gone", bruno.folderOwner(place))
        google.offline = true
        assertEquals(503, (error { bruno.folderOwner(place) } as DriveSyncException).code)
    }

    @Test fun anOlderGroupIsNeverGoneForALoginWithoutTheWholeDrive() {
        assertTrue(error { bruno.folderOwner("old-folder") } is DriveSlotException.OldGroup)
        assertNull(google.backend("g-bruno", fullDrive = { true }).folderOwner("old-folder"))
    }

    @Test fun anOlderWholeDriveLoginPicksTooButNotTheOwner() {
        val place = shared()
        val older = google.backend("g-bruno", DriveSlotAccess(MemoryStrings()), fullDrive = { true })
        assertTrue(error { older.folderOwner(place) } is DriveSlotException.NotAllPicked)
        assertEquals(6, older.filesToPick(place).size)
        older.notePicked(place)
        assertEquals("g-ana", older.folderOwner(place))
        assertEquals(emptyList<String>(), older.filesToPick(place))
        assertEquals("g-ana", google.backend("g-ana", DriveSlotAccess(MemoryStrings()), fullDrive = { true }).folderOwner(place))
    }

    @Test fun viewOnlyReadsAndCanNotWrite() {
        val place = shared()
        ana.files(place).create("a", changes, "x".toByteArray())
        ana.setRole(place, "g-bruno", DriveShareRole.READER)
        assertEquals(1, bruno.files(place).list(changes).size)
        assertEquals(403, (error { bruno.files(place).create("b", changes, ByteArray(1)) } as DriveSyncException).code)
    }

    @Test fun aSeventhPersonIsRefusedAndKeepsNoAccess() {
        val place = ana.createFolder("Nituva – Casa", "g1")
        for (n in 1..5) ana.share(place, "p$n@gmail.com", DriveShareRole.WRITER)
        ana.share(place, "p2@gmail.com", DriveShareRole.WRITER) // again: the same file
        assertTrue(error { ana.share(place, "bruno@gmail.com", DriveShareRole.WRITER) } is DriveSlotException.Full)
        assertEquals(6, ana.permissions(place).size)
        assertEquals(6, google.items.values.count { !it.folder })
    }

    @Test fun aPersonWhoReplacesAnotherGetsOneMoreFileAndNothingIsLost() {
        val place = shared()
        bruno.files(place).create("b", changes, "from bruno".toByteArray())
        for (n in 1..4) ana.share(place, "p$n@gmail.com", DriveShareRole.WRITER)
        val p1Access = DriveSlotAccess(MemoryStrings())
        val p1 = google.backend("g-p1", p1Access)
        google.pick("g-p1", DriveSlotPlace.parse(place)!!.slots)
        assertEquals("g-ana", p1.folderOwner(place))

        ana.removePermission(place, "g-bruno")
        ana.share(place, "carla@gmail.com", DriveShareRole.WRITER)
        val newer = ana.currentPlace(place)
        assertEquals("Carla's invite has 7 files", 7, DriveSlotPlace.parse(newer)!!.slots.size)
        val carla = google.backend("g-carla")
        google.pick("g-carla", carla.filesToPick(newer))
        carla.files(newer).create("c", changes, "from carla".toByteArray())
        val all = listOf("from bruno" to "g-bruno", "from carla" to "g-carla")
        assertEquals("a removed person's changes stay", all, texts(carla.files(newer)))
        assertEquals(all, texts(ana.files(place)))

        // P1 did not pick the new file yet: the rest goes on, and the group screen asks.
        assertEquals("g-ana", p1.folderOwner(place))
        assertEquals(listOf("from bruno" to "g-bruno"), texts(p1.files(place)))
        assertTrue(p1Access.needsPick(DriveSlotPlace.folderId(place)))
        val missing = p1.filesToPick(place)
        assertEquals(1, missing.size)
        google.pick("g-p1", missing)
        p1.notePicked(place)
        assertEquals(all, texts(p1.files(place)))
        assertFalse(p1Access.needsPick(DriveSlotPlace.folderId(place)))
    }

    @Test fun twoPhonesOfOnePersonNeverLoseAChange() {
        val place = shared()
        val second = google.backend("g-bruno")
        // The second phone read the file before the first one wrote: its write misses "one".
        val slot = DriveSlotPlace.parse(place)!!.slots[1]
        val before = google.items[slot]!!.versions.last()
        bruno.files(place).create("b1", changes, "one".toByteArray())
        val stale = DriveSlotContent.decode(before.data, slot).adding(listOf(DriveSlotEntry("e2", "b2", changes, "two".toByteArray())))
        google.items[slot]!!.versions += FakeGoogleDrive.Version("v-stale", "g-bruno", stale.encoded())
        assertEquals(listOf("two" to "g-bruno"), texts(ana.files(place)))
        assertTrue("the first phone puts its change back", (bruno.files(place) as SlotDriveFolder).repair())
        assertFalse((bruno.files(place) as SlotDriveFolder).repair())
        second.files(place).create("b3", changes, "three".toByteArray())
        assertEquals(listOf("one", "three", "two"), texts(ana.files(place)).map { it.first })
    }

    @Test fun aFileWrittenBySomeoneElseIsNotReadAndANewerFormatIsNeverOverwritten() {
        val place = shared()
        bruno.files(place).create("b", changes, "from bruno".toByteArray())
        val slot = google.items[DriveSlotPlace.parse(place)!!.slots[1]]!!
        slot.versions += FakeGoogleDrive.Version("v-evil", "g-ana", """{"version":1,"entries":[],"gone":[]}""".toByteArray())
        assertEquals(emptyList<Pair<String, String?>>(), texts(ana.files(place)))
        assertTrue((bruno.files(place) as SlotDriveFolder).repair())
        assertEquals(listOf("from bruno" to "g-bruno"), texts(ana.files(place)))
        slot.versions += FakeGoogleDrive.Version("v-new", "g-bruno", """{"version":2}""".toByteArray())
        val count = slot.versions.size
        assertTrue(error { bruno.files(place).create("b", changes, ByteArray(1)) } is DriveSlotException.NeedsNewerApp)
        assertEquals(count, slot.versions.size)
    }

    /** The exact text the iPhone writes (`SlotDriveFolderTests.testTheFileFormatIsTheAndroidOne`). */
    @Test fun theFileFormatIsTheIphoneOne() {
        val iphone = """{"entries":[{"data":"AQL\/","id":"e1","name":"n","properties":{"kind":"changes","seq":"1"}}],"gone":["e0"],"version":1}"""
        val content = DriveSlotContent.decode(iphone.toByteArray(), "s")
        assertEquals(setOf("e0"), content.gone)
        assertEquals(mapOf("kind" to "changes", "seq" to "1"), content.entries.single().properties)
        assertArrayEquals(byteArrayOf(1, 2, -1), content.entries.single().data)
        assertEquals(iphone.replace("\\/", "/"), String(content.encoded()).replace("\\/", "/"))
    }

    @Test fun theInviteCarriesTheFilesAndOlderAppsRefuseIt() {
        val place = DriveSlotPlace("f1", listOf("a", "b"))
        val invite = DriveGroupInvite("g", place.text, "o", 0, ByteArray(32) { 1 }, "Casa", "Ana")
        assertTrue(invite.fragment.startsWith("d2."))
        assertEquals(invite, DriveGroupInvite.parse(invite.url))
        assertNull(DriveGroupInvite.parse(invite.url.replace("#d2.", "#d1.")))
        assertTrue(invite.copy(folderId = "f1").fragment.startsWith("d1."))
        assertNotNull(DriveGroupInvite.parse(invite.copy(folderId = "f1").url))
    }

    @Test fun theJournalSurvivesARestart() {
        val root = Files.createTempDirectory("slots").toFile()
        try {
            DriveSlotFileJournal.named("a/b", root).save(listOf(DriveSlotEntry("1", "n", mapOf("k" to "v"), byteArrayOf(1))))
            assertEquals(listOf("1"), DriveSlotFileJournal.named("a/b", root).load().map { it.id })
            assertEquals(emptyList<DriveSlotEntry>(), DriveSlotFileJournal.named("other", root).load())
        } finally { root.deleteRecursively() }
    }
}
