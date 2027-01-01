package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.DeleteActCover
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue

/** Wire names of the group space's own tables (iOS `GroupWire`; docs/family-groups-plan.md). */
object GroupWire {
    const val GROUPS_TABLE = "groups"
    const val MEMBERS_TABLE = "group_members"

    const val CREATED_BY = "created_by_uid"
    // groups
    const val OWNER_UID = "owner_uid"
    // group_members
    const val UID = "uid"
    const val ROLE = "role"
    const val PERMISSIONS = "permissions"
    const val PUBLISHES = "publishes"
    const val DEVICE_IDS = "device_ids"
    const val CLOUD_ID = "cloud_id"
    const val IS_REMOVED = "is_removed"
    // Moving a group from iCloud to Google Drive (`GroupCloudMove`)
    const val MOVED_TO = "moved_to"
    const val MOVE_ACCOUNT = "move_account"
    const val MOVED_FOR = "moved_for"
    // End-to-end encrypted group notices (`GroupNoticeData`)
    const val NOTICE_KEY = "notice_key"
    const val PUSH_TOKENS = "push_tokens"
    /** JSON {sync device id: public signing key, base64} of that member's phones (`GroupDeviceKeys`). */
    const val DEVICE_KEYS = "device_keys"
    /** The member's small profile photo, JPEG as base64 (`GroupMemberPhotos`). */
    const val PHOTO = "photo"
    /** An iCloud group's copy in Google Drive (iOS `GroupDriveCopy`): the place, never the key. */
    const val ALSO_IN = "also_in"
    /** What a member sees and may do (`FamilyAccess` JSON). The owner writes it. */
    const val ACCESS = "access"
    /** A limited member's own space (`FamilyPlace` JSON). The owner writes it. */
    const val PLACE = "place"
    /** Only in a limited member's own space: what the owner's phone worked out for them. */
    const val PART_VIEW = "part_view"
    /** The owner's "who sees this" choices. Never in a limited member's space. */
    const val VISIBILITY = "family_visibility"
    /** Money a member asked for, and answers to waiting transfers. The member writes it. */
    const val NOTES = "family_notes"
    /** What an adult with their own money shows the owner. */
    const val SHARE = "family_share"
    /** On both rows of money between a group and a person (`FamilyTransferLink` JSON). */
    const val TRANSFER = "family_transfer"

    /**
     * Fields that decide where a member's alerts go and which phone may ask for them. The cloud must
     * prove the save: the member themself or the group's owner ([GroupChangeGuard]).
     */
    val ADDRESS_FIELDS: Set<String> = setOf(PUSH_TOKENS, DEVICE_KEYS)

    /** Fields of a member's own row that the member may change themself. */
    val SELF_EDITABLE: Set<String> = setOf("name", PUBLISHES, DEVICE_IDS, MOVE_ACCOUNT, MOVED_FOR, PUSH_TOKENS, DEVICE_KEYS, PHOTO, NOTES)

    fun memberRowUuid(groupId: String, uid: String): String = DeterministicIdentity.v5("groupmember|$groupId|$uid")

    /** A JSON list of strings; anything else (or one non-string item) is no devices, like the iOS decode. */
    fun decodeDeviceIds(value: SyncValue?): Set<String> {
        val json = (value as? SyncValue.Text)?.value ?: return emptySet()
        return runCatching { (SyncJson.parse(json) as List<*>).map { it as String }.toSet() }.getOrDefault(emptySet())
    }

    /** Sorted, `["a","b"]`: the same bytes as iOS. */
    fun encodeDeviceIds(ids: Set<String>): SyncValue = SyncValue.Text(SyncJson.write(ids.sorted()))

    /**
     * The kind of data a synced table holds, for the permission switches. Null = no switch covers it:
     * only the owner may change it.
     */
    fun kind(table: String): GroupDataKind? = when (table) {
        "transactions", "wallet_entries", "categories" -> GroupDataKind.TRANSACTIONS
        "budgets", "budget_allocations", "currency_budgets", "currency_budget_allocations" -> GroupDataKind.BUDGETS
        "credit_cards", "credit_card_statements" -> GroupDataKind.CARDS
        else -> null
    }
}

