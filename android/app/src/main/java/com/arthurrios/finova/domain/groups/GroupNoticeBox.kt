package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PublicKey
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * The encrypted group notice, the same bytes as iOS `GroupNoticeBox.swift` (plan
 * `docs/drive-groups-android-port.md`, "Alerts"). The maker's phone seals the text with the group's
 * notice key; our relay, Google and Apple carry the box but can not read it.
 *
 * - Box key: HKDF-SHA256(notice key, no salt, info "nituva-notice-v1", 32 bytes).
 * - Plain: 2-byte length (big end first) + JSON + zero fill to [PADDED_SIZE].
 * - Box: AES-256-GCM, base64 of nonce(12) | text | tag(16) = [BOX_LENGTH] characters.
 * Pure JVM: no Android classes, so the unit tests run it as is.
 */

/** What the box carries. Field names are the wire names. */
data class GroupNoticeContent(
    val v: Int = 1,
    /** Group id. */
    val g: String,
    /** Notice id, so the app and the alert agree on one notice. */
    val id: String,
    /** The text, in the maker's language. */
    val b: String,
    /** One line per change, for a summary. */
    val d: List<String> = emptyList(),
    /** Row keys ("table|id") the notice covers. */
    val r: List<String> = emptyList(),
    /** Not a notice: a View only member's push address. */
    val a: GroupNoticeAddress? = null,
    /** Not a notice: a part of a View only member's photo ([GroupPhotoRelay]). */
    val p: GroupNoticePhotoPart? = null,
    /**
     * When the change was made: the newest field clock of its rows, Unix seconds (iOS 2026-12-17).
     * The optional fields stay out of the JSON when null, so older builds open new boxes (they skip
     * keys they do not know) and new builds old ones.
     */
    val t: Long? = null,
    /** The stacked form of several changes: the group name (the alert title) ... */
    val n: String? = null,
    /** ... and line 1 without the group. [d] then holds lines 2 and 3 (counts, examples). */
    val w: String? = null,
    /** The in-app sublist, grouped by kind. Cut first when the box is full. */
    val e: List<GroupNoticeLine>? = null,
) {
    /** What the alert shows, with no edit time. */
    val display: Pair<String, String> get() = shown(null)

    /**
     * What the alert shows. One change: its sentence. Several (stacked): the group name as the title
     * and three lines. Several from an older build: its summary as the title, one line each below.
     * [suffix]: the edit time after line 1 ("(yesterday, 10:04 PM)"), when it is old.
     */
    fun shown(suffix: String?): Pair<String, String> {
        fun withTime(line: String) = if (suffix == null) line else "$line $suffix"
        if (w != null) return (n ?: "") to (listOf(withTime(w)) + d).joinToString("\n")
        return if (d.isEmpty()) "" to withTime(b) else withTime(b) to d.joinToString("\n")
    }

    internal fun toMap(): Map<String, Any?> = buildMap {
        put("v", v); put("g", g); put("id", id); put("b", b); put("d", d); put("r", r)
        if (a != null) put("a", a.toMap())
        if (p != null) put("p", p.toMap())
        if (t != null) put("t", t)
        if (n != null) put("n", n)
        if (w != null) put("w", w)
        if (e != null) put("e", e.map { it.toMap() })
    }

    companion object {
        internal fun fromMap(map: Map<*, *>): GroupNoticeContent = GroupNoticeContent(
            v = (map["v"] as? Number)?.toInt() ?: 1,
            g = map["g"] as String,
            id = map["id"] as String,
            b = map["b"] as String,
            d = (map["d"] as? List<*>)?.map { it as String } ?: emptyList(),
            r = (map["r"] as? List<*>)?.map { it as String } ?: emptyList(),
            a = (map["a"] as? Map<*, *>)?.let(GroupNoticeAddress::fromMap),
            p = (map["p"] as? Map<*, *>)?.let(GroupNoticePhotoPart::fromMap),
            t = (map["t"] as? Number)?.toLong(),
            n = map["n"] as? String,
            w = map["w"] as? String,
            e = (map["e"] as? List<*>)?.mapNotNull { (it as? Map<*, *>)?.let(GroupNoticeLine::fromMap) },
        )
    }
}

