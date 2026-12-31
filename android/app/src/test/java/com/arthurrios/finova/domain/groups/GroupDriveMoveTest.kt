package com.arthurrios.finova.domain.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A group of an older Drive folder moves to slot files (twins of the iOS `GroupCloudMoveTests`). The service tests run again too. */
class GroupDriveMoveTest : GroupDriveServiceTest() {
    private fun Phone.syncAll(mustChoose: MutableList<String> = mutableListOf()) =
        service.syncAll(account, { group, tag -> mustChoose += "${group.name} $tag" }) { zone, error -> throw AssertionError("${zone.groupId} failed", error) }
    private fun Phone.zone(group: String) = local.zone(group, account)!!
    private fun Phone.titles(group: String) = local.rows(group, "transactions").keys.mapNotNull { title(group, it) }.sorted()
    private fun Phone.bridges() = GroupMoveBridges(local, account).all()

    /** "Casa" in an older folder with Bruno and Carla; from now on Google makes slot files, and members must choose them. */
    private fun olderCasa(): Pair<String, String> {
        val (group, groceries) = casaWithMembers(bruno, carla)
        for (phone in listOf(ana, bruno, carla)) phone.syncAll()
        drive.slotGroups = true
        drive.picked = mutableSetOf()
        return group.id to groceries
    }
    private fun choose(phone: Phone, group: String) {
        assertTrue(runCatching { phone.service.chooseFiles(group, phone.account) }.exceptionOrNull() is DriveSlotException.NotAllPicked)
        drive.picked!! += phone.google.me
        phone.service.chooseFiles(group, phone.account)
    }

    @Test fun theOwnerMovesAndMembersFollowWithNothingLost() {
        val (group, groceries) = olderCasa()
        val older = folderOf(ana, group)
        assertTrue(ana.service.canUpdateSharing(group, ana.account))
        assertFalse(bruno.service.canUpdateSharing(group, bruno.account))

        ana.service.moveToSlotFiles(group, ana.account)
        assertTrue(ana.zone(group).isSlots)
        assertTrue("pre-group-move" in ana.backups)
        assertEquals("the older folder stays", 2, drive.folders.size)
        val place = DriveSlotPlace.parse(folderOf(ana, group))!!
        assertEquals("writer", drive.role("g-bruno", place.folder))
        assertTrue("the group was copied", drive.slots.getValue(place.slots[0]).versions.last().third.isNotEmpty())
        assertEquals(1 to 3, ana.service.moveProgress(group, ana.account))

        // Bruno's phone reads the note in the older folder. It tells him, and does not move by itself.
        val told = mutableListOf<String>()
        bruno.syncAll(told)
        assertEquals(1, told.size)
        assertTrue(bruno.service.mustChooseNewFiles(group, bruno.account))
        assertEquals(older, folderOf(bruno, group))
        choose(bruno, group)
        assertTrue(bruno.zone(group).isSlots)
        assertEquals("Groceries", bruno.title(group, groceries))

        // Bruno (new files) and Carla (older folder) see each other's rows through Ana's phone.
        val rent = bruno.addTransaction("Rent", group)
        bruno.syncAll()
        val water = carla.addTransaction("Water", group)
        carla.syncAll()
        ana.syncAll(); ana.syncAll()
        bruno.syncAll(); carla.syncAll()
        assertEquals("Water", bruno.title(group, water))
        assertEquals("Rent", carla.title(group, rent))
        assertEquals("Carla has not moved", 1, ana.bridges().size)

        choose(carla, group)
        ana.syncAll()
        assertTrue(ana.bridges().isEmpty())
        assertNull(ana.service.moveProgress(group, ana.account))
        assertFalse("nothing is deleted", drive.folders.getValue(older).trashed)
        for (phone in listOf(ana, bruno, carla)) assertEquals(listOf("Groceries", "Rent", "Water"), phone.titles(group))
    }

    @Test fun aMemberSendsBackNothingTheNewFilesHoldAndTheMoveIsNoNews() {
        val (group, _) = olderCasa()
        for (phone in listOf(ana, bruno, carla)) { phone.syncAll(); phone.syncAll(); phone.noticeSpy.sent.clear() }
        ana.service.moveToSlotFiles(group, ana.account)
        assertEquals("the copy makes no alert", emptyList<Any>(), ana.noticeSpy.sent)
        bruno.syncAll()
        // What "choose the files" does, step by step, to see what is sent.
        drive.picked!! += "g-bruno"
        val slots = GroupZoneTarget.drive(group, folderOf(ana, group), "g-ana")
        bruno.local.movePlace(slots, bruno.account, keepOlder = false)
        assertTrue("everything counts as not sent", bruno.local.syncStore(group, bruno.account).dirtyChanges().size > 3)
        val report = bruno.sync(group)
        assertEquals("only his own row, with the 'moved' note", 1, report.pushedChanges)
        assertEquals(emptyList<Any>(), bruno.noticeSpy.sent)
        assertEquals("all is sent", 0, bruno.local.syncStore(group, bruno.account).dirtyChanges().size)

        // A row Ana's phone only carries across is not her news; the next row she makes is.
        carla.addTransaction("Water", group)
        carla.syncAll()
        ana.syncAll()
        assertEquals(emptyList<Any>(), ana.noticeSpy.sent)
        ana.addTransaction("Bread", group)
        ana.syncAll()
        assertEquals(1, ana.noticeSpy.sent.size)
    }

    @Test fun aChangeNotSentYetGoesWithTheMember() {
        val (group, _) = olderCasa()
        ana.service.moveToSlotFiles(group, ana.account)
        bruno.syncAll()
        val rent = bruno.addTransaction("Rent", group) // offline, then he chooses the files
        choose(bruno, group)
        ana.syncAll()
        assertEquals("Rent", ana.title(group, rent))
        carla.syncAll()
        ana.syncAll(); carla.syncAll()
        assertEquals("Rent", carla.title(group, rent))
    }

