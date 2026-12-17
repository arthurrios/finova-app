package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.groups.GroupAction.AutomaticPass
import com.arthurrios.finova.domain.groups.GroupAction.Create
import com.arthurrios.finova.domain.groups.GroupAction.Delete
import com.arthurrios.finova.domain.groups.GroupAction.Edit
import com.arthurrios.finova.domain.groups.GroupDataAction.CREATE
import com.arthurrios.finova.domain.groups.GroupDataAction.DELETE_ALL
import com.arthurrios.finova.domain.groups.GroupDataAction.DELETE_OWN
import com.arthurrios.finova.domain.groups.GroupDataAction.EDIT_ALL
import com.arthurrios.finova.domain.groups.GroupDataAction.EDIT_OWN
import com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS
import com.arthurrios.finova.domain.groups.GroupDataKind.CARDS
import com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS
import com.arthurrios.finova.domain.groups.GroupDecision.Allowed
import com.arthurrios.finova.domain.groups.GroupDecision.Denied
import com.arthurrios.finova.domain.groups.GroupDenial.CANNOT_REMOVE_OWNER
import com.arthurrios.finova.domain.groups.GroupDenial.NOT_A_MEMBER
import com.arthurrios.finova.domain.groups.GroupDenial.NOT_HYDRATED
import com.arthurrios.finova.domain.groups.GroupDenial.NO_PERMISSION
import com.arthurrios.finova.domain.groups.GroupDenial.ONLY_OWNER
import com.arthurrios.finova.domain.groups.GroupDenial.OWNER_CAN_NOT_LEAVE
import com.arthurrios.finova.domain.sync.SyncSpace
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of iOS `GroupRulesTests.swift`: per-member permissions, the hydration rule, owner-only actions,
 * and space identity.
 */
class GroupRulesTest {
    private val owner = "uid-owner"
    private val bia = "uid-bia"
    private val cadu = "uid-cadu"
    private val dani = "uid-dani"

    private fun group(bia: GroupPermissions = GroupPermissions.memberDefault): FamilyGroup {
        val group = FamilyGroup(name = "Casa", ownerUid = owner, ownerName = "Ana")
        return group.copy(
            members = group.members + listOf(
                GroupMember.create(this.bia, "Bia", permissions = bia),
                GroupMember.create(cadu, "Cadu", isRemoved = true),
                GroupMember.create(dani, "Dani"),
            ),
        )
    }

    private fun decide(action: GroupAction, me: String, hydrated: Boolean = true, bia: GroupPermissions = GroupPermissions.memberDefault) =
        GroupRules.decide(action, me, group(bia), hydrated)

    private fun only(action: GroupDataAction, on: GroupDataKind) = GroupPermissions.viewOnly.with(action, on, true)

    private fun denied(denial: GroupDenial) = Denied(denial)

    // ---- Default member

    @Test fun defaultMemberHandlesOwnTransactionsAndBudgets() {
        assertEquals(Allowed, decide(Create(TRANSACTIONS), bia))
        assertEquals(Allowed, decide(Edit(TRANSACTIONS, bia), bia))
        assertEquals(Allowed, decide(Delete(TRANSACTIONS, bia), bia))
        assertEquals(denied(NO_PERMISSION), decide(Edit(TRANSACTIONS, owner), bia))
        assertEquals(denied(NO_PERMISSION), decide(Delete(TRANSACTIONS, owner), bia))
        assertEquals(Allowed, decide(Create(BUDGETS), bia))
        assertEquals(Allowed, decide(Delete(BUDGETS, bia), bia))
        assertEquals(denied(NO_PERMISSION), decide(Edit(BUDGETS, owner), bia))
        assertEquals(denied(NO_PERMISSION), decide(Create(CARDS), bia))
        assertEquals(denied(NO_PERMISSION), decide(GroupAction.Invite, bia))
    }

    // ---- Every switch on its own

