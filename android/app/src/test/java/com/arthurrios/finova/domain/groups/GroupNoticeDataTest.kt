package com.arthurrios.finova.domain.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** Twins of the iOS `GroupNoticeDataTests` key and address rules, on one phone in memory. */
class GroupNoticeDataTest {
    private val local = MemoryGroupLocalSpace("0000000a", "uid-ana")
    private var nextKey = 1
    private val data = GroupNoticeData(local) { ByteArray(32) { nextKey.toByte() }.also { nextKey++ } }

    private val casa = FamilyGroup(id = "G1", name = "Casa", ownerUid = "uid-ana", ownerName = "Ana").let { made ->
        made.copy(members = listOf(
            made.members[0].copy(deviceIds = setOf("0000000a", "0000000d"), joinedAtMillis = 1_000),
            GroupMember.create("uid-bruno", "Bruno", joinedAtMillis = 2_000, deviceIds = setOf("0000000b")),
            GroupMember.create("uid-carla", "Carla", joinedAtMillis = 3_000, deviceIds = setOf("0000000c", "0000000e")),
        ))
    }

    init { local.save(casa, "uid-ana") }

    @Test fun theOwnerMakesTheNoticeKeyOnce() {
        assertNull(data.noticeKey("G1"))
        assertTrue(data.ensureNoticeKey("G1"))
        assertEquals(1, data.noticeKey("G1")!![0].toInt())
        assertFalse(data.ensureNoticeKey("G1"))
        assertEquals(1, data.noticeKey("G1")!![0].toInt())
        assertFalse("no group row, no key", data.ensureNoticeKey("G2"))
    }

    @Test fun aNewKeyOnlyWhenSomeoneWhoHadTheKeyLeft() {
        data.ensureNoticeKey("G1")
        assertFalse("first sight, nobody left", data.rotateIfMemberLeft("G1"))
        assertFalse(data.rotateIfMemberLeft("G1"))
        local.saveMember(casa.members[1].copy(isRemoved = true), "G1", "uid-ana")
        assertTrue(data.rotateIfMemberLeft("G1"))
        assertEquals(2, data.noticeKey("G1")!![0].toInt())
        assertFalse("the new key was never Bruno's", data.rotateIfMemberLeft("G1"))
        local.saveMember(GroupMember.create("uid-dani", "Dani", deviceIds = setOf("0000000f")), "G1", "uid-ana")
        assertFalse("a new member is no reason", data.rotateIfMemberLeft("G1"))
    }

    @Test fun aPhoneThatFirstSeesTheKeyAfterALeaveMakesANewOne() {
        data.ensureNoticeKey("G1")
        local.saveMember(casa.members[1].copy(isRemoved = true), "G1", "uid-ana")
        assertTrue(data.rotateIfMemberLeft("G1"))
        assertFalse(data.rotateIfMemberLeft("G1"))
    }

    @Test fun eachPhoneWritesItsAddressOnItsOwnRow() {
        assertTrue(data.setMyToken("token-a-0000000000000000", "G1", "uid-ana", "0000000a"))
        assertFalse("the same address: no write", data.setMyToken("token-a-0000000000000000", "G1", "uid-ana", "0000000a"))
        assertTrue(data.setMyToken("token-d-0000000000000000", "G1", "uid-ana", "0000000d"))
        assertEquals(setOf("token-a-0000000000000000", "token-d-0000000000000000"), data.myTokens("G1", "uid-ana"))
        assertTrue("switch off: the address leaves", data.setMyToken("", "G1", "uid-ana", "0000000d"))
        assertEquals(setOf("token-a-0000000000000000"), data.myTokens("G1", "uid-ana"))
        assertTrue(data.hasToken("", "G1", "uid-ana", "0000000d"))
        assertFalse("not an active member", data.setMyToken("token-x-0000000000000000", "G1", "uid-zed", "0000000z"))
    }

