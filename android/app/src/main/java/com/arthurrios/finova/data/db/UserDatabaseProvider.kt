package com.arthurrios.finova.data.db

import android.content.Context

/**
 * Hands out the database of whoever is signed in, and swaps it when the account changes. Port of
 * the role SecureLocalDataManager.authenticateUser / signOut plays on iOS.
 */
class UserDatabaseProvider(private val context: Context) {
    private var current: Pair<String, FinovaDatabase>? = null

    @Synchronized
    fun forUser(uid: String): FinovaDatabase {
        current?.let { (openUid, db) -> if (openUid == uid) return db else db.close() }
        // A restore the user asked for must run before Room opens the file (Settings → Backups).
        // MainActivity runs it off the main thread at launch; this is the safety net for any other path.
        val backups = com.arthurrios.finova.data.backup.BackupService.forUser(context, uid)
        backups.applyPendingRestoreIfNeeded()
        // A copy before a schema migration rewrites the rows. A failed copy does not stop the app.
        runCatching { backups.savePreMigrationCopyIfNeeded() }
            .onFailure { android.util.Log.e("UserDatabaseProvider", "Pre-migration backup failed", it) }
        return FinovaDatabase.open(context, uid).also { current = uid to it }
    }

    /**
     * Runs a waiting restore for [uid] now, if that database is not open yet. Disk work: MainActivity
     * calls it on a background thread before any screen can open the database.
     */
    @Synchronized
    fun runPendingRestore(uid: String) {
        if (current?.first == uid) return
        com.arthurrios.finova.data.backup.BackupService.forUser(context, uid).applyPendingRestoreIfNeeded()
    }

    @Synchronized
    fun close() {
        current?.second?.close()
        current = null
    }

    companion object {
        /** Used when no Firebase account exists yet (a build without google-services.json). */
        const val LOCAL_UID = "local"
    }
}
