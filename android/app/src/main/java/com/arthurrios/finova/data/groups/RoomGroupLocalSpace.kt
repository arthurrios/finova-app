package com.arthurrios.finova.data.groups

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.data.sync.GroupBridgeMarks
import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.data.sync.SyncSpaceSql
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupChangeLog
import com.arthurrios.finova.domain.groups.GroupCopying
import com.arthurrios.finova.domain.groups.GroupIdentity
import com.arthurrios.finova.domain.groups.GroupLocalSpace
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupMemberPhotos
import com.arthurrios.finova.domain.groups.GroupMoveBridges
import com.arthurrios.finova.domain.groups.GroupPermissions
import com.arthurrios.finova.domain.groups.GroupReread
import com.arthurrios.finova.domain.groups.GroupRole
import com.arthurrios.finova.domain.groups.GroupWire
import com.arthurrios.finova.domain.groups.GroupZoneTarget
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncSpace
import com.arthurrios.finova.domain.sync.SyncValue

/**
 * The local side of the groups of one account database: the `FamilyGroups` / `FamilyGroupMembers`
 * rows read into and written from the models (iOS `GroupSpaceStore`), the zone registry and the
 * local-only removal of a group (iOS `GroupLocalStore`).
 *
 * Writes are plain SQL: the clock triggers stamp them, and the group's sync store sends them.
 * Removal runs with `SyncClock.applying = 1`, so no delete clock is made and nothing is sent.
 */
