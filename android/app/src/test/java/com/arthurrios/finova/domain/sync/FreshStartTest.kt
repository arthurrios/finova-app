package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.UUID

/**
 * "Start the cloud fresh from this device" and the join question on a fake Drive folder: two
 * devices, the real merge core and the gate the controller runs before each run (iOS
 * `FreshStartTests` and the join cases of `SyncSessionTests`).
 */
class FreshStartTest {
    private val account = "sync_test"
    private val folder = FakeDriveFolder()
    private var now = 1_765_300_000_000L

    private inner class Device(val id: String) {
        val store = InMemorySyncStore(account, firstPullDone = false, pullToken = null).also { it.asksToJoin = true }
        val cloud = DriveSyncCloud(folder, account, id, null, MemoryDriveSeqStore())
        val clock = HybridLogicalClockGenerator(id) { now }
        var last = SyncRunReport()

        /** What the controller does for one run. */
        fun run(): FreshStart.Gate {
            now += 10
            val gate = FreshStart.gate(cloud.readGeneration(), store, id)
            if (gate == FreshStart.Gate.Wait) return gate
            val copy = (gate as? FreshStart.Gate.TakeCopy)?.generation
            if (copy == null) FreshStart.finishWipe(cloud, store)
            last = SyncSession(store, cloud, clock).run(SyncRunOptions(freshCopy = copy))
            if (last.status == SyncRunStatus.Ok) FreshStart.markReadyIfComplete(cloud, store, id)
            return gate
        }

        fun startFresh(id: String = UUID.randomUUID().toString()) = FreshStart.start(cloud, store, SyncSpaceGeneration(id, this.id, ready = false))

        fun add(title: String) {
            now += 1
            store.write(SyncRowKey("transactions", "T-$title"), mapOf("title" to SyncValue.Text(title)), clock.next())
        }

        val titles get() = store.rows.values.filter { !it.isDeleted }.mapNotNull { (it.values["title"] as? SyncValue.Text)?.value }.sorted()
    }

    private val a = Device("0000000a")
    private val b = Device("0000000b")

    private fun bothSynced() {
        a.add("Good")
        a.run()
        b.run()
        assertEquals(listOf("Good"), b.titles)
    }

    @Test fun `the other device takes the fresh copy and the wrong row is gone`() {
        bothSynced()
        b.add("Wrong")
        b.run()

        a.startFresh()
        assertEquals("a has not sent its copy yet", FreshStart.Gate.Wait, b.run())
        assertEquals("waiting drops nothing", listOf("Good", "Wrong"), b.titles)
        a.run()
        assertEquals(true, a.cloud.readGeneration()?.ready)

        assertTrue(b.run() is FreshStart.Gate.TakeCopy)
        assertEquals(listOf("Good"), b.titles)
        assertTrue("pre-fresh-cloud" in b.store.automaticBackups)
        a.run()
        assertEquals("the wrong row never came back", listOf("Good"), a.titles)
        assertEquals("taken once", FreshStart.Gate.Proceed, b.run())
    }

    @Test fun `a lost connection while taking the copy leaves the device as it was`() {
        bothSynced()
        b.add("Mine")
        b.run()
        a.startFresh()
        a.run()

        folder.failDownloadNumber = folder.downloads + 1
        try { b.run(); fail("the download must fail") } catch (_: DriveSyncException) {}
        assertEquals(listOf("Good", "Mine"), b.titles)
        assertFalse("pre-fresh-cloud" in b.store.automaticBackups)

        folder.failDownloadNumber = null
        assertTrue(b.run() is FreshStart.Gate.TakeCopy)
        assertEquals(listOf("Good"), b.titles)
    }

