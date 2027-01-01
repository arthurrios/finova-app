package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.groups.GroupChangeRefusal.FixedField
import com.arthurrios.finova.domain.groups.GroupChangeRefusal.MakerMismatch
import com.arthurrios.finova.domain.groups.GroupChangeRefusal.NotAllowed
import com.arthurrios.finova.domain.groups.GroupChangeRefusal.UnknownDevice
import com.arthurrios.finova.domain.groups.GroupChangeRefusal.UnverifiedDevice
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of iOS `GroupChangeGuardTests.swift`: every phone checks every incoming group change by the
 * device id in each field clock, and member rows by the identity the cloud stamped on the save.
 */
class GroupChangeGuardTest {
    private val owner = "uid-owner"; private val bia = "uid-bia"; private val dani = "uid-dani"
    private val cadu = "uid-cadu"; private val eve = "uid-eve"
    private val ownerPhone = "0000000a"; private val biaPhone = "0000000b"; private val daniPhone = "0000000d"
    private val caduPhone = "0000000c"; private val evePhone = "0000000e"; private val biaNewPhone = "0000000f"
    private val strangerPhone = "000000ff"

    private fun group(bia: GroupPermissions = GroupPermissions.memberDefault): FamilyGroup {
        val base = FamilyGroup(id = "G1", name = "Casa", ownerUid = owner, ownerName = "Ana")
        return base.copy(
            members = listOf(
                base.members[0].copy(deviceIds = setOf(ownerPhone), cloudId = "_ckOwner"),
                GroupMember.create(this.bia, "Bia", permissions = bia, deviceIds = setOf(biaPhone), cloudId = "_ckBia"),
                GroupMember.create(dani, "Dani", deviceIds = setOf(daniPhone), cloudId = "_ckDani"),
                GroupMember.create(cadu, "Cadu", isRemoved = true, deviceIds = setOf(caduPhone)),
            ),
        )
    }

    private var tick = 1_000L

    private fun clock(device: String): HybridLogicalClock {
        tick += 1
        return HybridLogicalClock(tick, 0, device)
    }

    private fun change(table: String, values: Map<String, SyncValue>, by: String, id: String = "T1") =
        SyncChange(table, id, values, values.mapValues { clock(by) }, 1)

    private fun text(s: String) = SyncValue.Text(s)
    private fun int(i: Long) = SyncValue.Int(i)
    private fun bool(b: Boolean) = SyncValue.Bool(b)

    /** A local row made by `maker`, with old clocks. */
    private fun localRow(maker: String?, extra: Map<String, SyncValue> = emptyMap()): SyncRowState {
        val values = mutableMapOf<String, SyncValue>("title" to text("Market"), "amount" to int(5000), SYNC_DELETED_FIELD to bool(false))
        if (maker != null) values[GroupWire.CREATED_BY] = text(maker)
        values += extra
        val old = HybridLogicalClock(10, 0, ownerPhone)
        return SyncRowState(values, values.mapValues { old })
    }

    private fun check(change: SyncChange, local: SyncRowState?, bia: GroupPermissions = GroupPermissions.memberDefault, saver: String? = null) =
        GroupChangeGuard.check(change, local, group(bia), saver)

    private val noPermission = NotAllowed(GroupDenial.NO_PERMISSION)
    private val onlyOwner = NotAllowed(GroupDenial.ONLY_OWNER)

    // ---- Data rows

    @Test fun memberCreatesOwnTransaction() {
        val new = change("transactions", mapOf("title" to text("Bread"), "amount" to int(900), GroupWire.CREATED_BY to text(bia)), biaPhone)
        assertTrue(check(new, null).isClean)
    }

    @Test fun newRowMustNameItsRealMaker() {
        val forged = change("transactions", mapOf("title" to text("Bread"), GroupWire.CREATED_BY to text(owner)), biaPhone)
        val verdict = check(forged, null, GroupPermissions.fullAccess)
        assertNull(verdict.accepted)
        assertEquals(MakerMismatch, verdict.refused["title"])
    }

