package com.arthurrios.finova.domain.groups

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** Twins of the iOS `GroupMemberPhotosTests`, on one phone in memory. */
class GroupMemberPhotosTest {
    private val phone = "0000000a"
    private val me = "uid-ana"
    private val local = MemoryGroupLocalSpace(phone, me)
    private val photos = GroupMemberPhotos(local)
    private val first = byteArrayOf(1, 2, 3)
    private val second = byteArrayOf(4, 5, 6)
    private val casa = FamilyGroup(id = "G1", name = "Casa", ownerUid = me, ownerName = "Ana").let { made ->
        made.copy(members = listOf(made.members[0].copy(deviceIds = setOf(phone))))
    }

    init { local.save(casa, me) }

    private fun publish(file: ByteArray, after: Long = 0) = photos.publish(file, "G1", me, 1_800_000_000 + after) { it }
    private val sent: ByteArray? get() = photos.load("G1")[me]
    private fun setPhoto(text: String?) = local.setMemberText("G1", me, GroupWire.PHOTO, text)

    @Test fun sendsOnceAndAgainWhenThePhotoChanges() {
        assertTrue(publish(first))
        assertArrayEquals(first, sent)
        assertFalse(publish(first))
        assertTrue(publish(second))
        assertArrayEquals(second, sent)
    }

    /** A second phone of the same person, with an older photo file, must not replace the newer photo. */
    @Test fun keepsThePhotoAnotherPhoneSent() {
        setPhoto(Base64.getEncoder().encodeToString(second))
        assertFalse(publish(first))
        assertFalse(publish(first, after = 90_000))
        assertArrayEquals(second, sent)
    }

    /** An older app that puts "no photo" back must not start a loop. */
    @Test fun sendsAnErasedPhotoAgainAtMostOnceADay() {
        assertTrue(publish(first))
        setPhoto(null)
        assertFalse(publish(first, after = 3_600))
        assertTrue(publish(first, after = GroupMemberPhotos.RESEND_SECONDS))
        assertArrayEquals(first, sent)
    }

    @Test fun aPhoneTheGroupDoesNotKnowWaits() {
        local.saveMember(casa.members[0].copy(deviceIds = setOf("0000000b")), "G1", me)
        assertFalse(publish(first))
        assertNull(sent)
    }

    @Test fun aPhotoThatIsTooLargeIsNotSentAndNotRead() {
        val large = ByteArray(GroupMemberPhotos.MAX_TEXT_LENGTH)
        assertFalse(publish(large))
        setPhoto(Base64.getEncoder().encodeToString(large))
        assertNull(sent)
        setPhoto("not base64 !")
        assertNull(sent)
    }

    @Test fun theGroupRunSendsThePhotoUnlessTheMemberCanOnlyView() {
        val target = GroupZoneTarget("G1", "drive:folder")
        fun run() = GroupNoticeRun(local, pushToken = { null }, profilePhoto = { first }, shrinkPhoto = { it }, nowSeconds = { 1_800_000_000 })
        val bia = GroupMember.create("uid-bia", "Bia", permissions = GroupPermissions.viewOnly, deviceIds = setOf(phone))
        local.saveMember(bia, "G1", me)
        run().prepare(target, "uid-bia")
        assertEquals(emptyMap<String, ByteArray>(), photos.load("G1"))
        assertTrue(run().prepare(target, me))
        assertArrayEquals(first, sent)
    }
}
