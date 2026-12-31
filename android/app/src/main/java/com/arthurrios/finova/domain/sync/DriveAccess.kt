package com.arthurrios.finova.domain.sync

/**
 * The two Google Drive permissions Nituva asks for, each with its own saved state (iOS
 * `DriveRESTClient.scope` and `DriveRESTClient.groupScope`).
 *
 * Neither can see the user's own Drive files. Family groups see only files the app made or the person
 * picked (Arthur, 2026-12-31: no whole-Drive access, so no yearly paid security review). A member picks
 * the group's files once in Google's list (`GoogleDriveAuth.pick`).
 */
enum class DriveAccess(val scope: String, val prefsName: String) {
    /** Personal sync: the hidden app data folder only. */
    PERSONAL("https://www.googleapis.com/auth/drive.appdata", "sync_drive"),
    /** Family groups: files the app makes, and files the person picks. */
    GROUPS("https://www.googleapis.com/auth/drive.file", "sync_drive_groups"),
    ;

    /** Google gave this permission (the answer's granted scopes). */
    fun isGranted(granted: Collection<String>): Boolean = scope in granted || (this == GROUPS && FULL_DRIVE in granted)

    companion object {
        /** What group logins gave before 2027. Never asked for on a screen again; a login that has it still works. */
        const val FULL_DRIVE = "https://www.googleapis.com/auth/drive"
    }
}
