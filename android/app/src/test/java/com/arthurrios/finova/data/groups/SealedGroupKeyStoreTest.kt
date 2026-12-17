package com.arthurrios.finova.data.groups

import com.arthurrios.finova.domain.groups.GroupKeyChain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64
import javax.crypto.KeyGenerator

/**
 * The on-phone group key store. Android Keystore is not on the JVM: the tests use the same
 * AES-GCM box with a key in memory, which is what the Keystore key does on the phone.
 */
class SealedGroupKeyStoreTest {
    private val hardwareKey = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    private val prefs = MemoryStringStore()
    private fun phone() = SealedGroupKeyStore(SealedStringStore(AesGcmSecretBox({ hardwareKey }), prefs))

    private val chain = GroupKeyChain(ByteArray(32) { 7 }, 0).adding(ByteArray(32) { 9 }, 1)

    @Test fun aKeySurvivesAnAppRestart() {
        phone().save(chain, "G1")
        assertEquals("a new store on the same files: the app after a restart", chain, phone().load("G1"))
        assertNull(phone().load("G2"))
        phone().remove("G1")
        assertNull(phone().load("G1"))
    }

    @Test fun theFilesHoldOnlySealedBytes() {
        phone().save(chain, "G1")
        val stored = prefs.values.getValue("${SealedGroupKeyStore.PREFIX}G1")
        val raw = Base64.getDecoder().decode(stored)
        val plain = chain.encode().toByteArray()
        assertFalse(String(raw, Charsets.ISO_8859_1).contains(Base64.getEncoder().encodeToString(ByteArray(32) { 7 })))
        assertEquals("nonce + text + tag", 12 + plain.size + 16, raw.size)
    }

    @Test fun aChangedValueOrAnotherPhonesKeyReadsAsNoKey() {
        phone().save(chain, "G1")
        val key = "${SealedGroupKeyStore.PREFIX}G1"
        val raw = Base64.getDecoder().decode(prefs.values.getValue(key))
        raw[raw.size - 1] = (raw[raw.size - 1].toInt() xor 1).toByte()
        prefs.values[key] = Base64.getEncoder().encodeToString(raw)
        assertNull(phone().load("G1"))

        phone().save(chain, "G1")
        val otherKey = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val otherPhone = SealedGroupKeyStore(SealedStringStore(AesGcmSecretBox({ otherKey }), prefs))
        assertNull("a copied file does not open on another phone", otherPhone.load("G1"))
        assertTrue(phone().load("G1") == chain)
    }
}
