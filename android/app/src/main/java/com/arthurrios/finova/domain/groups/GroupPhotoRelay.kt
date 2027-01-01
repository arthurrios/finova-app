package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.groups.GroupNoticeData.AddressOutcome
import com.arthurrios.finova.domain.sync.SyncJson
import java.security.MessageDigest
import java.security.Signature
import java.util.Base64

/**
 * One part of a View only member's photo: uid, sync device id, the photo's SHA-256 (hex), this part
 * and how many there are, the text (base64url, no "="), the time (seconds) and the phone's
 * signature (raw r|s, base64). Field names are the wire names (iOS `GroupNoticePhotoPart`).
 */
data class GroupNoticePhotoPart(
    val u: String, val d: String, val h: String, val i: Int, val n: Int, val x: String, val ts: Long, val s: String,
) {
    internal fun toMap(): Map<String, Any?> =
        mapOf("u" to u, "d" to d, "h" to h, "i" to i, "n" to n, "x" to x, "ts" to ts, "s" to s)

    companion object {
        internal fun fromMap(map: Map<*, *>) = GroupNoticePhotoPart(
            u = map["u"] as String, d = map["d"] as String, h = map["h"] as String,
            i = (map["i"] as Number).toInt(), n = (map["n"] as Number).toInt(), x = map["x"] as String,
            ts = (map["ts"] as Number).toLong(), s = map["s"] as String,
        )
    }
}

/**
 * A View only member's photo (iOS `GroupPhotoRelay.swift`, the same rules and bytes). They can not
 * write to the group, and it stays so. Their phone sends the photo to the owner's phones the way it
 * sends its push address: sealed with the group's notice key, through the notice relay, which can
 * not read it and keeps nothing. The owner's phone writes it on the member's row.
 *
 * - A box holds about 1 KB, so a smaller photo ([STEPS]) goes in up to [MAX_PARTS] parts.
 * - Each part is signed by the phone's own key. The owner's phone takes it only when that key is
 *   already in the member's row, only for that member's photo, and only while they are View only.
 * - A quiet push may be dropped. Each try starts at another part, and the owner's phone keeps the
 *   parts it has, so the tries add up.
 */
class GroupPhotoRelay(private val local: GroupLocalSpace) {
    private val data = GroupNoticeData(local)

