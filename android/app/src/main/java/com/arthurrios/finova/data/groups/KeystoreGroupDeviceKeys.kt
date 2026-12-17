package com.arthurrios.finova.data.groups

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.arthurrios.finova.domain.groups.DeviceSigner
import com.arthurrios.finova.domain.groups.GroupDeviceKeyStore
import com.arthurrios.finova.domain.groups.GroupNoticeBox
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * This phone's P-256 signing keys for group addresses, in Android Keystore (iOS: the keychain,
 * this device only). Not exportable: the private key never leaves the secure hardware. One key per
 * group and login. Keystore signs DER and gives X.509 keys; [DeviceSigner] and
 * `GroupAddressSignature` turn them into the iOS raw forms.
 */
class KeystoreGroupDeviceKeys : GroupDeviceKeyStore {
    override fun signer(groupId: String, account: String): DeviceSigner? = synchronized(KeystoreGroupDeviceKeys::class.java) {
        runCatching {
            // An alias of fixed form: the hash of "login|group".
            val alias = "nituva_group_device_" + GroupNoticeBox.sha256Hex("$account|$groupId").take(32)
            val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
            val entry = store.getEntry(alias, null) as? KeyStore.PrivateKeyEntry
            val (private, public) = if (entry != null) {
                entry.privateKey to entry.certificate.publicKey
            } else {
                val pair = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, PROVIDER).run {
                    initialize(
                        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                            .setDigests(KeyProperties.DIGEST_SHA256)
                            .build(),
                    )
                    generateKeyPair()
                }
                pair.private to pair.public
            }
            DeviceSigner(public) { message -> sign(private, message) }
        }.getOrNull()
    }

    private fun sign(key: PrivateKey, message: ByteArray): ByteArray =
        Signature.getInstance("SHA256withECDSA").run { initSign(key); update(message); sign() }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
    }
}
