package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSeqStore
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncCloud
import com.arthurrios.finova.domain.sync.SyncPullPage
import java.util.Locale

/*
 * The cloud of one family group on Google Drive. Port of the iOS `DriveGroupCloud.swift`. Only the
 * transport differs from an iCloud group: `GroupGuardedCloud`, `GroupChangeGuard`, `GroupRules`, the
 * notices and the change log are the same.
 *
 * - The group is a normal Drive folder ("Nituva – <group>") made by the owner with scope `drive.file`,
 *   shared by e-mail with each member (writer; reader for View only).
 * - Inside, the same files as personal Drive sync ([DriveSyncCloud]): space `group-<groupId>`.
 *   They are entries in one file per person ([SlotDriveFolder]); older groups have real files.
 * - Every change file is sealed with the group key ([GroupDriveCrypto]). Key files (`kind = key`)
 *   count only when the folder owner made them (Google's owner stamp).
 * - Google stamps each file with its owner (`owners[].permissionId`): the change's `savedBy`.
 * - The folder is gone (deleted by the owner, or this login was removed: Google answers 404) →
 *   [zoneWasDeleted]. A network error is NOT "gone": the run fails and tries again later.
 */

/**
 * One group space this login syncs. Android has Drive groups only, but the text form is the iOS
 * one (`GroupZoneTarget`), so a group row's `ck_zone_owner` means the same on both phones:
 * `drive|<folderId>|<owner>`, where owner is the folder owner's Google permission id, or
 * [GroupGuardedCloud.CURRENT_USER] for a folder this login owns.
 */
data class GroupZoneTarget(val groupId: String, val zoneOwner: String) {
    val isDrive: Boolean get() = zoneOwner.startsWith(DRIVE_PREFIX)

    private val driveParts: List<String> get() = zoneOwner.removePrefix(DRIVE_PREFIX).split("|", limit = 2)

    /** The Drive folder of a Drive group. */
    val driveFolderId: String? get() = if (isDrive) driveParts.first() else null

    /** Who owns the space, as the cloud names that person (the join proof). CURRENT_USER = me. */
    val cloudOwner: String
        get() {
            if (!isDrive) return zoneOwner
            val parts = driveParts
            return if (parts.size == 2) parts[1] else GroupGuardedCloud.CURRENT_USER
        }

    /**
     * Drive groups live in slot files; one made before them lives in an older folder. While a group
     * moves, the owner's phone syncs both, each with its own marks and file numbers.
     */
    val isSlots: Boolean get() = driveFolderId?.let(DriveSlotPlace::parse) != null
    val isOlderDrive: Boolean get() = isDrive && !isSlots
    /** A limited person's own files ([FamilyDriveParts]). Only these have fewer files than a group. */
    val isPart: Boolean get() = driveFolderId?.let(DriveSlotPlace::parse)?.isPart == true
    /** Every part counts its files from 1, so each has its own numbers. */
    val storeVariant: String get() = when {
        isPart -> "-part-${driveFolderId?.let(DriveSlotPlace::folderId)}"
        isSlots -> "-slots"
        else -> ""
    }

    val ownedHere: Boolean get() = cloudOwner == GroupGuardedCloud.CURRENT_USER

    companion object {
        const val DRIVE_PREFIX = "drive|"

        /** A Drive group: the folder [folderId], owned by [ownerCloudId] (null = this login). */
        fun drive(groupId: String, folderId: String, ownerCloudId: String?) =
            GroupZoneTarget(groupId, "$DRIVE_PREFIX$folderId|${ownerCloudId ?: GroupGuardedCloud.CURRENT_USER}")
    }
}

/** A cloud of one group space (iOS `GroupZoneCloud`). */
interface GroupZoneCloud : SyncCloud {
    /** The space was deleted, or this login can no longer reach it. */
    val zoneWasDeleted: Boolean
    fun clearFlags()
    fun beginRun()
}

/** A group folder this app can see. */
data class DriveGroupFolder(val folderId: String, val groupId: String, val ownerId: String?)

/** One person's access to a group folder. [id] = their `about.user.permissionId`. */
data class DriveFolderPermission(
    val id: String,
    val role: String,
    /** Their Google email, when Google tells it (to the folder's owner). */
    val email: String? = null,
)

enum class DriveShareRole(val wire: String) { WRITER("writer"), READER("reader") }

