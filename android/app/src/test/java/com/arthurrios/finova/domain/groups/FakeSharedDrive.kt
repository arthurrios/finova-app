package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncException

/**
 * One fake Google Drive shared by every test account (twin of the iOS `FakeSharedDrive` in
 * GroupDriveTests.swift): folders, sharing, and Google's owner stamp on every file.
 */
class FakeSharedDrive {
    data class Folder(val owner: String, val groupId: String, var trashed: Boolean = false, val access: MutableMap<String, String>, val isPart: Boolean = false)
    data class StoredFile(val file: DriveFile, val folder: String, val data: ByteArray)

    val folders = mutableMapOf<String, Folder>()
    val files = linkedMapOf<String, StoredFile>()
    /** New groups are made of slot files. */
    var slotGroups = false
    /** Who chose the files of slot groups. Null: nobody has to choose. */
    var picked: MutableSet<String>? = null
    /** Giving access fails (Google's sharing limit). */
    var sharingFails = false
    class Slot(val folder: String, var person: String?, val versions: MutableList<Triple<String, String, ByteArray>>)
    val slots = linkedMapOf<String, Slot>()

    @Synchronized fun place(folder: String): String {
        val own = slots.filter { it.value.folder == folder }.keys.toList()
        return if (own.isEmpty()) folder else DriveSlotPlace(folder, own).text
    }
    /** Google e-mail → permission id. */
    val emails = mutableMapOf<String, String>()
    /** Every call fails like a dropped connection. */
    @Volatile var offline = false
    private var counter = 0

    @Synchronized fun nextId(prefix: String): String { counter += 1; return "$prefix$counter" }

    @Synchronized fun role(user: String, folder: String): String? {
        val found = folders[folder] ?: return null
        return if (found.trashed) null else found.access[user]
    }
}

/** The Drive as one Google account sees it. */
class FakeDriveUser(val drive: FakeSharedDrive, val me: String) : DriveGroupBackend {
    private fun online() { if (drive.offline) throw DriveSyncException("offline", 503) }

    override fun myPermissionId(): String { online(); return me }

    override fun createFolder(name: String, groupId: String): String {
        online()
        val id = drive.nextId("folder-")
        synchronized(drive) { drive.folders[id] = FakeSharedDrive.Folder(me, groupId, access = mutableMapOf(me to "owner")) }
        if (!drive.slotGroups) return id
        makeSlots(id, DriveSlotPlace.SLOT_COUNT)
        return drive.place(id)
    }

    override fun createPart(name: String, groupId: String): String {
        online()
        val id = drive.nextId("part-")
        synchronized(drive) { drive.folders[id] = FakeSharedDrive.Folder(me, groupId, access = mutableMapOf(me to "owner"), isPart = true) }
        makeSlots(id, DriveSlotPlace.PART_SLOTS)
        return drive.place(id)
    }

    override fun slotStore(folderId: String): DriveSlotStore { online(); return FakeSlotFiles(drive, DriveSlotPlace.parse(folderId)!!, me) }

    private fun makeSlots(id: String, count: Int) {
        repeat(count) { index ->
            val slot = drive.nextId("slot-")
            val version = Triple(drive.nextId("v-"), me, ByteArray(0))
            synchronized(drive) { drive.slots[slot] = FakeSharedDrive.Slot(id, if (index == 0) me else null, mutableListOf(version)) }
        }
    }

    override fun folderOwner(place: String): String? {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        if (drive.role(me, folderId) == null) return null
        val owner = synchronized(drive) { drive.folders[folderId]?.owner }
        if (DriveSlotPlace.parse(place) != null && owner != me && drive.picked?.contains(me) == false) throw DriveSlotException.NotAllPicked(place)
        return owner
    }

    override fun groupFolders(): List<DriveGroupFolder> {
        online()
        return synchronized(drive) {
            drive.folders.filter { !it.value.trashed && !it.value.isPart && it.value.access[me] != null }
                .map { DriveGroupFolder(drive.place(it.key), it.value.groupId, it.value.owner) }
        }
    }

    override fun share(place: String, email: String, role: DriveShareRole): String {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        if (drive.sharingFails) throw DriveSyncException("sharing limit", 403)
        val mine = drive.role(me, folderId)
        val person = synchronized(drive) { drive.emails[email] }
        if ((mine != "owner" && mine != "writer") || person == null) throw DriveSyncException("no", 403)
        synchronized(drive) {
            drive.folders[folderId]?.access?.put(person, role.wire)
            val own = drive.slots.values.filter { it.folder == folderId }
            if (own.none { it.person == person }) own.firstOrNull { it.person == null }?.person = person
        }
        return person
    }

