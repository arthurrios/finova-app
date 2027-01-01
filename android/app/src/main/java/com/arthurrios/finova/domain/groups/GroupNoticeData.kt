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
        local.loadMembers(groupId)
            .filter { !it.isRemoved && !FamilySettings(local).isClosed(it.uid, groupId) }.map { it.uid }.toSet()

    /**
     * Owner's phone: when a member who could read the current notice key is no longer active, makes
     * a new key (the relay then gets the new join proof, so the old key's proof stops working there).
     * This phone notes which members were active with which key (SyncState `notice_members:<group>`,
     * the key's SHA-256, never the key). True when the key changed now.
     */
    fun rotateIfMemberLeft(groupId: String): Boolean {
        val key = local.groupText(groupId, GroupWire.NOTICE_KEY)?.takeIf { noticeKey(groupId) != null } ?: return false
        val members = local.loadMembers(groupId)
        // Without the people who have only their own part: they get no notices and may not keep the key.
        val active = activeMemberUids(groupId)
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

    // Device keys (`GroupDeviceKeys`)

    fun deviceKeys(groupId: String, uid: String): Map<String, String> =
        decodeTokens(local.memberText(groupId, uid, GroupWire.DEVICE_KEYS))

    /** This phone's public key on this login's member row (only for a phone in the row's device list). */
    fun setMyDeviceKey(publicKey: String, groupId: String, uid: String, deviceId: String): Boolean {
        val member = local.load(groupId)?.activeMember(uid) ?: return false
        if (deviceId !in member.deviceIds) return false
        val current = deviceKeys(groupId, uid)
        val map = current.filterKeys { it in member.deviceIds } + (deviceId to publicKey)
        if (map == current) return false
        return local.setMemberText(groupId, uid, GroupWire.DEVICE_KEYS, encodeTokens(map))
    }

    // View only members' addresses, through the owner

    /** Sent again only for a new address, or 6 hours later while the owner has not written it. */
    fun addressDue(groupId: String, token: String, nowSeconds: Long): Boolean {
        val parts = local.state("notice_address:$groupId")?.split("|") ?: return true
        val at = parts.getOrNull(1)?.toLongOrNull()
        if (parts.size != 2 || at == null || parts[0] != GroupNoticeBox.sha256Hex(token)) return true
        return nowSeconds - at >= ADDRESS_RESEND_SECONDS
    }

    fun noteAddressSent(groupId: String, token: String, nowSeconds: Long) =
        local.setState("notice_address:$groupId", "${GroupNoticeBox.sha256Hex(token)}|$nowSeconds")

    sealed interface AddressOutcome {
        /** Signed by the key in the member's row: written (the caller runs the group). */
        data class Written(val groupId: String) : AddressOutcome
        /** Same address as the row already has. */
        data object Unchanged : AddressOutcome
        /** A phone with no key in the row: waits for the owner to compare the codes. */
        data class WaitingForOwner(val groupId: String, val uid: String) : AddressOutcome
        /** Not for a group this login owns, a bad or old signature, another key, a non-member. */
        data object Refused : AddressOutcome
    }

    /** A phone the owner has not confirmed yet (on the owner's phone only, in SyncState). */
    data class AddressRequest(val groupId: String, val uid: String, val device: String, val key: String, val token: String, val at: Long) {
        val code: String get() = GroupDeviceKeys.confirmCode(groupId, uid, device, key)
        internal fun stateKey() = "$REQUEST_PREFIX$groupId|$uid|$device"
        internal fun encode() = com.arthurrios.finova.domain.sync.SyncJson.write(
            mapOf("groupId" to groupId, "uid" to uid, "device" to device, "key" to key, "token" to token, "at" to at),
        )
    }

    /**
     * Owner's phone: a quiet push brought an address. Opens it with the key of each group this login
     * owns. It must be signed by a member of that group; when the member's row has a key for that
     * phone, by that key. A phone with no key waits for the owner (never trusted on first arrival).
     */
    fun acceptAddress(box: String, account: String, nowSeconds: Long): AddressOutcome {
        for (zone in local.registeredZones(account)) {
            val groupId = zone.groupId
            val group = local.load(groupId)?.takeIf { it.ownerUid == account } ?: continue
            val key = noticeKey(groupId) ?: continue
            val content = runCatching { GroupNoticeBox.open(box, key) }.getOrNull() ?: continue
            if (content.g != groupId) continue
            content.p?.let { return GroupPhotoRelay(local).accept(it, groupId, account, nowSeconds) }
            val address = content.a ?: continue
            val publicKey = address.k
            if (address.u == account || group.activeMember(address.u) == null || publicKey == null ||
                !GroupAddressSignature.verify(address, groupId, nowSeconds)
            ) return AddressOutcome.Refused
            return when (deviceKeys(groupId, address.u)[address.d]) {
                publicKey -> when {
                    setToken(address.t, groupId, address.u, address.d, knownDeviceOnly = true) -> AddressOutcome.Written(groupId)
                    hasToken(address.t, groupId, address.u, address.d) -> AddressOutcome.Unchanged
                    else -> AddressOutcome.Refused
                }
                null -> {
                    // A phone with no key that wants no alerts: nothing to confirm.
                    if (address.t.isEmpty()) return AddressOutcome.Unchanged
                    val request = AddressRequest(groupId, address.u, address.d, publicKey, address.t, nowSeconds)
                    local.setState(request.stateKey(), request.encode())
                    AddressOutcome.WaitingForOwner(groupId, address.u)
                }
                else -> AddressOutcome.Refused
            }
        }
        return AddressOutcome.Refused
    }

    /** Owner's phone: the phones waiting for the code check in this group (expired ones and non-members go). */
    @Suppress("UNCHECKED_CAST")
    fun addressRequests(groupId: String, nowSeconds: Long): List<AddressRequest> {
        val members = activeMemberUids(groupId)
        return local.stateKeys("$REQUEST_PREFIX$groupId|").mapNotNull { stateKey ->
            val map = runCatching { com.arthurrios.finova.domain.sync.SyncJson.parse(local.state(stateKey)!!) as Map<String, Any?> }.getOrNull()
            val request = map?.let {
                runCatching {
                    AddressRequest(it["groupId"] as String, it["uid"] as String, it["device"] as String, it["key"] as String,
                        it["token"] as String, (it["at"] as? Number)?.toLong() ?: 0)
                }.getOrNull()
            }
            if (request != null && request.uid in members && nowSeconds - request.at <= GroupDeviceKeys.MAX_AGE_SECONDS) request
            else { local.setState(stateKey, null); null }
        }
    }

    /**
     * Owner's phone, after the owner saw the same code on both phones: the phone joins the member's
     * device list with its key and address. True when the row changed (the caller runs the group).
     */
    fun confirmAddress(request: AddressRequest): Boolean {
        try {
            val group = local.load(request.groupId) ?: return false
            val member = group.activeMember(request.uid) ?: return false
            if (request.device !in member.deviceIds &&
                !local.saveMember(member.copy(deviceIds = member.deviceIds + request.device), request.groupId, group.ownerUid)
            ) return false
            val keys = deviceKeys(request.groupId, request.uid) + (request.device to request.key)
            local.setMemberText(request.groupId, request.uid, GroupWire.DEVICE_KEYS, encodeTokens(keys))
            setToken(request.token, request.groupId, request.uid, request.device, knownDeviceOnly = true)
            return true
        } finally {
            refuseAddress(request)
        }
    }

    /** Owner's phone: the codes did not match, or not now. */
    fun refuseAddress(request: AddressRequest) = local.setState(request.stateKey(), null)

    companion object {
        const val ADDRESS_RESEND_SECONDS = 6L * 60 * 60
        private const val REQUEST_PREFIX = "address_request|"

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
