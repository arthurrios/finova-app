package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Deleting the Nituva account deletes its Drive copy: only this login's own space, never another
 * login's or a group's, and a failure is reported, never hidden. Fake folder only, no real account.
 */
class DriveAccountEraserTest {
    private val me = "uid-me"
    private val other = "uid-other"

    private fun seeded(folder: DriveApi = FakeDriveFolder()): DriveApi {
        folder.create("$me.owner.json", mapOf("space" to me, "kind" to "owner", "account" to me), ByteArray(0))
        for (seq in 1..3) {
            folder.create("$me.d1.changes.$seq.jsonl", mapOf("space" to me, "kind" to "changes", "device" to "d1", "seq" to "$seq"), ByteArray(0))
        }
        folder.create("$other.owner.json", mapOf("space" to other, "kind" to "owner", "account" to other), ByteArray(0))
        folder.create("$other.d2.changes.1.jsonl", mapOf("space" to other, "kind" to "changes", "device" to "d2", "seq" to "1"), ByteArray(0))
        folder.create("group.changes.1.jsonl", mapOf("space" to "group-x", "kind" to "changes", "device" to "d1", "seq" to "1"), ByteArray(0))
        return folder
    }

    /** Fails the first [failures] deletes, like a dropped connection. */
    private class FlakyFolder(var failures: Int) : DriveApi {
        val inner = FakeDriveFolder()
        override fun list(properties: Map<String, String>) = inner.list(properties)
        override fun download(id: String) = inner.download(id)
        override fun create(name: String, properties: Map<String, String>, data: ByteArray) = inner.create(name, properties, data)
        override fun delete(id: String) {
            if (failures > 0) { failures -= 1; throw java.io.IOException("offline") }
            inner.delete(id)
        }
    }

    @Test
    fun deletesOnlyMyOwnSpace() {
        val folder = seeded()
        val outcome = DriveAccountEraser.erase(folder, me, connected = true, used = true)
        assertEquals(DriveAccountEraser.Outcome.Erased, outcome)
        assertTrue(folder.list(mapOf("space" to me)).isEmpty())
        assertEquals(2, folder.list(mapOf("space" to other)).size)
        assertEquals(1, folder.list(mapOf("space" to "group-x")).size)
    }

    @Test
    fun anotherOwnerIsNeverDeleted() {
        val folder = FakeDriveFolder()
        folder.create("x.owner.json", mapOf("space" to me, "kind" to "owner", "account" to other), ByteArray(0))
        val outcome = DriveAccountEraser.erase(folder, me, connected = true, used = true)
        assertEquals(DriveAccountEraser.Outcome.Failed(DriveAccountEraser.Problem.OtherAccount), outcome)
        assertEquals(1, folder.files.size)
    }

    @Test
    fun notConnectedFailsWhenUsedAndIsSkippedWhenNot() {
        val folder = seeded()
        assertEquals(
            DriveAccountEraser.Outcome.Failed(DriveAccountEraser.Problem.SignedOut),
            DriveAccountEraser.erase(folder, me, connected = false, used = true),
        )
        assertEquals(DriveAccountEraser.Outcome.Skipped, DriveAccountEraser.erase(folder, me, connected = false, used = false))
        assertEquals(4, folder.list(mapOf("space" to me)).size)
    }

    @Test
    fun revokedPermissionCountsAsSignedOut() {
        class Revoked : Exception()
        val folder = object : DriveApi by FakeDriveFolder() {
            override fun list(properties: Map<String, String>): List<DriveFile> = throw Revoked()
        }
        val outcome = DriveAccountEraser.erase(folder, me, connected = true, used = true, isSignedOut = { it is Revoked })
        assertTrue(outcome is DriveAccountEraser.Outcome.Failed && outcome.problem == DriveAccountEraser.Problem.SignedOut)
    }

    @Test
    fun offlineFailsThenRetryDeletesTheRest() {
        val folder = FlakyFolder(failures = 2)
        seeded(folder)
        val first = DriveAccountEraser.erase(folder, me, connected = true, used = true)
        assertTrue(first is DriveAccountEraser.Outcome.Failed && first.problem == DriveAccountEraser.Problem.Offline)
        assertTrue(folder.list(mapOf("space" to me)).isNotEmpty())

        assertEquals(DriveAccountEraser.Outcome.Erased, DriveAccountEraser.erase(folder, me, connected = true, used = true))
        assertTrue(folder.list(mapOf("space" to me)).isEmpty())
        assertEquals(2, folder.list(mapOf("space" to other)).size)
    }

