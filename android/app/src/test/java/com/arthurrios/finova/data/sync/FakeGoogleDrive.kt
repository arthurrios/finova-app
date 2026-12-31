package com.arthurrios.finova.data.sync

import com.arthurrios.finova.data.groups.DriveSlotAccess
import com.arthurrios.finova.data.groups.StringStore
import com.arthurrios.finova.domain.groups.DriveSlotEntry
import com.arthurrios.finova.domain.groups.DriveSlotJournal
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson
import java.net.URI
import java.net.URLDecoder

/**
 * A small Google Drive that answers the real web calls, with the `drive.file` rules seen on real
 * Google on 2026-12-31: a person opens only files their app made or files they picked; a folder never
 * opens for a member; the search shows a member nothing; every version keeps its writer.
 */
class FakeGoogleDrive {
    class Version(val id: String, val writer: String, val data: ByteArray)
    class Item(val id: String, val owner: String, val parent: String?, val folder: Boolean, val properties: MutableMap<String, String>) {
        var trashed = false
        val versions = mutableListOf<Version>()
        val access = mutableMapOf<String, String>()
    }

    val items = linkedMapOf<String, Item>()
    val emails = mutableMapOf<String, String>()
    /** person → files they picked. */
    val picked = mutableMapOf<String, MutableSet<String>>()
    var offline = false
    private var counter = 0
    private fun next(prefix: String) = "$prefix${++counter}"

    fun role(me: String, item: Item): String? = (item.parent?.let(items::get) ?: item).access[me]
    private fun opens(me: String, item: Item) =
        role(me, item) != null && (item.owner == me || item.id in picked[me].orEmpty())

    fun pick(me: String, ids: List<String>) { picked.getOrPut(me) { mutableSetOf() } += ids }

    fun backend(me: String, access: DriveSlotAccess = DriveSlotAccess(MemoryStrings()), fullDrive: () -> Boolean = { false }): DriveGroupRestBackend {
        val journals = mutableMapOf<String, DriveSlotJournal>()
        return DriveGroupRestBackend(
            send = { method, url, _, body -> synchronized(this) { answer(me, method, url, body) } },
            folderClient = { error("slot groups never use the folder client") },
            access = access, journal = { journals.getOrPut(it) { MemoryJournal() } }, fullDrive = fullDrive,
        )
    }

    private fun answer(me: String, method: String, url: String, body: ByteArray?): ByteArray {
        if (offline) throw DriveSyncException("offline", 503)
        val uri = URI(url)
        val query = uri.rawQuery.orEmpty().split("&").filter { "=" in it }
            .associate { it.substringBefore("=") to URLDecoder.decode(it.substringAfter("="), "UTF-8") }
        val path = uri.path.removePrefix("/upload").removePrefix("/drive/v3/").split("/")
        fun json(value: Any?) = SyncJson.write(value).toByteArray()
        val sent by lazy { SyncJson.parse(String(body!!)) as Map<*, *> }
        if (path[0] == "about") return json(mapOf("user" to mapOf("permissionId" to me)))
        if (path.size == 1 && method == "POST") {
            val item = Item(
                next("id-"), me, (sent["parents"] as? List<*>)?.first() as String?, sent["mimeType"] == DriveGroupRestBackend.FOLDER_MIME,
                DriveSlotRestStore.properties(sent).toMutableMap(),
            )
            for ((key, value) in item.properties) check(key.length + value.toByteArray().size <= 124) { "Google refuses the long property $key" }
            if (item.parent == null) item.access[me] = "owner"
            item.versions += Version(next("v-"), me, ByteArray(0))
            items[item.id] = item
            return json(mapOf("id" to item.id))
        }
        if (path.size == 1) {
            val q = query.getValue("q")
            val wanted = Regex("key='([^']+)' and value='([^']+)'").findAll(q).associate { it.groupValues[1] to it.groupValues[2] }
            val parent = Regex("'([^']+)' in parents").find(q)?.groupValues?.get(1)
            val found = items.values.filter { item ->
                item.owner == me && !item.trashed && (parent == null || item.parent == parent) && wanted.all { item.properties[it.key] == it.value }
            }
            return json(mapOf("files" to found.map(::describe)))
        }
        val item = items[path[1]]?.takeIf { opens(me, it) } ?: throw DriveSyncException("not found", 404)
        val mayWrite = role(me, item) != "reader"
        return when {
            path.size == 2 && method == "GET" -> json(describe(item))
            path.size == 2 && method == "PATCH" -> {
                if (!mayWrite) throw DriveSyncException("read only", 403)
                if ("/upload/" in url) item.versions += Version(next("v-"), me, body!!)
                else {
                    item.properties += DriveSlotRestStore.properties(sent)
                    if (sent["trashed"] == true) items.values.filter { it.id == item.id || it.parent == item.id }.forEach { it.trashed = true }
                }
                json(describe(item))
            }
            path[2] == "revisions" && path.size == 3 ->
                json(mapOf("revisions" to item.versions.map { mapOf("id" to it.id, "lastModifyingUser" to mapOf("permissionId" to it.writer)) }))
            path[2] == "revisions" -> item.versions.first { it.id == path[3] }.data
            method == "GET" -> json(mapOf("permissions" to item.access.map { mapOf("id" to it.key, "role" to it.value) }))
            method == "POST" -> {
                val person = emails[sent["emailAddress"]] ?: throw DriveSyncException("no such account", 400)
                item.access[person] = sent["role"] as String
                json(mapOf("id" to person))
            }
            method == "PATCH" -> { item.access[path[3]] = sent["role"] as String; json(emptyMap<String, Any>()) }
            method == "DELETE" -> { item.access.remove(path[3]) ?: throw DriveSyncException("not found", 404); ByteArray(0) }
            else -> error("$method $url")
        }
    }

    private fun describe(item: Item): Map<String, Any?> = mapOf(
        "id" to item.id, "trashed" to item.trashed, "appProperties" to item.properties.toMap(),
        "headRevisionId" to item.versions.last().id, "owners" to listOf(mapOf("permissionId" to item.owner)),
    )
}

class MemoryJournal : DriveSlotJournal {
    private var entries = emptyList<DriveSlotEntry>()
    override fun load() = entries
    override fun save(entries: List<DriveSlotEntry>) { this.entries = entries }
}

class MemoryStrings : StringStore {
    private val values = mutableMapOf<String, String>()
    override fun get(key: String) = values[key]
    override fun put(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    override fun keys() = values.keys.toSet()
}
