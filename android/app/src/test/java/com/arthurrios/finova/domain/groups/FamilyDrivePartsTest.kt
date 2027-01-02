package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.MemoryDriveSeqStore
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.UUID

/** Limited people's own parts on one fake Google Drive, between the owner's phone and theirs. Made-up data. */
class FamilyDrivePartsTest {
    private var now = LocalDate.of(2027, 1, 5).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    private val drive = FakeSharedDrive().apply {
        slotGroups = true
        emails += mapOf("dad@gmail.com" to "g-dad", "ana@gmail.com" to "g-ana", "mom@gmail.com" to "g-mom")
    }

    private inner class Phone(device: String, val account: String, google: String) {
        val google = FakeDriveUser(drive, google)
        val local = MemoryGroupLocalSpace(device, account)
        val keys = MemoryGroupKeyStore()
        val backups = mutableListOf<String>()
        val asked = mutableListOf<String>()
        val applied = mutableSetOf<SyncRowKey>()
        private val seqs = mutableMapOf<String, MemoryDriveSeqStore>()
        val parts = FamilyDriveParts(local, { this.google }, keys, { _, _, _ -> emptyMap() }, zone = ZoneOffset.UTC, now = { now })
        val runner = GroupDriveRunner(
            local, { this.google }, keys, { target, _ -> seqs.getOrPut(target.groupId + target.storeVariant) { MemoryDriveSeqStore() } },
            backup = { backups += it; true }, family = FamilyRun(parts), onApplied = { applied += it },
        )
        val service = GroupDriveService(local, { this.google }, keys, runGroup = runner::run, backup = { backups += it; true }, canOwnGroups = { true }, parts = parts)
        val settings = FamilySettings(local)

        init { runner.onMembersChanged = { groupId, account -> service.applyFolderPermissions(groupId, account) } }

        fun sync() = service.syncAll(account, { _, tag -> asked += tag }) { _, error -> throw AssertionError("run failed", error) }

        fun add(title: String, category: String = "food", amount: Long = 1000): String {
            val uuid = UUID.randomUUID().toString()
            local.write(
                GROUP, SyncRowKey("transactions", uuid),
                mapOf(
                    "title" to SyncValue.Text(title), "category" to SyncValue.Text(category), "type" to SyncValue.Text("expense"),
                    "amount" to SyncValue.Int(amount), "date" to SyncValue.Int(now / 1000), GroupWire.CREATED_BY to SyncValue.Text(account),
                    SYNC_DELETED_FIELD to SyncValue.Bool(false),
                ),
            )
            return uuid
        }

        fun edit(uuid: String, field: String, value: SyncValue) = local.write(GROUP, SyncRowKey("transactions", uuid), mapOf(field to value))

        fun titles() = local.rows(GROUP, "transactions").values.filter { !it.isDeleted }.map { (it.values["title"] as SyncValue.Text).value }.toSet()
        val zone get() = local.zone(GROUP, account)
    }

