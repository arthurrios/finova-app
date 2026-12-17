package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.URI

/**
 * The group key, sealed files, key files and invite links (iOS `GroupDriveTests` crypto and link
 * tests). Shared fixtures in `sync-fixtures/group-drive/`: `ios.json` is made by the iOS code and
 * opened here; `android.json` is made here and opened by the iOS test `GroupDriveFixtureTests`.
 */
class GroupDriveKeysTest {
    private val seven = ByteArray(32) { 7 }

    @Test fun theJoinSecretMatchesTheRelayAndIos() {
        // functions/test/relay.test.js and iOS testJoinSecretMatchesTheRelay have the same value.
        val secret = GroupDriveCrypto.joinSecret(seven)
        assertEquals("5a99f17641e4c696d6f1ea626afefddf93ec352ffb2fd574f741980ae939f634", secret)
        assertEquals(64, GroupDriveCrypto.joinHash(secret).length)
    }

    @Test fun aSealedFileOpensOnlyWithItsKeyAndItsGroup() {
        val key = GroupDriveCrypto.newKey()
        val sealed = GroupDriveCrypto.seal("hello".toByteArray(), key, 3, "g1")
        assertEquals(3, GroupDriveCrypto.epoch(sealed))
        assertArrayEquals("hello".toByteArray(), GroupDriveCrypto.open(sealed, mapOf(3 to key), "g1"))
        assertFails { GroupDriveCrypto.open(sealed, mapOf(3 to key), "g2") }
        assertFails { GroupDriveCrypto.open(sealed, mapOf(2 to key), "g1") }
        assertFails { GroupDriveCrypto.open(sealed, mapOf(3 to GroupDriveCrypto.newKey()), "g1") }
        assertFails { GroupDriveCrypto.open(sealed, mapOf(3 to key), "g1", GroupDriveCrypto.HISTORY) }
        assertNull(GroupDriveCrypto.epoch("plain text".toByteArray()))
    }

    @Test fun theSealedLayoutIsMagicEpochNonceTextTag() {
        val nonce = ByteArray(12) { it.toByte() }
        val sealed = GroupDriveCrypto.seal("abc".toByteArray(), seven, 258, "g1", nonce = nonce)
        assertArrayEquals("NVG1".toByteArray(), sealed.copyOfRange(0, 4))
        assertArrayEquals(byteArrayOf(0, 0, 1, 2), sealed.copyOfRange(4, 8))
        assertArrayEquals(nonce, sealed.copyOfRange(8, 20))
        assertEquals(4 + 4 + 12 + 3 + 16, sealed.size)
    }

    @Test fun keyFilesGiveOldMembersTheNextKeyAndNewMembersTheOldKeys() {
        var owner = GroupKeyChain(GroupDriveCrypto.newKey()).adding(GroupDriveCrypto.newKey(), 1)
        val file1 = GroupDriveCrypto.KeyFileBody.decode(GroupDriveCrypto.keyFile(owner, 1, "g1"))!!
        owner = owner.adding(GroupDriveCrypto.newKey(), 2)
        val file2 = GroupDriveCrypto.KeyFileBody.decode(GroupDriveCrypto.keyFile(owner, 2, "g1"))!!

        val oldMember = GroupDriveCrypto.absorb(listOf(file2, file1), GroupKeyChain(owner.keys.getValue(0)), "g1")
        assertEquals(owner, oldMember)

        val lateJoiner = GroupDriveCrypto.absorb(listOf(file1, file2), GroupKeyChain(owner.keys.getValue(2), 2), "g1")
        assertEquals(owner, lateJoiner)

        assertNull(GroupDriveCrypto.absorb(listOf(file1, file2), GroupKeyChain(GroupDriveCrypto.newKey()), "g1"))
    }

    @Test fun theKeyChainRoundTripsThroughItsStoredText() {
        val chain = GroupKeyChain(GroupDriveCrypto.newKey()).adding(GroupDriveCrypto.newKey(), 1)
        assertEquals(chain, GroupKeyChain.decode(chain.encode()))
        assertNull(GroupKeyChain.decode("nope"))
    }

    @Test fun theInviteLinkRoundTripsAndRefusesOtherLinks() {
        val invite = DriveGroupInvite("g1", "f1", "g-ana", 2, seven, "Casa ☀️", "Ana")
        val uri = URI(invite.url)
        assertEquals("nituva.com", uri.host)
        assertNull("the key is only after #, never sent to a server", uri.rawQuery)
        assertEquals(invite, DriveGroupInvite.parse(invite.url))
        assertEquals(invite, DriveGroupInvite.parse("nituva://join#${invite.fragment}"))
        assertNull(DriveGroupInvite.parse("https://evil.example/join#${invite.fragment}"))
        assertNull(DriveGroupInvite.parse("https://nituva.com/join#d1.bm9wZQ"))
        assertNull(DriveGroupInvite.parse("https://nituva.com/join"))
        assertNull(DriveGroupInvite.parse("not a link"))
    }

    // Shared fixtures with iOS

