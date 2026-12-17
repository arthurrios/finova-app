package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import java.io.File
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Plan step 7b: the group notice box and signed addresses match iOS byte for byte. The shared
 * fixtures in `sync-fixtures/group-notices/` prove it: `ios.json` is made by the iOS test
 * `GroupNoticeFixtureTests` and opened here; `android.json` is made here and opened there.
 */
class GroupNoticeBoxTest {
    private val key = ByteArray(32) { 7 }
    private val groupId = "group-fixture-0001"
    private val content = GroupNoticeContent(
        g = groupId, id = "notice-fixture-0001",
        b = "Ana fez 2 mudanças em Casa",
        d = listOf("Apagou “Farmácia/Drogaria” · R$ 12,50", "Adicionou Mercado 🛒"),
        r = listOf("transactions|t-1", "transactions|t-2"),
    )

    private fun newKeyPair() = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
        .generateKeyPair()

    @Test fun joinSecretMatchesTheIosVector() {
        assertEquals("5a99f17641e4c696d6f1ea626afefddf93ec352ffb2fd574f741980ae939f634", GroupNoticeBox.joinSecret(key))
    }

    @Test fun aBoxOpensWithItsKeyOnly() {
        val box = GroupNoticeBox.seal(content, key)
        assertEquals(GroupNoticeBox.BOX_LENGTH, box.length)
        assertEquals(content, GroupNoticeBox.open(box, key))
        assertNull(GroupNoticeBox.openWithAny(box, listOf(ByteArray(32) { 9 })))
        assertEquals(content, GroupNoticeBox.openWithAny(box, listOf(ByteArray(32) { 9 }, key)))
    }

    @Test fun everyBoxHasTheSameLength() {
        val short = GroupNoticeBox.seal(content.copy(b = "x", d = emptyList(), r = emptyList()), key)
        assertEquals(GroupNoticeBox.seal(content, key).length, short.length)
    }

    @Test fun aLongNoticeIsCutToFit() {
        val long = content.copy(b = "é".repeat(3000), d = List(50) { "line $it" }, r = List(50) { "transactions|$it" })
        val opened = GroupNoticeBox.open(GroupNoticeBox.seal(long, key), key)
        assertTrue(opened.r.isEmpty())
        assertTrue(opened.d.isEmpty())
        assertTrue(opened.b.isNotEmpty() && opened.b.length < 3000)
    }

    @Test fun displayIsTheSentenceOrTheSummary() {
        assertEquals("Ana fez 2 mudanças em Casa" to content.d.joinToString("\n"), content.display)
        assertEquals("" to "Ana apagou Mercado", content.copy(b = "Ana apagou Mercado", d = emptyList()).display)
    }

    @Test fun signaturesConvertBothWays() {
        val pair = newKeyPair()
        repeat(20) {
            val der = Signature.getInstance("SHA256withECDSA").run { initSign(pair.private); update(byteArrayOf(it.toByte())); sign() }
            val raw = GroupAddressSignature.derToRaw(der)
            assertEquals(64, raw.size)
            assertEquals(raw.toList(), GroupAddressSignature.derToRaw(GroupAddressSignature.rawToDer(raw)).toList())
        }
        val raw = GroupAddressSignature.rawPublicKey(pair.public)
        assertEquals(pair.public, GroupAddressSignature.publicKey(raw))
    }

    private fun signedAddress(now: Long): GroupNoticeAddress {
        val pair = newKeyPair()
        return GroupAddressSignature.signed(
            GroupNoticeAddress(u = "uid-bruno", d = "device-01", t = "fcm-address-of-bruno-0000"),
            groupId, pair.public, now,
        ) { bytes -> Signature.getInstance("SHA256withECDSA").run { initSign(pair.private); update(bytes); sign() } }
    }

    @Test fun aSignedAddressVerifiesInItsTimeWindowOnly() {
        val now = 1_800_000_000L
        val address = signedAddress(now)
        assertTrue(GroupAddressSignature.verify(address, groupId, now))
        assertTrue(GroupAddressSignature.verify(address, groupId, now + GroupAddressSignature.MAX_AGE_SECONDS))
        assertFalse(GroupAddressSignature.verify(address, groupId, now + GroupAddressSignature.MAX_AGE_SECONDS + 1))
        assertFalse(GroupAddressSignature.verify(address, groupId, now - GroupAddressSignature.MAX_AHEAD_SECONDS - 1))
        assertFalse(GroupAddressSignature.verify(address, "other-group", now))
        assertFalse(GroupAddressSignature.verify(address.copy(t = "fcm-address-of-someone-else"), groupId, now))
    }

    @Test fun anAddressBoxCarriesTheSignedAddress() {
        val address = signedAddress(1_800_000_000L)
        val box = GroupNoticeBox.seal(GroupNoticeContent(g = groupId, id = "a-1", b = "", a = address), key)
        assertEquals(address, GroupNoticeBox.open(box, key).a)
    }

    // MARK: - Shared fixtures with iOS

    private fun fixtureDir(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null && !File(dir, "sync-fixtures").isDirectory) dir = dir.parentFile
        return File(requireNotNull(dir) { "sync-fixtures not found" }, "sync-fixtures/group-notices").apply { mkdirs() }
    }

    /** Made once here and checked in; iOS opens it. Remake by deleting the file. */
    @Test fun androidFixtureExists() {
        val file = File(fixtureDir(), "android.json")
        if (!file.exists()) {
            val now = System.currentTimeMillis() / 1000
            val fixture = mapOf(
                "groupId" to groupId,
                "noticeKey" to Base64.getEncoder().encodeToString(key),
                "content" to content.toMap(),
                "box" to GroupNoticeBox.seal(content, key),
                "address" to signedAddress(now).toMap(),
            )
            file.writeText(SyncJson.write(fixture) + "\n")
        }
        val fixture = SyncJson.parse(file.readText()) as Map<*, *>
        assertEquals(content, GroupNoticeBox.open(fixture["box"] as String, key))
    }

    /** Made by the iOS test `GroupNoticeFixtureTests`: a box and a signed address from CryptoKit. */
    @Test fun iosFixtureOpensOnAndroid() {
        val file = File(fixtureDir(), "ios.json")
        assertTrue("missing ${file.path}: run the iOS GroupNoticeFixtureTests once", file.exists())
        val fixture = SyncJson.parse(file.readText()) as Map<*, *>
        val iosKey = Base64.getDecoder().decode(fixture["noticeKey"] as String)
        val opened = GroupNoticeBox.open(fixture["box"] as String, iosKey)
        assertEquals(GroupNoticeContent.fromMap(fixture["content"] as Map<*, *>), opened)
        val address = GroupNoticeAddress.fromMap(fixture["address"] as Map<*, *>)
        assertNotNull(address.ts)
        assertTrue(GroupAddressSignature.verify(address, fixture["groupId"] as String, address.ts!!))
    }
}