    @Test
    fun emptySpaceCountsAsErased() {
        assertEquals(DriveAccountEraser.Outcome.Erased, DriveAccountEraser.erase(FakeDriveFolder(), me, connected = true, used = true))
    }
}

/** Other phones of a deleted account, and the marker the iPhone reads too. */
class DriveAccountDeletedMarkerTest {
    private val me = "uid-me"

    private fun change(id: String) = SyncChange(
        "transactions", id, mapOf("amount" to SyncValue.Int(5000)),
        mapOf("amount" to HybridLogicalClock.parse("0001765300000000-0003-a1b2c3d4")!!), 1,
    )

    /**
     * Phone A deletes the account. Phone B is still signed in and sends a pending row after the
     * delete, which rebuilds the space. B's next run finds the marker, removes the copy again and stops.
     */
    @Test
    fun anotherSignedInPhoneCannotBringTheCopyBack() {
        val folder = FakeDriveFolder()
        val phoneB = DriveSyncCloud(folder, me, "B", seqStore = MemoryDriveSeqStore())
        phoneB.claim(me)
        phoneB.push(listOf(change("t1")), "B")

        assertEquals(DriveAccountEraser.Outcome.Erased, DriveAccountEraser.erase(folder, me, connected = true, used = true))

        phoneB.claim(me)
        phoneB.push(listOf(change("t2")), "B")
        assertTrue(folder.list(mapOf("space" to me)).isNotEmpty())

        assertTrue(DriveAccountEraser.accountWasDeleted(folder, me))
        assertTrue(folder.list(mapOf("space" to me)).isEmpty())
        assertEquals(1, folder.list(mapOf("kind" to "deleted")).size)
    }

    @Test
    fun markerIsWrittenOnceAndHoldsNoUid() {
        val folder = FakeDriveFolder()
        DriveAccountEraser.erase(folder, me, connected = true, used = true)
        DriveAccountEraser.erase(folder, me, connected = true, used = true)
        val markers = folder.list(mapOf("kind" to "deleted"))
        assertEquals(1, markers.size)
        assertEquals(null, markers[0].appProperties?.get("space"))
        assertTrue(me !in markers[0].name)
    }

    /** Same tag as iOS `SyncCloudRecordFormat.zoneName(account:)`, so both apps read one marker. */
    @Test
    fun markerTagMatchesIos() {
        val tag = DriveAccountEraser.markerTag("abc")
        // sha256("abc") = ba7816bf8f01cfea…
        assertEquals("FinovaSync-ba7816bf8f01cfea", tag)
    }

    @Test
    fun anotherLoginIsNotStopped() {
        val folder = FakeDriveFolder()
        DriveAccountEraser.erase(folder, me, connected = true, used = true)
        assertTrue(!DriveAccountEraser.accountWasDeleted(folder, "uid-other"))
    }
}

/** The marker can not be written: the space is NOT deleted, and the failure is shown. */
class DriveAccountMarkerFailureTest {
    private val me = "uid-me"

    private class MarkerRefusingFolder : DriveApi {
        val inner = FakeDriveFolder()
        override fun list(properties: Map<String, String>) = inner.list(properties)
        override fun download(id: String) = inner.download(id)
        override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile {
            if (properties["kind"] == "deleted") throw DriveSyncException("insufficientPermissions", 403)
            return inner.create(name, properties, data)
        }
        override fun delete(id: String) = inner.delete(id)
    }

    @Test
    fun noMarkerMeansNoDelete() {
        val folder = MarkerRefusingFolder()
        folder.create("$me.owner.json", mapOf("space" to me, "kind" to "owner", "account" to me), ByteArray(0))
        folder.create("$me.d1.changes.1.jsonl", mapOf("space" to me, "kind" to "changes", "device" to "d1", "seq" to "1"), ByteArray(0))
        val outcome = DriveAccountEraser.erase(folder, me, connected = true, used = true)
        assertTrue(outcome is DriveAccountEraser.Outcome.Failed)
        assertEquals(2, folder.list(mapOf("space" to me)).size)
    }

    /** Drive not used for this login: a failure never blocks the account delete. */
    @Test
    fun unusedDriveNeverBlocks() {
        val outcome = DriveAccountEraser.erase(MarkerRefusingFolder(), me, connected = true, used = false)
        assertEquals(DriveAccountEraser.Outcome.Skipped, outcome)
    }
}
