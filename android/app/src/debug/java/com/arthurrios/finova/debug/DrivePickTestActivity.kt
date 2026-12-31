package com.arthurrios.finova.debug

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.util.Base64
import android.util.Log
import android.widget.TextView
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationRequest.ResourceParameter
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.Scope
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import kotlin.concurrent.thread

/**
 * Debug builds only: the Android half of `tools/drive-file-test`. Can a member open the owner's
 * files with the small `drive.file` access, picked here or picked before on an iPhone?
 *
 *   adb shell am start -n com.arthurrios.finova/.debug.DrivePickTestActivity --es files ID1,ID2 --ez pick true
 *
 * Add `--es client CLIENT_ID` to use Google's page in the browser instead (needs no new Play services).
 * Its answer comes back through the scheme given to the build: `-PpickTestScheme=...`.
 *
 * With it, `--es browser com.android.chrome --ez authtab true` uses Chrome's Auth Tab.
 *
 * `pick false` shows no file list: it reads files that were picked on another device. It touches no
 * Nituva data and saves nothing. Results: on the screen and in logcat (tag NituvaPickTest).
 */
class DrivePickTestActivity : Activity() {
    private lateinit var out: TextView
    private lateinit var files: List<String>

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        out = TextView(this).apply { textSize = 18f; setPadding(48, 160, 48, 48) }
        setContentView(out)
        files = intent.getStringExtra("files").orEmpty().split(",").filter { it.isNotBlank() }
        if (files.isEmpty()) return say("No file ids given")
        if (savedInstanceState != null) return // Google's sheet is open: its answer comes to onActivityResult
        val pick = intent.getBooleanExtra("pick", false)
        intent.getStringExtra("client")?.let { return browser(it, pick) }
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(Scope(SCOPE)))
            .setOptOutIncludingGrantedScopes(true)
        if (pick) {
            request.setPrompt(AuthorizationRequest.Prompt.CONSENT)
                .addResourceParameter(ResourceParameter.PICKER_OAUTH_TRIGGER, "true")
                .addResourceParameter(ResourceParameter.PICKER_ALLOW_MULTIPLE, "true")
                .addResourceParameter(ResourceParameter.PICKER_FILE_IDS, files.joinToString(","))
        }
        say(if (pick) "Pick all ${files.size} files" else "Reading ${files.size} files, no pick")
        Identity.getAuthorizationClient(this).authorize(request.build())
            .addOnSuccessListener { result ->
                val sheet = result.pendingIntent
                if (result.hasResolution() && sheet != null) {
                    startIntentSenderForResult(sheet.intentSender, SHEET, null, 0, 0, 0)
                } else {
                    read(result)
                }
            }
            .addOnFailureListener { say("FAIL Google refused: $it") }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == AUTH_TAB) {
            say("Auth Tab result $resultCode, answer ${data?.data != null}")
            data?.data?.let(::answer)
        }
        if (requestCode != SHEET) return
        runCatching { Identity.getAuthorizationClient(this).getAuthorizationResultFromIntent(data) }
            .onSuccess(::read)
            .onFailure { say("FAIL no answer from the sheet: $it") }
    }

    private fun read(result: AuthorizationResult) {
        val token = result.accessToken ?: return say("FAIL no access token")
        say("answer keys ${result.tokenResponseParams?.keySet().orEmpty()}")
        check(token, result.tokenResponseParams?.getString("picked_file_ids").orEmpty())
    }

    /** The one-pick page in the browser, as on iPhone: code + PKCE, back through a custom scheme. */
    private fun browser(client: String, pick: Boolean) {
        fun random() = Base64.encodeToString(ByteArray(32).also(SecureRandom()::nextBytes), URL_SAFE)
        verifier = random(); state = random(); clientId = client
        val hash = MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray())
        val url = Uri.parse("https://accounts.google.com/o/oauth2/v2/auth").buildUpon()
            .appendQueryParameter("client_id", client).appendQueryParameter("redirect_uri", redirect())
            .appendQueryParameter("response_type", "code").appendQueryParameter("scope", SCOPE)
            .appendQueryParameter("state", state).appendQueryParameter("code_challenge_method", "S256")
            .appendQueryParameter("code_challenge", Base64.encodeToString(hash, URL_SAFE))
            .appendQueryParameter("prompt", if (pick) "consent" else "select_account")
        if (pick) {
            url.appendQueryParameter("trigger_onepick", "true").appendQueryParameter("allow_multiple", "true")
                .appendQueryParameter("file_ids", files.joinToString(","))
        }
        say("Browser: " + if (pick) "pick all ${files.size} files" else "reading ${files.size} files, no pick")
        // A custom tab, not plain Chrome: there the Google Drive app took over drive.google.com/picker
        // and the sign-in ended with error 400.
        val tab = Intent(Intent.ACTION_VIEW, url.build())
        tab.putExtras(Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
        tab.setPackage(intent.getStringExtra("browser"))
        if (!intent.getBooleanExtra("authtab", false)) return startActivity(tab)
        // Chrome 137+: a window made for sign-in, which gives the answer straight back to this screen.
        tab.putExtra("androidx.browser.auth.extra.LAUNCH_AUTH_TAB", true)
            .putExtra("androidx.browser.auth.extra.REDIRECT_SCHEME", redirect().substringBefore(":"))
        startActivityForResult(tab, AUTH_TAB)
    }

    private fun redirect() = clientId.split(".").reversed().joinToString(".") + ":/oauth2redirect"

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        say("Answer came through a normal link")
        intent.data?.let(::answer)
    }

    private fun answer(answer: Uri) {
        if (answer.getQueryParameter("state") != state) return say("FAIL wrong state")
        val code = answer.getQueryParameter("code") ?: return say("FAIL no code: ${answer.getQueryParameter("error")}")
        thread {
            runCatching {
                val call = URL("https://oauth2.googleapis.com/token").openConnection() as HttpURLConnection
                call.doOutput = true
                val form = mapOf("client_id" to clientId, "code" to code, "code_verifier" to verifier,
                    "grant_type" to "authorization_code", "redirect_uri" to redirect())
                call.outputStream.use { o -> o.write(form.map { "${it.key}=${Uri.encode(it.value)}" }.joinToString("&").toByteArray()) }
                JSONObject(call.inputStream.bufferedReader().readText()).getString("access_token")
            }.onSuccess { check(it, answer.getQueryParameter("picked_file_ids").orEmpty()) }
                .onFailure { say("FAIL no token: $it") }
        }
    }

    private fun check(token: String, pickedIds: String) {
        val picked = pickedIds.split(",")
        say("picked ${picked.count { it in files }} of ${files.size}")
        thread {
            // A wider token would make every file readable for the wrong reason, so ask Google what it can do.
            val scopes = runCatching { scopes(token) }.getOrElse { return@thread say("FAIL no scope answer: $it") }
            say("token scopes $scopes")
            if (scopes.any { it.endsWith("/auth/drive") }) return@thread say("FAIL the token has full Drive access")
            val codes = files.map { id -> runCatching { status(id, token) }.getOrElse { -1 } }
            say((if (codes.all { it == 200 }) "PASS" else "FAIL") + " read answers $codes")
        }
    }

    private fun scopes(token: String): List<String> {
        val call = URL("https://oauth2.googleapis.com/tokeninfo").openConnection() as HttpURLConnection
        call.doOutput = true
        call.outputStream.use { it.write("access_token=$token".toByteArray()) }
        return JSONObject(call.inputStream.bufferedReader().readText()).getString("scope").split(" ")
    }

    private fun status(id: String, token: String): Int {
        val call = URL("https://www.googleapis.com/drive/v3/files/$id?alt=media").openConnection() as HttpURLConnection
        call.setRequestProperty("Authorization", "Bearer $token")
        return try { call.responseCode } finally { call.disconnect() }
    }

    private fun say(line: String) {
        Log.i("NituvaPickTest", line)
        runOnUiThread { out.append("$line\n\n") }
    }

    private var verifier = ""
    private var state = ""
    private var clientId = ""

    private companion object {
        const val URL_SAFE = Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
        const val SCOPE = "https://www.googleapis.com/auth/drive.file"
        const val SHEET = 41
        const val AUTH_TAB = 42
    }
}
