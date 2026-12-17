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
}