    /** A phone that was offline pulls one merged record: Bia's new row plus Dani's later edit. */
    @Test fun mergedNewRowKeepsAnotherMembersAllowedEdit() {
        val merged = SyncChange("transactions", "T1",
            mapOf("title" to text("Bread"), "amount" to int(1200), GroupWire.CREATED_BY to text(bia)),
            mapOf("title" to clock(biaPhone), GroupWire.CREATED_BY to clock(biaPhone), "amount" to clock(ownerPhone)), 1)
        val verdict = check(merged, null)
        assertTrue(verdict.isClean)
        assertEquals(int(1200), verdict.accepted?.values?.get("amount"))
    }

    @Test fun mergedNewRowRefusesAnEditTheEditorMayNotMake() {
        // Dani has the member default: she may not edit Bia's row. Only her field is refused.
        val merged = SyncChange("transactions", "T1",
            mapOf("title" to text("Bread"), "amount" to int(1200), GroupWire.CREATED_BY to text(bia)),
            mapOf("title" to clock(biaPhone), GroupWire.CREATED_BY to clock(biaPhone), "amount" to clock(daniPhone)), 1)
        val verdict = check(merged, null)
        assertEquals(mapOf("amount" to noPermission), verdict.refused)
        assertEquals(text("Bread"), verdict.accepted?.values?.get("title"))
    }

    @Test fun mergedNewRowWithAForgedMakerIsRefusedWhole() {
        // The maker field names Bia but is signed by Dani's phone: nothing is kept.
        val forged = SyncChange("transactions", "T1",
            mapOf("title" to text("Bread"), GroupWire.CREATED_BY to text(bia)),
            mapOf("title" to clock(ownerPhone), GroupWire.CREATED_BY to clock(daniPhone)), 1)
        val verdict = check(forged, null)
        assertNull(verdict.accepted)
        assertEquals(MakerMismatch, verdict.refused["title"])
    }

    @Test fun makerNeverChanges() {
        val move = change("transactions", mapOf(GroupWire.CREATED_BY to text(bia)), ownerPhone)
        assertEquals(MakerMismatch, check(move, localRow(owner)).refused[GroupWire.CREATED_BY])
    }

    @Test fun editOfOthersRowNeedsEditAll() {
        val edit = change("transactions", mapOf("amount" to int(1)), biaPhone)
        assertEquals(noPermission, check(edit, localRow(owner)).refused["amount"])
        assertTrue(check(edit, localRow(owner), GroupPermissions.fullAccess).isClean)
        assertTrue(check(edit, localRow(bia)).isClean)
    }

    @Test fun deleteAndBringBackNeedDeleteSwitch() {
        val delete = change("transactions", mapOf(SYNC_DELETED_FIELD to bool(true)), biaPhone)
        assertTrue(check(delete, localRow(bia)).isClean)
        assertEquals(noPermission, check(delete, localRow(owner)).refused[SYNC_DELETED_FIELD])
        val back = change("transactions", mapOf(SYNC_DELETED_FIELD to bool(false)), biaPhone)
        assertEquals(noPermission, check(back, localRow(owner)).refused[SYNC_DELETED_FIELD])
    }