sealed interface GroupChangeRefusal {
    data object UnknownDevice : GroupChangeRefusal
    data class NotAllowed(val denial: GroupDenial) : GroupChangeRefusal
    /** `created_by_uid` must name the maker on a new row and never changes after. */
    data object MakerMismatch : GroupChangeRefusal
    /** The field is fixed after the row exists (owner, role, cloud identity, member uid). */
    data object FixedField : GroupChangeRefusal
    /** A device id was added in a save the cloud did not stamp with that member's identity. */
    data object UnverifiedDevice : GroupChangeRefusal
}

/**
 * What a phone may take from before it had the group: for each member (uid), fields up to this clock were made
 * under other rules than today's. A former member: when they left. An active one: when the owner last changed what
 * they may do, only in the first download. What came later and is refused was refused on every phone.
 */
data class GroupHistory(val until: Map<String, HybridLogicalClock>)

data class GroupChangeVerdict(
    /** The change with only the fields that may be merged. Null when nothing is left. */
    val accepted: SyncChange?,
    val refused: Map<String, GroupChangeRefusal>,
) {
    val isClean: Boolean get() = refused.isEmpty()
}

/**
 * Enforcement layer 2 of family groups (port of iOS `GroupChangeGuard.swift`): there is no server,
 * so EVERY phone checks every change that comes into a group space before it merges it. A field
 * change the maker was not allowed to make is not applied; on the owner's phones the caller puts
 * the old value back ([ownerRestores]).
 *
 * Who made a field change: every field clock ends with the device id of the phone that made it, and
 * each member row lists that member's device ids. A device id joins a member row only in a save the
 * CLOUD stamped with that member's identity (`saverCloudId`: the Google account that owns the Drive
 * file, or the CloudKit user record name of the saver).
 *
 * Pure code. Only fields that are NEWER than this phone's copy are judged.
 *
 * Known limit, on purpose: a member's offline edits that arrive after the member was removed are
 * refused (the member is no longer active). Nothing is lost on the member's own phone. What they made
 * before they left is taken by a phone that reads the group from the start (`history`).
 */
object GroupChangeGuard {

    /**
     * Checks one inbound change of a group space.
     * @param local this phone's copy of the row, null when it has none.
     * @param saverCloudId the identity the cloud stamped on this save, when the transport has it.
     * @param savedByZoneOwner the cloud stamped this save with the group owner's identity.
     * @param history set while this phone reads what happened before it had the group. A field of a data row that
     *   the rules of today refuse is taken when it was right when it was made ([GroupHistory]). Else this phone
     *   would miss rows and deletes the others have, and the app would make those months again for everyone.
     */
    fun check(
        change: SyncChange,
        local: SyncRowState?,
        group: FamilyGroup,
        saverCloudId: String?,
        savedByZoneOwner: Boolean = false,
        history: GroupHistory? = null,
    ): GroupChangeVerdict {
        val newer = change.values.keys.filter { field ->
            val clock = change.clocks[field] ?: return@filter false
            val mine = local?.clocks?.get(field) ?: return@filter true
            clock > mine
        }
        if (newer.isEmpty()) return GroupChangeVerdict(change, emptyMap())

        val owners = deviceOwners(group)
        val isNewRow = local?.values?.isEmpty() ?: true
        val refused = mutableMapOf<String, GroupChangeRefusal>()

        // Member rows: a member may register a new phone in their own row. The phone is not known
        // yet, so the cloud's stamp must prove the save came from that member.
        if (change.table == GroupWire.MEMBERS_TABLE) {
            refused += checkMemberRow(change, newer.toSet(), local, isNewRow, group, owners, saverCloudId, savedByZoneOwner)
        } else {
            for (field in newer) {
                val device = change.clocks[field]?.device
                val author = device?.let { owners[it] }
                val refusal = if (author == null) GroupChangeRefusal.UnknownDevice
                else checkDataField(field, change, local, isNewRow, author, group, owners)
                if (refusal == null || history != null && wasRight(field, change, local, isNewRow, group, history)) continue
                refused[field] = refusal
            }
            // A new row stands or falls with its maker field: without it no field is kept.
            val makerRefusal = refused[GroupWire.CREATED_BY]
            if (isNewRow && makerRefusal != null) {
                for (field in newer) if (refused[field] == null) refused[field] = makerRefusal
            }
            // Only the maker is left of a new row: nothing is kept, or the same row read again would count as an edit
            // of their own row, which they may do without the right to add.
            val rest = refused.values.firstOrNull()
            if (isNewRow && rest != null && newer.all { it == GroupWire.CREATED_BY || it in refused }) refused.putIfAbsent(GroupWire.CREATED_BY, rest)
        }
        return verdict(change, refused)
    }

