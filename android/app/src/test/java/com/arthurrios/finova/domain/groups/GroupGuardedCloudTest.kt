package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.FakeSyncCloud
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.InMemorySyncStore
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncCloud
import com.arthurrios.finova.domain.sync.SyncPullPage
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A group space in the cloud: rows plus who saved each record last (Drive: the file's owner). */
private class StampedSpace {
    val inner = FakeSyncCloud()
    val savers = mutableMapOf<SyncRowKey, String>()

    fun push(changes: List<SyncChange>, saver: String, device: String) {
        inner.push(changes, device)
        for (change in changes) savers[SyncRowKey(change.table, change.id)] = saver
    }

    fun pull(after: String?, limit: Int): SyncPullPage {
        val page = inner.pull(after, limit)
        return page.copy(changes = page.changes.map { it.copy(savedBy = savers[SyncRowKey(it.table, it.id)]) })
    }

    fun row(key: SyncRowKey): SyncRowState? = inner.rows[key]?.first
}

/** The space as one login reaches it. */
private class StampedView(val space: StampedSpace, val saver: String) : SyncCloud {
    override fun accountMarker() = space.inner.accountMarker()
    override fun claim(account: String) = space.inner.claim(account)
    override fun push(changes: List<SyncChange>, device: String) = space.push(changes, saver, device)
    override fun pull(after: String?, limit: Int) = space.pull(after, limit)
}

/**
 * The guarded-cloud parts of iOS `GroupCloudSyncTests.swift` that need no database, on an in-memory
 * store and a fake cloud that stamps every save with the saver's cloud identity. The iOS tests run
 * through `GroupSyncController` and a real database; these call [GroupGuardedCloud] (and
 * [SyncSession]) directly.
 */
class GroupGuardedCloudTest {
    private val g1 = "group-one"
    private val ana = "acct-a"; private val bruno = "acct-b"
    private val anaPhone = "0000000a"; private val brunoPhone = "0000000b"; private val strangerPhone = "0000000c"
    private var tick = 1_800_000_000_000L

    private fun clock(device: String): HybridLogicalClock = HybridLogicalClock(++tick, 0, device)

    private fun change(table: String, id: String, values: Map<String, SyncValue>, device: String) =
        SyncChange(table, id, values, values.mapValues { clock(device) })

    private fun text(s: String) = SyncValue.Text(s)

    private fun groupRow() = change(GroupWire.GROUPS_TABLE, g1, mapOf(
        "name" to text("Casa"), "currency" to text("BRL"), GroupWire.OWNER_UID to text(ana)), anaPhone)

    private fun memberRow(uid: String, name: String, role: GroupRole, device: String, cloudId: String, writer: String = anaPhone) =
        change(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(g1, uid), mapOf(
            GroupWire.UID to text(uid), "name" to text(name), GroupWire.ROLE to text(role.wire),
            GroupWire.PERMISSIONS to text((if (role == GroupRole.OWNER) GroupPermissions.fullAccess else GroupPermissions.memberDefault).asJSON),
            GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(device)), GroupWire.CLOUD_ID to text(cloudId),
            GroupWire.IS_REMOVED to SyncValue.Bool(false),
        ), writer)

    private fun tx(id: String, title: String, maker: String, device: String) = change("transactions", id, mapOf(
        "title" to text(title), "amount" to SyncValue.Int(5000), GroupWire.CREATED_BY to text(maker)), device)

    /** The group as both phones know it after the first pull. */
    private fun known(): FamilyGroup {
        val base = FamilyGroup(id = g1, name = "Casa", ownerUid = ana, ownerName = "Ana")
        return base.copy(members = listOf(
            base.members[0].copy(deviceIds = setOf(anaPhone), cloudId = "_ana"),
            GroupMember.create(bruno, "Bruno", deviceIds = setOf(brunoPhone), cloudId = "_bruno"),
        ))
    }

    /** A space holding the group, both member rows (saved by the owner) and Ana's transaction. */
    private fun seeded(): StampedSpace = StampedSpace().apply {
        push(listOf(groupRow(), memberRow(ana, "Ana", GroupRole.OWNER, anaPhone, "_ana"),
            memberRow(bruno, "Bruno", GroupRole.MEMBER, brunoPhone, "_bruno"), tx("t-groceries", "Groceries", ana, anaPhone)),
            "_ana", anaPhone)
    }

    private fun guarded(
        space: StampedSpace, me: String, myCloudId: String, zoneOwner: String, store: InMemorySyncStore,
        group: () -> FamilyGroup?,
    ) = GroupGuardedCloud(StampedView(space, myCloudId), g1, me, myCloudId, zoneOwner, store, loadGroup = group)

    @Test fun groupCloudHasNoAccountMarkerAndNeverClaims() {
        val space = StampedSpace()
        space.inner.marker = "somebody-else"
        val cloud = guarded(space, bruno, "_bruno", "_ana", InMemorySyncStore(bruno, false, null)) { null }
        assertNull(cloud.accountMarker())
        cloud.claim(bruno)
        assertEquals("claim is never forwarded", "somebody-else", space.inner.marker)

        // Members are other accounts: a session of B on A's space is not an account mismatch.
        val store = InMemorySyncStore(bruno, false, null)
        val report = SyncSession(store, guarded(seeded().also { it.inner.marker = "somebody-else" }, bruno, "_bruno", "_ana", store) { null },
            HybridLogicalClockGenerator(brunoPhone)).run()
        assertEquals(SyncRunStatus.Ok, report.status)
    }

    @Test fun bootstrapTakesTheOwnersRowsAndRefusesUnknownDevices() {
        val space = seeded()
        // A phone of no member writes a row into the space (it has folder access, nothing else).
        space.push(listOf(tx("stranger-row", "Mine now", "x", strangerPhone)), "_x", strangerPhone)

        val store = InMemorySyncStore(bruno, false, null)
        val cloud = guarded(space, bruno, "_bruno", "_ana", store) { null }
        val report = SyncSession(store, cloud, HybridLogicalClockGenerator(brunoPhone)).run()

        assertEquals(SyncRunStatus.Ok, report.status)
        assertEquals(text("Groceries"), store.rows[SyncRowKey("transactions", "t-groceries")]?.values?.get("title"))
        assertNull(store.rows[SyncRowKey("transactions", "stranger-row")])
        assertTrue(store.rows.containsKey(SyncRowKey(GroupWire.GROUPS_TABLE, g1)))
        assertTrue(store.rows.containsKey(SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(g1, ana))))
        assertTrue(store.rows.containsKey(SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(g1, bruno))))
        assertTrue(store.firstPullDone)
        assertEquals(GroupChangeRefusal.UnknownDevice, cloud.refusals[SyncRowKey("transactions", "stranger-row")]?.get("title"))
        assertEquals(ana, cloud.makers[SyncRowKey("transactions", "t-groceries")])
    }

    @Test fun bootstrapRefusesAGroupNotSavedByTheZoneOwner() {
        val space = StampedSpace()
        // The rows reach the space, but the cloud says someone else saved them.
        space.push(listOf(groupRow(), memberRow(ana, "Ana", GroupRole.OWNER, anaPhone, "_ana"), tx("t1", "Groceries", ana, anaPhone)),
            "_mallory", anaPhone)
        val store = InMemorySyncStore(bruno, false, null)
        val report = SyncSession(store, guarded(space, bruno, "_bruno", "_ana", store) { null }, HybridLogicalClockGenerator(brunoPhone)).run()
        assertEquals(emptySet<SyncRowKey>(), report.changed)
        assertTrue(store.rows.isEmpty())
    }

    @Test fun refusedEditIsDroppedAndTheOwnerPutsTheValueBack() {
        val space = seeded()
        // Ana's phone already holds everything up to here.
        val store = InMemorySyncStore(ana, true, null)
        SyncSession(store, guarded(space, ana, "_ana", GroupGuardedCloud.CURRENT_USER, store) { known() },
            HybridLogicalClockGenerator(anaPhone)).run()
        val key = SyncRowKey("transactions", "t-groceries")

        // B (Member default: edit own only) edits A's row.
        space.push(listOf(change("transactions", "t-groceries", mapOf("title" to text("Hacked")), brunoPhone)), "_bruno", brunoPhone)
        assertEquals("the space holds what B sent", text("Hacked"), space.row(key)?.values?.get("title"))

        val cloud = guarded(space, ana, "_ana", GroupGuardedCloud.CURRENT_USER, store) { known() }
        SyncSession(store, cloud, HybridLogicalClockGenerator(anaPhone)).run()
        assertEquals("the refused field is not merged", text("Groceries"), store.rows[key]?.values?.get("title"))
        assertEquals(setOf("title"), cloud.restores[key])
        assertEquals(GroupChangeRefusal.NotAllowed(GroupDenial.NO_PERMISSION), cloud.refusals[key]?.get("title"))
    }

    @Test fun aMemberDoesNotRestore() {
        val space = seeded()
        val store = InMemorySyncStore(bruno, false, null)
        SyncSession(store, guarded(space, bruno, "_bruno", "_ana", store) { known() }, HybridLogicalClockGenerator(brunoPhone)).run()
        space.push(listOf(change("transactions", "t-groceries", mapOf("title" to text("x")), strangerPhone)), "_x", strangerPhone)
        val cloud = guarded(space, bruno, "_bruno", "_ana", store) { known() }
        SyncSession(store, cloud, HybridLogicalClockGenerator(brunoPhone)).run()
        assertTrue(cloud.restores.isEmpty())
        assertTrue(cloud.refusals.isNotEmpty())
    }

    @Test fun dataFromAPhoneOfNoMemberIsRefusedAfterBootstrapToo() {
        val space = seeded()
        val store = InMemorySyncStore(bruno, false, null)
        SyncSession(store, guarded(space, bruno, "_bruno", "_ana", store) { known() }, HybridLogicalClockGenerator(brunoPhone)).run()
        space.push(listOf(tx("late-stranger", "x", bruno, strangerPhone)), "_bruno", strangerPhone)
        SyncSession(store, guarded(space, bruno, "_bruno", "_ana", store) { known() }, HybridLogicalClockGenerator(brunoPhone)).run()
        assertNull(store.rows[SyncRowKey("transactions", "late-stranger")])
    }

    @Test fun aMembersOwnRowAcceptsTheirChangeAndTheOwnerVouchesForANewPhone() {
        val space = seeded()
        val store = InMemorySyncStore(ana, true, null)
        SyncSession(store, guarded(space, ana, "_ana", GroupGuardedCloud.CURRENT_USER, store) { known() },
            HybridLogicalClockGenerator(anaPhone)).run()
        val row = GroupWire.memberRowUuid(g1, bruno)
        val newPhone = "0000000f"
        space.push(listOf(change(GroupWire.MEMBERS_TABLE, row,
            mapOf(GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(brunoPhone, newPhone))), newPhone)), "_bruno", newPhone)
        val cloud = guarded(space, ana, "_ana", GroupGuardedCloud.CURRENT_USER, store) { known() }
        SyncSession(store, cloud, HybridLogicalClockGenerator(anaPhone)).run()
        val key = SyncRowKey(GroupWire.MEMBERS_TABLE, row)
        assertEquals(setOf(brunoPhone, newPhone), GroupWire.decodeDeviceIds(store.rows[key]?.values?.get(GroupWire.DEVICE_IDS)))
        assertEquals(setOf(key), cloud.endorsements)
        assertTrue(cloud.before.containsKey(key))
    }

    /** iOS `testAReadOnlyMembersOwnAddressFieldIsNeverSent`, at the push. */
    @Test fun aReadOnlyMembersOwnAddressFieldIsNeverSent() {
        val space = StampedSpace()
        val viewOnly = known().let { g -> g.copy(members = g.members.map { if (it.uid == bruno) it.copy(permissions = GroupPermissions.viewOnly) else it }) }
        val cloud = guarded(space, bruno, "_bruno", "_ana", InMemorySyncStore(bruno, true, null)) { viewOnly }
        val myRow = GroupWire.memberRowUuid(g1, bruno)
        val address = change(GroupWire.MEMBERS_TABLE, myRow, mapOf(GroupWire.PUSH_TOKENS to text("[\"token\"]")), brunoPhone)
        val other = tx("t1", "Bread", bruno, brunoPhone)
        cloud.push(listOf(address, other), brunoPhone)
        assertNull(space.row(SyncRowKey(GroupWire.MEMBERS_TABLE, myRow)))
        assertTrue(space.row(SyncRowKey("transactions", "t1")) != null)
        assertEquals(listOf(other), cloud.sent)

        // A member who can write sends it.
        val writer = guarded(space, bruno, "_bruno", "_ana", InMemorySyncStore(bruno, true, null)) { known() }
        writer.push(listOf(address), brunoPhone)
        assertTrue(space.row(SyncRowKey(GroupWire.MEMBERS_TABLE, myRow)) != null)
    }

    @Test fun withoutOwnAddressKeepsOtherPhonesAndClearedAddresses() {
        val myRow = GroupWire.memberRowUuid(g1, bruno)
        val byOtherPhone = change(GroupWire.MEMBERS_TABLE, myRow, mapOf(GroupWire.PUSH_TOKENS to text("[]")), "0000000f")
        val cleared = change(GroupWire.MEMBERS_TABLE, myRow, mapOf(GroupWire.PUSH_TOKENS to SyncValue.Null), brunoPhone)
        val othersRow = change(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(g1, ana), mapOf(GroupWire.PUSH_TOKENS to text("[]")), brunoPhone)
        val all = listOf(byOtherPhone, cleared, othersRow)
        assertEquals(all, GroupGuardedCloud.withoutOwnAddress(all, g1, bruno, brunoPhone))
    }

    @Test fun aViewOnlyPhoneDoesNotSendItsPhoto() {
        val myRow = GroupWire.memberRowUuid(g1, bruno)
        val mine = change(GroupWire.MEMBERS_TABLE, myRow, mapOf(GroupWire.PHOTO to text("AQID")), brunoPhone)
        assertEquals(emptyList<Any>(), GroupGuardedCloud.withoutOwnAddress(listOf(mine), g1, bruno, brunoPhone))
    }

    @Test fun cloudKitsThisLoginNameIsNormalized() {
        val cloud = guarded(StampedSpace(), ana, "_ana", GroupGuardedCloud.CURRENT_USER, InMemorySyncStore(ana, true, null)) { null }
        assertEquals("_ana", cloud.normalize(GroupGuardedCloud.CURRENT_USER))
        assertEquals("_x", cloud.normalize("_x"))
    }
}
