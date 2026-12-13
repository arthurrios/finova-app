package com.arthurrios.finova.domain.sync

import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.FreeLimits
import com.arthurrios.finova.domain.purchases.PlanTier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Sync needs Nituva Plus (docs/subscription-plan.md 5f). The gate rules, and sync runs in memory: a
 * lapse keeps every row and sends nothing; a restore (first download) works without Plus; Plus coming
 * back sends what waited. Mirrors iOS SyncPlusGateTests.
 */
class SyncPlusGateTest {
    private val now = 1_800_000_000_000L

    private fun canSync(tier: PlanTier?, founder: Boolean = false, syncUntil: Long? = null) =
        EntitlementPolicy.canSync(EntitlementPolicy.State(tier, founder, true, syncUntil, FreeLimits(), now))

    // ---- Who may sync

    @Test fun freeCannotSync() {
        assertFalse(canSync(PlanTier.FREE))
        assertEquals(SyncPlusGate.Mode.PAUSED, SyncPlusGate.mode(canSync(PlanTier.FREE), firstPullDone = true))
    }

    @Test fun plusFamilyAndFoundersCanSync() {
        for (tier in listOf(PlanTier.PLUS, PlanTier.FAMILY_OWNER, PlanTier.FAMILY_MEMBER)) {
            assertEquals(tier.name, SyncPlusGate.Mode.FULL, SyncPlusGate.mode(canSync(tier), firstPullDone = true))
        }
        assertEquals(SyncPlusGate.Mode.FULL, SyncPlusGate.mode(canSync(PlanTier.FREE, founder = true), firstPullDone = true))
    }

    @Test fun aValidPlusUntilRecordCanSyncAndAnExpiredOneCannot() {
        assertEquals(SyncPlusGate.Mode.FULL, SyncPlusGate.mode(canSync(PlanTier.FREE, syncUntil = now + 60_000), true))
        assertEquals(SyncPlusGate.Mode.PAUSED, SyncPlusGate.mode(canSync(PlanTier.FREE, syncUntil = now), true))
    }

    @Test fun restoreIsNeverGated() {
        assertEquals(SyncPlusGate.Mode.RESTORE_ONLY, SyncPlusGate.mode(canSync = false, firstPullDone = false))
        assertEquals(SyncPlusGate.Mode.FULL, SyncPlusGate.mode(canSync = true, firstPullDone = false))
    }

    @Test fun debugTestLoginsKeepSyncingUnlessTheGateIsTurnedOn() {
        assertTrue(SyncPlusGate.allows(canSync = false, isDebugTestLogin = true, enforceInDebug = false))
        assertFalse(SyncPlusGate.allows(canSync = false, isDebugTestLogin = true, enforceInDebug = true))
        assertFalse(SyncPlusGate.allows(canSync = false, isDebugTestLogin = false, enforceInDebug = false))
        assertTrue(SyncPlusGate.allows(canSync = true, isDebugTestLogin = false, enforceInDebug = true))
    }

    @Test fun syncStartsAgainOnlyWhenPlusComesBack() {
        assertTrue(SyncPlusGate.resumes(before = false, after = true))
        assertFalse(SyncPlusGate.resumes(before = true, after = true))
        assertFalse(SyncPlusGate.resumes(before = true, after = false))
        assertFalse(SyncPlusGate.resumes(before = false, after = false))
    }

    // ---- Runs in memory

    private class Phone(id: String, account: String = "acct-plus") {
        val store = InMemorySyncStore(account, firstPullDone = false, pullToken = null)
        val clock = HybridLogicalClockGenerator(id)

        fun add(id: String, title: String) = store.write(SyncRowKey("transactions", id), mapOf("title" to SyncValue.Text(title)), clock.next())

        /** One run the way SyncController runs it: the gate picks the mode. null = paused, no run. */
        fun sync(cloud: SyncCloud, canSync: Boolean): SyncRunReport? {
            val mode = SyncPlusGate.mode(canSync, store.firstPullDone)
            if (mode == SyncPlusGate.Mode.PAUSED) return null
            return SyncSession(store, cloud, clock).run(SyncRunOptions(pullOnly = mode == SyncPlusGate.Mode.RESTORE_ONLY))
        }
    }

    @Test fun aLapseKeepsEveryRowSendsNothingAndPlusBackSendsWhatWaited() {
        val cloud = FakeSyncCloud()
        val phone = Phone("0000000a")
        phone.add("T1", "Rent")
        phone.add("T2", "Coffee")
        assertEquals(2, phone.sync(cloud, canSync = true)?.pushedChanges)
        val inCloud = cloud.rows.toMap()

        // Plus lapses. The user keeps editing.
        phone.add("T3", "Lunch")
        assertNull("paused: no run, no call to Drive", phone.sync(cloud, canSync = false))
        assertEquals("local data stays", 3, phone.store.rows.size)
        assertEquals("the Drive copy stays as it was: nothing sent, nothing deleted", inCloud, cloud.rows.toMap())
        assertTrue("the new row waits, marked unsent", phone.store.dirtyChanges().isNotEmpty())

        // Plus comes back: a normal run, pull first, then the waiting row goes.
        assertEquals(1, phone.sync(cloud, canSync = true)?.pushedChanges)
        assertTrue(phone.store.dirtyChanges().isEmpty())
        assertEquals(3, cloud.rows.size)
    }

