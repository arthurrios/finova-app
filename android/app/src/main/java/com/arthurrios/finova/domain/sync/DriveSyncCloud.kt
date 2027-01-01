package com.arthurrios.finova.domain.sync

import android.util.Log
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.Executors

/**
 * Sync through the user's Google Drive app data folder. Port of the iOS `DriveSyncCloud.swift`, and
 * the files are the same, byte for byte (docs/sync-wire-format.md section 6, plan section 5.2):
 * an iPhone and an Android phone on one login read and write one set of files.
 *
 * Drive stores files, with no records and no locks, so each device writes only its own files and
 * never edits one: a device's changes are numbered files, 1, 2, 3… Receiving reads every device's
 * files after the last number it applied. Merging is field by field with clocks, so the order between
 * devices does not matter, and reading a file twice changes nothing.
 *
 * Files are flat (no folders) and found by their app properties:
 *   space  = the Nituva account (the Firebase uid; one space per login)
 *   kind   = owner | changes | generation | plus ("plus until" record, [SyncPlusRecord])
 *   device = the writer's device id (changes)
 *   seq    = the file number (changes)
 * Names: `<space>.owner.json`, `<space>.<device>.changes.<seq, 10 digits>.jsonl`.
 */

/** One file in the Drive app data folder. */
data class DriveFile(
    val id: String,
    val name: String,
    val appProperties: Map<String, String>? = null,
    val createdTime: String? = null,
    /**
     * The file owner's Google permission id, as Google stamps it (only asked for in a family group's
     * folder). A changed app can not fake it: it is the group's join proof ([SyncChange.savedBy]).
     */
    val ownerId: String? = null,
)

/** The few Drive calls sync needs. The app uses `DriveRestClient`; tests use a fake folder. */
interface DriveApi {
    /** Every file whose app properties match all of [properties]. */
    fun list(properties: Map<String, String>): List<DriveFile>
    fun download(id: String): ByteArray
    fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile
    fun delete(id: String)
}

class DriveSyncException(message: String, val code: Int = 0) : Exception(message)

/**
 * Downloaded change files kept on the device. A change file is never edited after it is written, so
 * a copy stays right: a first download that stops goes on from the files it already has.
 */
interface DriveFileCache {
    fun data(device: String, seq: Int, id: String): ByteArray?
    fun store(data: ByteArray, device: String, seq: Int, id: String)
    /** Drops the copies already applied (`seq <= applied[device]`). */
    fun dropApplied(applied: Map<String, Int>)
}

/** Where a device keeps the next number for its own change files (the list can lag behind a new file). */
interface DriveSeqStore {
    fun load(): Int?
    fun save(next: Int)
}

