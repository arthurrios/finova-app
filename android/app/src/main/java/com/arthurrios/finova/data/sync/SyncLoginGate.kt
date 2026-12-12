package com.arthurrios.finova.data.sync

/**
 * Sync runs that start on their own wait until the user is past the login screen. The app asks
 * for the login at each start unless biometrics are on, while the Firebase session stays on the
 * device; without this gate a launch synced from behind the login screen (2026-12-12).
 */
class SyncLoginGate {
    @Volatile var isOpen = false
        private set

    /** A signed-in screen is showing. True only the first time: that is the launch's sync. */
    fun open(): Boolean {
        if (isOpen) return false
        isOpen = true
        return true
    }

    /** The login screen is showing. */
    fun close() {
        isOpen = false
    }
}
