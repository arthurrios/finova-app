package com.arthurrios.finova.data.sync

import android.app.Activity
import android.content.Context
import android.content.IntentSender
import android.util.Log
import com.arthurrios.finova.data.groups.DriveSlotAccess
import com.arthurrios.finova.data.groups.PrefsStringStore
import com.arthurrios.finova.domain.groups.DriveGroupBackend
import com.arthurrios.finova.domain.groups.DriveSlotFileJournal
import com.arthurrios.finova.domain.sync.DriveAccess
import com.google.android.gms.auth.GoogleAuthUtil
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationRequest.ResourceParameter
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.Scope
import com.google.android.gms.tasks.Tasks
import kotlinx.coroutines.tasks.await

/**
 * The Google account sync uses, with ONE permission each ([DriveAccess]):
 * - personal sync ([DriveAccess.PERSONAL], the default): the Drive app data folder (`drive.appdata`).
 *   It can not see the user's own Drive files. The same Google Cloud project as the iPhone app, so
 *   both see the same hidden folder.
 * - family groups ([DriveAccess.GROUPS], [forGroups]): `drive.file`, asked only when the user
 *   makes or joins a Drive group. Its own saved state: connecting groups never changes personal sync.
 *
 * Android's `AuthorizationClient` (Google Identity Services) is the Material/Android counterpart of
 * the iOS `GIDSignIn.addScopes`: the first time it shows Google's own account + permission sheet;
 * after that it hands out a fresh access token with no screen.
 */
class GoogleDriveAuth(private val context: Context, val access: DriveAccess = DriveAccess.PERSONAL) {
    private val prefs = context.getSharedPreferences(access.prefsName, Context.MODE_PRIVATE)

    private fun request(scope: String = access.scope) = AuthorizationRequest.builder()
        .setRequestedScopes(listOf(Scope(scope)))
        .build()

    /** Family groups: which Google login opened which group's files. */
    val slotAccess: DriveSlotAccess by lazy {
        DriveSlotAccess(PrefsStringStore(context.getSharedPreferences("group_slots", Context.MODE_PRIVATE)))
    }

    /** The last key carries the whole-Drive permission of older versions. */
    @Volatile private var fullDrive = false

    /** The user connected Google Drive on this device (and did not disconnect). */
    val isConnected: Boolean get() = prefs.getBoolean(KEY_CONNECTED, false)

    val connectedEmail: String? get() = prefs.getString(KEY_EMAIL, null)

    /** What connect() needs next: done, or Google's sheet to show. */
    sealed interface Step {
        data class Connected(val email: String?) : Step
        data class NeedsSheet(val sender: IntentSender) : Step
    }

    /** Asks for the permission. Shows nothing when the user already gave it. Main thread. */
    suspend fun connect(activity: Activity): Step {
        val result = Identity.getAuthorizationClient(activity).authorize(request()).await()
        val sender = result.pendingIntent?.intentSender
        return if (result.hasResolution() && sender != null) Step.NeedsSheet(sender) else Step.Connected(save(result))
    }

    /** The answer of Google's sheet (from the activity result). */
    fun finishConnect(data: android.content.Intent?): String? {
        val result = Identity.getAuthorizationClient(context).getAuthorizationResultFromIntent(data)
        return save(result)
    }

    /** What choosing files needs next: Google's list to show, or the picked ids. */
    sealed interface Pick {
        data class Done(val picked: Set<String>) : Pick
        data class NeedsSheet(val sender: IntentSender) : Pick
    }

