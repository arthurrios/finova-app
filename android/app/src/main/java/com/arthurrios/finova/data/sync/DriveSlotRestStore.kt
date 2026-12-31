package com.arthurrios.finova.data.sync

import com.arthurrios.finova.domain.groups.DriveSlot
import com.arthurrios.finova.domain.groups.DriveSlotRevision
import com.arthurrios.finova.domain.groups.DriveSlotStore
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson

/**
 * The Google Drive calls of `SlotDriveFolder` (port of the iOS `DriveSlotRESTStore`). Slots are opened
 * by id: Google's search does not show them to a member in time. The writer is the one of the newest
 * VERSION: the file's own `lastModifyingUser` also changes when the owner edits only app properties.
 */
class DriveSlotRestStore(
    private val ids: List<String>,
    private val send: (method: String, url: String, contentType: String?, body: ByteArray?) -> ByteArray,
    /** Each [slots]: true when a slot added later is closed for this account (not picked yet). */
    private val onLaterSlotClosed: (Boolean) -> Unit = {},
) : DriveSlotStore {
    /** "slot@version" → writer. The writer of a version never changes. */
    private val writers = java.util.concurrent.ConcurrentHashMap<String, String>()

    private fun get(path: String): Map<*, *> =
        SyncJson.parse(String(send("GET", "$BASE/$path", null, null), Charsets.UTF_8)) as? Map<*, *> ?: throw DriveSyncException("bad file: $path")

    /**
     * Throws code 404 when a slot is gone or closed for this account: the caller decides what that
     * means. Part of a group is never returned as if it were all of it.
     */
    override fun slots(): List<DriveSlot> {
        val main = ids.concurrentMap(::slot)
        val later = more(main.firstOrNull()?.second.orEmpty()).filter { it !in ids }.concurrentMap { id ->
            try { slot(id).first } catch (e: DriveSyncException) { if (e.code == 403 || e.code == 404) null else throw e }
        }
        onLaterSlotClosed(null in later)
        return main.map { it.first } + later.filterNotNull()
    }

    private fun slot(id: String): Pair<DriveSlot, Map<String, String>> {
        val file = get("files/$id?fields=id,trashed,appProperties,headRevisionId")
        if (file["trashed"] == true) throw DriveSyncException("slot in the trash", 404)
        val head = file["headRevisionId"] as? String ?: throw DriveSyncException("bad file: slot $id")
        val properties = properties(file)
        val person = properties[PERSON]?.takeIf { it.isNotEmpty() }
        return DriveSlot(id, person, head, person?.let { writer(id, head) }) to properties
    }

    override fun revisions(slot: String): List<DriveSlotRevision> {
        val out = mutableListOf<DriveSlotRevision>()
        var token: String? = null
        do {
            val page = get(
                "files/$slot/revisions?pageSize=1000&fields=nextPageToken,revisions(id,lastModifyingUser(permissionId))" +
                    (token?.let { "&pageToken=${DriveRestClient.encode(it)}" } ?: ""),
            )
            for (item in (page["revisions"] as? List<*>).orEmpty()) {
                val map = item as? Map<*, *> ?: continue
                val id = map["id"] as? String ?: continue
                out += DriveSlotRevision(id, (map["lastModifyingUser"] as? Map<*, *>)?.get("permissionId") as? String)
            }
            token = page["nextPageToken"] as? String
        } while (token != null)
        for (item in out) item.writer?.let { writers["$slot@${item.id}"] = it }
        return out
    }

    override fun read(slot: String, revision: String): ByteArray =
        send("GET", "$BASE/files/$slot/revisions/${DriveRestClient.encode(revision)}?alt=media", null, null)

    override fun write(slot: String, data: ByteArray): String {
        val answer = send("PATCH", "$UPLOAD/files/$slot?uploadType=media&fields=id,headRevisionId", "application/json", data)
        return (SyncJson.parse(String(answer, Charsets.UTF_8)) as? Map<*, *>)?.get("headRevisionId") as? String
            ?: throw DriveSyncException("bad file: slot $slot")
    }

    private fun writer(slot: String, revision: String): String? =
        writers["$slot@$revision"] ?: revisions(slot).firstOrNull { it.id == revision }?.writer

    companion object {
        const val PERSON = "person"
        /**
         * On the owner's slot: `more7`, `more8`… = the id of a slot added later, for a person who took
         * the place of a removed one.
         */
        const val MORE = "more"
        private const val BASE = "https://www.googleapis.com/drive/v3"
        private const val UPLOAD = "https://www.googleapis.com/upload/drive/v3"

        fun properties(file: Map<*, *>): Map<String, String> =
            (file["appProperties"] as? Map<*, *>).orEmpty().entries.associate { it.key.toString() to it.value.toString() }

        fun more(properties: Map<String, String>): List<String> =
            properties.filter { it.key.startsWith(MORE) && it.value.isNotEmpty() }.toList()
                .sortedWith(compareBy({ it.first.length }, { it.first })).map { it.second }
    }
}

/**
 * Runs one Google call per element at the same time: one after the other, a group's 6 files take
 * seconds. Same order as the list; throws the first failure.
 */
internal fun <A, B> List<A>.concurrentMap(work: (A) -> B): List<B> {
    if (size < 2) return map(work)
    val pool = java.util.concurrent.Executors.newFixedThreadPool(size)
    try {
        return map { item -> pool.submit(java.util.concurrent.Callable { runCatching { work(item) } }) }
            .map { it.get() }.map { it.getOrThrow() }
    } finally { pool.shutdown() }
}
