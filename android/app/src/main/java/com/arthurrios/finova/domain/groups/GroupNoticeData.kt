package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import java.security.SecureRandom
import java.util.Base64

/**
 * What end-to-end encrypted group notices need, kept in the group's own data (port of iOS
 * `GroupNoticeData.swift`; only members can read it, our server keeps nothing):
 * - `FamilyGroups.notice_key`: 32 random bytes (base64), made by the owner's phone. The box key and
 *   the relay's membership proof come from it ([GroupNoticeBox]). Owner only ([GroupChangeGuard]).
 * - `FamilyGroupMembers.push_tokens`: JSON {sync device id: FCM push address} of that member's
 *   phones. Each member writes their own row. A View only member can not write: their phone sends a
 *   signed address to the owner's phones through the relay, and the owner's phone writes it.
 * Each write is a local edit: the clock triggers stamp it and the next group run sends it.
 */
class GroupNoticeData(
    private val local: GroupLocalSpace,
    private val random: () -> ByteArray = { ByteArray(32).also(SecureRandom()::nextBytes) },
) {
    // Notice key

    fun noticeKey(groupId: String): ByteArray? {
        val text = local.groupText(groupId, GroupWire.NOTICE_KEY) ?: return null
        return runCatching { Base64.getDecoder().decode(text) }.getOrNull()?.takeIf { it.size == 32 }
    }

    /** Owner's phone: makes the group's notice key once. True when it made one now. */
    fun ensureNoticeKey(groupId: String): Boolean {
        if (noticeKey(groupId) != null) return false
        val key = random().takeIf { it.size == 32 } ?: return false
        return local.setGroupText(groupId, GroupWire.NOTICE_KEY, Base64.getEncoder().encodeToString(key))
    }

    /** The uids of the group's active members. */
    fun activeMemberUids(groupId: String): Set<String> =
        local.loadMembers(groupId).filter { !it.isRemoved }.map { it.uid }.toSet()

    /**
     * Owner's phone: when a member who could read the current notice key is no longer active, makes
     * a new key (the relay then gets the new join proof, so the old key's proof stops working there).
     * This phone notes which members were active with which key (SyncState `notice_members:<group>`,
     * the key's SHA-256, never the key). True when the key changed now.
     */
    fun rotateIfMemberLeft(groupId: String): Boolean {
        val key = local.groupText(groupId, GroupWire.NOTICE_KEY)?.takeIf { noticeKey(groupId) != null } ?: return false
        val members = local.loadMembers(groupId)
        val active = members.filter { !it.isRemoved }.map { it.uid }.toSet()
        val stateKey = "notice_members:$groupId"
        val saved = local.state(stateKey)?.let(::decodeKeyMembers)
        val tag = GroupNoticeBox.sha256Hex(key)
        var record = KeyMembers(tag, active.sorted())
        var rotated = false
        // First sight of this key on this phone: a member who already left may hold it.
        val leftBefore = saved == null && members.any { it.isRemoved }
        if (leftBefore || (saved != null && saved.key == tag && !active.containsAll(saved.uids))) {
            val fresh = random()
            val text = Base64.getEncoder().encodeToString(fresh)
            if (fresh.size == 32 && local.setGroupText(groupId, GroupWire.NOTICE_KEY, text)) {
                record = KeyMembers(GroupNoticeBox.sha256Hex(text), active.sorted())
                rotated = true
            }
        }
        if (record != saved) local.setState(stateKey, SyncJson.write(mapOf("key" to record.key, "uids" to record.uids)))
        return rotated
    }

    private data class KeyMembers(val key: String, val uids: List<String>)

    @Suppress("UNCHECKED_CAST")
    private fun decodeKeyMembers(json: String): KeyMembers? = runCatching {
        val map = SyncJson.parse(json) as Map<String, Any?>
        KeyMembers(map["key"] as String, (map["uids"] as List<Any?>).map { it as String })
    }.getOrNull()

    // Push addresses

    /** Puts this phone's push address on this login's member row ("" takes it off). True when the row changed. */
    fun setMyToken(token: String, groupId: String, uid: String, deviceId: String): Boolean =
        setToken(token, groupId, uid, deviceId, knownDeviceOnly = false)

    internal fun setToken(token: String, groupId: String, uid: String, deviceId: String, knownDeviceOnly: Boolean): Boolean {
        val member = local.load(groupId)?.activeMember(uid) ?: return false
        if (knownDeviceOnly && deviceId !in member.deviceIds) return false
        // Phones no longer in the row's device list lose theirs.
        val current = decodeTokens(local.memberText(groupId, uid, GroupWire.PUSH_TOKENS))
        val map = current.filterKeys { it in member.deviceIds }.toMutableMap()
        if (token.isEmpty()) map.remove(deviceId) else map[deviceId] = token
        if (map == current) return false
        return local.setMemberText(groupId, uid, GroupWire.PUSH_TOKENS, encodeTokens(map))
    }

    private fun activeMembersInOrder(groupId: String) =
        local.loadMembers(groupId).filter { !it.isRemoved }.sortedWith(compareBy({ it.joinedAtMillis / 1000 }, { it.uid }))

    /** The push addresses of every OTHER active member's phones: the maker is never alerted. */
    fun otherMembersTokens(groupId: String, me: String): List<String> =
        activeMembersInOrder(groupId).filter { it.uid != me }
            .flatMap { member -> decodeTokens(local.memberText(groupId, member.uid, GroupWire.PUSH_TOKENS)).toSortedMap().values }
            .distinct()

    /** My own phones' addresses (never sent to). */
    fun myTokens(groupId: String, me: String): Set<String> =
        decodeTokens(local.memberText(groupId, me, GroupWire.PUSH_TOKENS)).values.toSet()

    /** The owner's phones' addresses. */
    fun ownerTokens(groupId: String): List<String> {
        val owner = local.load(groupId)?.ownerUid ?: return emptyList()
        return decodeTokens(local.memberText(groupId, owner, GroupWire.PUSH_TOKENS)).toSortedMap().values.toList()
    }

    /** True when this phone's address is already on the member row ("" = no address for this phone). */
    fun hasToken(token: String, groupId: String, uid: String, deviceId: String): Boolean {
        val current = decodeTokens(local.memberText(groupId, uid, GroupWire.PUSH_TOKENS))[deviceId]
        return if (token.isEmpty()) current == null else current == token
    }

    /** This member is View only: they can not write to the group. */
    fun isViewOnly(groupId: String, uid: String): Boolean = local.load(groupId)?.activeMember(uid)?.isViewOnly ?: false

    companion object {
        @Suppress("UNCHECKED_CAST")
        fun decodeTokens(json: String?): Map<String, String> {
            if (json == null) return emptyMap()
            val map = runCatching { SyncJson.parse(json) as? Map<String, Any?> }.getOrNull() ?: return emptyMap()
            return map.mapNotNull { (key, value) -> (value as? String)?.let { key to it } }.toMap()
        }

        /** Sorted keys and `\/`, like the iOS `JSONEncoder` (the same map is the same text on both phones). */
        fun encodeTokens(map: Map<String, String>): String = SyncJson.write(map)

    }
}
