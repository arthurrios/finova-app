package com.arthurrios.finova.domain.groups

import java.security.MessageDigest
import java.util.Base64

/**
 * Each member's profile photo, for the other members of a family group (iOS `GroupMemberPhotos`,
 * the same rules).
 *
 * The photo travels in the member's own row (`group_members.photo`): a small square JPEG as base64
 * text, inside the group's own encrypted Drive files like every other group row. A View
 * only member's photo gets there through the owner's phone ([GroupPhotoRelay]). Only the member and the owner may change it ([GroupWire.SELF_EDITABLE]); it is
 * cleared when the member leaves or is removed.
 */
class GroupMemberPhotos(private val local: GroupLocalSpace) {
    /**
     * Puts this phone's photo on this login's member row. True when the row changed. It writes only
     * when this phone's photo [file] is not the one it sent last, so a phone with no photo, or an old
     * one, never replaces the photo of another phone. A photo an older app erased is sent again, at
     * most once a day.
     */
    fun publish(file: ByteArray, groupId: String, uid: String, nowSeconds: Long, shrink: (ByteArray) -> ByteArray?): Boolean {
        // A phone the group does not know yet: the others would refuse the change.
        val me = local.loadMembers(groupId).firstOrNull { it.uid == uid && !it.isRemoved } ?: return false
        if (local.deviceId !in me.deviceIds) return false
        val current = local.memberText(groupId, uid, GroupWire.PHOTO).orEmpty()
        val mark = MessageDigest.getInstance("SHA-256").digest(file).take(8).joinToString("") { "%02x".format(it) }
        val key = stateKey(groupId, uid)
        val state = local.state(key)?.split("|")
        if (state?.first() == mark) {
            val sentAt = state.getOrNull(1)?.toLongOrNull() ?: 0
            if (current.isNotEmpty() || nowSeconds - sentAt < RESEND_SECONDS) return false
        }
        // The first time on this phone, and another phone of this person already sent a photo: keep it.
        if (state == null && current.isNotEmpty()) {
            local.setState(key, "$mark|$nowSeconds")
            return false
        }
        val text = shrink(file)?.let(Base64.getEncoder()::encodeToString)?.takeIf { it.length <= MAX_TEXT_LENGTH } ?: return false
        val changed = local.setMemberText(groupId, uid, GroupWire.PHOTO, text)
        if (!changed && text != current) return false
        local.setState(key, "$mark|$nowSeconds")
        return changed
    }

    /** The JPEG of each active member who has one, by uid. */
    fun load(groupId: String): Map<String, ByteArray> = local.loadMembers(groupId).filter { !it.isRemoved }.mapNotNull { member ->
        val text = local.memberText(groupId, member.uid, GroupWire.PHOTO)?.takeIf { it.isNotEmpty() && it.length <= MAX_TEXT_LENGTH }
        text?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() }?.let { member.uid to it }
    }.toMap()

    companion object {
        /** Pixels per side: the largest avatar on screen is 56 dp. */
        const val SIDE = 192
        /** The text a phone accepts from another member. Larger is ignored (a changed app). */
        const val MAX_TEXT_LENGTH = 96 * 1024
        const val RESEND_SECONDS = 24 * 3600L

        fun stateKey(groupId: String, account: String) = "group_photo:$groupId:$account"
    }
}