    /**
     * On the owner's phones a refused field is put back: the caller keeps its local value and sends it
     * again with a new clock, so every phone ends with the allowed value.
     */
    fun ownerRestores(me: String, group: FamilyGroup): Boolean = group.isOwner(me)

    // ---- Data rows -------------------------------------------------------------------------------

    private fun checkDataField(
        field: String,
        change: SyncChange,
        local: SyncRowState?,
        isNewRow: Boolean,
        author: String,
        group: FamilyGroup,
        owners: Map<String, String>,
    ): GroupChangeRefusal? {
        val localMaker = text(local?.values?.get(GroupWire.CREATED_BY))

        if (change.table == GroupWire.GROUPS_TABLE) {
            // Group name, currency: owner only. The owner never changes.
            if (field == GroupWire.OWNER_UID) {
                return if (isNewRow && text(change.values[field]) == group.ownerUid && author == group.ownerUid) null
                else GroupChangeRefusal.FixedField
            }
            return if (group.isOwner(author)) null else GroupChangeRefusal.NotAllowed(GroupDenial.ONLY_OWNER)
        }

        // "I deleted N rows" notes: any active member writes their own, nobody changes another's.
        if (change.table == DeleteActCover.WIRE) {
            val maker = if (isNewRow) text(change.values[GroupWire.CREATED_BY]) else localMaker
            return if (maker == author && group.activeMember(author) != null) null else GroupChangeRefusal.MakerMismatch
        }

        val kind = GroupWire.kind(change.table)
            ?: return if (group.isOwner(author)) null else GroupChangeRefusal.NotAllowed(GroupDenial.ONLY_OWNER)

        if (field == GroupWire.CREATED_BY) {
            return if (isNewRow && text(change.values[field]) == author) null else GroupChangeRefusal.MakerMismatch
        }

        val action: GroupAction = if (isNewRow) {
            // The whole new row stands or falls with its maker field.
            val maker = text(change.values[GroupWire.CREATED_BY]) ?: return GroupChangeRefusal.MakerMismatch
            if (maker == author) {
                GroupAction.Create(kind)
            } else {
                // The cloud can hold one merged record per row. A phone that was offline can get the
                // maker's new row and another member's later edit in one pull. That field is the other
                // member's edit of the maker's row, if the maker field is signed by the maker.
                val makerDevice = change.clocks[GroupWire.CREATED_BY]?.device
                if (makerDevice == null || owners[makerDevice] != maker) return GroupChangeRefusal.MakerMismatch
                if (field == SYNC_DELETED_FIELD) GroupAction.Delete(kind, maker) else GroupAction.Edit(kind, maker)
            }
        } else if (field == SYNC_DELETED_FIELD) {
            // Delete and bring back both need the delete switch.
            GroupAction.Delete(kind, localMaker)
        } else {
            GroupAction.Edit(kind, localMaker)
        }
        // The maker's own hydration is not known here; it is checked on the maker's phone.
        val decision = GroupRules.decide(action, author, group, hydrated = true)
        return (decision as? GroupDecision.Denied)?.let { GroupChangeRefusal.NotAllowed(it.denial) }
    }

    // ---- Member rows -----------------------------------------------------------------------------

