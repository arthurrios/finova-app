package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.InMemorySyncStore
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue

/**
 * One phone's groups in memory. Group and member rows are kept as sync rows in each group's store,
 * with the wire values the Room tables send, so the real [GroupGuardedCloud] judges them. A local
 * edit gives a new clock to the changed fields only, as the SQL triggers do.
 */
class MemoryGroupLocalSpace(override val deviceId: String, private val account: String) : GroupLocalSpace {
    val stores = mutableMapOf<String, InMemorySyncStore>()
    private val zones = mutableMapOf<String, String>()
    val clock = HybridLogicalClockGenerator(deviceId)

    private fun store(groupId: String) = stores.getOrPut(groupId) { InMemorySyncStore(account, false, null) }

    /** A local edit: only fields whose value changed get a new clock. */
    fun write(groupId: String, key: SyncRowKey, values: Map<String, SyncValue>) {
        val store = store(groupId)
        val old = store.rows[key]?.values.orEmpty()
        val changed = values.filter { (field, value) -> old[field] != value }
        if (changed.isNotEmpty()) store.write(key, changed, clock.next())
    }

    fun rows(groupId: String, table: String): Map<String, SyncRowState> =
        stores[groupId]?.rows.orEmpty().filterKeys { it.table == table }.mapKeys { it.key.id }

    override fun load(groupId: String): FamilyGroup? {
        val row = rows(groupId, GroupWire.GROUPS_TABLE)[groupId]?.takeIf { !it.isDeleted } ?: return null
        val ownerUid = (row.values[GroupWire.OWNER_UID] as? SyncValue.Text)?.value ?: return null
        val made = FamilyGroup(
            id = groupId, name = "", ownerUid = ownerUid, ownerName = "",
            createdAtMillis = ((row.values["created_at"] as? SyncValue.Int)?.value ?: 0L) * 1000,
        )
        var group = GroupGuardedCloud.apply(row, GroupWire.GROUPS_TABLE, made.copy(members = emptyList()))
        for (member in rows(groupId, GroupWire.MEMBERS_TABLE).values.filter { !it.isDeleted }) {
            group = GroupGuardedCloud.apply(member, GroupWire.MEMBERS_TABLE, group)
        }
        return if (group.members.isEmpty()) group.copy(members = made.members) else group
    }

    override fun loadMembers(groupId: String): List<GroupMember> =
        if (rows(groupId, GroupWire.MEMBERS_TABLE).isEmpty()) emptyList() else load(groupId)?.members.orEmpty()

    override fun save(group: FamilyGroup, account: String, zoneOwner: String?): Boolean {
        val key = SyncRowKey(GroupWire.GROUPS_TABLE, group.id)
        val isNew = store(group.id).rows[key] == null
        write(
            group.id, key,
            mapOf("name" to SyncValue.Text(group.name), "currency" to SyncValue.Text(group.currency)) +
                if (isNew) mapOf(
                    GroupWire.OWNER_UID to SyncValue.Text(group.ownerUid),
                    "created_at" to SyncValue.Int(group.createdAtMillis / 1000),
                ) else emptyMap(),
        )
        for (member in group.members) saveMember(member, group.id, account)
        return true
    }

    override fun saveMember(member: GroupMember, groupId: String, account: String): Boolean {
        val key = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, member.uid))
        val old = store(groupId).rows[key]
        val values = mutableMapOf(
            "name" to SyncValue.Text(member.name),
            GroupWire.ROLE to SyncValue.Text(member.role.wire),
            GroupWire.PERMISSIONS to SyncValue.Text(member.permissions.asJSON),
            GroupWire.PUBLISHES to SyncValue.Bool(member.permissions.publishesPersonalLedger),
            GroupWire.DEVICE_IDS to GroupWire.encodeDeviceIds(member.deviceIds),
            GroupWire.IS_REMOVED to SyncValue.Bool(member.isRemoved),
        )
        if (old == null) {
            values[GroupWire.UID] = SyncValue.Text(member.uid)
            values["joined_at"] = SyncValue.Int(member.joinedAtMillis / 1000)
        }
        // A cloud id is never replaced (SQL `COALESCE`).
        val oldCloud = old?.values?.get(GroupWire.CLOUD_ID)
        if ((oldCloud == null || oldCloud == SyncValue.Null) && member.cloudId != null) values[GroupWire.CLOUD_ID] = SyncValue.Text(member.cloudId)
        write(groupId, key, values)
        return true
    }

    override fun registerZone(target: GroupZoneTarget, account: String) { zones[target.groupId] = target.zoneOwner }
    override fun zone(groupId: String, account: String) = zones[groupId]?.let { GroupZoneTarget(groupId, it) }
    override fun registeredZones(account: String) = zones.entries.sortedBy { it.key }.map { GroupZoneTarget(it.key, it.value) }

    override fun syncStore(groupId: String, account: String): SyncLocalStore = store(groupId)

    override fun restamp(key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator) {
        val groupId = stores.entries.firstOrNull { key in it.value.rows }?.key ?: return
        val row = store(groupId).rows.getValue(key)
        store(groupId).write(key, fields.associateWith { row.values[it] ?: SyncValue.Null }, clock.next())
    }

    override fun forgetPullPosition(groupId: String, account: String) { store(groupId).pullToken = null }

    val removals = mutableListOf<String>()

    override fun removeGroupLocally(groupId: String, account: String, backup: (String) -> Boolean, reason: String): Set<SyncRowKey> {
        check(backup("pre-group-$reason")) { "backup failed" }
        removals += reason
        val removed = stores.remove(groupId)?.rows?.keys.orEmpty()
        zones.remove(groupId)
        return removed
    }

    override fun tombstonePublishedCopies(groupId: String, account: String): Int = 0
}