    @Test fun aMoveThatStoppedHalfWayGoesOnAtTheNextSync() {
        val (group, _) = olderCasa()
        val older = ana.zone(group)
        ana.service.moveToSlotFiles(group, ana.account)
        // As if the app closed right after the note went out: still at the older folder, no bridge.
        GroupMoveBridges(ana.local, ana.account).end(group)
        ana.local.registerZone(older, ana.account)
        ana.syncAll()
        assertTrue(ana.zone(group).isSlots)
        assertEquals(1, ana.bridges().size)
        assertEquals("no second copy", 2, drive.folders.size)
    }

    @Test fun aFailedMoveLeavesTheGroupAsItWas() {
        val (group, _) = olderCasa()
        val older = ana.zone(group)
        drive.offline = true
        assertNotNull(runCatching { ana.service.moveToSlotFiles(group, ana.account) }.exceptionOrNull())
        drive.offline = false
        assertEquals(older, ana.zone(group))
        assertTrue(ana.bridges().isEmpty())
        ana.service.moveToSlotFiles(group, ana.account)
        assertTrue(ana.zone(group).isSlots)
    }

    @Test fun aMemberIsLetInLaterWhenSharingFailedAtTheMove() {
        val (group, _) = olderCasa()
        drive.sharingFails = true
        ana.service.moveToSlotFiles(group, ana.account)
        val place = DriveSlotPlace.folderId(folderOf(ana, group))
        assertNull(drive.role("g-bruno", place))
        drive.sharingFails = false
        ana.syncAll()
        assertEquals("writer", drive.role("g-bruno", place))
    }

    @Test fun onlyTheOwnerMovesAnOlderFolder() {
        val (group, _) = olderCasa()
        assertNotNull(runCatching { bruno.service.moveToSlotFiles(group, bruno.account) }.exceptionOrNull())
        assertEquals(1, drive.folders.size)
    }

    @Test fun aRemovedMemberLosesTheOlderFolderTooAndTheOthersStillReadIt() {
        val (group, _) = olderCasa()
        val older = folderOf(ana, group)
        ana.service.moveToSlotFiles(group, ana.account)
        ana.service.removeMember(group, bruno.account, ana.account)
        assertNull(drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group))))
        assertNull(drive.role("g-bruno", older))
        // Carla did not move yet. Rows closed with the new key still reach her.
        val rent = ana.addTransaction("Rent", group)
        ana.syncAll(); ana.syncAll()
        carla.syncAll()
        assertEquals("Rent", carla.title(group, rent))
    }

    @Test fun aNewPhoneOfTheOwnerFollowsThroughTheOlderFolder() {
        val (group, groceries) = olderCasa()
        val second = Phone("0000000d", ana.account, ana.google)
        second.keys.save(ana.keys.load(group)!!, group)
        ana.service.moveToSlotFiles(group, ana.account)
        second.service.adoptListedFolders(second.account)
        second.syncAll()
        assertEquals(folderOf(ana, group), folderOf(second, group))
        assertEquals("Groceries", second.title(group, groceries))
        val rent = second.addTransaction("Rent", group)
        second.syncAll()
        carla.syncAll()
        assertEquals("Rent", carla.title(group, rent))
        // The new phone did not send its empty "moved" note, or a new notice key, over the real ones.
        val before = listOf(GroupWire.MOVED_TO, GroupWire.NOTICE_KEY).map { ana.local.groupText(group, it) }
        assertTrue(before.all { it != null })
        ana.syncAll()
        assertEquals(before, listOf(GroupWire.MOVED_TO, GroupWire.NOTICE_KEY).map { ana.local.groupText(group, it) })
    }

    @Test fun theOlderFolderGoneNeverTakesTheGroupAway() {
        val (group, groceries) = olderCasa()
        val older = folderOf(ana, group)
        ana.service.moveToSlotFiles(group, ana.account)
        drive.folders.getValue(older).trashed = true
        ana.syncAll()
        assertEquals("Groceries", ana.title(group, groceries))
        assertTrue(ana.bridges().isEmpty())
        assertTrue(ana.local.removals.isEmpty())
    }

    @Test fun aRunFromAnOldListDoesNotPutTheOlderFolderBack() {
        val (group, _) = olderCasa()
        val older = ana.zone(group)
        ana.service.moveToSlotFiles(group, ana.account)
        ana.runner.run(older, ana.account)
        assertTrue(ana.zone(group).isSlots)
    }

    @Test fun deletingTheMovedGroupTrashesBothPlaces() {
        val (group, _) = olderCasa()
        ana.service.moveToSlotFiles(group, ana.account)
        ana.service.deleteGroup(group, ana.account)
        assertTrue(drive.folders.values.all { it.trashed })
        assertTrue(ana.bridges().isEmpty())
        carla.syncAll()
        assertNull(carla.local.load(group))
    }

    @Test fun aViewOnlyMemberMovesAndStillReads() {
        val (group, _) = olderCasa()
        ana.service.updatePermissions(group, carla.account, GroupPermissions.viewOnly, ana.account)
        carla.syncAll()
        ana.service.moveToSlotFiles(group, ana.account)
        assertEquals("reader", drive.role("g-carla", DriveSlotPlace.folderId(folderOf(ana, group))))
        carla.syncAll()
        choose(carla, group)
        val rent = ana.addTransaction("Rent", group)
        ana.syncAll()
        carla.syncAll()
        assertEquals("Rent", carla.title(group, rent))
    }
}