/** What Drive groups need from Google beyond the files of one folder (tests: a fake shared Drive). */
interface DriveGroupBackend {
    /** This Google account's permission id (the `cloud_id` of its member rows). */
    fun myPermissionId(): String
    /**
     * Makes the group's folder and slot files in this account's Drive; returns their place
     * ([DriveSlotPlace]). Every `folderId` below is such a place, or the folder id of an older group.
     */
    fun createFolder(name: String, groupId: String): String
    /**
     * The folder's owner (Google permission id), or null when the folder is gone for this account
     * (deleted, trashed, or no access any more). Throws on any other failure.
     */
    fun folderOwner(folderId: String): String?
    /** Every group folder the app can see (a second phone of the same person finds its groups). */
    fun groupFolders(): List<DriveGroupFolder>
    /** Gives [email] access; returns the new permission id. */
    fun share(folderId: String, email: String, role: DriveShareRole): String
    fun permissions(folderId: String): List<DriveFolderPermission>
    fun setRole(folderId: String, permissionId: String, role: DriveShareRole)
    fun removePermission(folderId: String, permissionId: String)
    fun trashFolder(folderId: String)
    /** The files of one folder. */
    fun files(folderId: String): DriveApi
    /** The files of this group that the person must still choose in Google's list. */
    fun filesToPick(folderId: String): List<String> = DriveSlotPlace.parse(folderId)?.slots ?: emptyList()
    /** The person chose all of them. */
    fun notePicked(folderId: String) {}
    /** Makes the two files of one limited person's part: the owner's, and a free one. Never listed by [groupFolders]. */
    fun createPart(name: String, groupId: String): String = throw UnsupportedOperationException()
    /** The slot files themselves ([FamilyDriveParts] writes the owner's file of a part as a whole). */
    fun slotStore(folderId: String): DriveSlotStore = throw UnsupportedOperationException()
    /** The place to put in a new invite. */
    fun currentPlace(folderId: String): String = folderId
}

/**
 * The small form of a change file: the byte 1, then raw DEFLATE (RFC 1951). A plain change file starts
 * with "{", so both forms are read. A slot is sent again as a whole with every change, so its size counts.
 * The same bytes as iOS `GroupDrivePacking`.
 */
object GroupDrivePacking {
    private const val MARK: Byte = 1
    /** Far above any real file; a broken or hostile one must not fill the memory. */
    private const val MAX_BYTES = 64 * 1024 * 1024

    fun pack(plain: ByteArray): ByteArray {
        val deflater = java.util.zip.Deflater(java.util.zip.Deflater.BEST_COMPRESSION, true)
        try {
            deflater.setInput(plain)
            deflater.finish()
            val out = java.io.ByteArrayOutputStream()
            out.write(MARK.toInt())
            val buffer = ByteArray(16 * 1024)
            while (!deflater.finished()) out.write(buffer, 0, deflater.deflate(buffer))
            return out.toByteArray()
        } finally {
            deflater.end()
        }
    }

    fun unpack(data: ByteArray): ByteArray {
        if (data.isEmpty() || data[0] != MARK) return data
        val inflater = java.util.zip.Inflater(true)
        try {
            // One extra byte: `Inflater` asks for it at the end of raw data.
            inflater.setInput(data.copyOfRange(1, data.size) + 0)
            val out = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(16 * 1024)
            while (!inflater.finished()) {
                val count = inflater.inflate(buffer)
                if (count == 0 && (inflater.needsInput() || inflater.needsDictionary())) throw DriveSyncException("bad file: packed changes")
                out.write(buffer, 0, count)
                if (out.size() > MAX_BYTES) throw DriveSyncException("bad file: packed changes too big")
            }
            return out.toByteArray()
        } catch (e: java.util.zip.DataFormatException) {
            throw DriveSyncException("bad file: packed changes")
        } finally {
            inflater.end()
        }
    }
}

/**
 * The change files of a group folder, sealed with the group key on the way out and opened on the
 * way in. List and delete pass through.
 */
class SealedDriveFolder(
    private val inner: DriveApi,
    private val groupId: String,
    /** Make the data small before it is sealed. Only in slot files: apps before them can not read it. */
    private val packs: Boolean = false,
    private val keys: () -> GroupKeyChain?,
) : DriveApi {
    override fun list(properties: Map<String, String>): List<DriveFile> = inner.list(properties)

    override fun download(id: String): ByteArray {
        val sealed = inner.download(id)
        val chain = keys() ?: throw GroupDriveCryptoException.MissingKey(GroupDriveCrypto.epoch(sealed) ?: 0)
        return GroupDrivePacking.unpack(GroupDriveCrypto.open(sealed, chain.keys, groupId))
    }

    override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile {
        val chain = keys()
        val key = chain?.currentKey ?: throw GroupDriveCryptoException.MissingKey(0)
        return inner.create(name, properties, GroupDriveCrypto.seal(if (packs) GroupDrivePacking.pack(data) else data, key, chain.current, groupId))
    }

    override fun delete(id: String) = inner.delete(id)
}

