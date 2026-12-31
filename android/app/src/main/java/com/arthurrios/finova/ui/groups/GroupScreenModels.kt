package com.arthurrios.finova.ui.groups

import androidx.annotation.StringRes
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDataAction
import com.arthurrios.finova.domain.groups.GroupDataKind
import com.arthurrios.finova.domain.groups.GroupDecision
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupPermissions
import com.arthurrios.finova.domain.groups.GroupRules
import java.text.Normalizer
import java.util.Locale

/**
 * The rules of the family group screens (iOS `GroupViewModels.swift`), with no Android views, so unit
 * tests check them. A text is a [Text]: a string resource and its arguments; the screen resolves it.
 */
data class Text(@StringRes val id: Int, val args: List<Any> = emptyList())

object GroupText {
    /** Former member, or the real name. A deleted account carries the "Former member" key as its name. */
    fun isFormerName(member: GroupMember) = member.name == GroupMember.FORMER_MEMBER_KEY || member.name.isEmpty()

    /** "Owner", "View only", "Member default", "Full access" or "Custom". */
    fun roleLabel(member: GroupMember, group: FamilyGroup): Text = Text(
        when {
            group.isOwner(member.uid) -> R.string.groups_role_owner
            member.isRemoved -> if (isFormerName(member)) R.string.groups_member_accountDeleted else R.string.groups_member_former
            else -> when (GroupPreset.matching(member.permissions)) {
                GroupPreset.VIEW_ONLY -> R.string.groups_preset_viewOnly
                GroupPreset.MEMBER_DEFAULT -> R.string.groups_preset_memberDefault
                GroupPreset.FULL_ACCESS -> R.string.groups_preset_fullAccess
                null -> R.string.groups_preset_custom
            }
        },
    )

    fun initials(name: String): String {
        val letters = name.split(" ").filter { it.isNotEmpty() }.take(2).joinToString("") { it.first().toString() }
        return if (letters.isEmpty()) "?" else letters.uppercase(Locale.ROOT)
    }

    fun ownerName(group: FamilyGroup): String? =
        group.members.firstOrNull { it.uid == group.ownerUid }?.takeUnless(::isFormerName)?.name

    /** The sentence a locked action shows (iOS `GroupLockedAction.message`). Null owner name: "The group owner". */
    fun denied(denial: GroupDenial, action: GroupAction, ownerName: String?): Text {
        val owner: Any = ownerName?.takeIf { it.isNotEmpty() } ?: Text(R.string.groups_denied_theOwner)
        return when (denial) {
            GroupDenial.NO_PERMISSION -> Text(R.string.groups_denied_noPermission, listOf(owner, Text(phrase(action))))
            GroupDenial.NOT_HYDRATED -> Text(R.string.groups_denied_notHydrated)
            GroupDenial.ONLY_OWNER, GroupDenial.OWNER_CAN_NOT_LEAVE, GroupDenial.CANNOT_REMOVE_OWNER ->
                Text(R.string.groups_denied_onlyOwner, listOf(owner))
            GroupDenial.NOT_A_MEMBER -> Text(R.string.groups_denied_notAMember)
        }
    }

    @StringRes fun phrase(action: GroupAction): Int = when (action) {
        is GroupAction.Create -> when (action.kind) {
            GroupDataKind.TRANSACTIONS -> R.string.groups_action_create_transactions
            GroupDataKind.BUDGETS -> R.string.groups_action_create_budgets
            GroupDataKind.CARDS -> R.string.groups_action_create_cards
        }
        is GroupAction.Edit -> when (action.kind) {
            GroupDataKind.TRANSACTIONS -> R.string.groups_action_edit_transactions
            GroupDataKind.BUDGETS -> R.string.groups_action_edit_budgets
            GroupDataKind.CARDS -> R.string.groups_action_edit_cards
        }
        is GroupAction.Delete, is GroupAction.AutomaticPass -> when (
            if (action is GroupAction.Delete) action.kind else (action as GroupAction.AutomaticPass).kind
        ) {
            GroupDataKind.TRANSACTIONS -> R.string.groups_action_delete_transactions
            GroupDataKind.BUDGETS -> R.string.groups_action_delete_budgets
            GroupDataKind.CARDS -> R.string.groups_action_delete_cards
        }
        else -> R.string.groups_action_generic
    }

    /** "3 members · Google Drive". */
    fun membersLine(count: Int): Text =
        if (count == 1) Text(R.string.groups_switcher_members_one) else Text(R.string.groups_switcher_members_other, listOf(count))
}

/** The permission presets (iOS `MemberPermissionsEditorViewModel.Preset`). */
enum class GroupPreset(val permissions: GroupPermissions, @StringRes val title: Int) {
    VIEW_ONLY(GroupPermissions.viewOnly, R.string.groups_preset_viewOnly),
    MEMBER_DEFAULT(GroupPermissions.memberDefault, R.string.groups_preset_memberDefault),
    FULL_ACCESS(GroupPermissions.fullAccess, R.string.groups_preset_fullAccess),
    ;