/** One line of a stacked notice's sublist (iOS `GroupNoticeLine`). */
data class GroupNoticeLine(
    /** "h" a kind header, else the kind of the change: "a" added, "e" edited, "d" deleted. */
    val k: String,
    /** The text ("Netflix, R$ 28,90", "DELETED (30)", "and 2 more"). */
    val x: String,
    /** The row ("transactions|<uuid>") a tap opens. Only for added and edited transactions. */
    val r: String? = null,
) {
    val isHeader: Boolean get() = k == "h"

    internal fun toMap(): Map<String, Any?> = buildMap {
        put("k", k); put("x", x)
        if (r != null) put("r", r)
    }

    companion object {
        internal fun fromMap(map: Map<*, *>): GroupNoticeLine? {
            val k = map["k"] as? String ?: return null
            val x = map["x"] as? String ?: return null
            return GroupNoticeLine(k, x, map["r"] as? String)
        }
    }
}

/** When a group change was made, told on the phone that shows it (iOS `GroupNoticeTime`). */
object GroupNoticeTime {
    /** Older than this: line 1 gets the edit time. */
    const val SHOW_TIME_AFTER_SECONDS = 60L * 60
    /** Older than this: no phone alert, only the in-app list (under its real date). */
    const val ALERT_WINDOW_SECONDS = 7L * 24 * 60 * 60

    fun isStale(t: Long?, nowSeconds: Long): Boolean = t != null && nowSeconds - t > ALERT_WINDOW_SECONDS

    /**
     * "(today, 9:15 AM)", "(yesterday, 10:04 PM)", "(Dec 12, 10:04 PM)"; pt-BR "(hoje, 09:15)",
     * "(ontem, 22:04)", "(12/12, 22:04)". Null when under an hour old or with no time.
     * [text]: this phone's language (the alert is shown here).
     */
    fun suffix(t: Long?, nowSeconds: Long, zone: java.time.ZoneId, text: GroupActivityText): String? {
        if (t == null || nowSeconds - t <= SHOW_TIME_AFTER_SECONDS) return null
        val made = java.time.Instant.ofEpochSecond(t).atZone(zone)
        val now = java.time.Instant.ofEpochSecond(nowSeconds).atZone(zone).toLocalDate()
        val pt = text.language.startsWith("pt")
        val time = java.time.format.DateTimeFormatter.ofPattern(if (pt) "HH:mm" else "h:mm a", text.locale).format(made)
            .replace('\u202F', ' ').replace('\u00A0', ' ')
        return when (made.toLocalDate()) {
            now -> text.format("groups.activity.time.today", time)
            now.minusDays(1) -> text.format("groups.activity.time.yesterday", time)
            else -> text.format("groups.activity.time.date",
                java.time.format.DateTimeFormatter.ofPattern(if (pt) "dd/MM" else "MMM d", text.locale).format(made), time)
        }
    }
}

/**
 * A View only member's phone and its push address: uid, sync device id, FCM address; then the
 * phone's public key (raw x|y, base64), the time (seconds) and the signature (raw r|s, base64).
 */
data class GroupNoticeAddress(
    val u: String,
    val d: String,
    val t: String,
    val k: String? = null,
    val ts: Long? = null,
    val s: String? = null,
) {
    internal fun toMap(): Map<String, Any?> = buildMap {
        put("u", u); put("d", d); put("t", t)
        if (k != null) put("k", k)
        if (ts != null) put("ts", ts)
        if (s != null) put("s", s)
    }

    companion object {
        internal fun fromMap(map: Map<*, *>) = GroupNoticeAddress(
            u = map["u"] as String,
            d = map["d"] as String,
            t = map["t"] as String,
            k = map["k"] as? String,
            ts = (map["ts"] as? Number)?.toLong(),
            s = map["s"] as? String,
        )
    }
}

class GroupNoticeBoxException(message: String) : Exception(message)

object GroupNoticeBox {
    const val PADDED_SIZE = 1536
    /** 12 nonce + 1,536 + 16 tag = 1,564 bytes, as base64. */
    const val BOX_LENGTH = 2088
    private val INFO = "nituva-notice-v1".toByteArray()

    /** The key that seals and opens boxes of one group. */
    fun boxKey(noticeKey: ByteArray): ByteArray {
        if (noticeKey.size != 32) throw GroupNoticeBoxException("bad key")
        // HKDF (RFC 5869) with no salt: salt = 32 zero bytes. One block is 32 bytes.
        val prk = hmac(ByteArray(32), noticeKey)
        return hmac(prk, INFO + byteArrayOf(1))
    }

