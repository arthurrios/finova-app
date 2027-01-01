package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.InMemorySyncStore
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncRowWrite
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
                    // As in the database: a new row sends its empty columns too.
                    GroupWire.MOVED_TO to SyncValue.Null, GroupWire.NOTICE_KEY to SyncValue.Null,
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

    /** The older folder of a moved group: the same rows, its own sent marks (what `GroupBridgeMarks` does in SQL). */
    private class Bridge(private val main: InMemorySyncStore, override var firstPullDone: Boolean, override var pullToken: String?) : SyncLocalStore by main {
        val sent = mutableMapOf<Pair<SyncRowKey, String>, HybridLogicalClock>()
        override fun commit(writes: List<SyncRowWrite>, pullToken: String, firstPullDone: Boolean) {
            for (write in writes) {
                main.rows[write.key] = write.row
                // The older folder holds these values; the new files do not.
                main.dirty.getOrPut(write.key) { mutableSetOf() } += write.clean + write.dirty
                for (field in write.clean) write.row.clocks[field]?.let { sent[write.key to field] = it }
            }
            this.pullToken = pullToken
            this.firstPullDone = firstPullDone
        }
        override fun dirtyChanges(): List<SyncChange> = main.rows.toList().sortedWith(compareBy({ it.first.table }, { it.first.id })).mapNotNull { (key, row) ->
            val fields = row.clocks.filter { (field, clock) -> sent[key to field]?.let { it < clock } ?: true }.keys
            if (fields.isEmpty()) null
            else SyncChange(key.table, key.id, fields.associateWith { row.values[it] ?: SyncValue.Null }, fields.associateWith { row.clocks.getValue(it) })
        }
        override fun markSent(changes: List<SyncChange>) {
            for (change in changes) for ((field, clock) in change.clocks) sent[SyncRowKey(change.table, change.id) to field] = clock
        }
    }
    private val bridges = mutableMapOf<String, Bridge>()
    override fun bridgeStore(groupId: String, account: String): SyncLocalStore = bridges.getValue(groupId)

    override fun movePlace(target: GroupZoneTarget, account: String, keepOlder: Boolean) {
        val main = store(target.groupId)
        if (keepOlder) {
            val bridge = Bridge(main, main.firstPullDone, main.pullToken)
            for ((key, row) in main.rows) for ((field, clock) in row.clocks) {
                if (field !in main.dirty[key].orEmpty()) bridge.sent[key to field] = clock
            }
            bridges[target.groupId] = bridge
        }
        main.forgetPlace()
        GroupCopying.start(this, target.groupId, account)
        registerZone(target, account)
    }

    private val partStores = mutableMapOf<String, Bridge>()
    override fun partStore(groupId: String, account: String, part: String): SyncLocalStore = partStores.getOrPut(part) { Bridge(store(groupId), false, null) }
    override fun forgetPart(groupId: String, account: String, part: String) { partStores.remove(part) }
    override fun allRows(groupId: String, account: String) = stores[groupId]?.rows?.toMap().orEmpty()
    override fun removeRows(keys: Collection<SyncRowKey>, groupId: String) { stores[groupId]?.let { it.rows -= keys.toSet(); it.dirty -= keys.toSet() } }

    override fun forgetBridge(groupId: String, account: String) { bridges.remove(groupId) }

    override fun restamp(key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator) {
        val groupId = stores.entries.firstOrNull { key in it.value.rows }?.key ?: return
        val row = store(groupId).rows.getValue(key)
        store(groupId).write(key, fields.associateWith { row.values[it] ?: SyncValue.Null }, clock.next())
    }

    override fun forgetPullPosition(groupId: String, account: String, bridge: Boolean) {
        if (bridge) bridges[groupId]?.pullToken = null else store(groupId).pullToken = null
    }

    val removals = mutableListOf<String>()

    override fun removeGroupLocally(groupId: String, account: String, backup: (String) -> Boolean, reason: String): Set<SyncRowKey> {
        check(backup("pre-group-$reason")) { "backup failed" }
        removals += reason
        val removed = stores.remove(groupId)?.rows?.keys.orEmpty()
        zones.remove(groupId)
        GroupMoveBridges(this, account).end(groupId)
        return removed
    }

    override fun tombstonePublishedCopies(groupId: String, account: String): Int = 0

    private fun liveRow(groupId: String, key: SyncRowKey) = stores[groupId]?.rows?.get(key)?.takeIf { !it.isDeleted }

    private fun text(row: SyncRowState?, column: String) = (row?.values?.get(column) as? SyncValue.Text)?.value

    private fun setText(groupId: String, key: SyncRowKey, column: String, value: String?): Boolean {
        val row = liveRow(groupId, key) ?: return false
        if (text(row, column) == value) return false
        write(groupId, key, mapOf(column to (value?.let(SyncValue::Text) ?: SyncValue.Null)))
        return true
    }

    override fun groupText(groupId: String, column: String) = text(liveRow(groupId, SyncRowKey(GroupWire.GROUPS_TABLE, groupId)), column)
    override fun setGroupText(groupId: String, column: String, value: String?) =
        setText(groupId, SyncRowKey(GroupWire.GROUPS_TABLE, groupId), column, value)

    private fun memberKey(groupId: String, uid: String) = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, uid))
    override fun memberText(groupId: String, uid: String, column: String) = text(liveRow(groupId, memberKey(groupId, uid)), column)
    override fun setMemberText(groupId: String, uid: String, column: String, value: String?) =
        setText(groupId, memberKey(groupId, uid), column, value)

    val states = sortedMapOf<String, String>()
    override fun state(key: String) = states[key]
    override fun setState(key: String, value: String?) { if (value == null) states.remove(key) else states[key] = value }
    override fun stateKeys(prefix: String) = states.keys.filter { it.startsWith(prefix) }
}