    private lateinit var GROUP: String
    private val dad = Phone("0000000d", "uid-dad", "g-dad")
    private val ana = Phone("0000000a", "uid-ana", "g-ana")
    private val mom = Phone("0000000c", "uid-mom", "g-mom")
    private val teen = FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.Full, "food").withShare(FamilyShare.Hidden, "salary")
        .withOthersExpenses(true)

    private fun start(vararg people: Phone) {
        GROUP = dad.service.createGroup("Casa", "BRL", dad.account, "Dad").id
        dad.add("Groceries")
        dad.add("Secret", category = "salary")
        dad.sync()
        for (phone in people) {
            val invite = dad.service.invite(GROUP, "${phone.google.me.removePrefix("g-")}@gmail.com", dad.account)
            phone.service.join(DriveGroupInvite.parse(invite.url)!!, phone.account, phone.account.removePrefix("uid-"))
        }
        dad.sync()
    }

    private fun limit(phone: Phone, access: FamilyAccess = teen) {
        assertTrue(dad.settings.save(access, phone.account, GROUP, dad.account))
        dad.sync()
    }

    private fun round(vararg phones: Phone) = phones.forEach { it.sync() }

    @Test fun aLimitedPersonGetsOnlyTheirPart() {
        start(ana, mom)
        assertEquals(setOf("Groceries", "Secret"), ana.titles())
        val before = dad.keys.load(GROUP)!!.current
        limit(ana)
        assertFalse(ana.zone!!.isPart)

        round(ana)
        assertTrue(ana.zone!!.isPart)
        assertEquals(setOf("Groceries"), ana.titles())
        assertNotNull(ana.local.groupText(GROUP, GroupWire.PART_VIEW))
        assertTrue("no copy of what they may not see", ana.backups.none { "family" in it })
        assertEquals("the part has a key of its own", 1, ana.keys.load(GROUP)!!.keys.size)

        // The owner's phone sees that they moved: the group closes for them, with a new key.
        round(dad)
        val main = DriveSlotPlace.folderId(dad.zone!!.driveFolderId!!)
        assertNull(drive.role("g-ana", main))
        assertEquals("writer", drive.role("g-mom", main))
        assertEquals(before + 1, dad.keys.load(GROUP)!!.current)
        round(mom)
        assertEquals(setOf("Groceries", "Secret"), mom.titles())
    }

    @Test fun changesGoBothWays() {
        start(ana, mom)
        limit(ana)
        round(ana, dad)
        val bus = ana.add("Bus")
        round(ana, dad, mom)
        assertTrue("Bus" in dad.titles())
        assertTrue("Bus" in mom.titles())
        dad.edit(bus, "amount", SyncValue.Int(5))
        val bread = mom.add("Bread")
        round(mom, dad, ana)
        assertEquals(setOf("Groceries", "Bus", "Bread"), ana.titles())
        assertEquals(SyncValue.Int(5), ana.local.rows(GROUP, "transactions")[bus]!!.values["amount"])
        // Deleted by someone else, and hidden by a new category: both leave the phone.
        dad.edit(bus, SYNC_DELETED_FIELD, SyncValue.Bool(true))
        dad.edit(bread, "category", SyncValue.Text("salary"))
        round(dad, ana)
        assertEquals(setOf("Groceries"), ana.titles())
        assertTrue(ana.local.rows(GROUP, "transactions")[bread] == null)
        // Nothing more is written when nothing changed.
        val writes = drive.slots.values.sumOf { it.versions.size }
        round(dad, ana, dad, ana)
        assertEquals(writes, drive.slots.values.sumOf { it.versions.size })
    }

    @Test fun whatWasNotSentGoesAlong() {
        start(ana)
        limit(ana)
        // Ana adds while offline; the same sync both sends it and moves.
        ana.local.write(GROUP, SyncRowKey("transactions", ana.add("Juice")), mapOf("amount" to SyncValue.Int(9)))
        round(ana, dad)
        assertTrue("Juice" in dad.titles())
        round(ana)
        assertTrue("Juice" in ana.titles())
    }

    @Test fun thePersonChoosesTheNewFilesFirst() {
        start(ana)
        limit(ana)
        drive.picked = mutableSetOf()
        ana.local.setState("x", null)
        val invite = ana.parts.next(ana.zone!!, ana.account)
        assertNull("not read yet", invite)
        drive.picked = mutableSetOf("g-ana")
        ana.runner.run(ana.zone!!, ana.account)
        assertNotNull(ana.parts.next(ana.zone!!, ana.account))
        assertTrue(ana.service.mustChooseNewFiles(GROUP, ana.account))
        assertNotNull(ana.service.nextFiles(GROUP, ana.account))
        drive.picked = mutableSetOf()
        runCatching { ana.service.chooseFiles(GROUP, ana.account) }.exceptionOrNull().let { assertTrue("$it", it is DriveSlotException.NotAllPicked) }
        assertFalse(ana.zone!!.isPart)
        drive.picked = mutableSetOf("g-ana")
        ana.service.chooseFiles(GROUP, ana.account)
        assertTrue(ana.zone!!.isPart)
        assertEquals(setOf("Groceries"), ana.titles())
    }

    @Test fun backToTheWholeGroup() {
        start(ana)
        limit(ana)
        round(ana, dad)
        ana.add("Bus")
        round(ana)
        limit(ana, FamilyAccess.of(FamilyPreset.PARTNER))
        round(ana)
        assertFalse(ana.zone!!.isPart)
        assertEquals(setOf("Groceries", "Secret", "Bus"), ana.titles())
        assertEquals("writer", drive.role("g-ana", DriveSlotPlace.folderId(dad.zone!!.driveFolderId!!)))
        val part = drive.folders.values.single { it.isPart }
        round(dad)
        assertFalse(part.trashed)
        now += 25 * 3_600_000L
        round(dad)
        assertTrue(part.trashed)
        round(ana, dad)
        assertEquals(setOf("Groceries", "Secret", "Bus"), ana.titles())

        // Limited again: a new part.
        limit(ana)
        round(ana, dad)
        assertTrue(ana.zone!!.isPart)
        assertEquals(setOf("Groceries", "Bus"), ana.titles())
        assertEquals(1, drive.folders.values.count { it.isPart && !it.trashed })
    }

    @Test fun limitedAgainBeforeThePartIsGone() {
        start(ana)
        limit(ana); round(ana, dad)
        limit(ana, FamilyAccess.of(FamilyPreset.PARTNER)); round(ana, dad)
        limit(ana); round(ana, dad)
        assertTrue(ana.zone!!.isPart)
        assertEquals(setOf("Groceries"), ana.titles())
        assertNull(drive.role("g-ana", DriveSlotPlace.folderId(dad.zone!!.driveFolderId!!)))
        round(ana, dad, ana)
        assertTrue(ana.zone!!.isPart)
    }

    @Test fun aRemovedPersonAndADeletedGroupLeaveNoPart() {
        start(ana, mom)
        limit(ana); limit(mom)
        round(ana, mom, dad)
        assertEquals(2, drive.folders.values.count { it.isPart && !it.trashed })
        dad.service.removeMember(GROUP, ana.account, dad.account)
        dad.sync()
        assertEquals(1, drive.folders.values.count { it.isPart && !it.trashed })
        ana.sync()
        assertNull(ana.local.load(GROUP))
        dad.service.deleteGroup(GROUP, dad.account)
        assertEquals(0, drive.folders.values.count { it.isPart && !it.trashed })
        mom.sync()
        assertNull(mom.local.load(GROUP))
    }

    /** The person leaves at every step of getting a limited role: nothing of the group stays or comes back. */
    @Test fun aLimitedPersonWhoLeavesGetsNothingBack() {
        for (step in 0..3) {
            start(ana, mom)
            limit(ana)
            if (step >= 1) round(ana)
            if (step >= 2) round(dad)
            if (step >= 3) round(ana)
            ana.service.leave(GROUP, ana.account)
            repeat(3) {
                round(ana, dad, mom)
                assertNull("step $step", ana.local.load(GROUP))
                assertNull("step $step", ana.zone)
                assertTrue("step $step", ana.local.allRows(GROUP, ana.account).isEmpty())
                ana.service.adoptListedFolders(ana.account)
            }
            assertNull("step $step", ana.zone)
            assertEquals("step $step", true, dad.local.load(GROUP)!!.members.first { it.uid == ana.account }.isRemoved)
            assertEquals("step $step: no part left", 0, drive.folders.values.count { it.isPart && !it.trashed })
            dad.service.deleteGroup(GROUP, dad.account)
            round(mom)
        }
    }

    @Test fun aLimitedPersonWhoLeftComesBack() {
        start(ana, mom)
        limit(ana); round(ana, dad)
        ana.service.leave(GROUP, ana.account)
        round(dad, mom)
        val invite = dad.service.invite(GROUP, "ana@gmail.com", dad.account)
        ana.service.join(DriveGroupInvite.parse(invite.url)!!, ana.account, "ana")
        round(dad, ana, dad, mom, ana)
        assertNotNull(dad.local.load(GROUP)!!.activeMember(ana.account))
        assertNotNull(mom.local.load(GROUP)!!.activeMember(ana.account))
        assertTrue("limited still: their own part", ana.zone!!.isPart)
        assertEquals(setOf("Groceries"), ana.titles())
        ana.add("Bus")
        round(ana, dad, mom)
        assertTrue("Bus" in dad.titles() && "Bus" in mom.titles())
        assertNull(drive.role("g-ana", DriveSlotPlace.folderId(dad.zone!!.driveFolderId!!)))
    }

    /** Seen on two iPhones, 2027-01-01: the part that waits its day brought the group back after "Leave". */
    @Test fun leavingSoonAfterTeenLeavesThePartToo() {
        start(ana, mom)
        limit(ana); round(ana, dad)
        limit(ana, FamilyAccess.of(FamilyPreset.PARTNER)); round(ana, dad)
        val part = drive.folders.entries.single { it.value.isPart }
        assertFalse(ana.zone!!.isPart)
        assertEquals("the part still waits", "writer", drive.role("g-ana", part.key))
        ana.service.leave(GROUP, ana.account)
        assertTrue(drive.folders.keys.all { drive.role("g-ana", it) == null })
        ana.sync()
        assertNull(ana.zone)
        assertEquals(setOf("Groceries", "Secret"), dad.titles())
    }

    /** They leave before their phone moved to the part: that one goes too. */
    @Test fun leavingBeforeTheFirstPartLeavesItToo() {
        start(ana, mom)
        limit(ana)
        ana.service.leave(GROUP, ana.account)
        assertTrue(drive.folders.keys.all { drive.role("g-ana", it) == null })
    }

    @Test fun theOwnersSecondPhoneKeepsThePartToo() {
        start(ana)
        limit(ana); round(ana, dad)
        val tablet = Phone("0000000e", "uid-dad", "g-dad")
        tablet.keys.save(dad.keys.load(GROUP)!!, GROUP)
        tablet.service.adoptListedFolders(tablet.account)
        tablet.sync()
        ana.add("Bus")
        round(ana, tablet)
        assertTrue("Bus" in tablet.titles())
        tablet.add("Market")
        round(tablet, ana)
        assertEquals(setOf("Groceries", "Bus", "Market"), ana.titles())
        round(dad, ana)
        assertEquals(setOf("Groceries", "Bus", "Market"), ana.titles())
        assertNotEquals(emptySet<String>(), dad.titles())
    }

    @Test fun aChangedAppCanNotReadOrWriteMore() {
        start(ana)
        limit(ana); round(ana, dad)
        val groceries = dad.local.rows(GROUP, "transactions").entries.first { it.value.values["title"] == SyncValue.Text("Groceries") }.key
        // Own settings: refused by the owner's phone.
        ana.local.setMemberText(GROUP, ana.account, GroupWire.ACCESS, FamilyAccess.of(FamilyPreset.PARTNER).text)
        ana.edit(groceries, "amount", SyncValue.Int(1))
        round(ana, dad)
        assertTrue(dad.settings.isLimited(ana.account, GROUP))
        assertEquals(SyncValue.Int(1000), dad.local.rows(GROUP, "transactions")[groceries]!!.values["amount"])
    }
}