    companion object {
        /** The preset these switches equal (Transparent Mode is the member's own: ignored). */
        fun matching(permissions: GroupPermissions): GroupPreset? =
            entries.firstOrNull { it.permissions == permissions.copy(publishesPersonalLedger = false) }
    }
}

/** The groups this login is an active member of, by name (Settings → Groups, and the space switcher). */
object GroupList {
    data class Row(val groupId: String, val name: String, val isOwner: Boolean, val memberCount: Int)

    fun rows(groups: List<FamilyGroup>, account: String): List<Row> = groups
        .filter { it.activeMember(account) != null }
        .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
        .map { Row(it.id, it.name, it.isOwner(account), it.activeMembers.size) }
}

/** Create a group (iOS `CreateGroupViewModel`). On Android the place is always Google Drive. */
object CreateGroupRules {
    const val MAX_NAME_LENGTH = 40

    fun trimmed(name: String) = name.trim()

    fun isValid(name: String, canOwn: Boolean): Boolean = canOwn && trimmed(name).let { it.isNotEmpty() && it.length <= MAX_NAME_LENGTH }
}

/** The group screen (iOS `GroupDetailsViewModel`). */
class GroupDetailsModel(
    val group: FamilyGroup, val account: String, private val hydrated: Boolean,
    /** The owner can still start the group from their personal data (it is empty). */
    val canCopyPersonal: Boolean = false,
) {
    data class MemberRow(
        val uid: String,
        val name: String,
        val isMe: Boolean,
        val role: Text,
        val initials: String,
        val isOwner: Boolean,
        val isFormer: Boolean,
        /** The owner may open this member's permissions. */
        val opensPermissions: Boolean,
    )

    val isOwner: Boolean get() = group.isOwner(account)
    val exists: Boolean get() = group.activeMember(account) != null

    /** Active members (owner first, then by join date), then former members. */
    val memberRows: List<MemberRow>
        get() {
            val active = group.members.filter { !it.isRemoved }
                .sortedWith(compareBy<GroupMember> { !group.isOwner(it.uid) }.thenBy { it.joinedAtMillis })
            val former = group.members.filter { it.isRemoved }.sortedBy { it.joinedAtMillis }
            return (active + former).map { member ->
                val isMe = member.uid == account
                MemberRow(
                    uid = member.uid,
                    name = if (GroupText.isFormerName(member)) "" else member.name,
                    isMe = isMe,
                    role = GroupText.roleLabel(member, group),
                    initials = if (member.isRemoved) "–" else GroupText.initials(member.name),
                    isOwner = group.isOwner(member.uid),
                    isFormer = member.isRemoved,
                    opensPermissions = isOwner && !isMe && !member.isRemoved && !group.isOwner(member.uid),
                )
            }
        }

    fun decision(action: GroupAction): GroupDecision = GroupRules.decide(action, account, group, hydrated)

    /** The locked sentence of [action], or null when allowed. */
    fun denied(action: GroupAction): Text? =
        (decision(action) as? GroupDecision.Denied)?.let { GroupText.denied(it.denial, action, GroupText.ownerName(group)) }

    /** Other active members a delete also takes the group from. */
    val otherMembers: Int get() = group.activeMembers.count { it.uid != account }

    /** The typed confirmation of "Delete group": the group's name, case, accents and outer spaces ignored. */
    fun deleteConfirmationMatches(typed: String): Boolean {
        val wanted = fold(group.name)
        return wanted.isNotEmpty() && fold(typed) == wanted
    }

    private fun fold(text: String) =
        Normalizer.normalize(text.trim(), Normalizer.Form.NFD).replace(Regex("\\p{M}+"), "").lowercase(Locale.ROOT)
}

/** One member's permissions (iOS `MemberPermissionsEditorViewModel`). */
class PermissionsEditor(private val group: FamilyGroup, val memberUid: String, private val account: String, private val hydrated: Boolean) {
    data class Switch(val kind: GroupDataKind, val action: GroupDataAction)

    private val original: GroupPermissions = group.members.firstOrNull { it.uid == memberUid }?.permissions ?: GroupPermissions.viewOnly
    var permissions: GroupPermissions = original
        private set

    val memberName: String = group.members.firstOrNull { it.uid == memberUid }?.takeUnless(GroupText::isFormerName)?.name ?: ""

    private fun decide(action: GroupAction) = GroupRules.decide(action, account, group, hydrated)

    val editDenied: GroupDenial? get() = (decide(GroupAction.EditPermissions(memberUid)) as? GroupDecision.Denied)?.denial
    val removeDenied: GroupDenial? get() = (decide(GroupAction.RemoveMember(memberUid)) as? GroupDecision.Denied)?.denial
    val canEdit: Boolean get() = editDenied == null
    val preset: GroupPreset? get() = GroupPreset.matching(permissions)
    val hasChanges: Boolean get() = permissions != original

