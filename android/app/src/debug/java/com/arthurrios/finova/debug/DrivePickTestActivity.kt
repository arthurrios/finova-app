package com.arthurrios.finova.debug

import android.app.Activity
import android.content.Intent
import android.os.Bundle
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
import kotlin.concurrent.thread

/**
 * Debug builds only: the Android half of `tools/drive-file-test`. Can a member open the owner's
 * files with the small `drive.file` access, picked here or picked before on an iPhone?
 *
 *   adb shell am start -n com.arthurrios.finova/.debug.DrivePickTestActivity --es files ID1,ID2 --ez pick true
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
        if (requestCode != SHEET) return
        runCatching { Identity.getAuthorizationClient(this).getAuthorizationResultFromIntent(data) }
            .onSuccess(::read)
            .onFailure { say("FAIL no answer from the sheet: $it") }
    }

    private fun read(result: AuthorizationResult) {
        val token = result.accessToken ?: return say("FAIL no access token")
        val picked = result.tokenResponseParams?.getString("picked_file_ids").orEmpty().split(",").filter { it.isNotBlank() }
        say("answer keys ${result.tokenResponseParams?.keySet().orEmpty()}")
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

    private companion object {
        const val SCOPE = "https://www.googleapis.com/auth/drive.file"
        const val SHEET = 41
    }
}