    @Test fun aPhoneNoLongerInTheDeviceListLosesItsAddress() {
        data.setMyToken("token-a-0000000000000000", "G1", "uid-ana", "0000000a")
        data.setMyToken("token-d-0000000000000000", "G1", "uid-ana", "0000000d")
        local.saveMember(casa.members[0].copy(deviceIds = setOf("0000000a")), "G1", "uid-ana")
        assertTrue(data.setMyToken("token-a2-000000000000000", "G1", "uid-ana", "0000000a"))
        assertEquals(mapOf("0000000a" to "token-a2-000000000000000"),
            GroupNoticeData.decodeTokens(local.memberText("G1", "uid-ana", GroupWire.PUSH_TOKENS)))
    }

    @Test fun theOthersAddressesInJoinOrderWithoutMineOrTwins() {
        data.setMyToken("token-a-0000000000000000", "G1", "uid-ana", "0000000a")
        data.setToken("token-c-e000000000000000", "G1", "uid-carla", "0000000e", knownDeviceOnly = false)
        data.setToken("token-c-c000000000000000", "G1", "uid-carla", "0000000c", knownDeviceOnly = false)
        data.setToken("token-b-0000000000000000", "G1", "uid-bruno", "0000000b", knownDeviceOnly = false)
        assertEquals(listOf("token-b-0000000000000000", "token-c-c000000000000000", "token-c-e000000000000000"),
            data.otherMembersTokens("G1", "uid-ana"))
        assertEquals(listOf("token-a-0000000000000000"), data.ownerTokens("G1"))
        local.saveMember(casa.members[1].copy(isRemoved = true), "G1", "uid-ana")
        assertEquals("a removed member gets nothing", listOf("token-c-c000000000000000", "token-c-e000000000000000"),
            data.otherMembersTokens("G1", "uid-ana"))
    }

    @Test fun addressesAreWrittenLikeTheIphoneDoes() {
        // iOS JSONEncoder with .sortedKeys: sorted keys and "/" written as "\/" (base64 keys have "/").
        assertEquals("""{"0000000a":"a\/b+c=","0000000b":"x"}""", GroupNoticeData.encodeTokens(mapOf("0000000b" to "x", "0000000a" to "a/b+c=")))
        assertEquals(mapOf("0000000a" to "a/b+c="), GroupNoticeData.decodeTokens("""{"0000000a":"a\/b+c="}"""))
        assertEquals(emptyMap<String, String>(), GroupNoticeData.decodeTokens("not json"))
        assertNotNull(Base64.getDecoder())
    }

    // View only members' addresses (plan step 7e): this phone is the owner's (uid-ana).

    private val keys = MemoryGroupDeviceKeys()
    private val now = 1_766_000_000L

    private fun ownedWithKey() {
        local.registerZone(GroupZoneTarget.drive("G1", "f1", null), "uid-ana")
        data.ensureNoticeKey("G1")
    }

    private fun box(address: GroupNoticeAddress, group: String = "G1", key: ByteArray = data.noticeKey("G1")!!) =
        com.arthurrios.finova.data.groups.GroupNoticeSender.addressBox(group, address, key)

    private fun carlaSigned(device: String = "0000000c", token: String = "token-c-new-00000000000", at: Long = now) =
        GroupDeviceKeys.signed(GroupNoticeAddress(u = "uid-carla", d = device, t = token), "G1", keys.signer("G1", "uid-carla:$device"), at)

    private fun carlaKeyInRow(device: String = "0000000c") =
        local.setMemberText("G1", "uid-carla", GroupWire.DEVICE_KEYS,
            GroupNoticeData.encodeTokens(data.deviceKeys("G1", "uid-carla") + (device to keys.signer("G1", "uid-carla:$device").publicKeyText)))

    @Test fun anAddressSignedByTheKeyInTheRowIsWritten() {
        ownedWithKey()
        carlaKeyInRow()
        assertEquals(GroupNoticeData.AddressOutcome.Written("G1"), data.acceptAddress(box(carlaSigned()), "uid-ana", now))
        assertEquals("token-c-new-00000000000", GroupNoticeData.decodeTokens(local.memberText("G1", "uid-carla", GroupWire.PUSH_TOKENS))["0000000c"])
        assertEquals(GroupNoticeData.AddressOutcome.Unchanged, data.acceptAddress(box(carlaSigned()), "uid-ana", now))
    }