    /** The first download of a phone that joins after Cadu left. */
    @Test fun whatWasRightBeforeIsTakenInTheFirstDownload() {
        val made = change("transactions", mapOf("title" to text("Bread"), GroupWire.CREATED_BY to text(cadu)), caduPhone)
        val deleted = change("transactions", mapOf(SYNC_DELETED_FIELD to bool(true)), caduPhone)
        val left = GroupHistory(mapOf(cadu to clock(ownerPhone)))
        val after = change("transactions", mapOf("title" to text("Later"), GroupWire.CREATED_BY to text(cadu)), caduPhone, "T2")
        fun first(change: SyncChange, local: SyncRowState? = null) = GroupChangeGuard.check(change, local, group(), null, history = left)
        assertTrue(first(made).isClean)
        assertNull("made after they left", first(after).accepted)
        assertNull("a normal read", check(made, null).accepted)
        assertTrue("a row of someone else that they deleted", first(deleted, localRow(owner)).isClean)
        assertNull(check(deleted, localRow(owner)).accepted)
        // Dani could edit every row once; now only their own.
        val old = change("transactions", mapOf("amount" to int(5)), daniPhone)
        val limited = GroupHistory(left.until + (dani to clock(ownerPhone)))
        assertTrue(GroupChangeGuard.check(old, localRow(owner), group(), null, history = limited).isClean)
        val refused = change("transactions", mapOf("amount" to int(6)), daniPhone)
        assertNull("after the limit", GroupChangeGuard.check(refused, localRow(owner), group(), null, history = limited).accepted)

        // One record: Cadu's row with a later edit. Bia may edit every row, Dani may not.
        fun merged(editor: String) = SyncChange("transactions", "T3", made.values + ("amount" to int(7)), made.clocks + ("amount" to clock(editor)), 1)
        fun judged(change: SyncChange) = GroupChangeGuard.check(change, null, group(GroupPermissions.fullAccess), null, history = left)
        assertTrue(judged(merged(biaPhone)).isClean)
        assertEquals(setOf("amount"), judged(merged(daniPhone)).refused.keys)

        val forged = change("transactions", mapOf("title" to text("X"), GroupWire.CREATED_BY to text(cadu)), daniPhone)
        assertNull("the maker is who made it", first(forged).accepted)
        assertEquals(setOf(GroupWire.CREATED_BY), first(change("transactions", mapOf(GroupWire.CREATED_BY to text(dani)), daniPhone), localRow(owner)).refused.keys)
        assertNull(first(change("transactions", mapOf("title" to text("X"), GroupWire.CREATED_BY to text(cadu)), strangerPhone)).accepted)
        assertNull("the group's own row", first(change(GroupWire.GROUPS_TABLE, mapOf("name" to text("X")), daniPhone, "G1")).accepted)
    }

    @Test fun unknownAndRemovedPhonesAreRefused() {
        val edit = change("transactions", mapOf("amount" to int(1)), strangerPhone)
        assertEquals(UnknownDevice, check(edit, localRow(owner)).refused["amount"])
        val late = change("transactions", mapOf("amount" to int(1)), caduPhone)
        assertEquals(UnknownDevice, check(late, localRow(cadu)).refused["amount"])
    }

    @Test fun onlyNewerFieldsAreJudged() {
        // A whole row comes back from the cloud: old fields (same clocks) are not changes.
        val local = localRow(owner)
        val whole = SyncChange("transactions", "T1",
            local.values + ("title" to text("Market, Saturday")), local.clocks + ("title" to clock(ownerPhone)), 1)
        assertTrue(check(whole, local).isClean)
    }

    @Test fun mixedChangeKeepsTheAllowedFields() {
        val mixed = SyncChange("transactions", "T1", mapOf("title" to text("x"), "amount" to int(1)),
            mapOf("title" to clock(ownerPhone), "amount" to clock(biaPhone)), 1)
        val verdict = check(mixed, localRow(owner))
        assertEquals(mapOf("title" to text("x")), verdict.accepted?.values)
        assertEquals(mapOf("amount" to noPermission), verdict.refused)
    }

    @Test fun cardsNeedTheirOwnSwitch() {
        val card = change("credit_cards", mapOf("name" to text("Nubank"), GroupWire.CREATED_BY to text(bia)), biaPhone)
        assertEquals(noPermission, check(card, null).refused["name"])
        assertTrue(check(card, null, GroupPermissions.fullAccess).isClean)
    }

    @Test fun tablesWithNoSwitchAreOwnerOnly() {
        val wallet = change("wallets", mapOf("name" to text("USD")), biaPhone)
        assertEquals(onlyOwner, check(wallet, null, GroupPermissions.fullAccess).refused["name"])
        assertTrue(check(change("wallets", mapOf("name" to text("USD")), ownerPhone), null).isClean)
    }

    @Test fun walletMoneyAndBudgetsFollowTheMembersSwitches() {
        // By default a member adds money moves and budgets, but does not change the owner's.
        for (table in listOf("wallet_entries", "currency_budgets", "currency_budget_allocations")) {
            val edit = change(table, mapOf("amount" to int(1)), biaPhone)
            assertEquals(table, noPermission, check(edit, localRow(owner)).refused["amount"])
            assertTrue(table, check(edit, localRow(owner), GroupPermissions.fullAccess).isClean)
        }
    }

