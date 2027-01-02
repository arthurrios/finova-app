package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.MemoryDriveSeqStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

/**
 * Family groups on Google Drive, service level (twins of the iOS `GroupDriveTests` service tests):
 * create, invite, join, sync both ways, the guard, View only, removal with a key change, leave,
 * delete, account deletion. One fake Drive is shared by three phones.
 */
open class GroupDriveServiceTest {
    /** [GroupDriveSlotServiceTest] runs every test here again on slot files. */
    protected open val usesSlots get() = false

    protected class SpyRelay : GroupWakeRelaying {
        val calls = mutableListOf<String>()
        override fun createGroup(groupId: String, joinHash: String) { calls += "create $groupId $joinHash" }
        override fun joinGroup(groupId: String, joinSecret: String) { calls += "join $groupId $joinSecret" }
        override fun leaveGroup(groupId: String) { calls += "leave $groupId" }
        override fun removeMember(groupId: String, uid: String) { calls += "remove $groupId $uid" }
        override fun rotateJoinSecret(groupId: String, joinHash: String) { calls += "rotate $groupId" }
        override fun deleteGroup(groupId: String) { calls += "delete $groupId" }
        override fun groupChanged(groupId: String) { calls += "changed $groupId" }
    }

    protected class SpySender : GroupNoticeSending {
        data class Sent(val groupId: String, val notices: List<GroupActivityNotice>, val rows: Set<SyncRowKey>, val key: ByteArray, val tokens: List<String>)
        val sent = mutableListOf<Sent>()
        val registered = mutableListOf<String>()
        val addresses = mutableListOf<Pair<GroupNoticeAddress, List<String>>>()
        override fun sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: ByteArray, tokens: List<String>) {
            addresses += address to tokens
        }
        val photos = mutableListOf<Pair<List<GroupNoticePhotoPart>, List<String>>>()
        override fun sendPhoto(groupId: String, parts: List<GroupNoticePhotoPart>, noticeKey: ByteArray, tokens: List<String>) {
            photos += parts to tokens
        }
        override fun send(groupId: String, notices: List<GroupActivityNotice>, rows: Set<SyncRowKey>, noticeKey: ByteArray, tokens: List<String>) {
            sent += Sent(groupId, notices, rows, noticeKey, tokens)
        }
        override fun registerOwner(groupId: String, noticeKey: ByteArray) { registered += groupId }
        override fun retryPendingDeletes() {}
        override fun deleteOwner(groupId: String) {}
    }

    protected inner class Phone(device: String, val account: String, val google: FakeDriveUser) {
        val noticeSpy = SpySender()
        val deviceKeys = MemoryGroupDeviceKeys()
        val local = MemoryGroupLocalSpace(device, account)
        val keys = MemoryGroupKeyStore()
        val relay = SpyRelay()
        val backups = mutableListOf<String>()
        val noticeDeletes = mutableListOf<String>()
        private val seqs = mutableMapOf<String, MemoryDriveSeqStore>()
        var canOwn = true
        var pushToken: String? = "token-of-${device}-0000000000"
        var alertsOn = true
        var photo: ByteArray? = null
        val runner = GroupDriveRunner(
            local, { google }, keys, { target, _ -> seqs.getOrPut(target.groupId + target.storeVariant) { MemoryDriveSeqStore() } },
            backup = { backups += it; true },
        )
        val service = GroupDriveService(
            local, { google }, keys, runGroup = runner::run, backup = { backups += it; true },
            canOwnGroups = { canOwn }, relay = relay, notices = { noticeDeletes += it }, runBridge = { older, login -> runner.run(older, login, bridge = true) },
        )

        init {
            runner.onMembersChanged = { groupId, account -> service.applyFolderPermissions(groupId, account) }
            runner.onSent = relay::groupChanged
            runner.notices = GroupNoticeRun(local, { pushToken }, { _, _ -> alertsOn }, sender = noticeSpy, deviceKeys = deviceKeys,
                profilePhoto = { photo }, shrinkPhoto = { it }, shrinkForRelay = { file, _, _ -> file })
        }

        fun sync(groupId: String) = runner.run(local.zone(groupId, account)!!, account)

        fun addTransaction(title: String, group: String): String {
            val uuid = UUID.randomUUID().toString()
            local.write(group, SyncRowKey("transactions", uuid), mapOf("title" to SyncValue.Text(title), GroupWire.CREATED_BY to SyncValue.Text(account)))
            return uuid
        }

        fun title(group: String, uuid: String): String? =
            (local.rows(group, "transactions")[uuid]?.values?.get("title") as? SyncValue.Text)?.value

        fun groupRows(group: String) = local.stores[group]?.rows?.size ?: 0
    }

    protected val drive = FakeSharedDrive().apply {
        slotGroups = usesSlots
        emails += mapOf("ana@gmail.com" to "g-ana", "bruno@gmail.com" to "g-bruno", "carla@gmail.com" to "g-carla")
    }
    protected val ana = Phone("0000000a", "uid-ana", FakeDriveUser(drive, "g-ana"))
    protected val bruno = Phone("0000000b", "uid-bruno", FakeDriveUser(drive, "g-bruno"))
    protected val carla = Phone("0000000c", "uid-carla", FakeDriveUser(drive, "g-carla"))

    /** Ana makes "Casa" on Drive with one transaction; the members join by invite. */
    protected fun casaWithMembers(vararg members: Phone): Pair<FamilyGroup, String> {
        val group = ana.service.createGroup("Casa", "BRL", ana.account, "Ana")
        val groceries = ana.addTransaction("Groceries", group.id)
        ana.sync(group.id)
        for (phone in members) {
            val email = "${phone.google.me.removePrefix("g-")}@gmail.com"
            val invite = ana.service.invite(group.id, email, ana.account)
            val link = DriveGroupInvite.parse(invite.url)!!
            phone.service.join(link, phone.account, email.substringBefore("@").replaceFirstChar(Char::uppercase))
        }
        ana.sync(group.id)
        return group to groceries
    }

    protected fun folderOf(phone: Phone, groupId: String) = phone.local.zone(groupId, phone.account)!!.driveFolderId!!

    // Create, join, sync

    @Test fun createJoinAndSyncBothWaysWithSealedFiles() {
        val (group, groceries) = casaWithMembers(bruno)

        assertEquals("Groceries", bruno.title(group.id, groceries))
        val seen = bruno.local.load(group.id)!!
        assertEquals(ana.account, seen.ownerUid)
        assertEquals("Casa", seen.name)
        assertEquals("g-bruno", seen.activeMember(bruno.account)?.cloudId)
        assertTrue(bruno.local.isHydrated(group.id, bruno.account))
        assertEquals(setOf("0000000b"), ana.local.load(group.id)?.activeMember(bruno.account)?.deviceIds)
        assertEquals(GroupZoneTarget.drive(group.id, folderOf(ana, group.id), "g-ana"), bruno.local.zone(group.id, bruno.account))
        assertTrue(ana.local.zone(group.id, ana.account)!!.ownedHere)

        val rent = bruno.addTransaction("Rent", group.id)
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals("Rent", ana.title(group.id, rent))

        for (stored in drive.files.values.filter { it.file.appProperties?.get("kind") == "changes" }) {
            assertNotNull(GroupDriveCrypto.epoch(stored.data))
            val text = String(stored.data, Charsets.ISO_8859_1)
            assertFalse(text.contains("Groceries") || text.contains("Rent"))
        }
        val key = ana.keys.load(group.id)!!.currentKey!!
        val secret = GroupDriveCrypto.joinSecret(key)
        assertTrue(ana.relay.calls.contains("create ${group.id} ${GroupDriveCrypto.joinHash(secret)}"))
        assertTrue(bruno.relay.calls.contains("join ${group.id} $secret"))
        assertTrue(bruno.relay.calls.contains("changed ${group.id}"))
    }

    @Test fun onlyAPlanThatOwnsGroupsCanCreate() {
        ana.canOwn = false
        assertTrue(runCatching { ana.service.createGroup("Casa", "BRL", ana.account, "Ana") }.exceptionOrNull() is GroupServiceException.CannotOwnGroups)
        assertTrue(drive.folders.isEmpty())
    }

    /** Same as iOS: the plan is asked only when a group is made. An ended plan takes nothing away. */
    @Test fun anOwnerWhoseFamilyPlanEndedKeepsTheGroupAndItsData() {
        val (group, groceries) = casaWithMembers(bruno)
        ana.canOwn = false
        val water = ana.addTransaction("Water", group.id)
        ana.sync(group.id)
        val rent = bruno.addTransaction("Rent", group.id)
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals("Water", bruno.title(group.id, water))
        assertEquals("Rent", ana.title(group.id, rent))
        assertEquals("Groceries", ana.title(group.id, groceries))
        // Still the owner: can rename and invite.
        ana.service.rename(group.id, "Lar", ana.account)
        val link = DriveGroupInvite.parse(ana.service.invite(group.id, "carla@gmail.com", ana.account).url)!!
        carla.service.join(link, carla.account, "Carla")
        assertEquals("Lar", carla.local.load(group.id)?.name)
        assertEquals("Water", carla.title(group.id, water))
        // Only a second group needs the plan again.
        assertTrue(runCatching { ana.service.createGroup("Praia", "BRL", ana.account, "Ana") }.exceptionOrNull() is GroupServiceException.CannotOwnGroups)
    }

    @Test fun joinNeedsFolderAccessAndTheRealOwner() {
        val group = ana.service.createGroup("Casa", "BRL", ana.account, "Ana")
        val link = ana.service.inviteLink(group.id, ana.account)
        assertTrue(runCatching { bruno.service.join(link, bruno.account, "Bruno") }.exceptionOrNull() is DriveGroupException.FolderNotReachable)
        ana.service.invite(group.id, "bruno@gmail.com", ana.account)
        val forged = link.copy(ownerCloudId = "g-mallory")
        assertTrue(runCatching { bruno.service.join(forged, bruno.account, "Bruno") }.exceptionOrNull() is DriveGroupException.WrongOwner)
        assertNull(bruno.local.zone(group.id, bruno.account))
    }

    @Test fun aRefusedEditIsDroppedAndTheOwnerPutsItBack() {
        val (group, groceries) = casaWithMembers(bruno)
        // Bruno (Member default: edit own only) edits Ana's row.
        bruno.local.write(group.id, SyncRowKey("transactions", groceries), mapOf("title" to SyncValue.Text("Hacked")))
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals("Groceries", ana.title(group.id, groceries))
        bruno.sync(group.id)
        assertEquals("every phone ends with the allowed value", "Groceries", bruno.title(group.id, groceries))
    }

    /** What every phone refused is not history for a phone that joins later, before or after the owner put it back. */
    @Test fun aRefusedChangeReachesNoNewPhone() {
        for (ownerSyncs in listOf(true, false)) {
            val (group, groceries) = casaWithMembers(bruno)
            ana.service.updatePermissions(group.id, bruno.account, GroupPermissions.memberDefault.with(GroupDataAction.CREATE, GroupDataKind.TRANSACTIONS, false), ana.account)
            bruno.sync(group.id)
            bruno.local.clock.observe(ana.local.clock.next()) // the app's database does this at each pull
            bruno.local.write(group.id, SyncRowKey("transactions", groceries), mapOf("title" to SyncValue.Text("Hacked")))
            val secret = bruno.addTransaction("Secret", group.id)
            bruno.sync(group.id)
            if (ownerSyncs) ana.sync(group.id)
            // What he sees changes later. That says nothing about what he may write.
            ana.local.clock.observe(bruno.local.clock.next())
            ana.local.write(group.id, SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(group.id, bruno.account)), mapOf(GroupWire.ACCESS to SyncValue.Text("{}")))
            if (ownerSyncs) ana.sync(group.id)
            carla.service.join(DriveGroupInvite.parse(ana.service.invite(group.id, "carla@gmail.com", ana.account).url)!!, carla.account, "Carla")
            carla.sync(group.id)
            ana.sync(group.id)
            carla.sync(group.id)
            for (phone in listOf(ana, carla)) {
                assertEquals("Groceries", phone.title(group.id, groceries))
                assertNull("${phone.account}, owner synced first: $ownerSyncs", phone.title(group.id, secret))
            }
        }
    }

    @Test fun groupRowsNotSavedByTheFolderOwnerAreRefused() {
        val group = ana.service.createGroup("Casa", "BRL", ana.account, "Ana")
        val folder = folderOf(ana, group.id)
        ana.service.invite(group.id, "bruno@gmail.com", ana.account)
        ana.service.invite(group.id, "carla@gmail.com", ana.account)
        // Bruno (writer) writes a fake history: a "groups" row that names him the owner, sealed with the right key.
        val fakeOwner = FamilyGroup(id = group.id, name = "Mine", ownerUid = bruno.account, ownerName = "Bruno")
        val faker = MemoryGroupLocalSpace("0000000b", bruno.account)
        faker.save(fakeOwner.copy(members = listOf(fakeOwner.members[0].copy(deviceIds = setOf("0000000b")))), bruno.account)
        val changes = faker.syncStore(group.id, bruno.account).dirtyChanges()
        val key = ana.keys.load(group.id)!!
        val sealed = SealedDriveFolder(bruno.google.files(folder), group.id) { key }
        com.arthurrios.finova.domain.sync.DriveSyncCloud(sealed, DriveGroupCloud.space(group.id), "0000000b", seqStore = MemoryDriveSeqStore())
            .push(changes, "0000000b")

        carla.service.join(ana.service.inviteLink(group.id, ana.account), carla.account, "Carla")
        val seen = carla.local.load(group.id)!!
        assertEquals("Casa", seen.name)
        assertEquals(ana.account, seen.ownerUid)
        assertNull("Bruno's fake rows came from a phone of no member", seen.activeMember(bruno.account))
    }

    // Permissions, removal, key change

    @Test fun viewOnlyIsReaderAndRemovalTakesAccessAndChangesTheKey() {
        val (group, _) = casaWithMembers(bruno, carla)
        val folder = folderOf(ana, group.id)
        bruno.sync(group.id)
        carla.sync(group.id)

        ana.service.updatePermissions(group.id, carla.account, GroupPermissions.viewOnly, ana.account)
        assertEquals("View only is enforced by Google too", "reader", drive.role("g-carla", DriveSlotPlace.folderId(folder)))
        carla.sync(group.id)
        assertTrue(carla.local.load(group.id)!!.activeMember(carla.account)!!.isViewOnly)

        ana.service.removeMember(group.id, bruno.account, ana.account)
        assertNull(drive.role("g-bruno", DriveSlotPlace.folderId(folder)))
        assertEquals("the key changed after a removal", 1, ana.keys.load(group.id)?.current)
        assertTrue(ana.relay.calls.contains("remove ${group.id} ${bruno.account}"))
        assertTrue(ana.relay.calls.contains("rotate ${group.id}"))

        val after = ana.addTransaction("After removal", group.id)
        ana.sync(group.id)
        carla.sync(group.id)
        assertEquals("Carla read the new key from the key file", "After removal", carla.title(group.id, after))
        assertEquals(1, carla.keys.load(group.id)?.current)

        // Bruno's phone: Google says the folder is gone for him → the group leaves his phone only.
        assertTrue(bruno.groupRows(group.id) > 0)
        bruno.sync(group.id)
        assertEquals(0, bruno.groupRows(group.id))
        assertNull(bruno.local.zone(group.id, bruno.account))
        assertTrue("a backup first", bruno.backups.contains("pre-group-gone"))
        assertTrue("nothing deleted for the others", ana.groupRows(group.id) > 0)
    }

    @Test fun aMemberWithoutTheSwitchCanNotChangePermissions() {
        val (group, _) = casaWithMembers(bruno, carla)
        bruno.sync(group.id)
        val refused = runCatching { bruno.service.updatePermissions(group.id, carla.account, GroupPermissions.viewOnly, bruno.account) }
        assertTrue(refused.exceptionOrNull() is GroupServiceException.NotAllowed)
        assertTrue(runCatching { bruno.service.applyFolderPermissions(group.id, bruno.account) }.exceptionOrNull() is GroupServiceException.NotAllowed)
    }

    @Test fun aLateJoinerReadsOlderFilesWithTheNewestKey() {
        val (group, groceries) = casaWithMembers(bruno)
        ana.service.removeMember(group.id, bruno.account, ana.account)
        val invite = ana.service.invite(group.id, "carla@gmail.com", ana.account)
        assertEquals(1, invite.epoch)
        carla.service.join(invite, carla.account, "Carla")
        assertEquals("an epoch-0 file, opened with the history", "Groceries", carla.title(group.id, groceries))
    }

    // Safety

    @Test fun aNetworkErrorNeverRemovesTheGroup() {
        val (group, groceries) = casaWithMembers(bruno)
        drive.offline = true
        assertTrue(runCatching { bruno.sync(group.id) }.exceptionOrNull() is DriveSyncException)
        drive.offline = false
        assertEquals("Groceries", bruno.title(group.id, groceries))
        assertNotNull(bruno.local.zone(group.id, bruno.account))
    }

    @Test fun leaveGivesUpAccessAndRemovesOnlyThisPhonesCopy() {
        val (group, groceries) = casaWithMembers(bruno)
        val folder = folderOf(ana, group.id)
        bruno.service.leave(group.id, bruno.account)
        assertNull(drive.role("g-bruno", DriveSlotPlace.folderId(folder)))
        assertEquals(0, bruno.groupRows(group.id))
        assertNull(bruno.keys.load(group.id))
        assertTrue(bruno.backups.contains("pre-group-leave"))
        assertTrue(bruno.relay.calls.contains("leave ${group.id}"))
        ana.sync(group.id)
        assertEquals("Groceries", ana.title(group.id, groceries))
        assertEquals(true, ana.local.load(group.id)?.members?.first { it.uid == bruno.account }?.isRemoved)
    }

    /** One member row per person for the life of the group: a return must open the old one again, on every phone. */
    private fun comesBack(phone: Phone, group: FamilyGroup) {
        fun isRemoved(on: Phone) = on.local.load(group.id)?.members?.first { it.uid == bruno.account }?.isRemoved
        val invite = ana.service.invite(group.id, "bruno@gmail.com", ana.account)
        ana.sync(group.id)
        assertEquals("invited, not in yet", true, isRemoved(ana))
        assertEquals("the new invite stays open", "writer", drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id))))
        phone.service.join(DriveGroupInvite.parse(invite.url)!!, phone.account, "Bruno")
        assertEquals("only the owner's phone opens the group again", true, isRemoved(phone))
        carla.sync(group.id)
        assertEquals(true, isRemoved(carla))
        for (each in listOf(ana, carla, phone, ana, carla, phone)) each.sync(group.id)
        for (each in listOf(ana, carla, phone)) {
            val member = each.local.load(group.id)?.activeMember(bruno.account)
            assertNotNull("${each.account} sees Bruno as a member again", member)
            assertTrue(phone.local.deviceId in member!!.deviceIds)
        }
        assertEquals("writer", drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id))))
        val back = phone.addTransaction("Back", group.id)
        phone.sync(group.id)
        ana.sync(group.id)
        carla.sync(group.id)
        assertEquals("Back", ana.title(group.id, back))
        assertEquals("Back", carla.title(group.id, back))
        // Removed again: out again, and not let in by the older note.
        ana.service.removeMember(group.id, bruno.account, ana.account)
        for (each in listOf(ana, carla, ana)) each.sync(group.id)
        assertEquals(true, isRemoved(ana))
        assertNull(drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id))))
    }

    /**
     * Seen on two iPhones, 2027-01-01: the rows a person made before they left came a moment after the group
     * opened for them, and the app had filled the hole with a second month of a repeat. For someone who joined
     * while they were out too.
     */
    @Test fun whatAPersonMadeBeforeIsReadAgainWhenTheyComeBack() {
        val (group, _) = casaWithMembers(bruno)
        val january = bruno.addTransaction("January", group.id)
        bruno.sync(group.id)
        ana.sync(group.id)
        bruno.service.leave(group.id, bruno.account)
        ana.sync(group.id)
        carla.service.join(DriveGroupInvite.parse(ana.service.invite(group.id, "carla@gmail.com", ana.account).url)!!, carla.account, "Carla")
        ana.sync(group.id)
        bruno.service.join(DriveGroupInvite.parse(ana.service.invite(group.id, "bruno@gmail.com", ana.account).url)!!, bruno.account, "Bruno")
        bruno.sync(group.id) // waits: nothing new to refuse in the next read
        ana.sync(group.id)

        // The connection goes after the first read is saved.
        val holes = mutableListOf<Boolean>()
        bruno.runner.onApplied = {
            if (bruno.local.load(group.id)?.activeMember(bruno.account) != null) {
                holes += bruno.title(group.id, january) == null && !GroupReread.isOwed(group.id, bruno.account, bruno.local)
                drive.offline = true
            }
        }
        runCatching { bruno.sync(group.id) }
        assertEquals("never a hole without the note", listOf(false), holes)
        assertTrue(GroupReread.isOwed(group.id, bruno.account, bruno.local))

        drive.offline = false
        bruno.runner.onApplied = {}
        bruno.sync(group.id)
        assertEquals("January", bruno.title(group.id, january))
        assertFalse(GroupReread.isOwed(group.id, bruno.account, bruno.local))
        carla.sync(group.id)
        assertEquals("January", carla.title(group.id, january))
        assertFalse(GroupReread.isOwed(group.id, carla.account, carla.local))
    }

    /**
     * Ana's repeat, with a month that Bruno's phone made and Ana changed after. Bruno leaves. A phone that reads
     * the group for the first time after that must have that month: the app would make it again, with the same
     * id and the old amount, and that new copy would win on every phone.
     */
    @Test fun aLaterPhoneHasTheRowsOfAFormerMember() {
        val (group, _) = casaWithMembers(bruno)
        ana.service.updatePermissions(group.id, bruno.account, GroupPermissions.fullAccess, ana.account)
        bruno.sync(group.id)
        val head = ana.addTransaction("Rent", group.id)
        val march = SyncRowKey("transactions", com.arthurrios.finova.domain.importer.DeterministicIdentity.recurringInstance(head, java.time.YearMonth.of(2027, 3)))
        fun month(maker: String, amount: Long) = mapOf("title" to SyncValue.Text("Rent"), "amount" to SyncValue.Int(amount), GroupWire.CREATED_BY to SyncValue.Text(maker))
        bruno.local.write(group.id, march, month(bruno.account, 1000))
        bruno.sync(group.id)
        ana.sync(group.id)
        ana.local.write(group.id, march, mapOf("amount" to SyncValue.Int(1200)))
        ana.sync(group.id)
        // A month of hers that he deleted, in a file of its own.
        val trip = ana.addTransaction("Trip", group.id)
        ana.sync(group.id)
        bruno.sync(group.id)
        bruno.local.write(group.id, SyncRowKey("transactions", trip), mapOf(com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD to SyncValue.Bool(true)))
        bruno.sync(group.id)
        ana.sync(group.id)
        fun isDeleted(phone: Phone) = phone.local.rows(group.id, "transactions")[trip]?.isDeleted
        assertEquals(true, isDeleted(ana))
        bruno.service.leave(group.id, bruno.account)
        ana.sync(group.id)

        carla.service.join(DriveGroupInvite.parse(ana.service.invite(group.id, "carla@gmail.com", ana.account).url)!!, carla.account, "Carla")
        ana.sync(group.id)
        ana.service.updatePermissions(group.id, carla.account, GroupPermissions.fullAccess, ana.account)
        carla.sync(group.id)
        fun amount(phone: Phone) = phone.local.rows(group.id, "transactions")[march.id]?.values?.get("amount")
        // What the app does for a month that is not here.
        if (amount(carla) == null) carla.local.write(group.id, march, month(carla.account, 1000))
        carla.sync(group.id)
        ana.sync(group.id)
        assertEquals("Ana's amount stays", SyncValue.Int(1200), amount(ana))
        assertEquals(SyncValue.Int(1200), amount(carla))
        assertEquals("deleted here too", true, isDeleted(carla))
        assertEquals("Bruno is no member because of it", true, carla.local.load(group.id)!!.members.first { it.uid == bruno.account }.isRemoved)
    }

    /** Marked removed with no internet: still in the folder. Her phone may say what it wants, nothing opens. */
    @Test fun aRemovedMemberCanNotLetThemselfIn() {
        val (group, _) = casaWithMembers(bruno, carla)
        val out = ana.local.load(group.id)!!.activeMember(bruno.account)!!.copy(isRemoved = true)
        ana.local.saveMember(out, group.id, ana.account)
        GroupMemberOut.knock(group.id, bruno.account, bruno.account, bruno.local)
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals(true, ana.local.load(group.id)!!.members.first { it.uid == bruno.account }.isRemoved)
        assertNull("taken out of the folder now", drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id))))

        // Invited again. A changed app writes "not removed" itself: only the owner's word counts.
        val invite = ana.service.invite(group.id, "bruno@gmail.com", ana.account)
        bruno.service.join(DriveGroupInvite.parse(invite.url)!!, bruno.account, "Bruno")
        bruno.local.saveMember(out.copy(isRemoved = false), group.id, bruno.account)
        bruno.sync(group.id)
        carla.sync(group.id)
        assertEquals(true, carla.local.load(group.id)!!.members.first { it.uid == bruno.account }.isRemoved)
    }

    /** Let back in by the website or the owner's other phone, then removed here: out of the folder again. */
    @Test fun someoneLetBackInElsewhereCanBeRemovedHere() {
        val (group, _) = casaWithMembers(bruno, carla)
        fun role() = drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id)))
        ana.service.removeMember(group.id, bruno.account, ana.account)
        assertNull(role())
        val out = ana.local.load(group.id)!!.members.first { it.uid == bruno.account }
        assertTrue(GroupMemberOut.isOut(out.cloudId!!, group.id, ana.local))

        // What this phone finds after the other place let Bruno in: the folder open, the row not removed.
        ana.service.invite(group.id, "bruno@gmail.com", ana.account)
        ana.local.saveMember(out.copy(isRemoved = false), group.id, ana.account)
        assertNotNull(role())

        ana.service.removeMember(group.id, bruno.account, ana.account)
        assertNull("the folder is closed again", role())
    }

    /** An old login of Bruno's, removed, and his new one use the same Google account. */
    @Test fun aRemovedLoginDoesNotTakeTheSameGoogleAccountOut() {
        val (group, _) = casaWithMembers(bruno, carla)
        fun role() = drive.role("g-bruno", DriveSlotPlace.folderId(folderOf(ana, group.id)))
        val now = ana.local.load(group.id)!!.activeMember(bruno.account)!!
        ana.local.saveMember(now.copy(uid = "bruno-old", isRemoved = true), group.id, ana.account)
        repeat(3) { ana.service.applyFolderPermissions(group.id, ana.account) }
        assertNotNull("still a member", role())
        assertFalse("nothing left to do", GroupMemberOut.isOwed(group.id, ana.local))

        ana.service.removeMember(group.id, bruno.account, ana.account)
        assertNull("nobody active uses it now", role())
    }

    /** Removed with no internet, then invited again before the next sync. */
    @Test fun aNewInviteRightAfterAnOfflineRemovalWorks() {
        val (group, _) = casaWithMembers(bruno, carla)
        ana.local.saveMember(ana.local.load(group.id)!!.activeMember(bruno.account)!!.copy(isRemoved = true), group.id, ana.account)
        comesBack(bruno, group)
    }

    @Test fun aMemberWhoLeftComesBackWithANewInvite() {
        val (group, _) = casaWithMembers(bruno, carla)
        bruno.service.leave(group.id, bruno.account)
        ana.sync(group.id)
        carla.sync(group.id)
        comesBack(bruno, group)
    }

    @Test fun aRemovedMemberComesBackWithANewInvite() {
        val (group, _) = casaWithMembers(bruno, carla)
        ana.service.removeMember(group.id, bruno.account, ana.account)
        carla.sync(group.id)
        bruno.sync(group.id)
        comesBack(bruno, group)
    }

    @Test fun aMemberComesBackOnANewPhone() {
        val (group, _) = casaWithMembers(bruno, carla)
        bruno.service.leave(group.id, bruno.account)
        ana.sync(group.id)
        carla.sync(group.id)
        comesBack(Phone("000000b2", bruno.account, FakeDriveUser(drive, "g-bruno")), group)
    }

    /** A sync that waited, or starts in the middle of a leave, must not write the group on the phone again. */
    @Test fun aSyncDuringALeaveBringsNothingBack() {
        val (group, _) = casaWithMembers(bruno)
        val target = bruno.local.zone(group.id, bruno.account)!!
        var other: Thread? = null
        val started = java.util.concurrent.CountDownLatch(1)
        val hooked = object : DriveGroupBackend by bruno.google {
            override fun myPermissionId(): String {
                if (other == null) other = kotlin.concurrent.thread { started.countDown(); bruno.runner.run(target, bruno.account) }
                started.await()
                Thread.sleep(200) // time for that run, when nothing holds it
                return bruno.google.myPermissionId()
            }
            override fun removePermission(folderId: String, permissionId: String) {
                assertEquals("no run in the middle", Thread.State.BLOCKED, other!!.state)
                bruno.google.removePermission(folderId, permissionId)
            }
        }
        val service = GroupDriveService(bruno.local, { hooked }, bruno.keys, runGroup = bruno.runner::run, backup = { true }, canOwnGroups = { true })
        service.leave(group.id, bruno.account)
        // Still open in Google for a moment: the run must not even look.
        drive.folders.values.single().access["g-bruno"] = "writer"
        other!!.join()
        assertEquals(0, bruno.groupRows(group.id))
        bruno.runner.run(target, bruno.account)
        assertEquals(0, bruno.groupRows(group.id))
        assertNull(bruno.local.zone(group.id, bruno.account))
    }

    @Test fun theOwnerCanNotLeave() {
        val (group, _) = casaWithMembers(bruno)
        assertTrue(runCatching { ana.service.leave(group.id, ana.account) }.exceptionOrNull() is GroupServiceException.NotAllowed)
        assertNotNull(ana.local.zone(group.id, ana.account))
    }

    @Test fun deleteTrashesTheFolderAndMembersRemoveTheirCopy() {
        val (group, _) = casaWithMembers(bruno)
        val folder = folderOf(ana, group.id)
        assertTrue("owner only", runCatching { bruno.service.deleteGroup(group.id, bruno.account) }.isFailure)
        assertFalse(drive.folders.getValue(DriveSlotPlace.folderId(folder)).trashed)
        ana.service.deleteGroup(group.id, ana.account)
        assertTrue(drive.folders.getValue(DriveSlotPlace.folderId(folder)).trashed)
        assertEquals(0, ana.groupRows(group.id))
        assertTrue(ana.backups.contains("pre-group-delete"))
        bruno.sync(group.id)
        assertEquals(0, bruno.groupRows(group.id))
        assertTrue(ana.relay.calls.contains("delete ${group.id}"))
        assertEquals(listOf(group.id), ana.noticeDeletes)
        assertEquals("only the owner's phone", emptyList<String>(), bruno.noticeDeletes)
    }

    @Test fun aSecondPhoneOfTheOwnerFindsTheGroupWithItsKey() {
        val (group, groceries) = casaWithMembers()
        val pad = Phone("0000000d", ana.account, FakeDriveUser(drive, "g-ana"))
        assertTrue("no key: the group waits for the invite link", pad.service.adoptListedFolders(ana.account).isEmpty())
        pad.keys.save(ana.keys.load(group.id)!!, group.id)
        val adopted = pad.service.adoptListedFolders(ana.account).single()
        assertTrue(adopted.ownedHere)
        pad.sync(group.id)
        assertEquals("Groceries", pad.title(group.id, groceries))
        pad.sync(group.id)
        ana.sync(group.id)
        assertEquals("the pad added itself to Ana's row", setOf("0000000a", "0000000d"), ana.local.load(group.id)?.activeMember(ana.account)?.deviceIds)
    }

    @Test fun accountDeletionLeavesAJoinedGroupAsAFormerMember() {
        val (group, _) = casaWithMembers(bruno)
        val folder = folderOf(ana, group.id)
        val exit = GroupExit(group.id, bruno.local.zone(group.id, bruno.account)!!, deletes = false, cloudUser = bruno.service.cloudUser())
        bruno.service.finish(exit, bruno.account)
        assertNull(drive.role("g-bruno", DriveSlotPlace.folderId(folder)))
        assertEquals(0, bruno.groupRows(group.id))
        ana.sync(group.id)
        val former = ana.local.load(group.id)!!.members.first { it.uid == bruno.account }
        assertTrue(former.isRemoved)
        assertEquals(GroupMember.FORMER_MEMBER_KEY, former.name)
    }

    @Test fun accountDeletionTrashesAnOwnedGroupAndRefusesAnotherGoogleAccount() {
        val (group, _) = casaWithMembers(bruno)
        val folder = folderOf(ana, group.id)
        val target = ana.local.zone(group.id, ana.account)!!
        val wrong = GroupExit(group.id, target, deletes = true, cloudUser = "g-someone")
        assertTrue(runCatching { ana.service.finish(wrong, ana.account) }.exceptionOrNull() is GroupServiceException.OtherCloudAccount)
        assertFalse(drive.folders.getValue(DriveSlotPlace.folderId(folder)).trashed)
        ana.service.finish(GroupExit(group.id, target, deletes = true, cloudUser = "g-ana"), ana.account)
        assertTrue(drive.folders.getValue(DriveSlotPlace.folderId(folder)).trashed)
        assertEquals(0, ana.groupRows(group.id))
        assertTrue(ana.relay.calls.contains("delete ${group.id}"))
    }

    // Notices (plan step 7a)

    private fun tokens(phone: Phone, group: String, uid: String) =
        GroupNoticeData.decodeTokens(phone.local.memberText(group, uid, GroupWire.PUSH_TOKENS))

    @Test fun eachPhonesPushAddressReachesTheOthersAndTheOwnerMakesTheNoticeKey() {
        val (group, _) = casaWithMembers(bruno)
        bruno.sync(group.id)
        ana.sync(group.id)
        val key = GroupNoticeData(ana.local).noticeKey(group.id)
        assertNotNull("the owner's phone made the notice key", key)
        assertTrue(key!!.contentEquals(GroupNoticeData(bruno.local).noticeKey(group.id)!!))
        assertEquals(mapOf("0000000b" to "token-of-0000000b-0000000000"), tokens(ana, group.id, bruno.account))
        assertEquals(mapOf("0000000a" to "token-of-0000000a-0000000000"), tokens(bruno, group.id, ana.account))
        assertEquals(listOf("token-of-0000000b-0000000000"), GroupNoticeData(ana.local).otherMembersTokens(group.id, ana.account))
    }

    @Test fun theSwitchOffTakesThePhonesAddressOutAndAViewOnlyPhoneWritesNothing() {
        val (group, _) = casaWithMembers(bruno, carla)
        bruno.sync(group.id)
        carla.sync(group.id)
        ana.sync(group.id)
        bruno.alertsOn = false
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals(emptyMap<String, String>(), tokens(ana, group.id, bruno.account))

        ana.service.updatePermissions(group.id, carla.account, GroupPermissions.viewOnly, ana.account)
        carla.sync(group.id)
        carla.pushToken = "token-new-carla-0000000000"
        carla.sync(group.id)
        ana.sync(group.id)
        assertEquals("a reader can write no file: the old address stays", mapOf("0000000c" to "token-of-0000000c-0000000000"),
            tokens(ana, group.id, carla.account))
    }

    // Sending (plan step 7d)

    @Test fun theFifthChangeSendsOneAlertNotFive() {
        val (group, groceries) = casaWithMembers(bruno)
        bruno.sync(group.id)
        ana.sync(group.id)
        bruno.sync(group.id)
        ana.noticeSpy.sent.clear()
        for (number in 1..5) {
            ana.local.write(group.id, SyncRowKey("transactions", groceries), mapOf("title" to SyncValue.Text("Groceries $number")))
            ana.sync(group.id)
            assertEquals("change $number", number, ana.noticeSpy.sent.size)
            assertEquals("one call to the relay, change $number", 1, ana.noticeSpy.sent.last().notices.size)
        }
        ana.sync(group.id)
        bruno.sync(group.id)
        ana.sync(group.id)
        assertEquals("nothing new, nothing told", 5, ana.noticeSpy.sent.size)
    }

    @Test fun anAlertGoesToTheOtherMembersPhonesWithTheRealText() {
        val (group, _) = casaWithMembers(bruno)
        bruno.sync(group.id)
        ana.sync(group.id)
        bruno.sync(group.id)
        ana.noticeSpy.sent.clear()
        bruno.noticeSpy.sent.clear()
        val pharmacy = bruno.addTransaction("Pharmacy", group.id)
        bruno.sync(group.id)
        val sent = bruno.noticeSpy.sent.single()
        assertEquals("never the maker's own phones", listOf("token-of-0000000a-0000000000"), sent.tokens)
        assertTrue(sent.key.contentEquals(GroupNoticeData(bruno.local).noticeKey(group.id)!!))
        assertEquals(setOf(SyncRowKey("transactions", pharmacy)), sent.rows)
        val content = GroupNoticeOutgoing.contents(group.id, sent.notices, sent.rows).first()
        val opened = GroupNoticeBox.open(GroupNoticeBox.seal(content, sent.key), sent.key)
        assertTrue("real text: ${opened.b}", opened.b.contains("Pharmacy"))
        assertTrue("the owner's phone keeps the group on the relay", ana.noticeSpy.registered.contains(group.id))
        assertTrue("a member never registers", bruno.noticeSpy.registered.isEmpty())
        // Ana's own pull of Bruno's change tells nobody.
        ana.sync(group.id)
        assertTrue(ana.noticeSpy.sent.isEmpty())
    }

    // View only addresses (plan step 7e)

    @Test fun aViewOnlyPhoneSendsASignedAddressThatTheOwnerWrites() {
        val (group, _) = casaWithMembers(bruno, carla)
        carla.sync(group.id)
        ana.sync(group.id)
        bruno.sync(group.id)
        val carlaKey = GroupNoticeData(ana.local).deviceKeys(group.id, carla.account)["0000000c"]
        assertEquals("written while Carla could write", carla.deviceKeys.signer(group.id, carla.account).publicKeyText, carlaKey)

        ana.service.updatePermissions(group.id, carla.account, GroupPermissions.viewOnly, ana.account)
        carla.sync(group.id)
        carla.pushToken = "token-new-carla-0000000000"
        carla.sync(group.id)
        val (address, tokens) = carla.noticeSpy.addresses.single()
        assertEquals("to the owner's phones only", listOf("token-of-0000000a-0000000000"), tokens)
        carla.sync(group.id)
        assertEquals("not again before 6 hours", 1, carla.noticeSpy.addresses.size)

        val box = com.arthurrios.finova.data.groups.GroupNoticeSender.addressBox(group.id, address, GroupNoticeData(carla.local).noticeKey(group.id)!!)
        assertEquals(GroupNoticeData.AddressOutcome.Written(group.id),
            GroupNoticeData(ana.local).acceptAddress(box, ana.account, System.currentTimeMillis() / 1000))
        ana.sync(group.id)
        bruno.sync(group.id)
        assertEquals(mapOf("0000000c" to "token-new-carla-0000000000"), tokens(bruno, group.id, carla.account))
        assertTrue("Bruno's alerts now reach Carla's new address",
            GroupNoticeData(bruno.local).otherMembersTokens(group.id, bruno.account).contains("token-new-carla-0000000000"))
    }

    @Test fun aViewOnlyMembersPhotoReachesEveryoneThroughTheOwner() {
        val (group, _) = casaWithMembers(bruno, carla)
        listOf(ana, carla, ana).forEach { it.sync(group.id) }
        ana.service.updatePermissions(group.id, carla.account, GroupPermissions.viewOnly, ana.account)
        carla.sync(group.id)
        // Google makes her a reader: she can not write a file. Her first photo comes after that.
        carla.photo = ByteArray(1_500) { (it * 7).toByte() }
        carla.sync(group.id)
        val (parts, tokens) = carla.noticeSpy.photos.single()
        assertEquals("to the owner's phones only", listOf("token-of-0000000a-0000000000"), tokens)
        val key = GroupNoticeData(carla.local).noticeKey(group.id)!!
        val outcomes = parts.map {
            GroupNoticeData(ana.local).acceptAddress(GroupPhotoRelay.box(group.id, it, key), ana.account, System.currentTimeMillis() / 1000)
        }
        assertEquals(GroupNoticeData.AddressOutcome.Written(group.id), outcomes.last())
        listOf(ana, bruno, carla, carla).forEach { it.sync(group.id) }
        for (phone in listOf(ana, bruno, carla)) {
            org.junit.Assert.assertArrayEquals(carla.photo, GroupMemberPhotos(phone.local).load(group.id)[carla.account])
        }
        assertEquals("on her row: not sent again", 1, carla.noticeSpy.photos.size)
        assertTrue("still View only", bruno.local.load(group.id)!!.activeMember(carla.account)!!.isViewOnly)
    }

    @Test fun anEarlierMemberSeesALaterOneEvenWhenTheOwnersFileComesFirst() {
        // Bruno reads Ana's endorsement of Carla's phone (device "0000000a" sorts first) before
        // Carla's own join file, in one pull.
        val (group, _) = casaWithMembers(bruno, carla)
        bruno.sync(group.id)
        val seen = bruno.local.load(group.id)!!.activeMember(carla.account)
        assertNotNull("Bruno sees Carla", seen)
        assertEquals(setOf("0000000c"), seen!!.deviceIds)
        assertEquals("g-carla", seen.cloudId)
        val rent = carla.addTransaction("Rent", group.id)
        carla.sync(group.id)
        bruno.sync(group.id)
        assertEquals("and accepts her changes", "Rent", bruno.title(group.id, rent))
    }

    @Test fun theOwnerRenamesTheGroupAndAMemberCanNot() {
        val (group, _) = casaWithMembers(bruno)
        ana.service.rename(group.id, "  Casa da praia  ", ana.account)
        bruno.sync(group.id)
        assertEquals("Casa da praia", bruno.local.load(group.id)!!.name)
        val refused = runCatching { bruno.service.rename(group.id, "Mine", bruno.account) }.exceptionOrNull()
        assertTrue(refused is GroupServiceException.NotAllowed)
        ana.service.rename(group.id, "x".repeat(60), ana.account)
        assertEquals(GroupDriveService.MAX_NAME_LENGTH, ana.local.load(group.id)!!.name.length)
    }

    @Test fun anAccountDeleteDeletesOwnedGroupsAndLeavesJoinedOnes() {
        val (casa, _) = casaWithMembers(bruno)
        val exits = ana.service.accountExits(ana.account)
        assertEquals(listOf(casa.id to true), exits.map { it.groupId to it.deletes })
        assertEquals(listOf("Casa" to 1), ana.service.ownedGroupsWithOtherMembers(ana.account))
        val brunoExits = bruno.service.accountExits(bruno.account)
        assertEquals("Bruno leaves, never deletes", listOf(casa.id to false), brunoExits.map { it.groupId to it.deletes })
        assertTrue(bruno.service.ownedGroupsWithOtherMembers(bruno.account).isEmpty())
    }
}

/** Every Drive group test again, with a group made of slot files (as the app makes them now). */
class GroupDriveSlotServiceTest : GroupDriveServiceTest() {
    override val usesSlots get() = true
}
