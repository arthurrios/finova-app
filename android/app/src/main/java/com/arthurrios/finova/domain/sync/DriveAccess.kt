package com.arthurrios.finova.domain.sync

/**
 * The two Google Drive permissions Nituva asks for, each with its own saved state (iOS
 * `DriveRESTClient.scope` and `DriveRESTClient.groupScope`).
 *
 * Personal sync keeps the small one: it can not see the user's own Drive files. Family groups need
 * the full one: with `drive.file` a member saw only the files its own login made in the shared
 * folder, never the owner's, so a join never finished (iOS, Arthur chose A on 2026-12-14). No Google
 * Picker: iOS dropped it (62147726). Google calls the full scope "restricted": a public release needs
 * Google's verification and a yearly security review.
 */
enum class DriveAccess(val scope: String, val prefsName: String) {
    /** Personal sync: the hidden app data folder only. */
    PERSONAL("https://www.googleapis.com/auth/drive.appdata", "sync_drive"),
    /** Family groups: folders the app makes, and folders an owner shared with this account. */
    GROUPS("https://www.googleapis.com/auth/drive", "sync_drive_groups"),
    ;

    /** Google gave this permission (the answer's granted scopes). */
    fun isGranted(granted: Collection<String>): Boolean = scope in granted
}