    private fun fixtureDir(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null && !File(dir, "sync-fixtures").isDirectory) dir = dir.parentFile
        return File(requireNotNull(dir) { "sync-fixtures not found" }, "sync-fixtures/group-drive").apply { mkdirs() }
    }

    private val groupId = "group-fixture-drive-0001"
    private val plain = "{\"c\":{\"title\":\"0001765000000000-0000-0000000a\"},\"id\":\"t-1\",\"s\":1,\"t\":\"transactions\",\"v\":{\"title\":\"Mercado 🛒 “Farmácia”\"}}"

    /** Made once here and checked in; iOS opens it. Remake by deleting the file. */
    @Test fun androidFixtureExists() {
        val file = File(fixtureDir(), "android.json")
        if (!file.exists()) {
            val chain = GroupKeyChain(GroupDriveCrypto.newKey()).adding(GroupDriveCrypto.newKey(), 1)
            val key1 = chain.keys.getValue(1)
            val fixture = mapOf(
                "groupId" to groupId,
                "keys" to chain.keys.entries.associate { (e, k) -> e.toString() to GroupBase64.encode(k) },
                "plain" to plain,
                "sealedChanges" to GroupBase64.encode(GroupDriveCrypto.seal(plain.toByteArray(), key1, 1, groupId)),
                "keyFile" to String(GroupDriveCrypto.keyFile(chain, 1, groupId), Charsets.UTF_8),
                "invite" to DriveGroupInvite(groupId, "folder-fixture", "g-ana", 1, key1, "Casa ☀️", "Ana").url,
                "joinSecret" to GroupDriveCrypto.joinSecret(key1),
            )
            file.writeText(SyncJson.write(fixture) + "\n")
        }
        openFixture(file)
    }

    /** Made by the iOS code (CryptoKit): a sealed change file, a key file and an invite link. */
    @Test fun iosFixtureOpensOnAndroid() {
        val file = File(fixtureDir(), "ios.json")
        assertTrue("missing ${file.path}: run the iOS GroupDriveFixtureTests once", file.exists())
        openFixture(file)
    }

    private fun openFixture(file: File) {
        val fixture = SyncJson.parse(file.readText()) as Map<*, *>
        val gid = fixture["groupId"] as String
        val keys = (fixture["keys"] as Map<*, *>).entries.associate { (e, k) -> (e as String).toInt() to GroupBase64.decode(k as String)!! }
        val sealed = GroupBase64.decode(fixture["sealedChanges"] as String)!!
        assertEquals(1, GroupDriveCrypto.epoch(sealed))
        assertEquals(fixture["plain"], String(GroupDriveCrypto.open(sealed, mapOf(1 to keys.getValue(1)), gid), Charsets.UTF_8))
        assertFails { GroupDriveCrypto.open(sealed, keys, gid + "x") }

        // The same file read through the group folder: a sync change with the file owner as savedBy.
        val drive = FakeSharedDrive()
        val ana = FakeDriveUser(drive, "g-ana")
        val folder = ana.createFolder("Nituva – Casa", gid)
        synchronized(drive) {
            val stored = com.arthurrios.finova.domain.sync.DriveFile(
                "file-ios", "group-$gid.0000000a.changes.0000000001.jsonl",
                mapOf("space" to "group-$gid", "kind" to "changes", "device" to "0000000a", "seq" to "1"), ownerId = "g-ana",
            )
            drive.files[stored.id] = FakeSharedDrive.StoredFile(stored, folder, sealed)
        }
        val store = MemoryGroupKeyStore().apply { save(GroupKeyChain(keys.getValue(1), 1), gid) }
        val cloud = DriveGroupCloud(GroupZoneTarget.drive(gid, folder, null), ana, store, "0000000b", null)
        val change = cloud.pull(null, 100).changes.single()
        assertEquals("t-1", change.id)
        assertEquals(SyncValue.Text("Mercado 🛒 “Farmácia”"), change.values["title"])
        assertEquals("g-ana", change.savedBy)
        assertEquals(DriveSyncCloud.decodeLines(plain.toByteArray(), "x").single().clocks, change.clocks)

        val body = GroupDriveCrypto.KeyFileBody.decode((fixture["keyFile"] as String).toByteArray())!!
        val old = GroupDriveCrypto.absorb(listOf(body), GroupKeyChain(keys.getValue(0)), gid)!!
        assertArrayEquals(keys.getValue(1), old.keys[1])
        assertEquals(1, old.current)
        val late = GroupDriveCrypto.absorb(listOf(body), GroupKeyChain(keys.getValue(1), 1), gid)!!
        assertArrayEquals(keys.getValue(0), late.keys[0])

        val invite = assertNotNull(DriveGroupInvite.parse(fixture["invite"] as String))
        assertEquals(DriveGroupInvite(gid, "folder-fixture", "g-ana", 1, keys.getValue(1), "Casa ☀️", "Ana"), invite)
        assertEquals(fixture["joinSecret"], GroupDriveCrypto.joinSecret(keys.getValue(1)))
    }

    private fun <T> assertNotNull(value: T?): T { assertNotNull(null, value); return value!! }

    private fun assertFails(block: () -> Unit) {
        val failed = runCatching(block).isFailure
        assertTrue("expected a failure", failed)
    }
}
