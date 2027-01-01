package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncException
import com.arthurrios.finova.domain.sync.SyncJson
import java.io.File
import java.util.UUID

/*
 * A group's files on Drive as a few fixed files, one per person ("slots"). Port of the iOS
 * `SlotDriveFolder.swift`; the file content is the same, so both phones read and write one group.
 *
 * With the `drive.file` permission a member opens only files they picked once in Google's list. So the
 * owner makes the files at the start, and changes are ENTRIES inside a person's own file. Two phones
 * of one person can write at once: Google keeps every version, so the later writer finds the version
 * it missed and merges it.
 */

/**
 * Where a slot group is on Drive: its folder and its slot files. It travels as one text wherever a
 * Drive group had its folder id ([GroupZoneTarget], the invite), because a member can not open the
 * folder and can not search for the slots.
 */
data class DriveSlotPlace(val folder: String, val slots: List<String>) {
    /** A limited person's part has the owner's file and theirs ([FamilyDriveParts]); a group always has [SLOT_COUNT] or more. */
    val isPart: Boolean get() = slots.size == PART_SLOTS
    val text: String get() = PREFIX + (listOf(folder) + slots).joinToString(",")

    companion object {
        /** The owner and up to 5 people (the Family plan). */
        const val SLOT_COUNT = 6
        const val PART_SLOTS = 2
        private const val PREFIX = "slots:"

        /** Null for the folder id of a group made before slots. */
        fun parse(text: String): DriveSlotPlace? {
            if (!text.startsWith(PREFIX)) return null
            val parts = text.removePrefix(PREFIX).split(",").filter { it.isNotEmpty() }
            return if (parts.size < 2) null else DriveSlotPlace(parts[0], parts.drop(1))
        }

        /** The folder id of either kind of group (the owner's calls on the folder). */
        fun folderId(text: String): String = parse(text)?.folder ?: text
    }
}

/** One person's file. [person] = Google permission id, null while it is free. */
data class DriveSlot(val id: String, val person: String?, val revision: String, val lastWriter: String?)

data class DriveSlotRevision(val id: String, val writer: String?)

/** The Drive calls slots need. The app uses `DriveSlotRestStore`; tests use a fake. */
interface DriveSlotStore {
    fun slots(): List<DriveSlot>
    /** Oldest first. */
    fun revisions(slot: String): List<DriveSlotRevision>
    fun read(slot: String, revision: String): ByteArray
    /** Replaces the whole content; returns the new version's id. */
    fun write(slot: String, data: ByteArray): String
}

/** The entries this phone wrote, kept on the phone. */
interface DriveSlotJournal {
    fun load(): List<DriveSlotEntry>
    fun save(entries: List<DriveSlotEntry>)
}

class DriveSlotEntry(val id: String, val name: String, val properties: Map<String, String>, val data: ByteArray) {
    fun toMap(): Map<String, Any?> =
        mapOf("id" to id, "name" to name, "properties" to properties, "data" to GroupBase64.encode(data))

    companion object {
        fun from(map: Map<*, *>): DriveSlotEntry? {
            val properties = (map["properties"] as? Map<*, *>)?.entries?.associate { it.key as String to it.value as String } ?: return null
            return DriveSlotEntry(
                map["id"] as? String ?: return null, map["name"] as? String ?: return null, properties,
                GroupBase64.decode(map["data"] as? String ?: return null) ?: return null,
            )
        }
    }
}

/** The content of a slot. [gone] keeps the ids of deleted entries, so a merge can not bring them back. */
data class DriveSlotContent(val entries: List<DriveSlotEntry> = emptyList(), val gone: Set<String> = emptySet()) {
    fun adding(more: List<DriveSlotEntry>): DriveSlotContent {
        val known = entries.map { it.id }.toSet()
        return copy(entries = (entries + more.filter { it.id !in known }).filter { it.id !in gone })
    }

    fun merging(other: DriveSlotContent) = copy(gone = gone + other.gone).adding(other.entries)

