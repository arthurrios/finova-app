package com.arthurrios.finova.data.groups

import com.arthurrios.finova.domain.groups.DriveSlotException
import com.arthurrios.finova.domain.groups.DriveSlotPlace

/**
 * Port of the iOS `DriveSlotAccess.swift`. Google answers "not found" both for a deleted group and for
 * files this person did not pick yet (or must pick again, because they removed Nituva in their Google
 * Account). The two must never be mixed up: the first takes the group off this phone. So the phone
 * remembers which Google login opened a group's files, and only that login's "not found" means "gone".
 */
class DriveSlotAccess(private val store: StringStore) {
    private fun openedKey(folder: String) = "opened.$folder"
    private fun askKey(folder: String) = "ask.$folder"

    /** A new value after each time Google took the access back: older picks do not count then. */
    private fun login(me: String) = "$me#${store.get(COUNT) ?: "0"}"

    fun accessTakenBack() = store.put(COUNT, ((store.get(COUNT)?.toIntOrNull() ?: 0) + 1).toString())

    /** This login picked (or made, or could open) all files of the group. */
    fun noteOpened(folder: String, me: String) {
        store.put(openedKey(folder), login(me))
        store.put(askKey(folder), null)
    }

    fun wasOpened(folder: String, me: String): Boolean = store.get(openedKey(folder)) == login(me)

    /** The person must choose the group's files: the group screen shows a row for it. */
    fun needsPick(folder: String): Boolean = store.get(askKey(folder)) != null
    fun setNeedsPick(needed: Boolean, folder: String) {
        if (needed != needsPick(folder)) store.put(askKey(folder), if (needed) "1" else null)
    }

    /**
     * The group's owner from its files' owners (null = Google does not show that file). Null: the group
     * is gone. Throws `NotAllPicked` when the person must choose the files. [fullDrive]: an older login
     * that may open every file. It must pick too, because that access goes away, and then the files
     * would look deleted.
     */
    fun owner(owners: List<String?>, place: DriveSlotPlace, me: String, fullDrive: Boolean): String? {
        val openedBefore = wasOpened(place.folder, me)
        if (owners.all { it == null } && openedBefore) return null
        val owner = owners.firstOrNull()
        if (owner == null || owners.any { it != owner } || !(owner == me || openedBefore || !fullDrive)) {
            setNeedsPick(true, place.folder)
            throw DriveSlotException.NotAllPicked(place.text)
        }
        if (!openedBefore || needsPick(place.folder)) noteOpened(place.folder, me)
        return owner
    }

    private companion object { const val COUNT = "loginCount" }
}
