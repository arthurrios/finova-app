package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.SyncJson
import java.security.MessageDigest

/**
 * What the website needs (port of iOS `GroupWebAccess`, docs/sync-wire-format.md "A group on the website"). It has
 * no key store and never sees an invite link, so each phone leaves one small file per group in the person's OWN
 * hidden app folder, next to their Personal data: which files, and the keys. Only for someone who keeps Personal
 * in Google Drive. Erased with the account (`space` property).
 */
class GroupWebAccess(
    private val name: (groupId: String) -> String?,
    private val keys: GroupKeyStore,
    private val log: (String) -> Unit = {},
    /** This phone's app folder, null when Personal is not kept in Google Drive. */
    private val files: () -> DriveApi?,
) {
    /** What this phone wrote or saw last, by group: nothing is asked when nothing changed. */
    private val known = mutableMapOf<String, String>()

    /** After a run of the group. A limited person's record has their own part's place and key only. */
    @Synchronized
    fun publish(target: GroupZoneTarget, account: String, myCloudId: String) {
        try {
            val place = target.driveFolderId?.takeIf { target.isSlots } ?: return
            val owner = if (target.ownedHere) myCloudId else target.cloudOwner ?: return
            val chain = keys.load(target.groupId) ?: return
            val data = record(target.groupId, name(target.groupId).orEmpty(), place, owner, chain)
            val rev = rev(data)
            val mark = "$account.${target.groupId}"
            val folder = files() ?: return Unit.also { known -= mark }
            if (known[mark] == rev) return
            val old = folder.list(properties(target.groupId, account))
            if (old.size != 1 || old[0].appProperties?.get("rev") != rev) {
                folder.create("$account.group.${target.groupId}.json", properties(target.groupId, account) + ("rev" to rev), data)
                for (file in old) runCatching { folder.delete(file.id) }
            }
            known[mark] = rev
        } catch (error: Exception) {
            log("Website access of ${target.groupId.take(8)} waits: $error")
        }
    }

    /** The group is no longer this person's. */
    @Synchronized
    fun remove(groupId: String, account: String) {
        known -= "$account.$groupId"
        try {
            val folder = files() ?: return
            for (file in folder.list(properties(groupId, account))) folder.delete(file.id)
        } catch (error: Exception) {
            log("Website access of ${groupId.take(8)} not removed: $error")
        }
    }

    companion object {
        const val KIND = "group-access"

        private fun properties(groupId: String, account: String) = mapOf("space" to account, "kind" to KIND, "group" to groupId)

        /** The same bytes as an iPhone writes ([SyncJson] writes like Swift), so two phones of one person agree on `rev`. */
        fun record(groupId: String, name: String, place: String, owner: String, chain: GroupKeyChain): ByteArray = SyncJson.write(
            mapOf(
                "v" to 1, "group" to groupId, "name" to name, "place" to place, "owner" to owner, "current" to chain.current,
                "keys" to chain.keys.entries.associate { (epoch, key) -> epoch.toString() to GroupBase64.encode(key) },
            ),
        ).toByteArray()

        /** Not the plain hash of a file with keys: a short one only tells "changed". */
        fun rev(data: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(data).take(8).joinToString("") { "%02x".format(it) }
    }
}
