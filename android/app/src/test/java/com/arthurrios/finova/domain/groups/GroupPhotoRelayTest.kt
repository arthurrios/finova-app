package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.groups.GroupNoticeData.AddressOutcome
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** Twins of the iOS `GroupPhotoRelayTests`: a View only member's photo goes through the owner's phone. */
class GroupPhotoRelayTest {
    private val groupId = "0A1B2C3D-0000-4000-8000-00000000CA5A"
    private val leoUid = "aB3dE5gH7jK9mN1pQ3sT5vW7xY9z"
    private val now = 1_800_000_000L
    private val leoKey = MemoryGroupDeviceKeys().signer(groupId, leoUid)
    private val noticeKey = ByteArray(32) { 7 }
    private val photo = ByteArray(2_000) { (it * 31 + (it shr 3)).toByte() }

    private fun phone(device: String, account: String) = MemoryGroupLocalSpace(device, account).also { local ->
        val casa = FamilyGroup(id = groupId, name = "Casa", ownerUid = "uid-ana", ownerName = "Ana")
        local.save(casa.copy(members = listOf(
            casa.members[0].copy(deviceIds = setOf("0000000a")),
            GroupMember.create(leoUid, "Leo", joinedAtMillis = 2_000, deviceIds = setOf("0000000b")).copy(permissions = GroupPermissions.viewOnly),
        )), account)
        local.registerZone(GroupZoneTarget.drive(groupId, "f1", null), account)
        local.setGroupText(groupId, GroupWire.NOTICE_KEY, Base64.getEncoder().encodeToString(noticeKey))
        GroupNoticeData(local).setMyDeviceKey(leoKey.publicKeyText, groupId, leoUid, "0000000b")
    }

    private val ana = phone("0000000a", "uid-ana")
    private val leo = phone("0000000b", leoUid)

    private fun due(file: ByteArray = photo, at: Long = now) =
        GroupPhotoRelay(leo).due(file, groupId, leoUid, leoKey, at) { bytes, _, _ -> bytes }

    private fun arrive(part: GroupNoticePhotoPart, at: Long = now): AddressOutcome {
        val box = GroupPhotoRelay.box(groupId, part, noticeKey)
        assertEquals("our relay takes one size only", GroupNoticeBox.BOX_LENGTH, box.length)
        return GroupNoticeData(ana).acceptAddress(box, "uid-ana", at)
    }

    private fun face(local: GroupLocalSpace) = GroupMemberPhotos(local).load(groupId)[leoUid]

    private fun setPhoto(local: GroupLocalSpace, bytes: ByteArray) =
        local.setMemberText(groupId, leoUid, GroupWire.PHOTO, Base64.getEncoder().encodeToString(bytes))

    @Test fun theOwnersPhoneWritesThePhotoOnceAllPartsArrive() {
        val parts = due()
        assertEquals(3, parts.size)
        assertEquals(AddressOutcome.Unchanged, arrive(parts[2]))
        assertEquals(AddressOutcome.Unchanged, arrive(parts[0]))
        assertNull(face(ana))
        assertEquals(AddressOutcome.Written(groupId), arrive(parts[1]))
        assertArrayEquals(photo, face(ana))
        assertEquals("the same push again", AddressOutcome.Unchanged, arrive(parts[1]))
        assertTrue(ana.load(groupId)!!.activeMember(leoUid)!!.isViewOnly)
    }

    @Test fun onePartPerTryIsEnough() {
        assertEquals(AddressOutcome.Unchanged, arrive(due()[0]))
        assertTrue("not yet", due(at = now + 3_500).isEmpty())
        assertEquals(AddressOutcome.Unchanged, arrive(due(at = now + 3_600)[0], now + 3_600))
        assertEquals(AddressOutcome.Written(groupId), arrive(due(at = now + 7_200)[0], now + 7_200))
        assertArrayEquals(photo, face(ana))
    }

    @Test fun stopsOnceThePhotoIsOnTheRowAndSendsANewOne() {
        assertTrue(due().isNotEmpty())
        setPhoto(leo, photo)
        assertTrue(due(at = now + 90_000).isEmpty())
        val new = photo.reversedArray()
        setPhoto(ana, photo)
        due(new, now + 90_000).also { assertEquals(3, it.size) }.forEach { arrive(it, now + 90_000) }
        assertArrayEquals(new, face(ana))
    }

    @Test fun aPhotoAlreadyOnTheRowStays() {
        setPhoto(leo, byteArrayOf(9))
        assertTrue(due().isEmpty())
        assertTrue(due(at = now + 90_000).isEmpty())
    }

    @Test fun aPhoneTheGroupDoesNotKnowWaits() {
        leo.setMemberText(groupId, leoUid, GroupWire.DEVICE_KEYS, "{}")
        assertTrue(due().isEmpty())
    }

    @Test fun forgedOldOrForeignPartsAreRefused() {
        val part = due(byteArrayOf(1, 2, 3)).single()
        assertEquals("other bytes", AddressOutcome.Refused, arrive(part.copy(x = "AAAA")))
        assertEquals("the owner's row", AddressOutcome.Refused, arrive(part.copy(u = "uid-ana")))
        assertEquals("a phone that is not theirs", AddressOutcome.Refused, arrive(part.copy(d = "0000000a")))
        val other = MemoryGroupDeviceKeys().signer(groupId, "x")
        assertEquals("signed by another phone", AddressOutcome.Refused,
            arrive(GroupPhotoRelay.parts(byteArrayOf(6), groupId, leoUid, "0000000b", other, now).single()))
        assertEquals("too old", AddressOutcome.Refused, arrive(part, now + 25 * 3_600))
        assertEquals("not the owner's phone", AddressOutcome.Refused,
            GroupNoticeData(ana).acceptAddress(GroupPhotoRelay.box(groupId, part, noticeKey), leoUid, now))
        val member = ana.load(groupId)!!.activeMember(leoUid)!!
        ana.saveMember(member.copy(isRemoved = true), groupId, "uid-ana")
        assertEquals("not a member any more", AddressOutcome.Refused, arrive(part))
        assertNull(face(ana))
    }

    @Test fun aLatePartOfAnOlderPhotoDoesNotStopTheNewOne() {
        val old = due()
        val new = due(photo.reversedArray(), now + 60)
        arrive(new[0], now + 60)
        assertEquals(AddressOutcome.Refused, arrive(old[0], now + 61))
        arrive(new[1], now + 62)
        assertEquals(AddressOutcome.Written(groupId), arrive(new[2], now + 63))
    }

    /** The signed text is the same on both apps (iOS `testTheSignedTextIsTheSameOnBothApps`). */
    @Test fun theSignedTextIsTheSameOnBothApps() {
        val part = GroupNoticePhotoPart("u1", "0000000b", "ab12", 0, 2, "x_-", 1_800_000_000, "")
        assertEquals("nituva-photo-v1|G1|u1|0000000b|ab12|0|2|1800000000|x_-", String(GroupPhotoRelay.message(part, "G1")))
    }
}