    @Test fun eachSwitchAllowsOnlyItself() {
        for (kind in GroupDataKind.entries) {
            for (action in GroupDataAction.entries) {
                val permissions = only(action, kind)
                for (otherKind in GroupDataKind.entries) {
                    val sameKind = otherKind == kind
                    assertEquals("$kind.$action create $otherKind", sameKind && action == CREATE,
                        decide(Create(otherKind), bia, bia = permissions).isAllowed)
                    assertEquals("$kind.$action edit own", sameKind && (action == EDIT_OWN || action == EDIT_ALL),
                        decide(Edit(otherKind, bia), bia, bia = permissions).isAllowed)
                    assertEquals("$kind.$action edit others", sameKind && action == EDIT_ALL,
                        decide(Edit(otherKind, dani), bia, bia = permissions).isAllowed)
                    assertEquals("$kind.$action delete own", sameKind && (action == DELETE_OWN || action == DELETE_ALL),
                        decide(Delete(otherKind, bia), bia, bia = permissions).isAllowed)
                    assertEquals("$kind.$action delete others", sameKind && action == DELETE_ALL,
                        decide(Delete(otherKind, dani), bia, bia = permissions).isAllowed)
                }
            }
        }
    }

    @Test fun deleteAllLetsAMemberDeleteOthersRows() {
        assertEquals(Allowed, decide(Delete(TRANSACTIONS, owner), bia, bia = only(DELETE_ALL, TRANSACTIONS)))
    }

    @Test fun rowWithNoMakerIsNeverOwn() {
        assertEquals(denied(NO_PERMISSION), decide(Delete(TRANSACTIONS, null), bia))
        assertEquals(denied(NO_PERMISSION), decide(Edit(TRANSACTIONS, null), bia))
        assertEquals(Allowed, decide(Delete(TRANSACTIONS, null), bia, bia = GroupPermissions.fullAccess))
    }

    @Test fun ownerDoesEverything() {
        for (kind in GroupDataKind.entries) {
            assertEquals(Allowed, decide(Create(kind), owner))
            assertEquals(Allowed, decide(Edit(kind, bia), owner))
            assertEquals(Allowed, decide(Delete(kind, null), owner))
            assertEquals(Allowed, decide(AutomaticPass(kind), owner))
        }
    }

    // ---- Hydration

    @Test fun nothingDestructiveBeforeFullPull() {
        assertEquals(denied(NOT_HYDRATED), decide(Delete(TRANSACTIONS, owner), owner, hydrated = false))
        assertEquals(denied(NOT_HYDRATED), decide(Delete(TRANSACTIONS, bia), bia, hydrated = false))
        assertEquals(denied(NOT_HYDRATED), decide(AutomaticPass(TRANSACTIONS), owner, hydrated = false))
        assertEquals(denied(NOT_HYDRATED), decide(GroupAction.GenerateRows, owner, hydrated = false))
    }

    @Test fun typedRowsAllowedBeforeFullPull() {
        assertEquals(Allowed, decide(Create(TRANSACTIONS), bia, hydrated = false))
        assertEquals(Allowed, decide(Edit(TRANSACTIONS, bia), bia, hydrated = false))
    }

    @Test fun automaticPassNeedsDeleteAll() {
        assertEquals(denied(NO_PERMISSION), decide(AutomaticPass(TRANSACTIONS), bia))
        assertEquals(Allowed, decide(AutomaticPass(TRANSACTIONS), bia, bia = only(DELETE_ALL, TRANSACTIONS)))
        assertEquals(denied(NO_PERMISSION), decide(AutomaticPass(BUDGETS), bia, bia = only(DELETE_ALL, TRANSACTIONS)))
    }

    // ---- Members

    @Test fun removedAndUnknownLoginsMayDoNothing() {
        assertEquals(denied(NOT_A_MEMBER), decide(Create(TRANSACTIONS), cadu))
        assertEquals(denied(NOT_A_MEMBER), decide(GroupAction.Leave, "stranger"))
    }