    fun encoded(): ByteArray =
        SyncJson.write(mapOf("version" to VERSION, "entries" to entries.map { it.toMap() }, "gone" to gone.sorted())).toByteArray(Charsets.UTF_8)

    companion object {
        private const val VERSION = 1

        fun decode(data: ByteArray, slot: String): DriveSlotContent {
            if (data.isEmpty()) return DriveSlotContent()
            fun bad() = DriveSyncException("bad file: slot $slot")
            val map = runCatching { SyncJson.parse(String(data, Charsets.UTF_8)) as? Map<*, *> }.getOrNull() ?: throw bad()
            // A newer app may have changed the format. Never overwrite what this version can not read.
            if ((map["version"] as? Number)?.toInt() != VERSION) throw DriveSlotException.NeedsNewerApp()
            val entries = (map["entries"] as? List<*> ?: throw bad()).map { DriveSlotEntry.from(it as? Map<*, *> ?: throw bad()) ?: throw bad() }
            return DriveSlotContent(entries, (map["gone"] as? List<*>).orEmpty().map { it as String }.toSet())
        }
    }
}

sealed class DriveSlotException(message: String) : Exception(message) {
    /** This Google account has no slot, or did not pick it yet. */
    class NoSlot : DriveSlotException("no group file for this Google account")
    class NeedsNewerApp : DriveSlotException("a newer Nituva wrote this group")
    /** Other phones wrote at the same moment too many times; the next sync tries again. */
    class Busy : DriveSlotException("the group file is busy")
    /** The person must choose the group's files in Google's list. Not "the group is gone". */
    class NotAllPicked(val place: String) : DriveSlotException("not all group files are picked")
    /** The group has the owner and 5 people already. */
    class Full : DriveSlotException("the group is full")
    /** A group made before slots, and this login has no whole-Drive access: it waits for the owner's move. */
    class OldGroup : DriveSlotException("the owner must update Nituva first")
}

