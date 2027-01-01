package com.arthurrios.finova.data.sync

import com.arthurrios.finova.data.groups.DriveSlotAccess
import com.arthurrios.finova.domain.groups.DriveFolderPermission
import com.arthurrios.finova.domain.groups.DriveGroupBackend
import com.arthurrios.finova.domain.groups.DriveGroupFolder
import com.arthurrios.finova.domain.groups.DriveShareRole
import com.arthurrios.finova.domain.groups.DriveSlotException
import com.arthurrios.finova.domain.groups.DriveSlotJournal
import com.arthurrios.finova.domain.groups.DriveSlotPlace
import com.arthurrios.finova.domain.groups.DriveSlotStore
import com.arthurrios.finova.domain.groups.SlotDriveFolder
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson

/**
 * Folder, file and sharing calls of Drive groups (Drive v3, scope `drive.file`). Port of the iOS
 * `DriveGroupRESTBackend`: the same calls, fields and queries.
 *
 * [send] does one call and gives the answer body, or throws [DriveSyncException] with the HTTP code
 * (the app: [DriveRestClient.send], with its "slow down" handling). [folderClient] gives the file
 * calls of one folder.
 */
class DriveGroupRestBackend(
    private val send: (method: String, url: String, contentType: String?, body: ByteArray?) -> ByteArray,
    private val folderClient: (String) -> DriveApi,
    private val access: DriveSlotAccess,
    /** The entries this phone wrote, by group folder and Google account. */
    private val journal: (String) -> DriveSlotJournal,
    /** This login still has the whole-Drive permission of older versions. */
    private val fullDrive: () -> Boolean = { false },
) : DriveGroupBackend {
    /** The app: every call through one [DriveRestClient] signed with the group token. */
    constructor(
        token: () -> String, access: DriveSlotAccess, journal: (String) -> DriveSlotJournal,
        fullDrive: () -> Boolean, onRejected: (String) -> Unit = {},
    ) : this(DriveRestClient(token, onRejected = onRejected), token, access, journal, fullDrive, onRejected)

    private constructor(
        root: DriveRestClient, token: () -> String, access: DriveSlotAccess, journal: (String) -> DriveSlotJournal,
        fullDrive: () -> Boolean, onRejected: (String) -> Unit,
    ) : this(
        send = { method, url, type, body -> root.send(method, url, type, body) },
        folderClient = { folder -> DriveRestClient(token, folderId = folder, onRejected = onRejected) },
        access = access, journal = journal, fullDrive = fullDrive,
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

    override fun createFolder(name: String, groupId: String): String =
        makeFiles(name, groupId, mapOf("nituvaGroup" to "1", "groupId" to groupId), "slot", DriveSlotPlace.SLOT_COUNT)

    override fun createPart(name: String, groupId: String): String =
        makeFiles(name, groupId, mapOf("nituvaPart" to "1", "groupId" to groupId), "part", DriveSlotPlace.PART_SLOTS)

    private fun makeFiles(name: String, groupId: String, marks: Map<String, String>, kind: String, count: Int): String {
        val me = myPermissionId()
        val folder = make(mapOf("name" to name, "mimeType" to FOLDER_MIME, "appProperties" to marks))
        try {
            // The owner has the first slot. The others wait, free, until the owner shares the group.
            val slots = (1..count).toList().concurrentMap { number ->
                make(
                    slotFile(
                        number, folder,
                        mapOf(
                            "kind" to kind, "nituvaSlot" to number.toString(), "groupId" to groupId, "folder" to folder,
                            DriveSlotRestStore.PERSON to if (number == 1) me else "",
                        ),
                    ),
                )
            }
            val place = DriveSlotPlace(folder, slots)
            // An empty first version: a slot always has one, written by the owner.
            val store = slotStore(place)
            slots.concurrentMap { store.write(it, ByteArray(0)) }
            access.noteOpened(folder, me)
            return place.text
        } catch (e: Exception) {
            runCatching { trashFolder(folder) } // half a group is of no use
            throw e
        }
    }

    private fun slotFile(number: Int, folder: String, properties: Map<String, String>) =
        mapOf("name" to "Nituva $number", "mimeType" to "application/json", "parents" to listOf(folder), "appProperties" to properties)

    private fun make(file: Map<String, Any?>): String =
        call("POST", "files", listOf("fields" to "id"), file)["id"] as? String ?: throw DriveSyncException("Google Drive made no file")

    private fun slotStore(place: DriveSlotPlace) = DriveSlotRestStore(place.slots, send, { access.setNeedsPick(it, place.folder) })

    override fun slotStore(folderId: String): DriveSlotStore =
        slotStore(DriveSlotPlace.parse(folderId) ?: throw DriveSyncException("no slot files"))

    override fun folderOwner(folderId: String): String? {
        val place = DriveSlotPlace.parse(folderId)
        if (place == null) {
            val owner = fileOwner(folderId, setOf(404))
            // Without the whole-Drive access a member never sees an older group's folder: not "gone".
            if (owner == null && !fullDrive()) throw DriveSlotException.OldGroup()
            return owner
        }
        // A member can not open the folder; the slots tell the same.
        val owners = place.slots.concurrentMap { fileOwner(it) }
        return access.owner(owners, place, myPermissionId(), fullDrive())
    }

    private fun fileOwner(id: String, closed: Set<Int> = setOf(403, 404)): String? = try {
        val answer = call("GET", "files/${enc(id)}", listOf("fields" to "id,trashed,owners(permissionId)"))
        if (answer["trashed"] == true) null else ownerOf(answer) ?: ""
    } catch (e: DriveSyncException) {
        if (e.code in closed) null else throw e
    }

    override fun filesToPick(folderId: String): List<String> {
        val place = DriveSlotPlace.parse(folderId) ?: return emptyList()
        val closed = closedFiles(place.slots)
        // An older login opens everything without a pick: it must choose all of them.
        if (fullDrive()) return if (access.wasOpened(place.folder, myPermissionId())) emptyList() else allSlots(place)
        return closed.ifEmpty { closedFiles(allSlots(place)) }
    }

    private fun closedFiles(ids: List<String>): List<String> =
        ids.zip(ids.concurrentMap { fileOwner(it) }).filter { it.second == null }.map { it.first }

    override fun notePicked(folderId: String) {
        DriveSlotPlace.parse(folderId)?.let { access.noteOpened(it.folder, myPermissionId()) }
    }

    /** The group's place for a new invite: with the slots added later. */
    override fun currentPlace(folderId: String): String {
        val place = DriveSlotPlace.parse(folderId) ?: return folderId
        return DriveSlotPlace(place.folder, allSlots(place)).text
    }

    private fun allSlots(place: DriveSlotPlace): List<String> = try {
        place.slots + DriveSlotRestStore.more(properties(place.slots.first())).filter { it !in place.slots }
    } catch (e: DriveSyncException) {
        if (e.code == 404) place.slots else throw e // the owner's file is not picked yet
    }

    private fun properties(id: String) =
        DriveSlotRestStore.properties(call("GET", "files/${enc(id)}", listOf("fields" to "appProperties")))

    override fun groupFolders(): List<DriveGroupFolder> {
        val older = search("mimeType = '$FOLDER_MIME' and appProperties has { key='nituvaGroup' and value='1' } and trashed = false")
            .mapNotNull { file ->
                val groupId = DriveSlotRestStore.properties(file)["groupId"] ?: return@mapNotNull null
                DriveGroupFolder(file["id"] as? String ?: return@mapNotNull null, groupId, ownerOf(file))
            }
        class Found(val number: Int, val id: String, val groupId: String, val owner: String?)
        val slots = mutableMapOf<String, MutableList<Found>>()
        // Slots added later (`kind` = later) are found through the owner's slot, not here.
        for (file in search("appProperties has { key='kind' and value='slot' } and trashed = false")) {
            val properties = DriveSlotRestStore.properties(file)
            slots.getOrPut(properties["folder"] ?: continue) { mutableListOf() } += Found(
                properties["nituvaSlot"]?.toIntOrNull() ?: continue, file["id"] as? String ?: continue,
                properties["groupId"] ?: continue, ownerOf(file),
            )
        }
        // Google's search can be late: a group counts only when all of its slots are there.
        val complete = slots.filterValues { files -> files.map { it.number }.sorted() == (1..DriveSlotPlace.SLOT_COUNT).toList() }
            .map { (folder, files) ->
                DriveGroupFolder(DriveSlotPlace(folder, files.sortedBy { it.number }.map { it.id }).text, files[0].groupId, files[0].owner)
            }
        // Never a slot group as if it were an older one: its folder has slots.
        return older.filter { it.folderId !in slots && !isSlotFolder(it.folderId) } + complete
    }

    /**
     * A slot group whose slots the search does not show yet. A failure, or an empty folder, counts as
     * yes: the group then waits for the next look.
     */
    private fun isSlotFolder(id: String): Boolean {
        val children = runCatching { search("'$id' in parents and trashed = false") }.getOrNull() ?: return true
        return children.isEmpty() || children.any { "nituvaSlot" in DriveSlotRestStore.properties(it) }
    }

    private fun search(q: String): List<Map<*, *>> {
        val out = mutableListOf<Map<*, *>>()
        var pageToken: String? = null
        do {
            val query = mutableListOf("q" to q, "spaces" to "drive", "fields" to "nextPageToken,files(id,appProperties,owners(permissionId))")
            pageToken?.let { query += "pageToken" to it }
            val answer = call("GET", "files", query)
            (answer["files"] as? List<*>).orEmpty().mapNotNullTo(out) { it as? Map<*, *> }
            pageToken = answer["nextPageToken"] as? String
        } while (pageToken != null)
        return out
    }

    override fun share(folderId: String, email: String, role: DriveShareRole): String {
        val answer = call(
            "POST", "files/${enc(DriveSlotPlace.folderId(folderId))}/permissions",
            listOf("sendNotificationEmail" to "false", "fields" to "id"),
            mapOf("type" to "user", "role" to role.wire, "emailAddress" to email),
        )
        val id = answer["id"] as? String ?: throw DriveSyncException("Google Drive gave no permission")
        val place = DriveSlotPlace.parse(folderId) ?: return id
        try {
            if (permissions(folderId).size > DriveSlotPlace.SLOT_COUNT) throw DriveSlotException.Full()
            giveSlot(place, id)
        } catch (e: Exception) {
            // No file for this person: they must not keep access to the folder either.
            runCatching { removePermission(folderId, id) }
            throw e
        }
        return id
    }

    /**
     * Writes the person on a free slot, once. A person who comes back keeps the slot they had. A
     * removed person's slot keeps their changes, so when none is free the group gets one more.
     */
    private fun giveSlot(place: DriveSlotPlace, person: String) {
        val files = allSlots(place).concurrentMap { it to properties(it) }
        if (files.any { it.second[DriveSlotRestStore.PERSON] == person }) return
        val free = files.firstOrNull { it.second[DriveSlotRestStore.PERSON].isNullOrEmpty() }
        if (free != null) {
            call("PATCH", "files/${enc(free.first)}", json = mapOf("appProperties" to mapOf(DriveSlotRestStore.PERSON to person)))
            return
        }
        val number = files.size + 1
        val slot = make(slotFile(number, place.folder, mapOf("kind" to "later", DriveSlotRestStore.PERSON to person)))
        slotStore(place).write(slot, ByteArray(0))
        call("PATCH", "files/${enc(place.slots.first())}", json = mapOf("appProperties" to mapOf("${DriveSlotRestStore.MORE}$number" to slot)))
    }

    override fun permissions(folderId: String): List<DriveFolderPermission> {
        val answer = call("GET", "files/${enc(DriveSlotPlace.folderId(folderId))}/permissions", listOf("fields" to "permissions(id,role,emailAddress)"))
        return (answer["permissions"] as? List<*>).orEmpty().mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            val id = map["id"] as? String ?: return@mapNotNull null
            val role = map["role"] as? String ?: return@mapNotNull null
            DriveFolderPermission(id, role, map["emailAddress"] as? String)
        }
    }

    override fun setRole(folderId: String, permissionId: String, role: DriveShareRole) {
        call("PATCH", "files/${enc(DriveSlotPlace.folderId(folderId))}/permissions/${enc(permissionId)}", json = mapOf("role" to role.wire))
    }

    override fun removePermission(folderId: String, permissionId: String) {
        try {
            call("DELETE", "files/${enc(DriveSlotPlace.folderId(folderId))}/permissions/${enc(permissionId)}")
        } catch (e: DriveSyncException) {
            if (e.code != 404) throw e // 404: already gone
        }
    }

    override fun trashFolder(folderId: String) {
        try {
            call("PATCH", "files/${enc(DriveSlotPlace.folderId(folderId))}", json = mapOf("trashed" to true))
        } catch (e: DriveSyncException) {
            if (e.code != 404) throw e
        }
    }

    override fun files(folderId: String): DriveApi {
        val place = DriveSlotPlace.parse(folderId) ?: return folderClient(folderId)
        return SlotDriveFolder(slotStore(place), ::myPermissionId, { me -> journal("${place.folder}-$me") })
    }

    companion object {
        const val FOLDER_MIME = "application/vnd.google-apps.folder"
        private const val BASE = "https://www.googleapis.com/drive/v3/"
    }
}
