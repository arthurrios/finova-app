package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncException

/**
 * One fake Google Drive shared by every test account (twin of the iOS `FakeSharedDrive` in
 * GroupDriveTests.swift): folders, sharing, and Google's owner stamp on every file.
 */
class FakeSharedDrive {
    data class Folder(val owner: String, val groupId: String, var trashed: Boolean = false, val access: MutableMap<String, String>)
    data class StoredFile(val file: DriveFile, val folder: String, val data: ByteArray)

    val folders = mutableMapOf<String, Folder>()
    val files = linkedMapOf<String, StoredFile>()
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
        return id
    }

    override fun folderOwner(folderId: String): String? {
        online()
        if (drive.role(me, folderId) == null) return null
        return synchronized(drive) { drive.folders[folderId]?.owner }
    }

    override fun groupFolders(): List<DriveGroupFolder> {
        online()
        return synchronized(drive) {
            drive.folders.filter { !it.value.trashed && it.value.access[me] != null }
                .map { DriveGroupFolder(it.key, it.value.groupId, it.value.owner) }
        }
    }

    override fun share(folderId: String, email: String, role: DriveShareRole): String {
        online()
        val mine = drive.role(me, folderId)
        val person = synchronized(drive) { drive.emails[email] }
        if ((mine != "owner" && mine != "writer") || person == null) throw DriveSyncException("no", 403)
        synchronized(drive) { drive.folders[folderId]?.access?.put(person, role.wire) }
        return person
    }

    override fun permissions(folderId: String): List<DriveFolderPermission> {
        online()
        return synchronized(drive) { drive.folders[folderId]?.access.orEmpty().map { DriveFolderPermission(it.key, it.value) } }
    }

    override fun setRole(folderId: String, permissionId: String, role: DriveShareRole) {
        online()
        if (drive.role(me, folderId) != "owner") throw DriveSyncException("owner only", 403)
        synchronized(drive) { drive.folders[folderId]?.access?.put(permissionId, role.wire) }
    }

    override fun removePermission(folderId: String, permissionId: String) {
        online()
        if (drive.role(me, folderId) != "owner" && permissionId != me) throw DriveSyncException("no", 403)
        synchronized(drive) { drive.folders[folderId]?.access?.remove(permissionId) }
    }

    override fun trashFolder(folderId: String) {
        online()
        if (drive.role(me, folderId) != "owner") throw DriveSyncException("owner only", 403)
        synchronized(drive) { drive.folders[folderId]?.trashed = true }
    }

    override fun files(folderId: String): DriveApi = FakeFolderView(drive, folderId, me)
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