    @Test fun onlyOwnerManagesTheGroup() {
        val full = GroupPermissions.fullAccess
        assertEquals(denied(ONLY_OWNER), decide(GroupAction.DeleteGroup, bia, bia = full))
        assertEquals(denied(ONLY_OWNER), decide(GroupAction.Rename, bia, bia = full))
        assertEquals(denied(ONLY_OWNER), decide(GroupAction.EditPermissions(bia), bia, bia = full))
        assertEquals(denied(ONLY_OWNER), decide(GroupAction.EditPermissions(dani), bia, bia = full))
        assertEquals(Allowed, decide(GroupAction.DeleteGroup, owner))
        assertEquals(Allowed, decide(GroupAction.EditPermissions(bia), owner))
    }

    @Test fun removeMembers() {
        assertEquals(Allowed, decide(GroupAction.RemoveMember(dani), owner))
        assertEquals(denied(NO_PERMISSION), decide(GroupAction.RemoveMember(dani), bia))
        assertEquals(Allowed, decide(GroupAction.RemoveMember(dani), bia, bia = GroupPermissions.fullAccess))
        assertEquals(denied(CANNOT_REMOVE_OWNER), decide(GroupAction.RemoveMember(owner), bia, bia = GroupPermissions.fullAccess))
        assertEquals(denied(OWNER_CAN_NOT_LEAVE), decide(GroupAction.RemoveMember(owner), owner))
    }

    @Test fun leave() {
        assertEquals(denied(OWNER_CAN_NOT_LEAVE), decide(GroupAction.Leave, owner))
        assertEquals(Allowed, decide(GroupAction.Leave, bia))
    }

    @Test fun inviteNeedsOwnerOrSwitch() {
        assertEquals(denied(NO_PERMISSION), decide(GroupAction.Invite, bia, bia = GroupPermissions.memberDefault))
        assertEquals(Allowed, decide(GroupAction.Invite, bia, bia = GroupPermissions.fullAccess))
        assertEquals(Allowed, decide(GroupAction.Invite, owner))
    }

    // ---- Presets and wire

    @Test fun presets() {
        for (kind in GroupDataKind.entries) {
            for (action in GroupDataAction.entries) {
                assertFalse(GroupPermissions.viewOnly.allows(action, kind))
                assertTrue(GroupPermissions.fullAccess.allows(action, kind))
            }
        }
        assertFalse(GroupPermissions.memberDefault.canInvite)
        assertTrue(GroupPermissions.fullAccess.canInvite && GroupPermissions.fullAccess.canRemoveMembers)
    }

    @Test fun wireRoundTripAndMissingKeysAreOff() {
        val custom = only(EDIT_OWN, BUDGETS).with(CREATE, CARDS, true)
            .copy(canRemoveMembers = true, publishesPersonalLedger = true)
        assertEquals(custom, GroupPermissions.fromJSON(custom.asJSON))
        for (preset in listOf(GroupPermissions.viewOnly, GroupPermissions.memberDefault, GroupPermissions.fullAccess)) {
            assertEquals(preset, GroupPermissions.fromJSON(preset.asJSON))
        }
        assertEquals(only(CREATE, TRANSACTIONS), GroupPermissions.fromJSON("""{"transactions.create":true,"future.switch":true}"""))
        assertEquals(GroupPermissions.viewOnly, GroupPermissions.fromJSON("not json"))
    }

    @Test fun oldCanAddSwitchesReadAsMemberDefault() {
        // A member saved with the old "Can add" preset carries exactly these switches.
        val canAdd = """{"transactions.create":true,"transactions.editOwn":true,"transactions.deleteOwn":true,"budgets.create":true,"budgets.editOwn":true,"budgets.deleteOwn":true}"""
        assertEquals(GroupPermissions.memberDefault, GroupPermissions.fromJSON(canAdd))
    }