class DriveGroupCloud(
    val target: GroupZoneTarget,
    private val backend: DriveGroupBackend,
    private val keyStore: GroupKeyStore,
    device: String,
    seqStore: DriveSeqStore?,
    private val log: (String) -> Unit = {},
    /** Called at the start of each run (the REST client resets its "slow down" budget). */
    private val onBeginRun: () -> Unit = {},
) : GroupZoneCloud {
    private val files: DriveApi
    private val inner: DriveSyncCloud
    private var deleted = false

    init {
        require(target.isDrive) { "not a Drive group" }
        files = backend.files(target.driveFolderId.orEmpty())
        val groupId = target.groupId
        val sealed = SealedDriveFolder(files, groupId, packs = target.isSlots) { keyStore.load(groupId) }
        inner = DriveSyncCloud(sealed, space(groupId), device, seqStore = seqStore, forgetsGoneDevices = target.isPart)
    }

    override val zoneWasDeleted: Boolean get() = deleted
    override fun clearFlags() { deleted = false }
    override fun beginRun() = onBeginRun()

    /** Groups have no owner marker (`GroupGuardedCloud` never asks). */
    override fun accountMarker(): String? = null
    override fun claim(account: String) {}

    override fun push(changes: List<SyncChange>, device: String) {
        if (deleted) return
        inner.push(changes, device)
    }

    override fun pull(after: String?, limit: Int): SyncPullPage {
        val folder = target.driveFolderId
        val owner = folder?.let(backend::folderOwner)
        if (owner == null) {
            log("Drive folder of ${target.groupId.take(8)} is gone for this account")
            deleted = true
            return SyncPullPage(emptyList(), after ?: DriveSyncCloud.encodeToken(emptyMap()), false)
        }
        // A View only member can not write; the next run tries again after any other failure.
        (files as? SlotDriveFolder)?.let { slots -> runCatching { slots.repair() }.onFailure { log("Slot check waits: $it") } }
        refreshKeys(owner)
        return inner.pull(after, limit)
    }

    /** Reads the key files the folder owner wrote and adds the keys this phone did not have. */
    fun refreshKeys(folderOwner: String) {
        val listed = files.list(mapOf("space" to space(target.groupId), "kind" to KEY_KIND)).filter { it.ownerId == folderOwner }
        val chain = keyStore.load(target.groupId) ?: return
        if (listed.isEmpty()) return
        val unknown = listed.filter { file ->
            val epoch = file.appProperties?.get("epoch")?.toIntOrNull() ?: return@filter false
            chain.keys[epoch] == null || (0 until epoch).any { chain.keys[it] == null }
        }
        if (unknown.isEmpty()) return
        val bodies = unknown.mapNotNull { file ->
            runCatching { files.download(file.id) }.getOrNull()?.let(GroupDriveCrypto.KeyFileBody::decode)
        }
        val next = GroupDriveCrypto.absorb(bodies, chain, target.groupId) ?: return
        keyStore.save(next, target.groupId)
        log("${target.groupId.take(8)}: group key now at epoch ${next.current}")
    }

    companion object {
        const val KEY_KIND = "key"

        fun space(groupId: String) = "group-$groupId"

        /**
         * Owner only: a new key for the files from now on (a member was removed). The key file goes
         * first; the key store keeps the new key only once the file is written.
         */
        fun rotateKey(target: GroupZoneTarget, backend: DriveGroupBackend, keys: GroupKeyStore): GroupKeyChain {
            val chain = keys.load(target.groupId) ?: throw GroupDriveCryptoException.MissingKey(0)
            val folder = target.driveFolderId ?: throw GroupDriveCryptoException.MissingKey(0)
            val next = chain.adding(GroupDriveCrypto.newKey(), chain.current + 1)
            writeKeyFile(next, target.groupId, folder, backend)
            keys.save(next, target.groupId)
            return next
        }

        /** The key file of the newest key, for the phones that sync with [folder]. */
        fun writeKeyFile(chain: GroupKeyChain, groupId: String, folder: String, backend: DriveGroupBackend) {
            val epoch = chain.current
            val body = GroupDriveCrypto.keyFile(chain, epoch, groupId)
            val space = space(groupId)
            backend.files(folder).create(
                "$space.key.${String.format(Locale.ROOT, "%06d", epoch)}.json",
                mapOf("space" to space, "kind" to KEY_KIND, "epoch" to epoch.toString()),
                body,
            )
        }
    }
}
