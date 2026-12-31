package com.arthurrios.finova.data.sync

import android.util.Log
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.UUID

/**
 * Google Drive v3 web calls. Port of the iOS `DriveRESTClient`: the same queries, the same multipart
 * upload, the same "slow down" handling (wait and try again, within one budget per run, one shared
 * pause for parallel calls).
 *
 * [folderId] null: the hidden app data folder (personal sync, scope `drive.appdata`). Set: a normal
 * Drive folder the app made or one shared with the user (family groups, scope `drive.file`); there each
 * file also brings its owner (`owners(permissionId)`, the group's join proof).
 */
class DriveRestClient(
    private val token: () -> String,
    val folderId: String? = null,
    private val shouldKeepWaiting: () -> Boolean = { true },
    /** Drive refused this key (401): the token source must throw it away before it gives a new one. */
    private val onRejected: (String) -> Unit = {},
) : DriveApi {
    private val lock = Object()
    private var waitedMillis = 0L
    private var pausedUntil = 0L
    var waitBudgetMillis = DEFAULT_WAIT_BUDGET_MILLIS
    @Volatile private var cachedToken: String? = null

    private fun currentToken(fresh: Boolean): String {
        if (!fresh) cachedToken?.let { return it }
        return token().also { cachedToken = it }
    }

    private class Response(val code: Int, val body: ByteArray, val retryAfter: String?)

    /** Starts a new run: the "slow down" budget is whole again. */
    fun beginRun() = synchronized(lock) { waitedMillis = 0L; pausedUntil = 0L }

    fun send(method: String, url: String, contentType: String? = null, body: ByteArray? = null): ByteArray {
        var refreshed = false
        while (true) {
            waitForSharedPause()
            val response = call(method, url, currentToken(fresh = false), contentType, body)
            if (response.code in 200..299) return response.body
            val text = String(response.body, Charsets.UTF_8)
            // An expired token: one fresh try.
            if (response.code == 401 && !refreshed) {
                refreshed = true
                cachedToken?.let(onRejected)
                currentToken(fresh = true)
                continue
            }
            val slowDown = response.code == 429 || response.code >= 500 ||
                (response.code == 403 && ("rateLimitExceeded" in text || "userRateLimitExceeded" in text))
            if (!slowDown) throw DriveSyncException("Google Drive answered ${response.code}: ${text.take(300)}", response.code)
            val delay = ((response.retryAfter?.toDoubleOrNull() ?: 5.0).coerceIn(1.0, 60.0) * 1000).toLong()
            val allowed = synchronized(lock) {
                val now = System.currentTimeMillis()
                val target = now + delay
                val extra = maxOf(0L, target - maxOf(now, pausedUntil))
                if (waitedMillis + extra > waitBudgetMillis) false else {
                    waitedMillis += extra
                    if (target > pausedUntil) pausedUntil = target
                    true
                }
            }
            if (!allowed || !shouldKeepWaiting()) throw DriveSyncException("Google Drive answered ${response.code}: ${text.take(300)}", response.code)
            Log.w(TAG, "Google Drive asked to wait ${delay / 1000} s")
        }
    }

    private fun waitForSharedPause() {
        while (true) {
            val left = synchronized(lock) { pausedUntil - System.currentTimeMillis() }
            if (left <= 0) return
            if (!shouldKeepWaiting()) throw DriveSyncException("stopped while waiting", 429)
            Thread.sleep(minOf(1000L, left))
        }
    }

    private fun call(method: String, url: String, token: String, contentType: String?, body: ByteArray?): Response {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            // HttpURLConnection has no PATCH: Google takes a POST with the method override header.
            if (method == "PATCH") {
                connection.requestMethod = "POST"
                connection.setRequestProperty("X-HTTP-Method-Override", "PATCH")
            } else {
                connection.requestMethod = method
            }
            connection.connectTimeout = 30_000
            connection.readTimeout = 60_000
            connection.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                connection.doOutput = true
                contentType?.let { connection.setRequestProperty("Content-Type", it) }
                connection.setFixedLengthStreamingMode(body.size)
                connection.outputStream.use { it.write(body) }
            }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val bytes = stream?.use { input -> ByteArrayOutputStream().also { input.copyTo(it) }.toByteArray() } ?: ByteArray(0)
            return Response(code, bytes, connection.getHeaderField("Retry-After"))
        } finally {
            connection.disconnect()
        }
    }

    private fun quote(text: String) = text.replace("\\", "\\\\").replace("'", "\\'")


    override fun list(properties: Map<String, String>): List<DriveFile> {
        val query = properties.entries.sortedBy { it.key }
            .joinToString(" and ") { "appProperties has { key='${quote(it.key)}' and value='${quote(it.value)}' }" } +
            " and trashed = false" + (folderId?.let { " and '${quote(it)}' in parents" } ?: "")
        val ownerField = if (folderId == null) "" else ",owners(permissionId)"
        val files = mutableListOf<DriveFile>()
        var pageToken: String? = null
        do {
            val url = "https://www.googleapis.com/drive/v3/files?spaces=${if (folderId == null) "appDataFolder" else "drive"}" +
                "&q=${encode(query)}&pageSize=1000" +
                "&fields=${encode("nextPageToken,files(id,name,appProperties,createdTime$ownerField)")}" +
                (pageToken?.let { "&pageToken=${encode(it)}" } ?: "")
            val page = SyncJson.parse(String(send("GET", url), Charsets.UTF_8)) as Map<*, *>
            (page["files"] as? List<*>)?.forEach { item -> (item as? Map<*, *>)?.let { files += file(it) } }
            pageToken = page["nextPageToken"] as? String
        } while (pageToken != null)
        return files
    }

    internal fun file(map: Map<*, *>) = DriveFile(
        id = map["id"] as String,
        name = map["name"] as? String ?: "",
        appProperties = (map["appProperties"] as? Map<*, *>)?.entries?.associate { (k, v) -> k as String to v.toString() },
        createdTime = map["createdTime"] as? String,
        ownerId = ((map["owners"] as? List<*>)?.firstOrNull() as? Map<*, *>)?.get("permissionId") as? String,
    )

    override fun download(id: String): ByteArray =
        send("GET", "https://www.googleapis.com/drive/v3/files/${encode(id)}?alt=media")

    override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile {
        val boundary = "nituva-${UUID.randomUUID()}"
        val metadata = SyncJson.write(mapOf("name" to name, "parents" to listOf(folderId ?: "appDataFolder"), "appProperties" to properties))
        val body = ByteArrayOutputStream().apply {
            write("--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".toByteArray())
            write(metadata.toByteArray(Charsets.UTF_8))
            write("\r\n--$boundary\r\nContent-Type: application/json\r\n\r\n".toByteArray())
            write(data)
            write("\r\n--$boundary--\r\n".toByteArray())
        }.toByteArray()
        val ownerField = if (folderId == null) "" else ",owners(permissionId)"
        val response = send(
            "POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=${encode("id,name,appProperties$ownerField")}",
            "multipart/related; boundary=$boundary", body,
        )
        return file(SyncJson.parse(String(response, Charsets.UTF_8)) as Map<*, *>)
    }

    override fun delete(id: String) {
        send("DELETE", "https://www.googleapis.com/drive/v3/files/${encode(id)}")
    }

    companion object {
        private const val TAG = "DriveRestClient"
        const val DEFAULT_WAIT_BUDGET_MILLIS = 300_000L
        fun encode(text: String): String = URLEncoder.encode(text, "UTF-8").replace("+", "%20")
    }
}