    @Test fun switchOffRemovesIt() {
        var permissions = GroupPermissions.memberDefault
        for (kind in listOf(TRANSACTIONS, BUDGETS)) {
            for (action in listOf(CREATE, EDIT_OWN, DELETE_OWN)) permissions = permissions.with(action, kind, false)
        }
        assertEquals(GroupPermissions.viewOnly, permissions)
    }

    // ---- Transparent Mode

    @Test fun onlyTheMemberSetsTransparentMode() {
        assertEquals(Allowed, decide(GroupAction.SetPublishesPersonalLedger(bia), bia))
        assertEquals(denied(NO_PERMISSION), decide(GroupAction.SetPublishesPersonalLedger(bia), owner))
    }

    @Test fun transparentModeDefaultsOff() {
        for (preset in listOf(GroupPermissions.viewOnly, GroupPermissions.memberDefault, GroupPermissions.fullAccess)) {
            assertFalse(preset.publishesPersonalLedger)
        }
        assertFalse(GroupPermissions.fromJSON("{}").publishesPersonalLedger)
    }

    @Test fun ownerAlwaysHasFullAccess() {
        val made = FamilyGroup(name = "Casa", ownerUid = owner, ownerName = "Ana")
        assertEquals(GroupRole.OWNER, made.members.first().role)
        assertEquals(GroupPermissions.fullAccess, made.members.first().permissions)
    }

    // ---- Space identity

    /** iOS `testSpaceZoneNamesRoundTrip`, without the CloudKit zone names (no CloudKit on Android). */
    @Test fun spaceStateSuffixes() {
        assertEquals("personal state keys must not move", "", SyncSpace.Personal.stateSuffix)
        assertNotEquals(SyncSpace.Group("G1").stateSuffix, SyncSpace.Group("G2").stateSuffix)
        assertEquals(":group:G1", SyncSpace.Group("G1").stateSuffix)
        assertEquals("drive", SyncSpace.Personal.sentTag("drive"))
        assertEquals("drive:group:G1", SyncSpace.Group("G1").sentTag("drive"))
        assertFalse(SyncSpace.Personal.includes(GroupWire.MEMBERS_TABLE))
        assertTrue(SyncSpace.Group("G1").includes(GroupWire.MEMBERS_TABLE))
        assertFalse(SyncSpace.Group("G1").includes("settings"))
    }

    @Test fun publishedCopyNeverReusesThePersonalUuid() {
        val personal = "8F0C1A2B-0000-4000-8000-000000000001"
        val copyA = GroupIdentity.publishedCopyUuid("G1", personal)
        assertNotEquals(personal, copyA)
        assertEquals("two devices of one member must make the same copy", copyA, GroupIdentity.publishedCopyUuid("G1", personal))
        assertNotEquals(copyA, GroupIdentity.publishedCopyUuid("G2", personal))
    }

    @Test fun builtInCategoriesStayOutOfGroupSpaces() {
        assertFalse(GroupIdentity.isSentInGroupSpace("categories", "builtin.food"))
        assertTrue(GroupIdentity.isSentInGroupSpace("categories", UUID.randomUUID().toString()))
        assertTrue(GroupIdentity.isSentInGroupSpace("transactions", "builtin.food"))
    }

    // ---- Wire bytes (Android only: proves the iOS JSON shape)

    @Test fun permissionsJsonIsSortedWithNoSpaces() {
        assertEquals(
            """{"budgets.create":true,"budgets.deleteAll":false,"budgets.deleteOwn":true,"budgets.editAll":false,"budgets.editOwn":true,""" +
                """"cards.create":false,"cards.deleteAll":false,"cards.deleteOwn":false,"cards.editAll":false,"cards.editOwn":false,""" +
                """"members.invite":false,"members.remove":false,"publishesPersonalLedger":false,""" +
                """"transactions.create":true,"transactions.deleteAll":false,"transactions.deleteOwn":true,"transactions.editAll":false,"transactions.editOwn":true}""",
            GroupPermissions.memberDefault.asJSON,
        )
    }
}
