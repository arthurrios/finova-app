package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import java.net.URI
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/*
 * The group key of a family group on Google Drive. Port of the iOS `GroupDriveKeys.swift`, byte for
 * byte (docs/drive-groups-android-port.md "What must match iOS"):
 *
 * - Every change file in the group's folder is sealed with it (AES-GCM), so the folder is not plain
 *   money data in "Shared with me". The key travels only inside the invite link (the part after `#`)
 *   and in this phone's key store.
 * - Epochs: the owner makes a new key when a member is removed. The new key goes into a `key` file,
 *   sealed with the old key (`next`). The same file holds every older key sealed with the new one
 *   (`history`), so a member who joins later reads the old change files.
 * - Each sealed file names its epoch and is bound to the group id (authenticated data).
 * - The wake-up relay's join proof: `joinSecret = HMAC-SHA256(key, "wake-join")`.
 *
 * Pure JVM (javax.crypto), so the unit tests run it as is.
 */

/** Every key of one group, by epoch. [current] is the one new files use. */
data class GroupKeyChain(val keys: Map<Int, ByteArray>, val current: Int) {
    constructor(key: ByteArray, epoch: Int = 0) : this(mapOf(epoch to key), epoch)

    val currentKey: ByteArray? get() = keys[current]

    fun adding(key: ByteArray, epoch: Int) = GroupKeyChain(keys + (epoch to key), maxOf(current, epoch))

    // ByteArray has identity equality: compare the bytes.
    override fun equals(other: Any?): Boolean = other is GroupKeyChain && current == other.current &&
        keys.keys == other.keys.keys && keys.all { (e, k) -> k.contentEquals(other.keys[e]) }

    override fun hashCode(): Int = 31 * current + keys.keys.hashCode()

    /** The key store's text form: `{"current":n,"keys":{"0":"<base64>"}}`. Local only, never sent. */
    fun encode(): String = SyncJson.write(
        mapOf("current" to current.toLong(), "keys" to keys.entries.associate { (e, k) -> e.toString() to GroupBase64.encode(k) }),
    )

    companion object {
        fun decode(text: String): GroupKeyChain? = runCatching {
            val map = SyncJson.parse(text) as Map<*, *>
            val keys = (map["keys"] as Map<*, *>).entries.associate { (e, k) ->
                (e as String).toInt() to GroupBase64.decode(k as String)!!
            }
            GroupKeyChain(keys, (map["current"] as Long).toInt())
        }.getOrNull()
    }
}

sealed class GroupDriveCryptoException(message: String) : Exception(message) {
    class NotSealed : GroupDriveCryptoException("not a sealed group file")
    class MissingKey(val epoch: Int) : GroupDriveCryptoException("the group key of epoch $epoch is missing")
    class BadKeyFile : GroupDriveCryptoException("the key file could not be read")
}