class SlotDriveFolder(
    private val store: DriveSlotStore,
    private val whoAmI: () -> String,
    /** One journal per Google account: two accounts on one phone never mix their entries. */
    private val journalFor: (String) -> DriveSlotJournal,
    private val log: (String) -> Unit = {},
) : DriveApi {
    private val lock = Any()
    /** Slot contents already read, by "slot@version". A version never changes. */
    private val known = mutableMapOf<String, DriveSlotContent>()
    /** person → their slot. A slot never changes its person, so writes do not look it up each time. */
    private val slotOf = mutableMapOf<String, String>()

    override fun list(properties: Map<String, String>): List<DriveFile> = synchronized(lock) {
        val out = mutableListOf<DriveFile>()
        val live = mutableSetOf<String>()
        for (slot in store.slots()) {
            val person = slot.person ?: continue
            if (slot.lastWriter != person) {
                // A new slot is written by the owner (empty). Anything else is not this person's word.
                log("Slot ${slot.id.take(6)} skipped: its last writer is not its person")
                continue
            }
            live += key(slot.id, slot.revision)
            content(slot.id, slot.revision).entries
                .filter { entry -> properties.all { (k, v) -> entry.properties[k] == v } }
                .mapTo(out) { file(it, slot.id, slot.revision, person) }
        }
        known.keys.retainAll(live)
        out
    }

    override fun download(id: String): ByteArray = synchronized(lock) {
        val parts = id.split("/")
        if (parts.size != 3) throw DriveSyncException("bad file: $id")
        content(parts[0], parts[1]).entries.firstOrNull { it.id == parts[2] }?.data ?: throw DriveSyncException("no entry", 404)
    }

    override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile = synchronized(lock) {
        val entry = DriveSlotEntry(UUID.randomUUID().toString(), name, properties, data)
        val me = whoAmI()
        val journal = journalFor(me)
        val slot = mySlotId(me)
        val revision = update(slot, me) { it.adding(listOf(entry)) }
        // Kept only once Google has it: a failed send is sent again by sync with the same number.
        journal.save(journal.load() + entry)
        file(entry, slot, revision, me)
    }

    override fun delete(id: String): Unit = synchronized(lock) {
        val parts = id.split("/")
        val me = whoAmI()
        val slot = mySlotId(me)
        // Another person's entries are not this phone's to delete.
        if (parts.size != 3 || parts[0] != slot) throw DriveSyncException("not my slot", 403)
        val journal = journalFor(me)
        journal.save(journal.load().filter { it.id != parts[2] })
        update(slot, me) { it.copy(gone = it.gone + parts[2]).adding(emptyList()) }
    }

    /** Puts this phone's entries back when the slot lost them. Returns true when it wrote. */
    fun repair(): Boolean = synchronized(lock) {
        val me = whoAmI()
        val own = journalFor(me).load()
        if (own.isEmpty()) return false
        val slot = mySlot(me)
        if (slot.lastWriter == me) {
            val content = content(slot.id, slot.revision)
            val there = content.entries.map { it.id }.toSet() + content.gone
            if (own.all { it.id in there }) return false
        }
        log("This phone's entries were missing in its slot; sending them again")
        update(slot.id, me) { it }
        true
    }

    private fun mySlot(me: String): DriveSlot =
        store.slots().filter { it.person == me }.minByOrNull { it.id } ?.also { slotOf[me] = it.id } ?: throw DriveSlotException.NoSlot()

    private fun mySlotId(me: String): String = slotOf[me] ?: mySlot(me).id

    /**
     * Reads this person's newest version, changes it, writes it, and then looks for versions this
     * write did not include. Two phones writing at once both land here: the later one always sees the
     * earlier one's version, so nothing is lost.
     */
    private fun update(slot: String, me: String, change: (DriveSlotContent) -> DriveSlotContent): String {
        val journal = journalFor(me)
        // One read of the list: a version that comes after it is "missed" below, never skipped.
        val before = store.revisions(slot)
        var content = before.lastOrNull { it.writer == me }?.let { content(slot, it.id) } ?: DriveSlotContent()
        val skip = before.map { it.id }.toMutableSet()
        repeat(MAX_TRIES) {
            content = change(content.adding(journal.load()))
            val written = store.write(slot, content.encoded())
            known[key(slot, written)] = content
            skip += written
            val missed = store.revisions(slot).filter { it.writer == me && it.id !in skip }
            if (missed.isEmpty()) return written
            for (revision in missed) {
                content = content.merging(content(slot, revision.id))
                skip += revision.id
            }
        }
        throw DriveSlotException.Busy()
    }

    private fun content(slot: String, revision: String): DriveSlotContent =
        known.getOrPut(key(slot, revision)) { DriveSlotContent.decode(store.read(slot, revision), slot) }

    private fun key(slot: String, revision: String) = "$slot@$revision"

    private fun file(entry: DriveSlotEntry, slot: String, revision: String, person: String) =
        DriveFile("$slot/$revision/${entry.id}", entry.name, entry.properties, ownerId = person)

    companion object { const val MAX_TRIES = 5 }
}

/** The journal as a file on the phone, one per group and person. The entries are sealed already. */
class DriveSlotFileJournal(private val file: File) : DriveSlotJournal {
    override fun load(): List<DriveSlotEntry> {
        if (!file.exists()) return emptyList()
        return runCatching {
            (SyncJson.parse(file.readText()) as List<*>).mapNotNull { DriveSlotEntry.from(it as Map<*, *>) }
        }.getOrDefault(emptyList())
    }

    override fun save(entries: List<DriveSlotEntry>) {
        file.parentFile?.mkdirs()
        val next = File(file.path + ".new")
        next.writeText(SyncJson.write(entries.map { it.toMap() }))
        // One step: a stop halfway never leaves half a journal.
        if (!next.renameTo(file)) throw java.io.IOException("journal not saved")
    }

    companion object {
        fun named(name: String, root: File) =
            DriveSlotFileJournal(File(root, name.map { if (it.isLetterOrDigit() || it == '-') it else '_' }.joinToString("") + ".json"))
    }
}