    /** The membership proof the relay checks: HMAC(key, "wake-join") as hex. */
    fun joinSecret(noticeKey: ByteArray): String = hex(hmac(noticeKey, "wake-join".toByteArray()))

    fun sha256Hex(text: String): String = hex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray()))

    private fun size(content: GroupNoticeContent) = SyncJson.write(content.toMap()).toByteArray().size + 2

    /**
     * Fits the content in the fixed size: the in-app sublist drops lines from the end first, then
     * the row keys, then the lines under the body, and last the body is cut. So a stacked notice
     * keeps its three alert lines whole.
     */
    fun fitted(content: GroupNoticeContent): GroupNoticeContent {
        var fit = content
        if (size(fit) <= PADDED_SIZE) return fit
        var lines = fit.e
        while (lines != null && size(fit) > PADDED_SIZE && lines.isNotEmpty()) {
            lines = lines.dropLast(maxOf(1, lines.size / 8)).dropLastWhile { it.isHeader }
            fit = fit.copy(e = lines.ifEmpty { null })
        }
        while (size(fit) > PADDED_SIZE && fit.r.isNotEmpty()) fit = fit.copy(r = fit.r.dropLast(1))
        while (size(fit) > PADDED_SIZE && fit.d.isNotEmpty()) fit = fit.copy(d = fit.d.dropLast(1))
        while (size(fit) > PADDED_SIZE && fit.b.isNotEmpty()) {
            var cut = fit.b.length - maxOf(1, fit.b.length / 8)
            // Never leave half of a surrogate pair.
            if (cut > 0 && Character.isHighSurrogate(fit.b[cut - 1])) cut -= 1
            fit = fit.copy(b = fit.b.substring(0, cut))
        }
        return fit
    }

    fun seal(content: GroupNoticeContent, noticeKey: ByteArray, random: SecureRandom = SecureRandom()): String {
        val json = SyncJson.write(fitted(content).toMap()).toByteArray()
        if (json.size + 2 > PADDED_SIZE) throw GroupNoticeBoxException("too long")
        val plain = ByteArray(PADDED_SIZE)
        plain[0] = (json.size shr 8).toByte()
        plain[1] = (json.size and 0xff).toByte()
        json.copyInto(plain, 2)
        val nonce = ByteArray(12).also(random::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(boxKey(noticeKey), "AES"), GCMParameterSpec(128, nonce))
        return Base64.getEncoder().encodeToString(nonce + cipher.doFinal(plain))
    }

    fun open(box: String, noticeKey: ByteArray): GroupNoticeContent {
        if (box.length != BOX_LENGTH) throw GroupNoticeBoxException("bad box")
        val data = try { Base64.getDecoder().decode(box) } catch (e: IllegalArgumentException) {
            throw GroupNoticeBoxException("bad box")
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(boxKey(noticeKey), "AES"),
            GCMParameterSpec(128, data.copyOfRange(0, 12)))
        val plain = try { cipher.doFinal(data, 12, data.size - 12) } catch (e: Exception) {
            throw GroupNoticeBoxException("bad box")
        }
        if (plain.size != PADDED_SIZE) throw GroupNoticeBoxException("bad box")
        val length = (plain[0].toInt() and 0xff) shl 8 or (plain[1].toInt() and 0xff)
        if (length > PADDED_SIZE - 2) throw GroupNoticeBoxException("bad box")
        val map = SyncJson.parse(String(plain, 2, length, Charsets.UTF_8)) as? Map<*, *>
            ?: throw GroupNoticeBoxException("bad box")
        return try { GroupNoticeContent.fromMap(map) } catch (e: Exception) { throw GroupNoticeBoxException("bad box") }
    }

    /** Tries each key: the first that opens the box. Null when none does (show the generic text). */
    fun openWithAny(box: String, keys: Iterable<ByteArray>): GroupNoticeContent? =
        keys.firstNotNullOfOrNull { key -> try { open(box, key) } catch (e: GroupNoticeBoxException) { null } }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}

/**
 * Signed push addresses, the same as iOS `GroupDeviceKeys.swift`. iOS uses CryptoKit raw forms:
 * public key = 64 bytes x|y, signature = 64 bytes r|s. Java uses X.509 keys and DER signatures, so
 * this converts both ways.
 */
