package com.arthurrios.finova.data.groups

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.arthurrios.finova.domain.groups.GroupKeyChain
import com.arthurrios.finova.domain.groups.GroupKeyStore
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/*
 * Secrets of family groups on THIS phone (iOS: the keychain). Each value is sealed with an AES-256
 * key that lives in Android Keystore: the key never leaves the phone's secure hardware, so a copy of
 * the app's files (a backup, a rooted read) holds only sealed bytes. The sealed values sit in
 * SharedPreferences and survive an app restart and an app update.
 *
 * Differs from iOS: the iOS group keys and owner secrets are in the SYNCED iCloud Keychain, so a
 * second iPhone of the login has them. Android has no synced store: a second Android phone needs the
 * invite link again (the owner's own second phone too).
 */

/** Seals and opens small secrets. */
interface SecretBox {
    fun seal(plain: ByteArray): ByteArray
    /** Throws when the bytes were not sealed by this box or were changed. */
    fun open(sealed: ByteArray): ByteArray
}

/** AES-256-GCM: a 12-byte nonce, then the text and the 16-byte tag. */
class AesGcmSecretBox(private val key: () -> SecretKey, private val random: SecureRandom = SecureRandom()) : SecretBox {
    override fun seal(plain: ByteArray): ByteArray {
        val nonce = ByteArray(NONCE).also(random::nextBytes)
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, nonce))
        return nonce + cipher.doFinal(plain)
    }

    override fun open(sealed: ByteArray): ByteArray {
        require(sealed.size > NONCE) { "too short" }
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, sealed, 0, NONCE))
        return cipher.doFinal(sealed, NONCE, sealed.size - NONCE)
    }

    companion object {
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val NONCE = 12
        private const val TAG_BITS = 128

        /**
         * The app: an AES-256 key in Android Keystore, made on first use. Android Keystore makes the
         * nonce itself for a hardware key, so this box asks the cipher for it.
         */
        fun androidKeystore(alias: String): SecretBox = KeystoreBox(alias)
    }
}

/** Android Keystore AES-GCM. The cipher picks the nonce (a hardware key refuses a given one). */
private class KeystoreBox(private val alias: String) : SecretBox {
    private fun key(): SecretKey = synchronized(KeystoreBox::class.java) {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(alias, null) as? SecretKey) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
            init(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
            generateKey()
        }
    }

    override fun seal(plain: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return cipher.iv + cipher.doFinal(plain)
    }

    override fun open(sealed: ByteArray): ByteArray {
        require(sealed.size > 12) { "too short" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
        return cipher.doFinal(sealed, 12, sealed.size - 12)
    }

    companion object {
        const val PROVIDER = "AndroidKeyStore"
    }
}

/** Small text values by key (SharedPreferences in the app, a map in tests). */
interface StringStore {
    fun get(key: String): String?
    /** Null removes the key. */
    fun put(key: String, value: String?)
    fun keys(): Set<String>
}

class PrefsStringStore(private val prefs: SharedPreferences) : StringStore {
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun put(key: String, value: String?) {
        // commit: a key must be on disk before the app can be stopped (a lost key loses the group's data).
        prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.commit()
    }
    override fun keys(): Set<String> = prefs.all.keys.toSet()
}

class MemoryStringStore : StringStore {
    val values = linkedMapOf<String, String>()
    @Synchronized override fun get(key: String) = values[key]
    @Synchronized override fun put(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    @Synchronized override fun keys(): Set<String> = values.keys.toSet()
}

/** Text values sealed with a [SecretBox]. A value that does not open reads as missing. */
class SealedStringStore(private val box: SecretBox, private val storage: StringStore) {
    fun get(key: String): String? {
        val text = storage.get(key) ?: return null
        return runCatching { String(box.open(Base64.getDecoder().decode(text)), Charsets.UTF_8) }.getOrNull()
    }

    fun put(key: String, value: String?) {
        storage.put(key, value?.let { Base64.getEncoder().encodeToString(box.seal(it.toByteArray(Charsets.UTF_8))) })
    }

    fun keys(prefix: String): List<String> = storage.keys().filter { it.startsWith(prefix) }.sorted()
}

/**
 * The Drive group keys of this phone (iOS `KeychainGroupKeys`), sealed with Android Keystore. A
 * value that does not open (a changed file, a Keystore key lost by a factory reset of the secure
 * hardware) reads as no key: the group then waits for the invite link, it never loses data.
 */
class SealedGroupKeyStore(private val values: SealedStringStore) : GroupKeyStore {
    private fun key(groupId: String) = "$PREFIX$groupId"

    @Synchronized override fun load(groupId: String): GroupKeyChain? = values.get(key(groupId))?.let(GroupKeyChain::decode)

    @Synchronized override fun save(chain: GroupKeyChain, groupId: String) = values.put(key(groupId), chain.encode())

    @Synchronized override fun remove(groupId: String) = values.put(key(groupId), null)

    companion object {
        const val PREFIX = "chain:"

        /** The app's store: prefs `group_keys`, sealed with the Keystore key `nituva_group_keys`. */
        fun forApp(context: Context) = SealedGroupKeyStore(appValues(context, "group_keys"))

        /** Sealed values in prefs [name], one Keystore key per prefs file. */
        fun appValues(context: Context, name: String) = SealedStringStore(
            AesGcmSecretBox.androidKeystore("nituva_$name"),
            PrefsStringStore(context.getSharedPreferences(name, Context.MODE_PRIVATE)),
        )
    }
}