class RoomGroupLocalSpace(
    private val db: () -> SupportSQLiteDatabase,
    private val transaction: (() -> Unit) -> Unit,
    override val deviceId: String,
    private val storeFor: (groupId: String, account: String, bridge: Boolean) -> SyncLocalStore,
    private val partStoreFor: (groupId: String, account: String, part: String?) -> RoomSyncStore = { _, _, _ -> throw UnsupportedOperationException() },
) : GroupLocalSpace {

    private val sql: SupportSQLiteDatabase get() = db()

    private fun rows(query: String, vararg args: Any?): List<Map<String, Any?>> = sql.query(query, args).use { c ->
        buildList {
            while (c.moveToNext()) {
                add((0 until c.columnCount).associate { i ->
                    c.getColumnName(i) to when (c.getType(i)) {
                        android.database.Cursor.FIELD_TYPE_NULL -> null
                        android.database.Cursor.FIELD_TYPE_INTEGER -> c.getLong(i)
                        android.database.Cursor.FIELD_TYPE_FLOAT -> c.getDouble(i)
                        else -> c.getString(i)
                    }
                })
            }
        }
    }

    private fun exec(query: String, vararg args: Any?) = sql.execSQL(query, args)

    // Read

    override fun load(groupId: String): FamilyGroup? {
        val row = rows(
            "SELECT uuid, name, currency, owner_uid, created_at, moved_to FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0",
            groupId,
        ).firstOrNull() ?: return null
        val ownerUid = row["owner_uid"] as? String ?: return null
        val members = loadMembers(groupId)
        val made = FamilyGroup(
            id = groupId, name = row["name"] as? String ?: "", ownerUid = ownerUid,
            ownerName = members.firstOrNull { it.uid == ownerUid }?.name ?: "",
            currency = row["currency"] as? String ?: "BRL",
            createdAtMillis = ((row["created_at"] as? Long) ?: 0L) * 1000,
        )
        // No member row of the owner yet (still downloading): keep the one the model makes.
        return made.copy(
            members = members.ifEmpty { made.members },
            hasMoved = !(row["moved_to"] as? String).isNullOrEmpty(),
        )
    }

    override fun loadMembers(groupId: String): List<GroupMember> = rows(
        """SELECT uid, name, role, permissions, publishes, device_ids, cloud_id, is_removed, joined_at
             FROM FamilyGroupMembers WHERE shared_group_id = ? AND is_deleted = 0 ORDER BY joined_at, uid""",
        groupId,
    ).mapNotNull { row ->
        val uid = row["uid"] as? String ?: return@mapNotNull null
        // Transparent Mode is the member's own switch, kept in its own field.
        val permissions = GroupPermissions.fromJSON(row["permissions"] as? String ?: "{}")
            .copy(publishesPersonalLedger = (row["publishes"] as? Long ?: 0L) != 0L)
        val role = GroupRole.of(row["role"] as? String) ?: GroupRole.MEMBER
        val member = GroupMember.create(
            uid = uid, name = row["name"] as? String ?: "", role = role, permissions = permissions,
            joinedAtMillis = ((row["joined_at"] as? Long) ?: 0L) * 1000,
            isRemoved = (row["is_removed"] as? Long ?: 0L) != 0L,
            deviceIds = GroupWire.decodeDeviceIds((row["device_ids"] as? String)?.let { SyncValue.Text(it) }),
            cloudId = row["cloud_id"] as? String,
        )
        // iOS: an owner keeps Full access, but its Transparent Mode switch is its own.
        if (role == GroupRole.OWNER) member.copy(permissions = member.permissions.copy(publishesPersonalLedger = permissions.publishesPersonalLedger)) else member
    }

    // Write

    override fun save(group: FamilyGroup, account: String, zoneOwner: String?): Boolean = runCatching {
        transaction {
            exec(
                """INSERT INTO FamilyGroups (uuid, name, currency, owner_uid, created_at, shared_group_id, ck_zone_owner)
                   VALUES (?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT (uuid) DO UPDATE SET name = excluded.name, currency = excluded.currency,
                       ck_zone_owner = COALESCE(excluded.ck_zone_owner, FamilyGroups.ck_zone_owner)""",
                group.id, group.name, group.currency, group.ownerUid, group.createdAtMillis / 1000, group.id, zoneOwner,
            )
            for (member in group.members) saveMemberRow(member, group.id)
        }
    }.isSuccess

    override fun saveMember(member: GroupMember, groupId: String, account: String): Boolean =
        runCatching { saveMemberRow(member, groupId) }.isSuccess

    /**
     * The uid, role at creation and join date are fixed after the first save (`GroupChangeGuard`
     * refuses changes to them); the rest follows the model. A cloud id is never replaced.
     */
    private fun saveMemberRow(member: GroupMember, groupId: String) {
        val deviceIds = (GroupWire.encodeDeviceIds(member.deviceIds) as? SyncValue.Text)?.value ?: "[]"
        exec(
            """INSERT INTO FamilyGroupMembers (uuid, uid, name, role, permissions, publishes, device_ids, cloud_id,
                                               is_removed, joined_at, shared_group_id)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT (uuid) DO UPDATE SET
                   name = excluded.name, role = excluded.role, permissions = excluded.permissions,
                   publishes = excluded.publishes, device_ids = excluded.device_ids,
                   cloud_id = COALESCE(FamilyGroupMembers.cloud_id, excluded.cloud_id),
                   is_removed = excluded.is_removed,
                   photo = CASE WHEN excluded.is_removed = 1 THEN NULL ELSE FamilyGroupMembers.photo END""",
            GroupWire.memberRowUuid(groupId, member.uid), member.uid, member.name, member.role.wire,
            member.permissions.asJSON, if (member.permissions.publishesPersonalLedger) 1 else 0, deviceIds,
            member.cloudId, if (member.isRemoved) 1 else 0, member.joinedAtMillis / 1000, groupId,
        )
    }

    // Zone registry (iOS `SyncState` keys `group_zone:<account>:<groupId>`)

    private fun zoneKey(account: String, groupId: String) = "group_zone:$account:$groupId"

    override fun registerZone(target: GroupZoneTarget, account: String) {
        exec("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?)", zoneKey(account, target.groupId), target.zoneOwner)
        // The local-only column the screens read, once the row exists.
        exec("UPDATE FamilyGroups SET ck_zone_owner = ? WHERE uuid = ?", target.zoneOwner, target.groupId)
    }

    fun unregisterZone(groupId: String, account: String) = exec("DELETE FROM SyncState WHERE key = ?", zoneKey(account, groupId))

    override fun zone(groupId: String, account: String): GroupZoneTarget? =
        (rows("SELECT value FROM SyncState WHERE key = ?", zoneKey(account, groupId)).firstOrNull()?.get("value") as? String)
            ?.let { GroupZoneTarget(groupId, it) }

    override fun registeredZones(account: String): List<GroupZoneTarget> {
        val prefix = "group_zone:$account:"
        return rows("SELECT key, value FROM SyncState WHERE substr(key, 1, ?) = ? ORDER BY key", prefix.length, prefix)
            .mapNotNull { row ->
                val key = row["key"] as? String ?: return@mapNotNull null
                val owner = row["value"] as? String ?: return@mapNotNull null
                GroupZoneTarget(key.removePrefix(prefix), owner)
            }
    }

    // Sync

    override fun syncStore(groupId: String, account: String): SyncLocalStore = storeFor(groupId, account, false)
    override fun bridgeStore(groupId: String, account: String): SyncLocalStore = storeFor(groupId, account, true)

    override fun partStore(groupId: String, account: String, part: String): SyncLocalStore = partStoreFor(groupId, account, part)
    override fun allRows(groupId: String, account: String): Map<SyncRowKey, SyncRowState> = partStoreFor(groupId, account, null).allRows()

    override fun forgetPart(groupId: String, account: String, part: String) {
        for (name in listOf("pull_token", "first_pull_done")) setState(SyncSpaceSql.stateKey(SyncSpace.Group(groupId), SyncSpaceSql.part(part) + name, account), null)
    }

    override fun removeRows(keys: Collection<SyncRowKey>, groupId: String) = transaction {
        exec("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        try {
            // Deletes in the order of [groupTables]: what points at a row goes before it, as in `removeGroupLocally`.
            val byTable = keys.groupBy { it.table }
            for (table in groupTables()) for (key in byTable[table.wire].orEmpty()) {
                exec("DELETE FROM ${table.local} WHERE uuid = ? AND shared_group_id = ?", key.id, groupId)
                forgetRow(key)
            }
        } finally {
            exec("UPDATE SyncClock SET applying = 0 WHERE id = 1")
        }
    }

    private fun sideTables() = listOf("SyncExtraFields", "SyncWireOriginals").filter {
        rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?", it).isNotEmpty()
    }

    private fun forgetRow(key: SyncRowKey) {
        for (side in listOf("SyncFieldState") + sideTables()) exec("DELETE FROM $side WHERE tbl = ? AND uuid = ?", key.table, key.id)
    }

    /** The clocks of the group's rows. */
    private fun clocks(groupId: String) =
        SyncSpaceSql.clockFilter(SyncSpace.Group(groupId), groupTables().map { SyncSpaceSql.Table(it.wire, it.local, true) })

    override fun movePlace(target: GroupZoneTarget, account: String, keepOlder: Boolean) = transaction {
        val groupId = target.groupId
        val space = SyncSpace.Group(groupId)
        val filter = clocks(groupId)
        val marks = GroupBridgeMarks(sql, groupId)
        marks.forget()
        if (keepOlder) marks.start(filter)
        for (name in listOf("pull_token", "first_pull_done")) {
            val key = SyncSpaceSql.stateKey(space, name, account)
            setState(SyncSpaceSql.stateKey(space, SyncSpaceSql.BRIDGE + name, account), if (keepOlder) state(key) else null)
            setState(key, null)
        }
        exec(
            "UPDATE SyncFieldState SET dirty = 1 WHERE EXISTS (SELECT 1 FROM SyncFieldState s WHERE s.tbl = SyncFieldState.tbl " +
                "AND s.uuid = SyncFieldState.uuid AND s.field = SyncFieldState.field AND ${filter.sql})",
            *filter.args.toTypedArray(),
        )
        GroupCopying.start(this, groupId, account)
        registerZone(target, account)
    }

    override fun forgetBridge(groupId: String, account: String) = transaction {
        GroupBridgeMarks(sql, groupId).forget()
        for (name in listOf("pull_token", "first_pull_done")) {
            setState(SyncSpaceSql.stateKey(SyncSpace.Group(groupId), SyncSpaceSql.BRIDGE + name, account), null)
        }
    }

    override fun restamp(key: SyncRowKey, fields: Set<String>, clock: HybridLogicalClockGenerator) {
        for (field in fields.sorted()) {
            exec(
                """INSERT INTO SyncFieldState (tbl, uuid, field, clock, dirty) VALUES (?, ?, ?, ?, 1)
                   ON CONFLICT (tbl, uuid, field) DO UPDATE SET clock = excluded.clock, dirty = 1""",
                key.table, key.id, field, clock.next().toString(),
            )
        }
    }

    override fun forgetPullPosition(groupId: String, account: String, bridge: Boolean) {
        val name = if (bridge) SyncSpaceSql.BRIDGE + "pull_token" else "pull_token"
        exec("DELETE FROM SyncState WHERE key = ?", SyncSpaceSql.stateKey(SyncSpace.Group(groupId), name, account))
    }

    // Local removal

    /** Local tables that hold rows of a group space. */
    private fun groupTables(): List<SyncFieldClocks.Table> = SyncFieldClocks.tables.filter { table ->
        SyncSpace.Group("_").includes(table.wire) && "shared_group_id" in SyncFieldClocks.columnNames(sql, table.local)
    }

    override fun removeGroupLocally(groupId: String, account: String, backup: (String) -> Boolean, reason: String): Set<SyncRowKey> {
        if (!backup("pre-group-$reason")) throw IllegalStateException("backup before removing group failed")
        val removed = mutableSetOf<SyncRowKey>()
        val tables = groupTables()
        val hasSide = listOf("SyncExtraFields", "SyncWireOriginals").filter {
            rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?", it).isNotEmpty()
        }
        transaction {
            exec("UPDATE SyncClock SET applying = 1 WHERE id = 1")
            try {
                for (table in tables) {
                    for (row in rows("SELECT uuid FROM ${table.local} WHERE shared_group_id = ?", groupId)) {
                        (row["uuid"] as? String)?.let { removed += SyncRowKey(table.wire, it) }
                    }
                    exec("DELETE FROM ${table.local} WHERE shared_group_id = ?", groupId)
                }
                for (key in removed) {
                    exec("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ?", key.table, key.id)
                    for (side in hasSide) exec("DELETE FROM $side WHERE tbl = ? AND uuid = ?", key.table, key.id)
                    if (key.table == GroupChangeLog.TABLE) GroupChangeLogStore.forget(sql, key.id)
                }
                // State of this group's space (pull position, first pull), every place.
                val suffix = "${SyncSpace.Group(groupId).stateSuffix}:$account"
                for (row in rows("SELECT key FROM SyncState WHERE substr(key, 1, 5) = 'sync_'")) {
                    val key = row["key"] as? String ?: continue
                    if (key.endsWith(suffix)) exec("DELETE FROM SyncState WHERE key = ?", key)
                }
                runCatching { exec("DELETE FROM DeleteActCounts WHERE space = ?", groupId) }
                GroupCopyLinks.forget(sql, groupId)
                GroupMoveBridges(this, account).end(groupId)
                GroupCopying.end(this, groupId, account)
                GroupReread.end(groupId, account, this)
                // A later join sends this phone's photo again.
                setState(GroupMemberPhotos.stateKey(groupId, account), null)
                unregisterZone(groupId, account)
            } finally {
                exec("UPDATE SyncClock SET applying = 0 WHERE id = 1")
            }
        }
        return removed
    }

    override fun tombstonePublishedCopies(groupId: String, account: String): Int {
        var count = 0
        for (table in groupTables()) {
            if (table.wire in SyncSpace.GROUP_ONLY_TABLES) continue
            // One database per account on Android: every personal row is this login's.
            val personal = rows("SELECT uuid FROM ${table.local} WHERE shared_group_id IS NULL AND uuid IS NOT NULL")
                .mapNotNull { it["uuid"] as? String }
            for (chunk in personal.map { GroupIdentity.publishedCopyUuid(groupId, it) }.chunked(200)) {
                val marks = chunk.joinToString { "?" }
                val before = live(table.local, groupId)
                exec(
                    "UPDATE ${table.local} SET is_deleted = 1 WHERE shared_group_id = ? AND is_deleted = 0 AND uuid IN ($marks)",
                    groupId, *chunk.toTypedArray(),
                )
                count += before - live(table.local, groupId)
            }
        }
        return count
    }

    private fun live(table: String, groupId: String): Int =
        (rows("SELECT COUNT(*) AS n FROM $table WHERE shared_group_id = ? AND is_deleted = 0", groupId).first()["n"] as Long).toInt()

    // Notice fields: plain SQL, like iOS `GroupNoticeData`. The column names come from a fixed list.

    private fun column(name: String, allowed: Set<String>): String = name.also { require(it in allowed) { "column $it" } }

    override fun groupText(groupId: String, column: String): String? =
        rows("SELECT ${column(column, GROUP_TEXT)} AS v FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0", groupId)
            .firstOrNull()?.get("v") as? String

    override fun setGroupText(groupId: String, column: String, value: String?): Boolean {
        if (rows("SELECT 1 FROM FamilyGroups WHERE uuid = ? AND is_deleted = 0", groupId).isEmpty()) return false
        if (groupText(groupId, column) == value) return false
        exec("UPDATE FamilyGroups SET ${column(column, GROUP_TEXT)} = ? WHERE uuid = ?", value, groupId)
        return true
    }

    override fun memberText(groupId: String, uid: String, column: String): String? =
        rows("SELECT ${column(column, MEMBER_TEXT)} AS v FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0",
            GroupWire.memberRowUuid(groupId, uid)).firstOrNull()?.get("v") as? String

    override fun setMemberText(groupId: String, uid: String, column: String, value: String?): Boolean {
        val uuid = GroupWire.memberRowUuid(groupId, uid)
        if (rows("SELECT 1 FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0", uuid).isEmpty()) return false
        if (memberText(groupId, uid, column) == value) return false
        exec("UPDATE FamilyGroupMembers SET ${column(column, MEMBER_TEXT)} = ? WHERE uuid = ?", value, uuid)
        return true
    }

    override fun state(key: String): String? = rows("SELECT value FROM SyncState WHERE key = ?", key).firstOrNull()?.get("value") as? String

    override fun setState(key: String, value: String?) {
        if (value == null) exec("DELETE FROM SyncState WHERE key = ?", key)
        else exec("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?)", key, value)
    }

    override fun stateKeys(prefix: String): List<String> =
        rows("SELECT key FROM SyncState WHERE substr(key, 1, ?) = ? ORDER BY key", prefix.length, prefix).mapNotNull { it["key"] as? String }

    companion object {
        private val GROUP_TEXT = setOf(GroupWire.NOTICE_KEY, GroupWire.MOVED_TO, GroupWire.ALSO_IN, GroupWire.PART_VIEW, GroupWire.VISIBILITY)
        private val MEMBER_TEXT = setOf(GroupWire.PUSH_TOKENS, GroupWire.DEVICE_KEYS, GroupWire.MOVED_FOR, GroupWire.PHOTO,
            GroupWire.ACCESS, GroupWire.PLACE, GroupWire.NOTES, GroupWire.SHARE)

        /** The app: the account's Room database, and a group sync store per space. */
        fun forDatabase(database: FinovaDatabase, deviceId: String, backup: (String) -> Unit = {}) = RoomGroupLocalSpace(
            db = { database.openHelper.writableDatabase },
            transaction = { block -> database.runInTransaction(block) },
            deviceId = deviceId,
            storeFor = { groupId, account, bridge -> RoomSyncStore(database, account, backup = backup, space = SyncSpace.Group(groupId), bridge = bridge) },
            partStoreFor = { groupId, account, part -> RoomSyncStore(database, account, backup = backup, space = SyncSpace.Group(groupId), part = part) },
        )
    }
}