    @Test fun aFreeUserOnANewPhoneRestoresTheDriveCopyAndSendsNothing() {
        val cloud = FakeSyncCloud()
        val old = Phone("0000000a")
        listOf("Rent", "Coffee", "Lunch").forEachIndexed { i, title -> old.add("T$i", title) }
        old.sync(cloud, canSync = true)
        val inCloud = cloud.rows.toMap()

        val fresh = Phone("0000000b")
        fresh.add("NEW", "Typed before the restore")
        val report = fresh.sync(cloud, canSync = false)
        assertNotNull("restore runs without Plus", report)
        assertEquals(3, report!!.pulledChanges)
        assertEquals("nothing is sent without Plus", 0, report.pushedChanges)
        assertTrue(fresh.store.firstPullDone)
        assertEquals("the Drive copy is here, and the phone's own row stays", 4, fresh.store.rows.size)
        assertEquals("Drive is not touched", inCloud, cloud.rows.toMap())

        // After the restore, the phone is paused like any Free phone.
        assertNull(fresh.sync(cloud, canSync = false))
    }

    // ---- "Plus until" record on Drive ([SyncPlusRecord])

    private val account = "acct-plus"
    private val day = 24L * 60 * 60 * 1000
    private fun plusFiles(folder: FakeDriveFolder) = folder.files.filter { it.appProperties?.get("kind") == "plus" }
    private fun drive(folder: FakeDriveFolder, device: String) = DriveSyncCloud(folder, account, device)

    @Test fun aPhoneWithPlusWritesTheRecord() {
        val folder = FakeDriveFolder()
        val end = now + 30 * day
        assertEquals(end, drive(folder, "android").refreshPlusRecord(end))
        val files = plusFiles(folder)
        assertEquals(1, files.size)
        assertEquals("android", files[0].appProperties?.get("device"))
        assertEquals(end, SyncPlusRecord.decode(files[0].appProperties?.get("until")))

        // Lifetime and Founders: a clear "no end".
        val founder = FakeDriveFolder()
        assertEquals(SyncPlusRecord.NO_END, drive(founder, "android").refreshPlusRecord(SyncPlusRecord.NO_END))
        assertEquals("never", plusFiles(founder)[0].appProperties?.get("until"))
    }

    @Test fun theRecordIsWrittenAgainOnlyWhenItChanges() {
        val folder = FakeDriveFolder()
        val cloud = drive(folder, "android")
        val end = now + 3 * day
        cloud.refreshPlusRecord(end)
        val first = plusFiles(folder).single().id
        cloud.refreshPlusRecord(end)
        cloud.refreshPlusRecord(end + 60 * 60 * 1000)
        assertEquals("same value (or Play's horizon moved an hour): not written", listOf(first), plusFiles(folder).map { it.id })
        cloud.refreshPlusRecord(end + 2 * day)
        assertEquals("renewed: one file, the old one replaced", 1, plusFiles(folder).size)
        assertTrue(plusFiles(folder).single().id != first)
        assertFalse(SyncPlusRecord.needsWrite(SyncPlusRecord.NO_END, SyncPlusRecord.NO_END))
        assertTrue("lifetime bought", SyncPlusRecord.needsWrite(end, SyncPlusRecord.NO_END))
    }

    @Test fun anotherDevicesRecordUnlocksSyncAndAnExpiredOneDoesNot() {
        val folder = FakeDriveFolder()
        drive(folder, "iphone").refreshPlusRecord(now + day)
        val seen = drive(folder, "android").refreshPlusRecord(null)
        assertTrue("a Free phone syncs on the other device's Plus", canSync(PlanTier.FREE, syncUntil = seen))
        assertTrue("a Free phone writes nothing", plusFiles(folder).all { it.appProperties?.get("device") == "iphone" })

        val old = FakeDriveFolder()
        drive(old, "iphone").refreshPlusRecord(now - 60_000)
        assertFalse(canSync(PlanTier.FREE, syncUntil = drive(old, "android").refreshPlusRecord(null)))
    }

    @Test fun aLapseKeepsTheRecordAndItIsNeverData() {
        val folder = FakeDriveFolder()
        val iphone = Phone("0000000a", account)
        val iphoneDrive = drive(folder, "0000000a")
        iphone.add("T1", "Rent")
        iphoneDrive.refreshPlusRecord(now + day)
        iphone.sync(iphoneDrive, canSync = true)

        // Plus lapses: nothing to write, nothing deleted. The date runs out on its own.
        iphoneDrive.refreshPlusRecord(null)
        assertEquals(1, plusFiles(folder).size)

        // The record never reaches the database: a new phone pulls the one transaction only.
        val fresh = Phone("0000000b", account)
        val report = fresh.sync(drive(folder, "0000000b"), canSync = false)!!
        assertEquals(1, fresh.store.rows.size)
        assertEquals(0, report.pushedChanges)
        assertEquals("sync never deletes the record", 1, plusFiles(folder).size)
    }

    /** A new Android phone, Free, joins an iPhone's Drive space: the free first download reads the record. */
    @Test fun theFirstDownloadReadsTheRecordSoANewPhoneSyncs() {
        val folder = FakeDriveFolder()
        val iphone = Phone("0000000a", account)
        val iphoneDrive = drive(folder, "0000000a")
        iphone.add("T1", "Rent")
        iphoneDrive.refreshPlusRecord(now + 30 * day)
        iphone.sync(iphoneDrive, canSync = true)

        val android = Phone("0000000b", account)
        val androidDrive = drive(folder, "0000000b")
        android.add("A1", "Typed on Android")
        assertEquals(SyncPlusGate.Mode.RESTORE_ONLY, SyncPlusGate.mode(canSync(PlanTier.FREE), android.store.firstPullDone))
        // The controller's order: the record first, then the run.
        val allowed = canSync(PlanTier.FREE, syncUntil = androidDrive.refreshPlusRecord(null))
        assertTrue(allowed)
        val report = android.sync(androidDrive, canSync = allowed)!!
        assertEquals(1, report.pulledChanges)
        assertTrue("a full sync: Android's own row goes up", report.pushedChanges > 0)
    }
}
