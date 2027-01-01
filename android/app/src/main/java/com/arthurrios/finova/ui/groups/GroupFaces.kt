package com.arthurrios.finova.ui.groups

import android.graphics.BitmapFactory
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupMember

/** One member's face: the photo, or the initials. [name] is null for a former member with no name left. */
data class GroupFace(
    val name: String?,
    /** The first name, for a list row. The full name when two members share a first name. */
    val shortName: String?,
    val initials: String,
    val isFormer: Boolean,
    val photo: ImageBitmap?,
)

/**
 * The faces of the open group (iOS `GroupFaces`): the transaction list, the history timeline and the
 * member list draw them. Photos come from the member rows; my own comes from this phone, so a new
 * photo shows at once.
 */
class GroupFaces(private val faces: Map<String, GroupFace>) {
    /**
     * The person on a list row: who added it. Null in the personal space, in a group of one person, and
     * for an old row with no maker.
     */
    fun listFace(uid: String?): GroupFace? =
        if (uid == null || faces.size < 2) null else faces[uid] ?: GroupFace(null, null, "–", isFormer = true, photo = null)

    fun photo(uid: String?): ImageBitmap? = uid?.let { faces[it]?.photo }

    companion object {
        val NONE = GroupFaces(emptyMap())

        fun shortName(name: String, among: List<String>): String {
            fun first(text: String) = text.trim().substringBefore(' ')
            return if (among.count { first(it).equals(first(name), ignoreCase = true) } > 1) name else first(name)
        }

        fun of(group: FamilyGroup, photos: Map<String, ByteArray>): GroupFaces = GroupFaces(
            group.members.associate { member ->
                val name = member.name.takeUnless { it.isEmpty() || it == GroupMember.FORMER_MEMBER_KEY }
                member.uid to GroupFace(
                    name = name, shortName = name?.let { shortName(it, group.members.map(GroupMember::name)) }, isFormer = member.isRemoved,
                    initials = if (member.isRemoved || name == null) "–" else GroupText.initials(name),
                    photo = photos[member.uid]?.takeUnless { member.isRemoved }
                        ?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }?.asImageBitmap(),
                )
            },
        )
    }
}

/** The faces of the open group, for every screen (`FinovaNavHost` provides them). */
val LocalGroupFaces = staticCompositionLocalOf { GroupFaces.NONE }