    fun apply(preset: GroupPreset) {
        if (!canEdit) return
        permissions = preset.permissions.copy(publishesPersonalLedger = permissions.publishesPersonalLedger)
    }

    fun isOn(item: Switch) = permissions.allows(item.action, item.kind)

    fun set(item: Switch, on: Boolean) {
        if (canEdit) permissions = permissions.with(item.action, item.kind, on)
    }

    fun setCanInvite(on: Boolean) { if (canEdit) permissions = permissions.copy(canInvite = on) }
    fun setCanRemoveMembers(on: Boolean) { if (canEdit) permissions = permissions.copy(canRemoveMembers = on) }

    companion object {
        /** The 15 data switches, by kind then action. */
        val dataSwitches: List<Switch> = GroupDataKind.entries.flatMap { kind -> GroupDataAction.entries.map { Switch(kind, it) } }

        @StringRes fun kindTitle(kind: GroupDataKind): Int = when (kind) {
            GroupDataKind.TRANSACTIONS -> R.string.permissions_section_transactions
            GroupDataKind.BUDGETS -> R.string.groups_permissions_section_budgets
            GroupDataKind.CARDS -> R.string.groups_permissions_section_cards
        }

        @StringRes fun actionTitle(action: GroupDataAction): Int = when (action) {
            GroupDataAction.CREATE -> R.string.groups_permissions_action_create
            GroupDataAction.EDIT_OWN -> R.string.groups_permissions_action_editOwn
            GroupDataAction.EDIT_ALL -> R.string.groups_permissions_action_editAll
            GroupDataAction.DELETE_OWN -> R.string.groups_permissions_action_deleteOwn
            GroupDataAction.DELETE_ALL -> R.string.groups_permissions_action_deleteAll
        }
    }
}

/** The error sentence of a failed group action (iOS `GroupsUI.message`). Android groups are Drive only: never iCloud. */
object GroupErrors {
    fun message(error: Throwable, ownerName: String? = null): Text = when (error) {
        is com.arthurrios.finova.domain.groups.GroupServiceException.NotAllowed ->
            GroupText.denied(error.denial, GroupAction.Rename, ownerName)
        is com.arthurrios.finova.domain.groups.GroupServiceException.CannotOwnGroups -> Text(R.string.groups_create_gate)
        is com.arthurrios.finova.domain.groups.GroupServiceException.BackupFailed -> Text(R.string.groups_error_backup)
        is com.arthurrios.finova.data.sync.GoogleDriveAuth.DriveNotConnected -> Text(R.string.groups_error_driveAccess)
        is com.arthurrios.finova.data.sync.GoogleDriveAuth.PickNotSupported -> Text(R.string.groups_error_playServices)
        is com.arthurrios.finova.domain.groups.DriveSlotException -> slot(error)
        is com.arthurrios.finova.domain.sync.DriveSyncException ->
            if (error.code == 401) Text(R.string.groups_error_driveAccess) else Text(R.string.groups_error_drive)
        else -> Text(R.string.groups_error_drive)
    }

    private fun slot(error: com.arthurrios.finova.domain.groups.DriveSlotException): Text = Text(
        when (error) {
            is com.arthurrios.finova.domain.groups.DriveSlotException.NotAllPicked -> R.string.groups_error_files
            is com.arthurrios.finova.domain.groups.DriveSlotException.Full -> R.string.groups_error_full
            is com.arthurrios.finova.domain.groups.DriveSlotException.NeedsNewerApp -> R.string.groups_error_newerApp
            is com.arthurrios.finova.domain.groups.DriveSlotException.OldGroup -> R.string.groups_error_oldGroup
            is com.arthurrios.finova.domain.groups.DriveSlotException.NoSlot,
            is com.arthurrios.finova.domain.groups.DriveSlotException.Busy -> R.string.groups_error_drive
        },
    )

    /** The join screen's sentence (iOS `GroupJoinViewModel.message`, Drive). */
    fun joinMessage(error: Throwable): Text = when (error) {
        is com.arthurrios.finova.data.sync.GoogleDriveAuth.DriveNotConnected -> Text(R.string.groups_error_driveAccess)
        is com.arthurrios.finova.data.sync.GoogleDriveAuth.PickNotSupported -> Text(R.string.groups_error_playServices)
        is com.arthurrios.finova.domain.groups.DriveSlotException -> slot(error)
        is com.arthurrios.finova.domain.sync.DriveSyncException ->
            if (error.code == 401) Text(R.string.groups_error_driveAccess) else Text(R.string.groups_join_error_drive)
        else -> Text(R.string.groups_join_error_drive)
    }
}

