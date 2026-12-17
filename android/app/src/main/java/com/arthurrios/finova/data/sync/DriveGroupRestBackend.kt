package com.arthurrios.finova.data.sync

import com.arthurrios.finova.domain.groups.DriveFolderPermission
import com.arthurrios.finova.domain.groups.DriveGroupBackend
import com.arthurrios.finova.domain.groups.DriveGroupFolder
import com.arthurrios.finova.domain.groups.DriveShareRole
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson

/**
 * Folder and sharing calls of Drive groups (Drive v3, scope `drive`). Port of the iOS
 * `DriveGroupRESTBackend`: the same calls, fields and queries.
 *
 * [send] does one call and gives the answer body, or throws [DriveSyncException] with the HTTP code
 * (the app: [DriveRestClient.send], with its "slow down" handling). [folderClient] gives the file
 * calls of one folder.
 */
class DriveGroupRestBackend(
    private val send: (method: String, url: String, contentType: String?, body: ByteArray?) -> ByteArray,
    private val folderClient: (String) -> DriveApi,
) : DriveGroupBackend {
    /** The app: every call through one [DriveRestClient] signed with the group token. */
    constructor(token: () -> String, onRejected: (String) -> Unit = {}) : this(
        DriveRestClient(token, onRejected = onRejected),
        token,
        onRejected,
    )

    private constructor(root: DriveRestClient, token: () -> String, onRejected: (String) -> Unit) : this(
        send = { method, url, type, body -> root.send(method, url, type, body) },
        folderClient = { folder -> DriveRestClient(token, folderId = folder, onRejected = onRejected) },
    )

    @Volatile private var cachedPermissionId: String? = null

    private fun call(method: String, path: String, query: List<Pair<String, String>> = emptyList(), json: Any? = null): Map<*, *> {
        val url = BASE + path + if (query.isEmpty()) "" else "?" + query.joinToString("&") { (k, v) -> "${enc(k)}=${enc(v)}" }
        val body = json?.let { SyncJson.write(it).toByteArray(Charsets.UTF_8) }
        val answer = send(method, url, body?.let { "application/json" }, body)
        if (answer.isEmpty()) return emptyMap<String, Any?>()
        return runCatching { SyncJson.parse(String(answer, Charsets.UTF_8)) as? Map<*, *> }.getOrNull() ?: emptyMap<String, Any?>()
    }

    private fun enc(text: String) = java.net.URLEncoder.encode(text, "UTF-8").replace("+", "%20")

    private fun ownerOf(file: Map<*, *>): String? =
        ((file["owners"] as? List<*>)?.firstOrNull() as? Map<*, *>)?.get("permissionId") as? String

    override fun myPermissionId(): String {
        cachedPermissionId?.let { return it }
        val answer = call("GET", "about", listOf("fields" to "user(permissionId)"))
        val id = (answer["user"] as? Map<*, *>)?.get("permissionId") as? String
            ?: throw DriveSyncException("Google Drive gave no account id")
        cachedPermissionId = id
        return id
    }

    override fun createFolder(name: String, groupId: String): String {
        val answer = call(
            "POST", "files", listOf("fields" to "id"),
            mapOf("name" to name, "mimeType" to FOLDER_MIME, "appProperties" to mapOf("nituvaGroup" to "1", "groupId" to groupId)),
        )
        return answer["id"] as? String ?: throw DriveSyncException("Google Drive made no folder")
    }

    override fun folderOwner(folderId: String): String? = try {
        val answer = call("GET", "files/${enc(folderId)}", listOf("fields" to "id,trashed,owners(permissionId)"))
        if (answer["trashed"] == true) null else ownerOf(answer) ?: ""
    } catch (e: DriveSyncException) {
        if (e.code == 404) null else throw e
    }

    override fun groupFolders(): List<DriveGroupFolder> {
        val q = "mimeType = '$FOLDER_MIME' and appProperties has { key='nituvaGroup' and value='1' } and trashed = false"
        val out = mutableListOf<DriveGroupFolder>()
        var pageToken: String? = null
        do {
            val query = mutableListOf("q" to q, "spaces" to "drive", "fields" to "nextPageToken,files(id,appProperties,owners(permissionId))")
            pageToken?.let { query += "pageToken" to it }
            val answer = call("GET", "files", query)
            for (item in answer["files"] as? List<*> ?: emptyList<Any>()) {
                val file = item as? Map<*, *> ?: continue
                val id = file["id"] as? String ?: continue
                val groupId = (file["appProperties"] as? Map<*, *>)?.get("groupId") as? String ?: continue
                out += DriveGroupFolder(id, groupId, ownerOf(file))
            }
            pageToken = answer["nextPageToken"] as? String
        } while (pageToken != null)
        return out
    }

    override fun share(folderId: String, email: String, role: DriveShareRole): String {
        val answer = call(
            "POST", "files/${enc(folderId)}/permissions",
            listOf("sendNotificationEmail" to "false", "fields" to "id"),
            mapOf("type" to "user", "role" to role.wire, "emailAddress" to email),
        )
        return answer["id"] as? String ?: throw DriveSyncException("Google Drive gave no permission")
    }

    override fun permissions(folderId: String): List<DriveFolderPermission> {
        val answer = call("GET", "files/${enc(folderId)}/permissions", listOf("fields" to "permissions(id,role)"))
        return (answer["permissions"] as? List<*>).orEmpty().mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            val id = map["id"] as? String ?: return@mapNotNull null
            val role = map["role"] as? String ?: return@mapNotNull null
            DriveFolderPermission(id, role)
        }
    }

    override fun setRole(folderId: String, permissionId: String, role: DriveShareRole) {
        call("PATCH", "files/${enc(folderId)}/permissions/${enc(permissionId)}", json = mapOf("role" to role.wire))
    }

    override fun removePermission(folderId: String, permissionId: String) {
        try {
            call("DELETE", "files/${enc(folderId)}/permissions/${enc(permissionId)}")
        } catch (e: DriveSyncException) {
            if (e.code != 404) throw e // 404: already gone
        }
    }

    override fun trashFolder(folderId: String) {
        try {
            call("PATCH", "files/${enc(folderId)}", json = mapOf("trashed" to true))
        } catch (e: DriveSyncException) {
            if (e.code != 404) throw e
        }
    }

    override fun files(folderId: String): DriveApi = folderClient(folderId)

    companion object {
        const val FOLDER_MIME = "application/vnd.google-apps.folder"
        private const val BASE = "https://www.googleapis.com/drive/v3/"
    }
}
