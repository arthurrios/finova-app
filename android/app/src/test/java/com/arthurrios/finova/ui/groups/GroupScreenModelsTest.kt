package com.arthurrios.finova.ui.groups

import com.arthurrios.finova.R
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDataAction
import com.arthurrios.finova.domain.groups.GroupDataKind
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupPermissions
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The family group screen rules, against the iOS `GroupViewModels` behaviour. */
class GroupScreenModelsTest {
    private val ana = "uid-ana"
    private val casa: FamilyGroup = FamilyGroup(id = "G1", name = "Casa", ownerUid = ana, ownerName = "Ana", createdAtMillis = 1_000).let { g ->
        g.copy(
            members = listOf(
                GroupMember.create("uid-carla", "Carla Souza", permissions = GroupPermissions.viewOnly, joinedAtMillis = 3_000),
                GroupMember.create("uid-bruno", "Bruno", joinedAtMillis = 2_000),
                GroupMember.create("uid-dora", GroupMember.FORMER_MEMBER_KEY, joinedAtMillis = 1_500, isRemoved = true),
                GroupMember.create("uid-eva", "Eva", permissions = GroupPermissions.fullAccess, joinedAtMillis = 4_000, isRemoved = true),
            ) + g.members,
        )
    }

    @Test fun membersOwnerFirstThenByJoinDateThenFormer() {
        val rows = GroupDetailsModel(casa, ana, hydrated = true).memberRows
        assertEquals(listOf("uid-ana", "uid-bruno", "uid-carla", "uid-dora", "uid-eva"), rows.map { it.uid })
        assertEquals(Text(R.string.groups_role_owner), rows[0].role)
        assertEquals(Text(R.string.groups_preset_memberDefault), rows[1].role)
        assertEquals(Text(R.string.groups_preset_viewOnly), rows[2].role)
        assertEquals("deleted account", Text(R.string.groups_member_accountDeleted), rows[3].role)
        assertEquals(Text(R.string.groups_member_former), rows[4].role)
        assertEquals("CS", rows[2].initials)
        assertEquals("–", rows[4].initials)
        assertEquals("the owner opens active members only", listOf(false, true, true, false, false), rows.map { it.opensPermissions })
        assertTrue(rows[0].isMe)
        assertTrue("a member opens no one", GroupDetailsModel(casa, "uid-bruno", true).memberRows.none { it.opensPermissions })
    }

    @Test fun deleteNeedsTheGroupNameCaseAndAccentsIgnored() {
        val model = GroupDetailsModel(casa.copy(name = "Casa Ávila"), ana, true)
        assertTrue(model.deleteConfirmationMatches("  casa avila "))
        assertFalse(model.deleteConfirmationMatches("Casa"))
        assertFalse(GroupDetailsModel(casa.copy(name = " "), ana, true).deleteConfirmationMatches(" "))
        assertEquals(2, model.otherMembers)
    }

    @Test fun lockedActionsReadLikeIos() {
        val carla = GroupDetailsModel(casa, "uid-carla", hydrated = true)
        assertEquals(
            Text(R.string.groups_denied_noPermission, listOf("Ana", Text(R.string.groups_action_create_transactions))),
            carla.denied(GroupAction.Create(GroupDataKind.TRANSACTIONS)),
        )
        assertEquals(Text(R.string.groups_denied_onlyOwner, listOf("Ana")), carla.denied(GroupAction.DeleteGroup))
        assertEquals(Text(R.string.groups_denied_notHydrated), GroupDetailsModel(casa, ana, hydrated = false).denied(GroupAction.MoveCloud))
        assertNull(GroupDetailsModel(casa, ana, true).denied(GroupAction.Invite))
        assertEquals(
            "no owner name: The group owner",
            Text(R.string.groups_denied_onlyOwner, listOf(Text(R.string.groups_denied_theOwner))),
            GroupText.denied(GroupDenial.ONLY_OWNER, GroupAction.Rename, null),
        )
    }

    @Test fun presetsKeepTheMembersTransparentSwitch() {
        val withTransparent = casa.copy(members = casa.members.map {
            if (it.uid == "uid-bruno") it.copy(permissions = it.permissions.copy(publishesPersonalLedger = true)) else it
        })
        val editor = PermissionsEditor(withTransparent, "uid-bruno", ana, hydrated = true)
        assertEquals(GroupPreset.MEMBER_DEFAULT, editor.preset)
        editor.apply(GroupPreset.VIEW_ONLY)
        assertEquals(GroupPreset.VIEW_ONLY, editor.preset)
        assertTrue(editor.permissions.publishesPersonalLedger)
        assertTrue(editor.hasChanges)
        editor.set(PermissionsEditor.Switch(GroupDataKind.CARDS, GroupDataAction.CREATE), true)
        assertNull("custom", editor.preset)
        assertTrue(editor.isOn(PermissionsEditor.Switch(GroupDataKind.CARDS, GroupDataAction.CREATE)))
        assertEquals(15, PermissionsEditor.dataSwitches.size)
    }

    @Test fun onlyTheOwnerEditsAndNeverTheirOwn() {
        val byBruno = PermissionsEditor(casa, "uid-carla", "uid-bruno", hydrated = true)
        assertEquals(GroupDenial.ONLY_OWNER, byBruno.editDenied)
        byBruno.apply(GroupPreset.FULL_ACCESS)
        assertFalse(byBruno.hasChanges)
        assertFalse(PermissionsEditor(casa, ana, ana, hydrated = true).canEdit)
    }

    @Test fun groupListAndCreateRules() {
        val other = FamilyGroup(id = "G2", name = "apto", ownerUid = "uid-x", ownerName = "X")
        val rows = GroupList.rows(listOf(casa, other, other.copy(id = "G3", name = "Beach", members = other.members + GroupMember.create(ana, "Ana"))), ana)
        assertEquals(listOf("Beach", "Casa"), rows.map { it.name })
        assertEquals(listOf(false, true), rows.map { it.isOwner })
        assertEquals(3, rows[1].memberCount)
        assertTrue(CreateGroupRules.isValid("  Casa ", canOwn = true))
        assertFalse(CreateGroupRules.isValid("Casa", canOwn = false))
        assertFalse(CreateGroupRules.isValid("   ", canOwn = true))
        assertFalse(CreateGroupRules.isValid("x".repeat(41), canOwn = true))
        assertEquals(Text(R.string.groups_switcher_members_other, listOf(3)), GroupText.membersLine(3))
    }
}