/** iOS `Data.base64EncodedString()` (padded) and `Data.base64URL` (no padding). */
object GroupBase64 {
    fun encode(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
    fun decode(text: String): ByteArray? = runCatching { Base64.getDecoder().decode(text) }.getOrNull()
    fun encodeUrl(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    fun decodeUrl(text: String): ByteArray? = runCatching { Base64.getUrlDecoder().decode(text) }.getOrNull()
}

object GroupDriveCrypto {
    val MAGIC = "NVG1".toByteArray(Charsets.UTF_8)
    private const val NONCE = 12
    private const val TAG_BITS = 128

    const val CHANGES = "changes"
    const val NEXT_KEY = "next-key"
    const val HISTORY = "history"

    private val random = SecureRandom()

    fun newKey(): ByteArray = ByteArray(32).also(random::nextBytes)

    private fun context(groupId: String, epoch: Int, purpose: String) =
        "nituva-group|$groupId|$epoch|$purpose".toByteArray(Charsets.UTF_8)

    /** `NVG1` + epoch (4 bytes, big end first) + AES-GCM nonce, text and tag. */
    fun seal(
        plain: ByteArray, key: ByteArray, epoch: Int, groupId: String, purpose: String = CHANGES,
        nonce: ByteArray = ByteArray(NONCE).also(random::nextBytes),
    ): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD(context(groupId, epoch, purpose))
        val text = cipher.doFinal(plain)
        return MAGIC + ByteBuffer.allocate(4).putInt(epoch).array() + nonce + text
    }

    /** The epoch a sealed file was made with, null when it is not a sealed file. */
    fun epoch(sealed: ByteArray): Int? {
        if (sealed.size <= MAGIC.size + 4 || !sealed.copyOfRange(0, MAGIC.size).contentEquals(MAGIC)) return null
        return ByteBuffer.wrap(sealed, MAGIC.size, 4).int.toLong().and(0xffffffffL).toInt()
    }

    fun open(sealed: ByteArray, keys: Map<Int, ByteArray>, groupId: String, purpose: String = CHANGES): ByteArray {
        val epoch = epoch(sealed) ?: throw GroupDriveCryptoException.NotSealed()
        val key = keys[epoch] ?: throw GroupDriveCryptoException.MissingKey(epoch)
        val body = sealed.copyOfRange(MAGIC.size + 4, sealed.size)
        if (body.size < NONCE + TAG_BITS / 8) throw GroupDriveCryptoException.NotSealed()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, body, 0, NONCE))
        cipher.updateAAD(context(groupId, epoch, purpose))
        return cipher.doFinal(body, NONCE, body.size - NONCE)
    }

    // Wake-up relay join proof

    /** `HMAC-SHA256(key, "wake-join")`, lowercase hex. The relay's `joinRelayGroup` takes it. */
    fun joinSecret(groupKey: ByteArray): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(groupKey, "HmacSHA256"))
        return hex(mac.doFinal("wake-join".toByteArray(Charsets.UTF_8)))
    }

    /** `SHA-256(joinSecret)`, lowercase hex. The relay's `createRelayGroup` stores it. */
    fun joinHash(secret: String): String =
        hex(MessageDigest.getInstance("SHA-256").digest(secret.toByteArray(Charsets.UTF_8)))

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

    // Key files

    /** The `key` file body: `{"e": epoch, "next": <base64>, "history": <base64>}`. */
    data class KeyFileBody(val e: Int, val next: String, val history: String) {
        fun encode(): ByteArray = SyncJson.write(mapOf("e" to e.toLong(), "next" to next, "history" to history)).toByteArray(Charsets.UTF_8)

        companion object {
            fun decode(data: ByteArray): KeyFileBody? = runCatching {
                val map = SyncJson.parse(String(data, Charsets.UTF_8)) as Map<*, *>
                KeyFileBody((map["e"] as Long).toInt(), map["next"] as String, map["history"] as String)
            }.getOrNull()
        }
    }

    /**
     * The body of the `key` file of [epoch]: the new key sealed with the previous one, and every
     * older key sealed with the new one.
     */
    fun keyFile(chain: GroupKeyChain, epoch: Int, groupId: String): ByteArray {
        val key = chain.keys[epoch] ?: throw GroupDriveCryptoException.MissingKey(epoch)
        val previous = chain.keys[epoch - 1] ?: throw GroupDriveCryptoException.MissingKey(epoch - 1)
        val older = chain.keys.filterKeys { it < epoch }.entries.associate { (e, k) -> e.toString() to GroupBase64.encode(k) }
        val history = SyncJson.write(older).toByteArray(Charsets.UTF_8)
        return KeyFileBody(
            e = epoch,
            next = GroupBase64.encode(seal(key, previous, epoch - 1, groupId, NEXT_KEY)),
            history = GroupBase64.encode(seal(history, key, epoch, groupId, HISTORY)),
        ).encode()
    }

    /**
     * Adds what the key files tell, given the keys already known. Files are read in epoch order,
     * again until nothing new comes. Returns the new chain, or null when nothing changed.
     */
    fun absorb(files: List<KeyFileBody>, chain: GroupKeyChain, groupId: String): GroupKeyChain? {
        var out = chain
        var changed = false
        var progress = true
        while (progress) {
            progress = false
            for (file in files.sortedBy { it.e }) {
                if (out.keys[file.e] == null && out.keys[file.e - 1] != null) {
                    val key = GroupBase64.decode(file.next)?.let { runCatching { open(it, out.keys, groupId, NEXT_KEY) }.getOrNull() }
                    if (key != null) {
                        out = out.adding(key, file.e)
                        progress = true
                        changed = true
                    }
                }
                if (out.keys[file.e] != null && (0 until file.e).any { out.keys[it] == null }) {
                    val json = GroupBase64.decode(file.history)?.let { runCatching { open(it, out.keys, groupId, HISTORY) }.getOrNull() }
                    val older = json?.let { runCatching { SyncJson.parse(String(it, Charsets.UTF_8)) as Map<*, *> }.getOrNull() }
                    for ((e, text) in older.orEmpty()) {
                        val epoch = (e as? String)?.toIntOrNull() ?: continue
                        if (out.keys[epoch] != null) continue
                        val key = (text as? String)?.let(GroupBase64::decode) ?: continue
                        out = GroupKeyChain(out.keys + (epoch to key), out.current)
                        progress = true
                        changed = true
                    }
                }
            }
        }
        return if (changed) out else null
    }
}