    @Test fun groupInfoIsOwnerOnly() {
        val info = localRow(null, mapOf(GroupWire.OWNER_UID to text(owner)))
        val rename = change(GroupWire.GROUPS_TABLE, mapOf("name" to text("Nossa casa")), biaPhone, "G1")
        assertEquals(onlyOwner, check(rename, info, GroupPermissions.fullAccess).refused["name"])
        assertTrue(check(change(GroupWire.GROUPS_TABLE, mapOf("name" to text("Nossa casa")), ownerPhone, "G1"), info).isClean)
        val adjust = change(GroupWire.GROUPS_TABLE, mapOf("balance_offset" to int(900)), biaPhone, "G1")
        assertEquals(onlyOwner, check(adjust, info, GroupPermissions.fullAccess).refused["balance_offset"])
        assertTrue(check(change(GroupWire.GROUPS_TABLE, mapOf("balance_offset" to int(900)), ownerPhone, "G1"), info).isClean)
        val takeOver = change(GroupWire.GROUPS_TABLE, mapOf(GroupWire.OWNER_UID to text(bia)), ownerPhone, "G1")
        assertEquals(FixedField, check(takeOver, info).refused[GroupWire.OWNER_UID])
    }

    // ---- Member rows

    private fun joinRow(uid: String, cloudId: String, permissions: GroupPermissions = GroupPermissions.memberDefault, role: GroupRole = GroupRole.MEMBER) =
        change(GroupWire.MEMBERS_TABLE, mapOf(
            GroupWire.UID to text(uid), "name" to text("Eve"), GroupWire.ROLE to text(role.wire),
            GroupWire.PERMISSIONS to text(permissions.asJSON), GroupWire.CLOUD_ID to text(cloudId),
            GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(evePhone)), GroupWire.IS_REMOVED to bool(false),
        ), evePhone, GroupWire.memberRowUuid("G1", uid))

    @Test fun aNewMemberJoinsWithDefaults() {
        assertTrue(check(joinRow(eve, "_ckEve"), null, saver = "_ckEve").isClean)
    }

    @Test fun aJoinerCanNotGiveThemselfMore() {
        val verdict = check(joinRow(eve, "_ckEve", GroupPermissions.fullAccess), null, saver = "_ckEve")
        assertEquals(onlyOwner, verdict.refused[GroupWire.PERMISSIONS])
        assertEquals(FixedField, check(joinRow(eve, "_ckEve", role = GroupRole.OWNER), null, saver = "_ckEve").refused[GroupWire.ROLE])
    }

    @Test fun aJoinNeedsTheCloudsProof() {
        val verdict = check(joinRow(eve, "_ckEve"), null, saver = "_ckSomeoneElse")
        assertNull(verdict.accepted)
        assertEquals(UnverifiedDevice, verdict.refused[GroupWire.UID])
        assertNull(check(joinRow(eve, "_ckEve"), null, saver = null).accepted)
        assertNull("nobody joins as the owner", check(joinRow(owner, "_ckEve"), null, saver = "_ckEve").accepted)
    }

    private fun biaRow() = localRow(null, mapOf(
        GroupWire.UID to text(bia), GroupWire.CLOUD_ID to text("_ckBia"),
        GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(biaPhone)),
        GroupWire.PERMISSIONS to text(GroupPermissions.memberDefault.asJSON),
    ))

    @Test fun onlyTheMemberOrTheOwnerMayChangeWhereTheMembersAlertsGo() {
        for (field in listOf(GroupWire.PUSH_TOKENS, GroupWire.DEVICE_KEYS)) {
            // Dani's changed app puts Bia's phone id on the field clock: only the cloud's stamp tells.
            val forged = change(GroupWire.MEMBERS_TABLE, mapOf(field to text("{\"$biaPhone\":\"dani\"}")), biaPhone, "M-bia")
            assertEquals(field, UnverifiedDevice, check(forged, biaRow(), saver = "_ckDani").refused[field])
            assertEquals(field, UnverifiedDevice, check(forged, biaRow(), saver = null).refused[field])
            assertTrue("Bia herself", check(forged, biaRow(), saver = "_ckBia").isClean)
            val byOwner = change(GroupWire.MEMBERS_TABLE, mapOf(field to text("{}")), ownerPhone, "M-bia")
            assertTrue("the owner", GroupChangeGuard.check(byOwner, biaRow(), group(), "_ckOwner", savedByZoneOwner = true).isClean)
            assertEquals("the owner's phone id on a save Dani made", UnverifiedDevice,
                check(byOwner, biaRow(), saver = "_ckDani").refused[field])
        }
    }

    @Test fun aNewPhoneOfTheOwnerRegistersInTheDriveCopyOfAnICloudGroup() {
        val row = localRow(null, mapOf(
            GroupWire.UID to text(owner), GroupWire.CLOUD_ID to text("_ckOwner"),
            GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(ownerPhone)),
        ))
        val add = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(ownerPhone, "0000beef"))), "0000beef", "M-owner")
        assertTrue(GroupChangeGuard.check(add, row, group(), "1000000001", savedByZoneOwner = true).isClean)
        assertEquals("anyone else", UnverifiedDevice, check(add, row, saver = "1000000002").refused[GroupWire.DEVICE_IDS])
    }

    @Test fun aNewPhoneOfAMemberRegistersWithTheCloudsProof() {
        val add = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(biaPhone, biaNewPhone))), biaNewPhone, "M-bia")
        assertTrue(check(add, biaRow(), saver = "_ckBia").isClean)
        assertEquals(UnverifiedDevice, check(add, biaRow(), saver = "_ckDani").refused[GroupWire.DEVICE_IDS])
        val swap = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(biaNewPhone))), biaNewPhone, "M-bia")
        assertEquals("an unknown phone may only add itself", UnverifiedDevice,
            check(swap, biaRow(), saver = "_ckBia").refused[GroupWire.DEVICE_IDS])
    }

    @Test fun nobodyAddsAPhoneToAnotherMember() {
        val add = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(setOf(biaPhone, daniPhone))), daniPhone, "M-bia")
        assertEquals(noPermission, check(add, biaRow(), saver = "_ckDani").refused[GroupWire.DEVICE_IDS])
    }

    @Test fun aMemberEditsOnlyTheirOwnSafeFields() {
        val publish = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.PUBLISHES to bool(true)), biaPhone, "M-bia")
        assertTrue(check(publish, biaRow()).isClean)
        val promote = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.PERMISSIONS to text(GroupPermissions.fullAccess.asJSON)), biaPhone, "M-bia")
        assertEquals(onlyOwner, check(promote, biaRow(), GroupPermissions.fullAccess).refused[GroupWire.PERMISSIONS])
        val rename = change(GroupWire.MEMBERS_TABLE, mapOf("name" to text("B")), daniPhone, "M-bia")
        assertEquals(onlyOwner, check(rename, biaRow()).refused["name"])
        val ownerSets = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.PERMISSIONS to text(GroupPermissions.fullAccess.asJSON)), ownerPhone, "M-bia")
        assertTrue(check(ownerSets, biaRow()).isClean)
        // The cloud identity is fixed, even for the owner, until the group moved to Google Drive.
        val recloud = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.CLOUD_ID to text("_ckX")), ownerPhone, "M-bia")
        assertEquals(FixedField, check(recloud, biaRow()).refused[GroupWire.CLOUD_ID])
        val selfRecloud = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.CLOUD_ID to text("_ckX")), biaPhone, "M-bia")
        assertEquals(FixedField, check(selfRecloud, biaRow()).refused[GroupWire.CLOUD_ID])
        val otherRecloud = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.CLOUD_ID to text("_ckX")), daniPhone, "M-bia")
        assertEquals(FixedField, check(otherRecloud, biaRow()).refused[GroupWire.CLOUD_ID])
    }

    /**
     * Moving a group to Google Drive: the owner may set a member's Google account only once the group
     * row says it moved; each member writes only their own move fields; only the owner marks the move.
     */
    @Test fun moveToDriveFieldsFollowTheGuard() {
        val moved = group().copy(hasMoved = true)
        fun checkMoved(change: SyncChange, local: SyncRowState?) = GroupChangeGuard.check(change, local, moved, null)
        val recloud = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.CLOUD_ID to text("g-bia")), ownerPhone, "M-bia")
        assertTrue("owner, moved group", checkMoved(recloud, biaRow()).isClean)
        assertEquals("owner, not moved", FixedField, check(recloud, biaRow()).refused[GroupWire.CLOUD_ID])
        val memberRecloud = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.CLOUD_ID to text("g-x")), biaPhone, "M-bia")
        assertEquals(FixedField, checkMoved(memberRecloud, biaRow()).refused[GroupWire.CLOUD_ID])

        val ask = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.MOVE_ACCOUNT to text("bia@gmail.com"), GroupWire.MOVED_FOR to text("m1")), biaPhone, "M-bia")
        assertTrue("own row", checkMoved(ask, biaRow()).isClean)
        val forBia = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.MOVE_ACCOUNT to text("dani@gmail.com"), GroupWire.MOVED_FOR to text("m1")), daniPhone, "M-bia")
        val refused = checkMoved(forBia, biaRow()).refused
        assertEquals(onlyOwner, refused[GroupWire.MOVE_ACCOUNT])
        assertEquals(onlyOwner, refused[GroupWire.MOVED_FOR])

        val groupRow = localRow(null, mapOf("name" to text("Casa")))
        val memberMoves = change(GroupWire.GROUPS_TABLE, mapOf(GroupWire.MOVED_TO to text("https://nituva.com/join#d1.x")), biaPhone, "G1")
        assertEquals(onlyOwner, check(memberMoves, groupRow).refused[GroupWire.MOVED_TO])
        val ownerMoves = change(GroupWire.GROUPS_TABLE, mapOf(GroupWire.MOVED_TO to text("https://nituva.com/join#d1.x")), ownerPhone, "G1")
        assertTrue(check(ownerMoves, groupRow).isClean)
    }

    @Test fun leaveAndRemove() {
        val leave = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.IS_REMOVED to bool(true)), biaPhone, "M-bia")
        assertTrue(check(leave, biaRow()).isClean)
        val removeBia = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.IS_REMOVED to bool(true)), daniPhone, "M-bia")
        assertEquals(noPermission, check(removeBia, biaRow()).refused[GroupWire.IS_REMOVED])
        val ownerRow = localRow(null, mapOf(GroupWire.UID to text(owner), GroupWire.CLOUD_ID to text("_ckOwner")))
        val removeOwner = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.IS_REMOVED to bool(true)), biaPhone, "M-owner")
        assertEquals(noPermission, check(removeOwner, ownerRow, GroupPermissions.fullAccess).refused[GroupWire.IS_REMOVED])
        val ownerLeaves = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.IS_REMOVED to bool(true)), ownerPhone, "M-owner")
        assertEquals(NotAllowed(GroupDenial.OWNER_CAN_NOT_LEAVE), check(ownerLeaves, ownerRow).refused[GroupWire.IS_REMOVED])
    }

    @Test fun fullAccessMemberMayRemoveAnother() {
        val daniRow = localRow(null, mapOf(GroupWire.UID to text(dani), GroupWire.CLOUD_ID to text("_ckDani")))
        val remove = change(GroupWire.MEMBERS_TABLE, mapOf(GroupWire.IS_REMOVED to bool(true)), biaPhone, "M-dani")
        assertTrue(check(remove, daniRow, GroupPermissions.fullAccess).isClean)
    }

    @Test fun ownerPhonesRestore() {
        assertTrue(GroupChangeGuard.ownerRestores(owner, group()))
        assertFalse(GroupChangeGuard.ownerRestores(bia, group()))
    }

    @Test fun deviceIdsRoundTrip() {
        assertEquals(setOf(biaPhone, ownerPhone), GroupWire.decodeDeviceIds(GroupWire.encodeDeviceIds(setOf(biaPhone, ownerPhone))))
        assertEquals(emptySet<String>(), GroupWire.decodeDeviceIds(text("nope")))
        assertEquals(emptySet<String>(), GroupWire.decodeDeviceIds(null))
    }

    // ---- Wire bytes (Android only: proves the iOS shapes)

    @Test fun deviceIdsAndMemberRowUuidMatchIos() {
        assertEquals(text("""["0000000a","0000000b"]"""), GroupWire.encodeDeviceIds(setOf(biaPhone, ownerPhone)))
        // iOS DeterministicIdentity.v5 is uppercase RFC 4122 v5.
        assertTrue(Regex("^[0-9A-F]{8}-[0-9A-F]{4}-5[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$").matches(GroupWire.memberRowUuid("G1", bia)))
    }
}