    /**
     * Google's own list with only these files. The person taps each one; Google has no "select all".
     * Checked with real Google on Play services 26.49 (2026-12-31); an older one did not open the list.
     */
    suspend fun pick(activity: Activity, files: List<String>): Pick {
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(Scope(DriveAccess.GROUPS.scope)))
            .setOptOutIncludingGrantedScopes(true)
            .setPrompt(AuthorizationRequest.Prompt.CONSENT)
            .addResourceParameter(ResourceParameter.PICKER_OAUTH_TRIGGER, "true")
            .addResourceParameter(ResourceParameter.PICKER_ALLOW_MULTIPLE, "true")
            .addResourceParameter(ResourceParameter.PICKER_FILE_IDS, files.joinToString(","))
        // The same account as the group sign-in: another one would pick files for nothing.
        connectedEmail?.let { request.setAccount(android.accounts.Account(it, GoogleAuthUtil.GOOGLE_ACCOUNT_TYPE)) }
        val result = Identity.getAuthorizationClient(activity).authorize(request.build()).await()
        val sender = result.pendingIntent?.intentSender
        return if (result.hasResolution() && sender != null) Pick.NeedsSheet(sender) else Pick.Done(picked(result))
    }

    fun finishPick(data: android.content.Intent?): Set<String> =
        picked(Identity.getAuthorizationClient(context).getAuthorizationResultFromIntent(data))

    private fun picked(result: AuthorizationResult): Set<String> {
        val ids = result.tokenResponseParams?.getString("picked_file_ids") ?: throw PickNotSupported()
        return ids.split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
    }

    /** Google gave a key but showed no file list: Google Play services on this phone is too old. */
    class PickNotSupported : Exception("Google Play services did not show the file list")

    private fun save(result: AuthorizationResult): String? {
        if (result.accessToken == null || !access.isGranted(result.grantedScopes)) throw DriveNotConnected()
        val email = result.toGoogleSignInAccount()?.email
        prefs.edit().putBoolean(KEY_CONNECTED, true).putString(KEY_EMAIL, email).apply()
        return email
    }

    /** The last key handed out: Disconnect throws it away so Google can not hand it out again. */
    @Volatile private var lastToken: String? = null

    fun disconnect() {
        val wasConnected = isConnected
        prefs.edit().clear().apply()
        val known = lastToken
        lastToken = null
        if (known == null && !wasConnected) return
        // After a fresh start the app holds no key yet: ask Google for the one it keeps, then drop it.
        Thread {
            val token = known ?: runCatching { Tasks.await(Identity.getAuthorizationClient(context).authorize(request())).accessToken }.getOrNull()
            token?.let(::forget)
        }.start()
    }

    /**
     * Drive refused [token] (401). Google Play services keeps handing out a cached key until the app
     * throws it away, even after the user took the permission back in their Google Account. Throw it
     * away, so the next [accessToken] asks Google again (and gets "show the sheet" when the permission
     * is gone). Blocking: off the main thread.
     */
    fun rejected(token: String) {
        if (lastToken == token) lastToken = null
        forget(token)
    }

    private fun forget(token: String) {
        runCatching { GoogleAuthUtil.clearToken(context, token) }
            .onFailure { Log.w("NituvaSync", "Could not clear the Drive key: ${it.javaClass.simpleName}") }
    }

    /**
     * A fresh access token, with no screen. Blocking: call it off the main thread (the sync worker).
     * Throws when the permission was taken back (the user must connect again).
     */
    fun accessToken(): String {
        if (!isConnected) throw DriveNotConnected()
        var result = Tasks.await(Identity.getAuthorizationClient(context).authorize(request()))
        if (result.hasResolution() && access == DriveAccess.GROUPS) {
            // A login from before `drive.file`: its older permission still works, with no screen.
            result = Tasks.await(Identity.getAuthorizationClient(context).authorize(request(DriveAccess.FULL_DRIVE)))
        }
        if (result.hasResolution()) {
            if (access == DriveAccess.GROUPS) slotAccess.accessTakenBack()
            // The permission was taken back: show "not connected", so Connect brings Google's sheet.
            prefs.edit().putBoolean(KEY_CONNECTED, false).apply()
            throw DriveNotConnected()
        }
        fullDrive = DriveAccess.FULL_DRIVE in result.grantedScopes
        return (result.accessToken ?: throw DriveNotConnected()).also { lastToken = it }
    }

    /**
     * The folder and sharing calls of family groups, signed with this login's group token. Null until
     * the user gave the group permission (then the screens show Google's sheet with [connect]).
     */
    fun groupBackend(): DriveGroupBackend? {
        if (access != DriveAccess.GROUPS || !isConnected) return null
        val root = java.io.File(context.filesDir, "group_slots")
        return DriveGroupRestBackend(::accessToken, slotAccess, { DriveSlotFileJournal.named(it, root) }, { fullDrive }, ::rejected)
    }

    class DriveNotConnected : Exception("Google Drive is not connected on this device")

    companion object {
        const val SCOPE = "https://www.googleapis.com/auth/drive.appdata"
        /** Family groups only (iOS `DriveRESTClient.groupScope`). */
        const val GROUP_SCOPE = "https://www.googleapis.com/auth/drive.file"

        /** The group sign-in: asks `drive.file`, kept apart from personal sync. */
        fun forGroups(context: Context) = GoogleDriveAuth(context, DriveAccess.GROUPS)
        private const val KEY_CONNECTED = "connected"
        private const val KEY_EMAIL = "email"
    }
}