    private fun checkMemberRow(
        change: SyncChange,
        newer: Set<String>,
        local: SyncRowState?,
        isNewRow: Boolean,
        group: FamilyGroup,
        owners: Map<String, String>,
        saverCloudId: String?,
        savedByZoneOwner: Boolean,
    ): Map<String, GroupChangeRefusal> {
        val refused = mutableMapOf<String, GroupChangeRefusal>()
        // A member row this phone knows only from the owner's endorsement (its device list, sent in
        // an owner's Drive file read before the member's own join file) is still a join: without
        // this, the member's own file was judged as an edit by an unknown phone and refused for good
        // (2026-12-17, an earlier member never saw a later one). iOS has the same gap.
        val isNewRow = isNewRow || text(local?.values?.get(GroupWire.UID)) == null
        val rowUid = text(change.values[GroupWire.UID]) ?: text(local?.values?.get(GroupWire.UID))
        val rowCloudId = text(local?.values?.get(GroupWire.CLOUD_ID))
            ?: if (isNewRow) text(change.values[GroupWire.CLOUD_ID]) else null
        // The cloud proves who saved this row. A new row sets the cloud id to that proof.
        val savedByRowMember = saverCloudId != null && saverCloudId == rowCloudId

        for (field in newer) {
            val author = change.clocks[field]?.let { owners[it.device] }

            if (isNewRow) {
                if (field in GroupWire.ADDRESS_FIELDS && !(savedByRowMember || savedByZoneOwner)) {
                    refused[field] = GroupChangeRefusal.UnverifiedDevice
                    continue
                }
                newMemberRowRefusal(field, change, rowUid, author, group, savedByRowMember)?.let { refused[field] = it }
                continue
            }

            if (field == GroupWire.DEVICE_IDS) {
                // A new phone of the member adds itself: its id is not known yet, so the cloud's stamp
                // must prove the save is the member's, and it may only add. A known phone of the
                // member, or the owner (a lost phone), may change the list.
                val before = GroupWire.decodeDeviceIds(local?.values?.get(field))
                val after = GroupWire.decodeDeviceIds(change.values[field])
                // The owner's row names their iCloud identity also in the group's Drive copy (iOS
                // `GroupDriveCopy`): there Google's stamp of the files' owner proves it.
                val savedByOwner = savedByZoneOwner && rowUid == group.ownerUid
                val newPhone = (savedByRowMember || savedByOwner) && after.containsAll(before)
                val knownPhone = author != null && (author == rowUid || group.isOwner(author))
                if (!newPhone && !knownPhone) {
                    refused[field] = if (author == null) GroupChangeRefusal.UnverifiedDevice
                    else GroupChangeRefusal.NotAllowed(GroupDenial.NO_PERMISSION)
                }
                continue
            }

            // Where alerts go: a phone's device id can be faked on a field clock, so the cloud's own
            // stamp must show the member themself or the owner saved it.
            if (field in GroupWire.ADDRESS_FIELDS && !(savedByRowMember || savedByZoneOwner)) {
                refused[field] = GroupChangeRefusal.UnverifiedDevice
                continue
            }
            if (author == null) {
                refused[field] = GroupChangeRefusal.UnknownDevice
                continue
            }
            if (field == GroupWire.UID || field == GroupWire.ROLE) {
                refused[field] = GroupChangeRefusal.FixedField
            } else if (field == GroupWire.CLOUD_ID) {
                // The member's cloud identity is fixed, except that the owner sets each member's Google
                // account once the group row says it moved to Google Drive (`GroupCloudMove`).
                if (!group.isOwner(author) || !group.hasMoved) refused[field] = GroupChangeRefusal.FixedField
            } else if (group.isOwner(author)) {
                if (field == GroupWire.IS_REMOVED && rowUid == group.ownerUid) {
                    refused[field] = GroupChangeRefusal.NotAllowed(GroupDenial.OWNER_CAN_NOT_LEAVE)
                }
            } else if (field == GroupWire.IS_REMOVED) {
                val removing = change.values[field] == SyncValue.Bool(true)
                val action: GroupAction = if (rowUid == author) GroupAction.Leave else GroupAction.RemoveMember(rowUid ?: "")
                if (!removing || !GroupRules.decide(action, author, group, hydrated = true).isAllowed) {
                    refused[field] = GroupChangeRefusal.NotAllowed(GroupDenial.NO_PERMISSION)
                }
            } else if (!(rowUid == author && field in GroupWire.SELF_EDITABLE)) {
                // Permissions are the owner's; anything else on another member's row too.
                refused[field] = GroupChangeRefusal.NotAllowed(GroupDenial.ONLY_OWNER)
            }
        }
        return refused
    }