    @Test fun `an app that stops in the middle of the delete goes on with it`() {
        bothSynced()
        b.add("Wrong")
        b.run()
        // The marker is written, then the app stops: nothing else happened.
        a.cloud.writeGeneration(SyncSpaceGeneration("g-1", a.id, ready = false))
        assertEquals(FreshStart.Gate.Wait, b.run())

        assertEquals(FreshStart.Gate.Proceed, a.run())
        assertEquals("the old files were not read back", listOf("Good"), a.titles)
        assertEquals(true, a.cloud.readGeneration()?.ready)
        b.run()
        assertEquals(listOf("Good"), b.titles)
    }

    @Test fun `a stuck fresh start is ended by another one`() {
        a.add("From A")
        a.run()
        b.run()
        b.add("From B")
        b.run()

        a.startFresh() // never sends its copy
        assertEquals(FreshStart.Gate.Wait, b.run())
        b.startFresh()
        assertEquals(FreshStart.Gate.Proceed, b.run())
        assertEquals(true, b.cloud.readGeneration()?.ready)

        assertTrue(a.run() is FreshStart.Gate.TakeCopy)
        assertFalse(a.store.freshUploadPending)
        assertEquals(listOf("From A", "From B"), a.titles)
        assertEquals(b.store.knownGeneration, a.cloud.readGeneration()?.id)
    }

    @Test fun `a new device joins a fresh space normally`() {
        a.add("Good")
        a.run()
        a.startFresh()
        a.run()
        assertEquals(FreshStart.Gate.Proceed, b.run())
        assertEquals(listOf("Good"), b.titles)
        assertFalse("pre-fresh-cloud" in b.store.automaticBackups)
    }

    @Test fun `the owner and plus files stay and file numbers start again`() {
        bothSynced()
        a.cloud.writePlusRecord(now)
        a.startFresh()
        assertEquals(setOf("owner", "plus", "generation"), folder.files.mapNotNull { it.appProperties?.get("kind") }.toSet())
        a.run()
        assertEquals(listOf("1"), folder.files.filter { it.appProperties?.get("kind") == "changes" }.map { it.appProperties?.get("seq") })
    }

    // The join question

    @Test fun `a device with data is asked first and nothing moves`() {
        a.add("Cloud")
        a.run()
        b.add("Mine")
        val files = folder.files.size
        b.run()
        assertEquals(SyncRunStatus.NeedsJoinChoice, b.last.status)
        assertEquals(listOf("Mine"), b.titles)
        assertEquals(files, folder.files.size)
        assertNull(b.store.pullToken)
    }

    @Test fun `use the cloud's data removes this device's rows and sends none`() {
        a.add("Cloud")
        a.run()
        b.add("Mine")
        b.run()
        b.store.setJoinChoice(SyncJoinChoice.UseCloud)
        b.run()
        assertEquals(listOf("Cloud"), b.titles)
        assertEquals(listOf("pre-use-cloud"), b.store.automaticBackups)
        assertEquals(SyncJoinChoice.Done, b.store.joinChoice)
        a.run()
        assertEquals(listOf("Cloud"), a.titles)
    }

    @Test fun `add my data merges both`() {
        a.add("Cloud")
        a.run()
        b.add("Mine")
        b.run()
        b.store.setJoinChoice(SyncJoinChoice.AddMine)
        b.run()
        a.run()
        assertEquals(listOf("Cloud", "Mine"), b.titles)
        assertEquals(listOf("Cloud", "Mine"), a.titles)
    }

    @Test fun `an empty cloud asks nothing and never empties the device`() {
        b.add("Mine")
        b.store.setJoinChoice(SyncJoinChoice.UseCloud)
        b.run()
        assertEquals(SyncRunStatus.Ok, b.last.status)
        assertEquals(listOf("Mine"), b.titles)
        assertEquals(SyncJoinChoice.Done, b.store.joinChoice)
    }

    @Test fun `a first download that stopped half saved is not asked about its own rows`() {
        repeat(3) { a.add("R$it") }
        a.run()
        SyncSession(b.store, b.cloud, b.clock, pageSize = 1).run(SyncRunOptions(stopAfterPages = 1))
        b.run()
        assertEquals(SyncRunStatus.Ok, b.last.status)
        assertEquals(3, b.titles.size)
    }
}