    private fun photoHash(text: String?): String? = text?.takeIf { it.isNotEmpty() }
        ?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() }?.let(::hash)

    /** The member's phone: the parts to send now; empty when the row has this photo, or it is not time yet. */
    fun due(
        file: ByteArray, groupId: String, uid: String, signer: DeviceSigner, nowSeconds: Long,
        shrink: (ByteArray, Int, Int) -> ByteArray?,
    ): List<GroupNoticePhotoPart> {
        // The owner's phone only trusts a key that is already on the row.
        if (data.deviceKeys(groupId, uid)[local.deviceId] != signer.publicKeyText) return emptyList()
        val current = local.memberText(groupId, uid, GroupWire.PHOTO).orEmpty()
        val mark = hash(file).take(16)
        val doneKey = GroupMemberPhotos.stateKey(groupId, uid)
        val done = local.state(doneKey)?.substringBefore("|")
        // Sent before (also while this member could still write), or another phone of theirs sent one.
        if (current.isNotEmpty() && (done == null || done == mark)) {
            if (done == null) local.setState(doneKey, "$mark|$nowSeconds")
            return emptyList()
        }
        // mark | when | hash of what was sent | tries
        val last = local.state(sentKey(groupId, uid))?.split("|")?.takeIf { it.size == 4 && it[0] == mark }
        if (last != null && photoHash(current) == last[2]) {
            local.setState(doneKey, "$mark|$nowSeconds")
            return emptyList()
        }
        val tries = last?.get(3)?.toIntOrNull() ?: 0
        if (last != null && nowSeconds - (last[1].toLongOrNull() ?: 0) < waitAfter(tries)) return emptyList()
        val limit = MAX_PARTS * CHUNK_LENGTH / 4 * 3
        val photo = STEPS.firstNotNullOfOrNull { (side, quality) -> shrink(file, side, quality)?.takeIf { it.size in 1..limit } }
            ?: return emptyList()
        val parts = parts(photo, groupId, uid, local.deviceId, signer, nowSeconds)
        local.setState(sentKey(groupId, uid), "$mark|$nowSeconds|${hash(photo)}|${tries + 1}")
        val first = tries % parts.size
        return parts.drop(first) + parts.take(first)
    }

    /** The owner's phone: a part arrived for a group this login owns ([GroupNoticeData.acceptAddress] opened the box). */
    fun accept(part: GroupNoticePhotoPart, groupId: String, owner: String, nowSeconds: Long): AddressOutcome = synchronized(LOCK) {
        val member = local.load(groupId)?.activeMember(part.u)
        if (part.u == owner || member == null || !member.isViewOnly || part.n !in 1..ACCEPTED_PARTS || part.i !in 0 until part.n ||
            part.x.length > CHUNK_LENGTH || !verify(part, groupId, data.deviceKeys(groupId, part.u)[part.d], nowSeconds)
        ) return AddressOutcome.Refused
        if (photoHash(local.memberText(groupId, part.u, GroupWire.PHOTO)) == part.h) return AddressOutcome.Unchanged

        val stateKey = "group_photo_parts:$groupId:${part.u}"
        var arrived = local.state(stateKey)?.let(::decode)
        if (arrived != null && (arrived.h != part.h || arrived.n != part.n)) {
            // A late part of an older photo must not push out a newer one.
            if (part.ts <= arrived.t) return AddressOutcome.Refused
            arrived = null
        }
        val texts = arrived?.x.orEmpty() + (part.i to part.x)
        val whole = texts.size == part.n
        // Once the photo is whole, only its hash and time stay.
        val photo = Arrived(part.h, part.n, maxOf(arrived?.t ?: part.ts, part.ts), if (whole) emptyMap() else texts)
        local.setState(stateKey, encode(photo))
        if (!whole) return AddressOutcome.Unchanged
        val bytes = runCatching { Base64.getUrlDecoder().decode((0 until part.n).joinToString("") { texts.getValue(it) }) }.getOrNull()
        if (bytes == null || hash(bytes) != part.h ||
            !local.setMemberText(groupId, part.u, GroupWire.PHOTO, Base64.getEncoder().encodeToString(bytes))
        ) return AddressOutcome.Refused
        return AddressOutcome.Written(groupId)
    }

    /** What has arrived of one member's photo. */
    private data class Arrived(val h: String, val n: Int, val t: Long, val x: Map<Int, String>)

    private fun encode(a: Arrived) = SyncJson.write(mapOf("h" to a.h, "n" to a.n, "t" to a.t, "x" to a.x.mapKeys { it.key.toString() }))

    private fun decode(json: String): Arrived? = runCatching {
        val map = SyncJson.parse(json) as Map<*, *>
        Arrived(map["h"] as String, (map["n"] as Number).toInt(), (map["t"] as Number).toLong(),
            (map["x"] as Map<*, *>).entries.associate { (it.key as String).toInt() to it.value as String })
    }.getOrNull()

    companion object {
        /** Base64url letters per part: with the ids and the signature it fits one box. */
        const val CHUNK_LENGTH = 960
        /** What this build sends; [ACCEPTED_PARTS] is what it takes. */
        const val MAX_PARTS = 4
        const val ACCEPTED_PARTS = 8
        /** Side in pixels and JPEG quality, tried in order until the photo fits. */
        val STEPS = listOf(112 to 50, 96 to 50, 96 to 35, 80 to 35, 64 to 35, 48 to 30)
        private const val QUICK_TRIES = 6
        private val LOCK = Any()

        /** Hourly while the photo is not on the row, then once a day. */
        fun waitAfter(tries: Int): Long = if (tries < QUICK_TRIES) 3600L else 24 * 3600L

        private fun sentKey(groupId: String, uid: String) = "group_photo_relay:$groupId:$uid"

        fun hash(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        internal fun message(part: GroupNoticePhotoPart, groupId: String): ByteArray =
            "nituva-photo-v1|$groupId|${part.u}|${part.d}|${part.h}|${part.i}|${part.n}|${part.ts}|${part.x}".toByteArray()

        /** The signed parts of one photo. */
        fun parts(photo: ByteArray, groupId: String, uid: String, device: String, signer: DeviceSigner, nowSeconds: Long): List<GroupNoticePhotoPart> {
            val chunks = Base64.getUrlEncoder().withoutPadding().encodeToString(photo).chunked(CHUNK_LENGTH)
            val whole = hash(photo)
            return chunks.mapIndexed { index, chunk ->
                val part = GroupNoticePhotoPart(uid, device, whole, index, chunks.size, chunk, nowSeconds, "")
                part.copy(s = Base64.getEncoder().encodeToString(GroupAddressSignature.derToRaw(signer.signDer(message(part, groupId)))))
            }
        }

        private fun verify(part: GroupNoticePhotoPart, groupId: String, keyText: String?, nowSeconds: Long): Boolean {
            val age = nowSeconds - part.ts
            if (keyText == null || age > GroupAddressSignature.MAX_AGE_SECONDS || age < -GroupAddressSignature.MAX_AHEAD_SECONDS) return false
            return runCatching {
                Signature.getInstance("SHA256withECDSA").run {
                    initVerify(GroupAddressSignature.publicKey(Base64.getDecoder().decode(keyText)))
                    update(message(part, groupId))
                    verify(GroupAddressSignature.rawToDer(Base64.getDecoder().decode(part.s)))
                }
            }.getOrDefault(false)
        }

        /** The sealed part (same fixed size as a notice). */
        fun box(groupId: String, part: GroupNoticePhotoPart, noticeKey: ByteArray): String =
            GroupNoticeBox.seal(GroupNoticeContent(g = groupId, id = "", b = "", p = part), noticeKey)
    }
}