    @Test fun forgedOldOrForeignAddressesAreRefused() {
        ownedWithKey()
        carlaKeyInRow()
        val other = MemoryGroupDeviceKeys().signer("G1", "x")
        val forged = GroupDeviceKeys.signed(GroupNoticeAddress(u = "uid-carla", d = "0000000c", t = "token-evil-000000000000"), "G1", other, now)
        assertEquals("another key than the row's", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(forged), "uid-ana", now))
        assertEquals("too old", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(carlaSigned(at = now - 25 * 3600)), "uid-ana", now))
        assertEquals("a changed address", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(carlaSigned().copy(t = "token-other-00000000000")), "uid-ana", now))
        assertEquals("another group's key", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(carlaSigned(), key = ByteArray(32) { 99 }), "uid-ana", now))
        local.saveMember(casa.members[2].copy(isRemoved = true), "G1", "uid-ana")
        assertEquals("not a member any more", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(carlaSigned()), "uid-ana", now))
        assertEquals("a group this login does not own", GroupNoticeData.AddressOutcome.Refused, data.acceptAddress(box(carlaSigned()), "uid-bruno", now))
    }

    @Test fun aNewPhoneWaitsForTheCodeAndTheOwnerConfirmsIt() {
        ownedWithKey()
        val address = carlaSigned(device = "0000000f")
        assertEquals(GroupNoticeData.AddressOutcome.WaitingForOwner("G1", "uid-carla"), data.acceptAddress(box(address), "uid-ana", now))
        assertTrue("never trusted on first arrival", data.deviceKeys("G1", "uid-carla").isEmpty())
        val request = data.addressRequests("G1", now).single()
        assertEquals(GroupDeviceKeys.confirmCode("G1", "uid-carla", "0000000f", address.k!!), request.code)
        assertTrue(data.confirmAddress(request))
        assertTrue("0000000f" in local.load("G1")!!.activeMember("uid-carla")!!.deviceIds)
        assertEquals(address.k, data.deviceKeys("G1", "uid-carla")["0000000f"])
        assertEquals("token-c-new-00000000000", GroupNoticeData.decodeTokens(local.memberText("G1", "uid-carla", GroupWire.PUSH_TOKENS))["0000000f"])
        assertTrue(data.addressRequests("G1", now).isEmpty())
        // From now on the same phone is trusted by its key.
        assertEquals(GroupNoticeData.AddressOutcome.Written("G1"),
            data.acceptAddress(box(carlaSigned(device = "0000000f", token = "token-c-newer-000000000")), "uid-ana", now))
    }

    @Test fun aWaitingPhoneExpiresOrGoesWithItsMember() {
        ownedWithKey()
        data.acceptAddress(box(carlaSigned(device = "0000000f")), "uid-ana", now)
        assertEquals(1, data.addressRequests("G1", now + GroupDeviceKeys.MAX_AGE_SECONDS).size)
        assertTrue(data.addressRequests("G1", now + GroupDeviceKeys.MAX_AGE_SECONDS + 1).isEmpty())
        data.acceptAddress(box(carlaSigned(device = "0000000f")), "uid-ana", now)
        local.saveMember(casa.members[2].copy(isRemoved = true), "G1", "uid-ana")
        assertTrue(data.addressRequests("G1", now).isEmpty())
        assertTrue(local.stateKeys("address_request|").isEmpty())
    }

    @Test fun theAddressIsSentAgainOnlyWhenNewOrAfterSixHours() {
        assertTrue(data.addressDue("G1", "t1", now))
        data.noteAddressSent("G1", "t1", now)
        assertFalse(data.addressDue("G1", "t1", now + 60))
        assertTrue("a new address", data.addressDue("G1", "t2", now + 60))
        assertTrue(data.addressDue("G1", "t1", now + GroupNoticeData.ADDRESS_RESEND_SECONDS))
    }

    @Test fun aPhoneWritesItsPublicKeyOnlyForItselfInTheList() {
        assertTrue(data.setMyDeviceKey("KEY-A", "G1", "uid-ana", "0000000a"))
        assertFalse(data.setMyDeviceKey("KEY-A", "G1", "uid-ana", "0000000a"))
        assertFalse("not in the device list", data.setMyDeviceKey("KEY-Z", "G1", "uid-ana", "0000000z"))
        assertEquals(mapOf("0000000a" to "KEY-A"), data.deviceKeys("G1", "uid-ana"))
    }
}