/** Where the group keys are kept (Android: encrypted on the device; tests: memory). */
interface GroupKeyStore {
    fun load(groupId: String): GroupKeyChain?
    fun save(chain: GroupKeyChain, groupId: String)
    fun remove(groupId: String)
}

class MemoryGroupKeyStore : GroupKeyStore {
    private val chains = mutableMapOf<String, GroupKeyChain>()
    @Synchronized override fun load(groupId: String) = chains[groupId]
    @Synchronized override fun save(chain: GroupKeyChain, groupId: String) { chains[groupId] = chain }
    @Synchronized override fun remove(groupId: String) { chains.remove(groupId) }
}

/**
 * A Drive group invite: `https://nituva.com/join#d1.<payload>`. Everything is after `#`, so no web
 * server ever sees the key. The app also opens `nituva://join#d1.<payload>`.
 */
data class DriveGroupInvite(
    val groupId: String,
    val folderId: String,
    /** The folder owner's Google permission id (checked against Google on join). */
    val ownerCloudId: String,
    val epoch: Int,
    val key: ByteArray,
    val groupName: String,
    val ownerName: String,
) {
    val fragment: String
        get() = (if (DriveSlotPlace.parse(folderId) == null) PREFIX else SLOT_PREFIX) + GroupBase64.encodeUrl(
            SyncJson.write(
                mapOf(
                    "g" to groupId, "f" to folderId, "o" to ownerCloudId, "e" to epoch.toLong(),
                    "k" to GroupBase64.encodeUrl(key), "n" to groupName, "on" to ownerName,
                ),
            ).toByteArray(Charsets.UTF_8),
        )

    /** Shared as https so chat apps show it as a link. */
    val url: String get() = "https://nituva.com/join#$fragment"

    override fun equals(other: Any?): Boolean = other is DriveGroupInvite && groupId == other.groupId &&
        folderId == other.folderId && ownerCloudId == other.ownerCloudId && epoch == other.epoch &&
        key.contentEquals(other.key) && groupName == other.groupName && ownerName == other.ownerName

    override fun hashCode(): Int = groupId.hashCode() * 31 + folderId.hashCode()

    companion object {
        const val PREFIX = "d1."
        /**
         * A group made of slot files ([DriveSlotPlace]). Another prefix, so an app version that does not
         * know slots refuses the link instead of asking Google for a folder that does not exist.
         */
        const val SLOT_PREFIX = "d2."

        /** Null when the link is not a Drive group invite. */
        fun parse(link: String): DriveGroupInvite? = runCatching {
            val uri = URI(link.trim())
            val fragment = uri.rawFragment ?: return null
            val prefix = listOf(PREFIX, SLOT_PREFIX).firstOrNull { fragment.startsWith(it) } ?: return null
            val host = uri.host.orEmpty()
            if (uri.scheme != "nituva" && !host.endsWith("nituva.com")) return null
            val json = GroupBase64.decodeUrl(fragment.removePrefix(prefix)) ?: return null
            val p = SyncJson.parse(String(json, Charsets.UTF_8)) as? Map<*, *> ?: return null
            val key = GroupBase64.decodeUrl(p["k"] as String) ?: return null
            val g = p["g"] as String
            val f = p["f"] as String
            val o = p["o"] as String
            if ((prefix == SLOT_PREFIX) != (DriveSlotPlace.parse(f) != null)) return null
            if (key.size != 32 || g.isEmpty() || f.isEmpty() || o.isEmpty()) return null
            DriveGroupInvite(g, f, o, (p["e"] as Long).toInt(), key, p["n"] as String, p["on"] as String)
        }.getOrNull()
    }
}