class DriveSyncCloud(
    private val api: DriveApi,
    private val space: String,
    private val device: String,
    private val cache: DriveFileCache? = null,
    private val seqStore: DriveSeqStore? = null,
    /** The read position drops devices that have no file any more (a part: each new copy has a name of its own). */
    private val forgetsGoneDevices: Boolean = false,
) : SyncCloud {
    /** The next number for this device's change files, once known. */
    @Volatile private var nextSeq: Int? = null

    /** Called while a pull receives files, with the change count so far. */
    var onFetched: ((Int) -> Unit)? = null

    // Owner marker

    override fun accountMarker(): String? =
        api.list(mapOf("space" to space, "kind" to "owner")).firstOrNull()?.appProperties?.get("account")

    override fun claim(account: String) {
        if (accountMarker() != null) return
        val body = SyncJson.write(mapOf("account" to account)).toByteArray(Charsets.UTF_8)
        api.create("$space.owner.json", mapOf("space" to space, "kind" to "owner", "account" to account), body)
    }

    // Space generation (iOS "Start the cloud fresh", docs/sync-wire-format.md "Space generation")

    /** The newest generation file of this space, if a device started it fresh. */
    fun readGeneration(): SyncSpaceGeneration? {
        val newest = api.list(mapOf("space" to space, "kind" to "generation"))
            .maxByOrNull { it.appProperties?.get("at")?.toLongOrNull() ?: 0L } ?: return null
        val p = newest.appProperties ?: return null
        val id = p["generation"] ?: return null
        val device = p["device"] ?: return null
        return SyncSpaceGeneration(id, device, p["ready"] == "1")
    }

    /** Written first, the old ones removed after: a reader always finds one (the newest wins). */
    fun writeGeneration(generation: SyncSpaceGeneration) {
        val old = api.list(mapOf("space" to space, "kind" to "generation"))
        api.create(
            "$space.generation.json",
            mapOf(
                "space" to space, "kind" to "generation", "generation" to generation.id, "device" to generation.device,
                "ready" to if (generation.ready) "1" else "0", "at" to System.currentTimeMillis().toString(),
            ),
            "{}".toByteArray(),
        )
        old.forEach { file -> runCatching { api.delete(file.id) } }
    }

    /**
     * "Start the cloud fresh": deletes every change file of this space. The owner, the generation
     * and the "plus until" records stay. Listed again until nothing is left (Drive's list lags).
     */
    fun deleteOldCopy() {
        repeat(MAX_WIPE_ROUNDS) {
            val old = api.list(mapOf("space" to space)).filter { it.appProperties?.get("kind") !in KEPT_BY_FRESH_START }
            if (old.isEmpty()) {
                nextSeq = null
                seqStore?.save(0)
                return
            }
            for (file in old) {
                try {
                    api.delete(file.id)
                } catch (e: DriveSyncException) {
                    if (e.code != 404) throw e // 404: gone already
                }
            }
        }
        throw DriveSyncException("Drive still lists files of the old copy", 0)
    }

    // "Plus until" record ([SyncPlusRecord])

    /** Every device's record: device id → until. Not a change file: [pull] never reads it. */
    fun readPlusRecords(): Map<String, Long> {
        val out = mutableMapOf<String, Long>()
        for (file in api.list(mapOf("space" to space, "kind" to "plus"))) {
            val p = file.appProperties ?: continue
            val dev = p["device"] ?: continue
            val until = SyncPlusRecord.decode(p["until"]) ?: continue
            out[dev] = maxOf(out[dev] ?: until, until)
        }
        return out
    }

    /** Writes this device's record: the new file first, then this device's old ones go. Others are never touched. */
    fun writePlusRecord(until: Long) {
        val old = api.list(mapOf("space" to space, "kind" to "plus", "device" to device))
        val value = SyncPlusRecord.encode(until)
        api.create(
            "$space.plus.$device.json",
            mapOf("space" to space, "kind" to "plus", "device" to device, "until" to value, "at" to System.currentTimeMillis().toString()),
            "{\"until\":\"$value\",\"device\":\"$device\"}".toByteArray(),
        )
        for (file in old) runCatching { api.delete(file.id) }
    }

    /**
     * Reads every record, writes this device's own when [wanted] (its store Plus) changed, and returns
     * the date for `canSync` (the latest of all, null when none). Never deletes a record.
     */
    fun refreshPlusRecord(wanted: Long?): Long? {
        val records = readPlusRecords().toMutableMap()
        if (wanted != null && SyncPlusRecord.needsWrite(records[device], wanted)) {
            writePlusRecord(wanted)
            records[device] = wanted
        }
        return SyncPlusRecord.best(records.values)
    }

    // Receive

    private data class Entry(val device: String, val seq: Int, val file: DriveFile)

    override fun pull(after: String?, limit: Int): SyncPullPage {
        val applied = decodeToken(after).toMutableMap()
        cache?.dropApplied(applied)
        val listed = api.list(mapOf("space" to space, "kind" to "changes"))
        if (forgetsGoneDevices) applied.keys.retainAll(listed.mapNotNull { it.appProperties?.get("device") }.toSet())
        val unread = listed
            .mapNotNull { file ->
                val device = file.appProperties?.get("device") ?: return@mapNotNull null
                val seq = file.appProperties["seq"]?.toIntOrNull() ?: return@mapNotNull null
                if (seq > (applied[device] ?: 0)) Entry(device, seq, file) else null
            }
            .sortedWith(compareBy<Entry> { it.device }.thenBy { it.seq })

        // A device's files are applied in number order with no gap: the read position says
        // "everything up to here", so a file the list does not show yet must not be jumped.
        val readable = mutableListOf<Entry>()
        val next = applied.toMutableMap()
        val blocked = mutableSetOf<String>()
        for (entry in unread) {
            if (entry.device in blocked) continue
            // Two files with the same number (a retried upload): read both. Clocks make a repeat harmless.
            if (entry.seq == next[entry.device] && entry.seq > (applied[entry.device] ?: 0)) {
                readable += entry
                continue
            }
            if (entry.seq != (next[entry.device] ?: 0) + 1) {
                Log.w(TAG, "Drive file ${entry.seq} of device ${entry.device} waits for an earlier one")
                blocked += entry.device
                continue
            }
            readable += entry
            next[entry.device] = entry.seq
        }

        // Download a few files at once, then apply them in order. The page ends at a file boundary
        // once it holds `limit` changes; the rest waits for the next page.
        val changes = mutableListOf<SyncChange>()
        var waiting = false
        var start = 0
        read@ while (start < readable.size) {
            val batch = readable.subList(start, minOf(start + PARALLEL_DOWNLOADS, readable.size)).toList()
            val contents = fetch(batch)
            for ((entry, data) in batch.zip(contents)) {
                // Never between two files with the same number: the read position would pass the second.
                val sameNumberAsLast = applied[entry.device] == entry.seq
                if (changes.isNotEmpty() && changes.size >= limit && !sameNumberAsLast) {
                    waiting = true
                    break@read
                }
                // The file owner is who saved these changes (family groups: the join proof).
                // Personal sync ignores it.
                val owner = entry.file.ownerId
                changes += decodeLines(data, entry.file.name).map { if (owner == null) it else it.copy(savedBy = owner) }
                applied[entry.device] = entry.seq
                start += 1
            }
            onFetched?.invoke(changes.size)
        }
        if (!waiting && start < readable.size) waiting = true
        return SyncPullPage(changes, encodeToken(applied), waiting)
    }

    /** The bytes of each file, from the device cache or downloaded in parallel. Throws the first failure. */
    private fun fetch(batch: List<Entry>): List<ByteArray> {
        if (batch.size == 1) return listOf(fetchOne(batch[0]))
        val pool = Executors.newFixedThreadPool(batch.size)
        try {
            val futures = batch.map { entry -> pool.submit(Callable { runCatching { fetchOne(entry) } }) }
            return futures.map { it.get().getOrThrow() }
        } finally {
            pool.shutdown()
        }
    }

    private fun fetchOne(entry: Entry): ByteArray {
        cache?.data(entry.device, entry.seq, entry.file.id)?.let { return it }
        return api.download(entry.file.id).also { cache?.store(it, entry.device, entry.seq, entry.file.id) }
    }

    // Send

    override fun push(changes: List<SyncChange>, device: String) {
        if (changes.isEmpty()) return
        var seq = nextSeq ?: nextFileNumber()
        for (batch in changes.chunked(MAX_CHANGES_PER_FILE)) {
            val number = String.format(Locale.ROOT, "%010d", seq)
            api.create(
                "$space.${this.device}.changes.$number.jsonl",
                mapOf("space" to space, "kind" to "changes", "device" to this.device, "seq" to seq.toString()),
                encodeLines(batch),
            )
            seq += 1
            nextSeq = seq
            seqStore?.save(seq)
        }
    }

    private fun nextFileNumber(): Int {
        val own = api.list(mapOf("space" to space, "kind" to "changes", "device" to device))
        val listed = (own.mapNotNull { it.appProperties?.get("seq")?.toIntOrNull() }.maxOrNull() ?: 0) + 1
        // The list can miss the newest files: the number this device kept never goes back.
        return maxOf(listed, seqStore?.load() ?: 0)
    }

    // Test screen

    /** Deletes every file of this space (test logins only). */
    fun deleteSpace() {
        api.list(mapOf("space" to space)).forEach { api.delete(it.id) }
        nextSeq = null
        seqStore?.save(0)
    }

    /** Per device: how many change files and their numbers. */
    fun fileSummary(): String {
        val files = api.list(mapOf("space" to space))
        val byDevice = mutableMapOf<String, MutableList<Int>>()
        var owners = 0
        for (file in files) {
            if (file.appProperties?.get("kind") == "owner") { owners++; continue }
            val dev = file.appProperties?.get("device") ?: continue
            val seq = file.appProperties["seq"]?.toIntOrNull() ?: continue
            byDevice.getOrPut(dev) { mutableListOf() } += seq
        }
        val lines = mutableListOf("${files.size} files, $owners owner, this device $device")
        for ((dev, seqs) in byDevice.toSortedMap()) {
            val sorted = seqs.sorted()
            lines += "$dev: ${sorted.size} files, ${sorted.first()}-${sorted.last()}"
        }
        return lines.joinToString("\n")
    }

    companion object {
        private const val MAX_WIPE_ROUNDS = 5
        private val KEPT_BY_FRESH_START = setOf("owner", "generation", "plus")

        private const val TAG = "DriveSyncCloud"
        const val MAX_CHANGES_PER_FILE = 500
        /** Files downloaded at the same time during a receive. */
        const val PARALLEL_DOWNLOADS = 6

        /** The pull token: the last file number applied per device, as JSON with sorted keys. */
        fun decodeToken(token: String?): Map<String, Int> {
            if (token == null) return emptyMap()
            val map = runCatching { SyncJson.parse(token) as? Map<*, *> }.getOrNull() ?: return emptyMap()
            return map.entries.mapNotNull { (k, v) -> (k as? String)?.let { key -> (v as? Long)?.let { key to it.toInt() } } }.toMap()
        }

        fun encodeToken(map: Map<String, Int>): String = SyncJson.write(map)

        /** One change as the wire JSON `{"c","id","s","t","v"}`. */
        fun encodeChange(change: SyncChange): String = SyncJson.write(
            mapOf(
                "t" to change.table,
                "id" to change.id,
                "v" to change.values.mapValues { (_, value) -> value.toJson() },
                "c" to change.clocks.mapValues { (_, clock) -> clock.toString() },
                "s" to change.schema.toLong(),
            ),
        )

        fun encodeLines(changes: List<SyncChange>): ByteArray =
            changes.joinToString("\n", transform = ::encodeChange).toByteArray(Charsets.UTF_8)

        fun decodeLines(data: ByteArray, name: String): List<SyncChange> {
            val text = String(data, Charsets.UTF_8)
            return text.split("\n").filter { it.isNotEmpty() }.map { line ->
                decodeChange(line) ?: throw DriveSyncException("A sync file on Google Drive could not be read: $name")
            }
        }

        fun decodeChange(line: String): SyncChange? {
            val map = runCatching { SyncJson.parse(line) as? Map<*, *> }.getOrNull() ?: return null
            val table = map["t"] as? String ?: return null
            val id = map["id"] as? String ?: return null
            val schema = (map["s"] as? Long)?.toInt() ?: return null
            val rawValues = map["v"] as? Map<*, *> ?: return null
            val rawClocks = map["c"] as? Map<*, *> ?: return null
            val values = rawValues.entries.associate { (k, v) -> (k as String) to (fromJson(v) ?: return null) }
            // Like iOS: a clock that does not parse is dropped; its field then never wins a merge.
            val clocks = rawClocks.entries.mapNotNull { (k, v) ->
                (v as? String)?.let(HybridLogicalClock::parse)?.let { (k as String) to it }
            }.toMap()
            return SyncChange(table, id, values, clocks, schema)
        }

        private fun SyncValue.toJson(): Any? = when (this) {
            is SyncValue.Int -> value
            is SyncValue.Text -> value
            is SyncValue.Bool -> value
            SyncValue.Null -> null
        }

        private fun fromJson(value: Any?): SyncValue? = when (value) {
            null -> SyncValue.Null
            is Boolean -> SyncValue.Bool(value)
            is Long -> SyncValue.Int(value)
            is String -> SyncValue.Text(value)
            else -> null
        }
    }
}

/**
 * A device emptied the space and sends its own data as the new copy (iOS "Start the cloud fresh",
 * 2026-12-12). While [ready] is false it is still uploading.
 */
data class SyncSpaceGeneration(val id: String, val device: String, val ready: Boolean)