    /**
     * A new member row is a member joining. The cloud must prove the saver is that member, the role
     * is member, and the permissions are the default (the owner sets them after). The owner may also
     * write member rows (the owner's own row at creation, for example).
     */
    private fun newMemberRowRefusal(
        field: String,
        change: SyncChange,
        rowUid: String?,
        author: String?,
        group: FamilyGroup,
        savedByRowMember: Boolean,
    ): GroupChangeRefusal? {
        if (author != null && group.isOwner(author)) return null
        if (!savedByRowMember || rowUid == null) return GroupChangeRefusal.UnverifiedDevice
        if (rowUid == group.ownerUid) return GroupChangeRefusal.FixedField
        return when (field) {
            GroupWire.ROLE ->
                if (change.values[field] == SyncValue.Text(GroupRole.MEMBER.wire)) null else GroupChangeRefusal.FixedField
            GroupWire.PERMISSIONS -> {
                val json = text(change.values[field]) ?: return GroupChangeRefusal.NotAllowed(GroupDenial.ONLY_OWNER)
                if (GroupPermissions.fromJSON(json) == GroupPermissions.memberDefault) null
                else GroupChangeRefusal.NotAllowed(GroupDenial.ONLY_OWNER)
            }
            GroupWire.IS_REMOVED ->
                if (change.values[field] == SyncValue.Bool(false)) null else GroupChangeRefusal.NotAllowed(GroupDenial.NO_PERMISSION)
            else -> null
        }
    }

    // ---- Helpers ---------------------------------------------------------------------------------

    /** See `history` of [check]. The maker of a row is still only who really made it. */
    private fun wasRight(field: String, change: SyncChange, local: SyncRowState?, isNewRow: Boolean, group: FamilyGroup, history: GroupHistory): Boolean {
        if (change.table == GroupWire.GROUPS_TABLE) return false
        val clock = change.clocks[field] ?: return false
        if (field == GroupWire.CREATED_BY && !isNewRow) return false
        val before = history.until
        val isOld = group.members.any { member ->
            clock.device in member.deviceIds && (field != GroupWire.CREATED_BY || text(change.values[field]) == member.uid) &&
                before[member.uid]?.let { clock <= it } == true
        }
        if (isOld) return true
        // An active member's edit of a row whose maker is out: today's rules, as if nobody had left.
        val author = deviceOwners(group)[clock.device] ?: return false
        val everyone = group.members.filter { it.isRemoved }.flatMap { m -> m.deviceIds.map { it to m.uid } }.toMap() + deviceOwners(group)
        return checkDataField(field, change, local, isNewRow, author, group, everyone) == null
    }

    /** Device id → member uid, for active members only. */
    fun deviceOwners(group: FamilyGroup): Map<String, String> {
        val owners = mutableMapOf<String, String>()
        for (member in group.activeMembers) for (device in member.deviceIds) owners[device] = member.uid
        return owners
    }

    /** Like iOS, the trimmed change does not keep `savedBy` (only an untouched change does). */
    private fun verdict(change: SyncChange, refused: Map<String, GroupChangeRefusal>): GroupChangeVerdict {
        if (refused.isEmpty()) return GroupChangeVerdict(change, emptyMap())
        val values = change.values.filterKeys { it !in refused }
        val clocks = change.clocks.filterKeys { it !in refused }
        val accepted = if (values.isEmpty()) null else SyncChange(change.table, change.id, values, clocks, change.schema)
        return GroupChangeVerdict(accepted, refused)
    }

    private fun text(value: SyncValue?): String? = (value as? SyncValue.Text)?.value
}
