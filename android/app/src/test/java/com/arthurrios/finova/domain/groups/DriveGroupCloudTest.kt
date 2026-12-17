package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.MemoryDriveSeqStore
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Drive group transport on a fake shared Drive (iOS `GroupDriveTests` transport parts). */
class DriveGroupCloudTest {
    private val drive = FakeSharedDrive().apply { emails += mapOf("bruno@gmail.com" to "g-bruno", "carla@gmail.com" to "g-carla") }
    private val ana = FakeDriveUser(drive, "g-ana")
    private val bruno = FakeDriveUser(drive, "g-bruno")
    private val carla = FakeDriveUser(drive, "g-carla")
    private val groupId = "group-1"
    private val folder = ana.createFolder("Nituva – Casa", groupId)
    private val anaKeys = MemoryGroupKeyStore().apply { save(GroupKeyChain(GroupDriveCrypto.newKey()), groupId) }
    private val brunoKeys = MemoryGroupKeyStore().apply { save(anaKeys.load(groupId)!!, groupId) }

    private fun change(id: String, title: String) = SyncChange(
        "transactions", id, mapOf("title" to SyncValue.Text(title)),
        mapOf("title" to HybridLogicalClock.parse("0001765000000000-0000-0000000a")!!),
    )

    private fun cloud(user: FakeDriveUser, keys: GroupKeyStore, device: String, owner: String? = "g-ana") =
        DriveGroupCloud(GroupZoneTarget.drive(groupId, folder, if (user.me == owner) null else owner), user, keys, device, MemoryDriveSeqStore())

    @Test fun theTargetKeepsFolderAndOwnerInTheIosForm() {
        val mine = GroupZoneTarget.drive("g1", "f1", null)
        assertEquals("drive|f1|__defaultOwner__", mine.zoneOwner)
        assertTrue(mine.isDrive)
        assertTrue(mine.ownedHere)
        assertEquals("f1", mine.driveFolderId)
        val theirs = GroupZoneTarget.drive("g1", "f1", "g-ana")
        assertFalse(theirs.ownedHere)
        assertEquals("g-ana", theirs.cloudOwner)
        val iCloud = GroupZoneTarget("g2", "_owner")
        assertFalse(iCloud.isDrive)
        assertNull(iCloud.driveFolderId)
        assertEquals("_owner", iCloud.cloudOwner)
    }

    @Test fun filesAreSealedAndEachChangeCarriesItsFileOwner() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        cloud(ana, anaKeys, "0000000a").push(listOf(change("t-1", "Groceries")), "0000000a")
        cloud(bruno, brunoKeys, "0000000b").push(listOf(change("t-2", "Rent")), "0000000b")

