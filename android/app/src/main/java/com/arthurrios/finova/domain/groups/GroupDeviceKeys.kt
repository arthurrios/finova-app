package com.arthurrios.finova.domain.groups

import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64

/*
 * Signed push addresses for View only members (port of iOS `GroupDeviceKeys.swift`).
 *
 * Threat model: a MEMBER with a changed app. Every member holds the notice key, so the key alone can
 * not prove who sent an address. Each phone has its own P-256 signing key per group and login that
 * never leaves the phone. Its public key is in the member's row (`device_keys`), written while the
 * member can write. A View only phone signs its address and sends it through the relay; the owner's
 * phone writes it only when the signature matches the key already in the row. A phone with NO key in
 * the row is never trusted on first arrival: the owner compares a 16-digit code on both phones.
 */

/** One phone's signing key for one group and login. */
class DeviceSigner(val publicKey: PublicKey, private val sign: (ByteArray) -> ByteArray) {
    /** SHA256withECDSA, DER (Java's form; [GroupAddressSignature] turns it into iOS raw r|s). */
    fun signDer(message: ByteArray): ByteArray = sign(message)

    /** Raw x|y, base64: the form in `device_keys` (iOS CryptoKit `rawRepresentation`). */
    val publicKeyText: String get() = Base64.getEncoder().encodeToString(GroupAddressSignature.rawPublicKey(publicKey))
}

/** Where each phone's signing keys live (the app: Android Keystore; tests: memory). */
interface GroupDeviceKeyStore {
    /** This phone's key for one group and login, made on first ask. Null when the store fails. */
    fun signer(groupId: String, account: String): DeviceSigner?
}

class MemoryGroupDeviceKeys : GroupDeviceKeyStore {
    private val keys = mutableMapOf<String, DeviceSigner>()

    @Synchronized override fun signer(groupId: String, account: String): DeviceSigner = keys.getOrPut("$account|$groupId") {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        DeviceSigner(pair.public) { message ->
            Signature.getInstance("SHA256withECDSA").run { initSign(pair.private); update(message); sign() }
        }
    }
}

object GroupDeviceKeys {
    /** An address may be at most this old when the owner's phone checks it. */
    const val MAX_AGE_SECONDS = GroupAddressSignature.MAX_AGE_SECONDS
    const val CODE_DIGITS = 16

    fun signed(address: GroupNoticeAddress, groupId: String, signer: DeviceSigner, nowSeconds: Long): GroupNoticeAddress =
        GroupAddressSignature.signed(address, groupId, signer.publicKey, nowSeconds, signer::signDer)

    /**
     * The 16-digit code both phones show before the owner trusts a new phone ("1234 5678 9012 3456").
     * Long, because a member who sees the real phone's code can make keys until one matches: at 16
     * digits that takes about 10^16 tries.
     */
    fun confirmCode(groupId: String, uid: String, device: String, publicKey: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest("nituva-code-v2|$groupId|$uid|$device|$publicKey".toByteArray())
        // 64 bits mod 10^16 (unsigned): the bias is under 0.1 %.
        val first = digest.copyOfRange(0, 8).fold(0UL) { sum, byte -> (sum shl 8) or (byte.toULong() and 0xffUL) }
        val text = (first % 10_000_000_000_000_000UL).toString().padStart(CODE_DIGITS, '0')
        return text.chunked(4).joinToString(" ")
    }
}