    override fun permissions(place: String): List<DriveFolderPermission> {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        return synchronized(drive) { drive.folders[folderId]?.access.orEmpty().map { (id, role) -> DriveFolderPermission(id, role, drive.emails.entries.firstOrNull { it.value == id }?.key) } }
    }

    override fun setRole(place: String, permissionId: String, role: DriveShareRole) {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        if (drive.role(me, folderId) != "owner") throw DriveSyncException("owner only", 403)
        synchronized(drive) { drive.folders[folderId]?.access?.put(permissionId, role.wire) }
    }

    override fun removePermission(place: String, permissionId: String) {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        if (drive.role(me, folderId) != "owner" && permissionId != me) throw DriveSyncException("no", 403)
        synchronized(drive) { drive.folders[folderId]?.access?.remove(permissionId) }
    }

    override fun trashFolder(place: String) {
        val folderId = DriveSlotPlace.folderId(place)
        online()
        if (drive.role(me, folderId) != "owner") throw DriveSyncException("owner only", 403)
        synchronized(drive) { drive.folders[folderId]?.trashed = true }
    }

    private val journals = mutableMapOf<String, DriveSlotJournal>()

    override fun files(folderId: String): DriveApi {
        val place = DriveSlotPlace.parse(folderId) ?: return FakeFolderView(drive, folderId, me)
        val journal = journals.getOrPut(place.folder) {
            object : DriveSlotJournal {
                var kept = emptyList<DriveSlotEntry>()
                override fun load() = kept
                override fun save(entries: List<DriveSlotEntry>) { kept = entries }
            }
        }
        return SlotDriveFolder(FakeSlotFiles(drive, place, me), { me }, { journal })
    }
}

/** A group's slot files as one account sees them. */
class FakeSlotFiles(private val drive: FakeSharedDrive, private val place: DriveSlotPlace, private val me: String) : DriveSlotStore {
    private fun reach(): String {
        if (drive.offline) throw DriveSyncException("offline", 503)
        return drive.role(me, place.folder) ?: throw DriveSyncException("not found", 404)
    }
    override fun slots(): List<DriveSlot> {
        reach()
        return synchronized(drive) { place.slots.map { id -> drive.slots[id]!!.let { DriveSlot(id, it.person, it.versions.last().first, it.versions.last().second) } } }
    }
    override fun revisions(slot: String): List<DriveSlotRevision> {
        reach()
        return synchronized(drive) { drive.slots[slot]!!.versions.map { DriveSlotRevision(it.first, it.second) } }
    }
    override fun read(slot: String, revision: String): ByteArray {
        reach()
        return synchronized(drive) { drive.slots[slot]!!.versions.first { it.first == revision }.third }
    }
    override fun write(slot: String, data: ByteArray): String {
        if (reach() == "reader") throw DriveSyncException("read only", 403)
        val id = drive.nextId("v-")
        synchronized(drive) { drive.slots[slot]!!.versions += Triple(id, me, data) }
        return id
    }
}

/** One folder's files as one account sees them. Google stamps the creator as the owner. */
class FakeFolderView(private val drive: FakeSharedDrive, private val folder: String, private val me: String) : DriveApi {
    private fun reach(): String {
        if (drive.offline) throw DriveSyncException("offline", 503)
        return drive.role(me, folder) ?: throw DriveSyncException("not found", 404)
    }

    override fun list(properties: Map<String, String>): List<DriveFile> {
        reach()
        return synchronized(drive) {
            drive.files.values.filter { stored ->
                stored.folder == folder && properties.all { (k, v) -> stored.file.appProperties?.get(k) == v }
            }.map { it.file }
        }
    }

    override fun download(id: String): ByteArray {
        reach()
        val stored = synchronized(drive) { drive.files[id] }
        if (stored == null || stored.folder != folder) throw DriveSyncException("not found", 404)
        return stored.data
    }

    override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile {
        if (reach() == "reader") throw DriveSyncException("read only", 403)
        val file = DriveFile(drive.nextId("file-"), name, properties, ownerId = me)
        synchronized(drive) { drive.files[file.id] = FakeSharedDrive.StoredFile(file, folder, data) }
        return file
    }

    override fun delete(id: String) {
        reach()
        synchronized(drive) { drive.files.remove(id) }
    }
}
