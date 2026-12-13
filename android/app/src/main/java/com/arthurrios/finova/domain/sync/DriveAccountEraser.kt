package com.arthurrios.finova.domain.sync

/**
 * Deleting the Nituva account also deletes its sync copy (Arthur, 2026-12-11; the privacy text
 * promises it). On Android that is the Google Drive app data folder files whose `space` is this
 * login's uid. Nothing else: never another login's space, never a group space. A space whose owner
 * marker names another login is left alone and reported. A failure is never hidden.
 */
object DriveAccountEraser {
    enum class Problem { Offline, SignedOut, OtherAccount, Failed }

    sealed interface Outcome {
        /** The space is gone now (or there never was one). */
        data object Erased : Outcome
        /** This phone never used Drive sync for this login and is not connected: nothing known to delete. */
        data object Skipped : Outcome
        /** Drive may still hold the account's data. */
        data class Failed(val problem: Problem, val detail: String = "") : Outcome
    }

    /**
     * [used]: this phone synced with Drive for this login, so the delete must reach it.
     * [connected]: Drive permission is on for this phone. Blocking: call it off the main thread.
     */
    fun erase(api: DriveApi, space: String, connected: Boolean, used: Boolean, isSignedOut: (Throwable) -> Boolean = { false }): Outcome {
        if (!connected) return if (used) Outcome.Failed(Problem.SignedOut) else Outcome.Skipped
        return try {
            val owner = api.list(mapOf("space" to space, "kind" to "owner")).firstOrNull()?.appProperties?.get("account")
            if (owner != null && owner != space) {
                return if (used) Outcome.Failed(Problem.OtherAccount) else Outcome.Skipped
            }
            writeDeletedMarker(api, space)
            deleteSpaceFiles(api, space)
            if (api.list(mapOf("space" to space)).isEmpty()) Outcome.Erased
            else if (!used) Outcome.Skipped
            else Outcome.Failed(Problem.Failed, "files are still there after the delete")
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            val problem = classify(e, isSignedOut)
            // Drive not used for this login: best effort, never blocks the account delete.
            if (!used) Outcome.Skipped else Outcome.Failed(problem, e.message ?: e.toString())
        }
    }

    /**
     * The marker's name: "FinovaSync-" + the first 16 hex of sha256(uid), the same as iOS (iCloud
     * zone name and Drive marker). Never the uid itself.
     */
    fun markerTag(space: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(space.toByteArray(Charsets.UTF_8))
        return "FinovaSync-" + digest.joinToString("") { "%02x".format(it) }.take(16)
    }

    /** No `space` property, so deleting the space never removes it. Same form on iOS. */
    private fun markerProperties(space: String) = mapOf("kind" to "deleted", "deleted" to markerTag(space))

    fun hasDeletedMarker(api: DriveApi, space: String): Boolean = api.list(markerProperties(space)).isNotEmpty()

    private fun writeDeletedMarker(api: DriveApi, space: String) {
        if (hasDeletedMarker(api, space)) return
        val body = SyncJson.write(mapOf("deletedAtMillis" to System.currentTimeMillis())).toByteArray(Charsets.UTF_8)
        api.create("deleted.${markerTag(space)}.json", markerProperties(space), body)
    }

    /**
     * Checked before every sync run. A phone still signed in to a deleted account would otherwise
     * send its rows again and rebuild the copy (inserts before its first full download, pending
     * rows). With the marker found nothing is sent: the space is deleted again and sync stops.
     */
    fun accountWasDeleted(api: DriveApi, space: String): Boolean {
        if (!hasDeletedMarker(api, space)) return false
        runCatching { deleteSpaceFiles(api, space) }
        return true
    }

    /**
     * TODO(family groups): Arthur's rule (2026-12-11). When the OWNER deletes the account, the app
     * warns first and then deletes each Drive group folder it owns. When a MEMBER deletes the
     * account, nothing of the group is deleted: the member's rows stay, shown as "Former member".
     * Family groups are iOS (iCloud) only today: Android makes no Drive group folder, so there is
     * nothing to delete and this does nothing. Fill it in with the Drive groups work.
     */
    @Suppress("UNUSED_PARAMETER")
    fun deleteOwnedGroupSpaces(api: DriveApi?, account: String) {}

    private fun deleteSpaceFiles(api: DriveApi, space: String) {
        var lastError: Throwable? = null
        for (file in api.list(mapOf("space" to space))) {
            try {
                api.delete(file.id)
            } catch (e: DriveSyncException) {
                if (e.code != 404) lastError = e // already gone is fine: the list after decides
            } catch (e: Exception) {
                lastError = e
            }
        }
        lastError?.let { throw it }
    }

    fun classify(error: Throwable, isSignedOut: (Throwable) -> Boolean = { false }): Problem = when {
        isSignedOut(error) -> Problem.SignedOut
        error is DriveSyncException && error.code == 401 -> Problem.SignedOut
        error is DriveSyncException && (error.code == 429 || error.code >= 500) -> Problem.Offline
        error is java.io.IOException -> Problem.Offline
        else -> Problem.Failed
    }
}