object GroupAddressSignature {
    /** At most this old (seconds), like iOS `maxAge`. */
    const val MAX_AGE_SECONDS = 24L * 60 * 60
    /** At most this far in the future (seconds). */
    const val MAX_AHEAD_SECONDS = 10L * 60

    /** The fixed X.509 header of a P-256 public key, before 0x04 | x | y. */
    private val P256_SPKI_HEADER = hexBytes("3059301306072a8648ce3d020106082a8648ce3d030107034200")

    fun message(groupId: String, address: GroupNoticeAddress, time: Long): ByteArray =
        "nituva-address-v1|$groupId|${address.u}|${address.d}|${address.t}|$time".toByteArray()

    /** Raw x|y (64 bytes) from an X.509 P-256 key. */
    fun rawPublicKey(key: PublicKey): ByteArray {
        val encoded = key.encoded
        require(encoded.size == P256_SPKI_HEADER.size + 65 && encoded[P256_SPKI_HEADER.size] == 4.toByte()) {
            "not a P-256 key"
        }
        return encoded.copyOfRange(encoded.size - 64, encoded.size)
    }

    fun publicKey(raw: ByteArray): PublicKey {
        require(raw.size == 64) { "bad key" }
        return KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(P256_SPKI_HEADER + byteArrayOf(4) + raw))
    }

    /** DER ECDSA signature → raw r|s (64 bytes). */
    fun derToRaw(der: ByteArray): ByteArray {
        var at = 0
        fun next() = der[at++].toInt() and 0xff
        fun length(): Int {
            val first = next()
            return if (first < 0x80) first else (0 until (first and 0x7f)).fold(0) { sum, _ -> sum shl 8 or next() }
        }
        require(next() == 0x30) { "bad signature" }
        length()
        fun integer(): ByteArray {
            require(next() == 0x02) { "bad signature" }
            val size = length()
            val bytes = der.copyOfRange(at, at + size)
            at += size
            val trimmed = bytes.dropWhile { it == 0.toByte() }.toByteArray()
            require(trimmed.size <= 32) { "bad signature" }
            return ByteArray(32 - trimmed.size) + trimmed
        }
        return integer() + integer()
    }

    /** Raw r|s (64 bytes) → DER ECDSA signature. */
    fun rawToDer(raw: ByteArray): ByteArray {
        require(raw.size == 64) { "bad signature" }
        fun integer(part: ByteArray): ByteArray {
            var bytes = part.dropWhile { it == 0.toByte() }.toByteArray()
            if (bytes.isEmpty()) bytes = byteArrayOf(0)
            if (bytes[0].toInt() and 0x80 != 0) bytes = byteArrayOf(0) + bytes
            return byteArrayOf(2, bytes.size.toByte()) + bytes
        }
        val body = integer(raw.copyOfRange(0, 32)) + integer(raw.copyOfRange(32, 64))
        return byteArrayOf(0x30, body.size.toByte()) + body
    }

    /**
     * The address with the phone's public key, the time and the signature. [signDer] signs bytes
     * with SHA256withECDSA and returns DER (an Android Keystore key, or a test key).
     */
    fun signed(
        address: GroupNoticeAddress, groupId: String, publicKey: PublicKey,
        nowSeconds: Long, signDer: (ByteArray) -> ByteArray,
    ): GroupNoticeAddress {
        val signature = derToRaw(signDer(message(groupId, address, nowSeconds)))
        return address.copy(
            k = Base64.getEncoder().encodeToString(rawPublicKey(publicKey)),
            ts = nowSeconds,
            s = Base64.getEncoder().encodeToString(signature),
        )
    }

    /** True when the address is signed by its own key `k`, and is not too old or from the future. */
    fun verify(address: GroupNoticeAddress, groupId: String, nowSeconds: Long): Boolean {
        val keyText = address.k ?: return false
        val signatureText = address.s ?: return false
        val time = address.ts ?: return false
        val age = nowSeconds - time
        if (age > MAX_AGE_SECONDS || age < -MAX_AHEAD_SECONDS) return false
        return try {
            val key = publicKey(Base64.getDecoder().decode(keyText))
            Signature.getInstance("SHA256withECDSA").run {
                initVerify(key)
                update(message(groupId, address, time))
                verify(rawToDer(Base64.getDecoder().decode(signatureText)))
            }
        } catch (e: Exception) {
            false
        }
    }

    private fun hexBytes(text: String) = ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}