        for (stored in drive.files.values) {
            assertNotNull(GroupDriveCrypto.epoch(stored.data))
            val text = String(stored.data, Charsets.ISO_8859_1)
            assertFalse(text.contains("Groceries") || text.contains("Rent"))
        }
        val pulled = cloud(ana, anaKeys, "0000000a").pull(null, 100).changes.associateBy { it.id }
        assertEquals("g-ana", pulled.getValue("t-1").savedBy)
        assertEquals("g-bruno", pulled.getValue("t-2").savedBy)
        assertEquals(SyncValue.Text("Rent"), pulled.getValue("t-2").values["title"])
    }

    @Test fun aGoneFolderMarksTheZoneDeletedAndANetworkErrorDoesNot() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        val bruno = cloud(bruno, brunoKeys, "0000000b")
        drive.offline = true
        assertTrue(runCatching { bruno.pull(null, 100) }.exceptionOrNull() is DriveSyncException)
        assertFalse("a network error is never \"gone\"", bruno.zoneWasDeleted)
        drive.offline = false

        ana.removePermission(folder, "g-bruno")
        val page = bruno.pull("{\"0000000a\":3}", 100)
        assertTrue(bruno.zoneWasDeleted)
        assertTrue(page.changes.isEmpty())
        assertEquals("the read position stays", "{\"0000000a\":3}", page.nextToken)
        bruno.push(listOf(change("t-9", "late")), "0000000b")
        assertTrue("nothing is sent to a gone folder", drive.files.isEmpty())
        bruno.clearFlags()
        assertFalse(bruno.zoneWasDeleted)
    }

    @Test fun aTrashedFolderIsGoneToo() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        ana.trashFolder(folder)
        val bruno = cloud(bruno, brunoKeys, "0000000b")
        bruno.pull(null, 100)
        assertTrue(bruno.zoneWasDeleted)
    }

    @Test fun afterAKeyChangeOldMembersReadTheNewKeyAndALateJoinerReadsOldFiles() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        cloud(ana, anaKeys, "0000000a").push(listOf(change("t-1", "Before")), "0000000a")
        val target = GroupZoneTarget.drive(groupId, folder, null)
        val rotated = DriveGroupCloud.rotateKey(target, ana, anaKeys)
        assertEquals(1, rotated.current)
        val keyFile = drive.files.values.single { it.file.appProperties?.get("kind") == "key" }.file
        assertEquals("group-$groupId.key.000001.json", keyFile.name)
        assertEquals("1", keyFile.appProperties?.get("epoch"))
        cloud(ana, anaKeys, "0000000a").push(listOf(change("t-2", "After")), "0000000a")
        assertEquals(1, GroupDriveCrypto.epoch(drive.files.values.last().data))

        val pulled = cloud(bruno, brunoKeys, "0000000b").pull(null, 100).changes.map { it.id }
        assertEquals(listOf("t-1", "t-2"), pulled)
        assertEquals(1, brunoKeys.load(groupId)?.current)

        ana.share(folder, "carla@gmail.com", DriveShareRole.WRITER)
        val carlaKeys = MemoryGroupKeyStore().apply { save(GroupKeyChain(rotated.keys.getValue(1), 1), groupId) }
        assertEquals(listOf("t-1", "t-2"), cloud(carla, carlaKeys, "0000000c").pull(null, 100).changes.map { it.id })
        assertEquals(anaKeys.load(groupId), carlaKeys.load(groupId))
    }

    @Test fun aKeyFileNotWrittenByTheFolderOwnerIsIgnored() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        ana.share(folder, "carla@gmail.com", DriveShareRole.WRITER)
        // Bruno writes a key file of his own: epoch 1 with a key he chose.
        val forged = brunoKeys.load(groupId)!!.adding(GroupDriveCrypto.newKey(), 1)
        bruno.files(folder).create(
            "group-$groupId.key.000001.json",
            mapOf("space" to "group-$groupId", "kind" to DriveGroupCloud.KEY_KIND, "epoch" to "1"),
            GroupDriveCrypto.keyFile(forged, 1, groupId),
        )
        val carlaKeys = MemoryGroupKeyStore().apply { save(anaKeys.load(groupId)!!, groupId) }
        cloud(carla, carlaKeys, "0000000c").pull(null, 100)
        assertEquals("only the owner's key files count", 0, carlaKeys.load(groupId)?.current)
    }

    @Test fun aReaderCanReadButGoogleRefusesItsFiles() {
        ana.share(folder, "carla@gmail.com", DriveShareRole.READER)
        cloud(ana, anaKeys, "0000000a").push(listOf(change("t-1", "Groceries")), "0000000a")
        val carlaKeys = MemoryGroupKeyStore().apply { save(anaKeys.load(groupId)!!, groupId) }
        val carla = cloud(carla, carlaKeys, "0000000c")
        assertEquals(listOf("t-1"), carla.pull(null, 100).changes.map { it.id })
        assertEquals(403, (runCatching { carla.push(listOf(change("t-2", "No")), "0000000c") }.exceptionOrNull() as DriveSyncException).code)
    }

    @Test fun withoutTheKeyNothingIsSentOrRead() {
        ana.share(folder, "bruno@gmail.com", DriveShareRole.WRITER)
        cloud(ana, anaKeys, "0000000a").push(listOf(change("t-1", "Groceries")), "0000000a")
        val empty = MemoryGroupKeyStore()
        val bruno = cloud(bruno, empty, "0000000b")
        assertTrue(runCatching { bruno.pull(null, 100) }.exceptionOrNull() is GroupDriveCryptoException.MissingKey)
        assertTrue(runCatching { bruno.push(listOf(change("t-2", "x")), "0000000b") }.exceptionOrNull() is GroupDriveCryptoException.MissingKey)
    }

    @Test fun personalFilesWithNoOwnerKeepNoSavedBy() {
        val folder = com.arthurrios.finova.domain.sync.FakeDriveFolder()
        val personal = DriveSyncCloud(folder, "acct", "0000000a")
        personal.push(listOf(change("t-1", "x")), "0000000a")
        assertNull(personal.pull(null, 10).changes.single().savedBy)
    }
}
