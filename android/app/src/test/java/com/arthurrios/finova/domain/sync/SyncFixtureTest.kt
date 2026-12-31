package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.util.Locale

/**
 * Cloud sync plan step 4: runs every shared conflict case in `sync-fixtures/cases` (C1–C18)
 * through [SyncSession] with two devices in memory and one fake cloud. iOS runs the same files
 * (`SyncFixtureTests.swift`). No database, no network, no real data.
 */
class SyncFixtureTest {

    @Test fun everyCaseFile() {
        val files = SyncFixtureRunner.caseFiles()
        assertEquals("expected cases C1–C18 in sync-fixtures/cases", 18, files.size)
        val failures = files.flatMap { file -> SyncFixtureRunner(MiniJson.parse(file.readText()).obj()).run().map { "${file.name}: $it" } }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    // A wrong expectation must fail, so the runner can not pass by checking nothing.
    @Test fun runnerReportsAWrongExpectation() {
        val json = MiniJson.parse(
            """{"case":"X","devices":{"A":{"account":"acct-x","synced":true}},"cloudAccount":"acct-x",
               "shared":[{"t":"transactions","id":"T1","v":{"amount":1}}],"steps":[],
               "expect":[{"on":"A","t":"transactions","id":"T1","v":{"amount":2}}]}"""
        ).obj()
        assertEquals(1, SyncFixtureRunner(json).run().size)
    }
}

// ---- Device and cloud in memory ------------------------------------------------------------------

class InMemorySyncStore(override val account: String, override var firstPullDone: Boolean, override var pullToken: String?) : FreshStartStore {
    val rows = mutableMapOf<SyncRowKey, SyncRowState>()
    val dirty = mutableMapOf<SyncRowKey, MutableSet<String>>()
    val automaticBackups = mutableListOf<String>()

    /** A local edit: what the database triggers do in the app. */
    fun write(key: SyncRowKey, values: Map<String, SyncValue>, clock: HybridLogicalClock) {
        val row = rows[key] ?: SyncRowState()
        rows[key] = SyncRowState(row.values + values, row.clocks + values.mapValues { clock })
        dirty.getOrPut(key) { mutableSetOf() } += values.keys
    }

    override fun row(key: SyncRowKey) = rows[key]
    override fun liveRowCount() = rows.values.count { !it.isDeleted }

    override fun commit(writes: List<SyncRowWrite>, pullToken: String, firstPullDone: Boolean) {
        for (write in writes) {
            rows[write.key] = write.row
            val fields = dirty.getOrPut(write.key) { mutableSetOf() }
            fields -= write.clean
            fields += write.dirty
        }
        this.pullToken = pullToken
        this.firstPullDone = firstPullDone
    }

    override fun dirtyChanges(): List<SyncChange> = dirty.filterValues { it.isNotEmpty() }
        .toSortedMap(compareBy<SyncRowKey>({ it.table }, { it.id }))
        .mapNotNull { (key, fields) ->
            val row = rows[key] ?: return@mapNotNull null
            SyncChange(key.table, key.id, fields.associateWith { row.values[it] ?: SyncValue.Null },
                fields.mapNotNull { f -> row.clocks[f]?.let { f to it } }.toMap())
        }

    override fun markSent(changes: List<SyncChange>) {
        for (change in changes) {
            val key = SyncRowKey(change.table, change.id)
            for ((field, sent) in change.clocks) if (rows[key]?.clocks?.get(field) == sent) dirty[key]?.remove(field)
        }
    }

    override fun noteHeld(held: Map<SyncRowKey, Map<String, HybridLogicalClock>>) {
        for ((key, clocks) in held) for ((field, clock) in clocks) {
            if (rows[key]?.clocks?.get(field)?.let { it <= clock } == true) dirty[key]?.remove(field)
        }
    }

    override fun takeBackup(reason: String) { automaticBackups += reason }

    override fun restampAll(newClock: () -> HybridLogicalClock) {
        for ((key, row) in rows.toMap()) {
            rows[key] = row.copy(clocks = row.values.keys.associateWith { newClock() })
            dirty[key] = row.values.keys.toMutableSet()
        }
        pullToken = null
    }

    override var knownGeneration: String? = null
    override val isNewToPlace get() = !firstPullDone && pullToken == null
    override var freshUploadPending = false
        private set
    override var freshWipePending = false
        private set
    override var joinChoice: SyncJoinChoice? = null
        private set
    override fun setJoinChoice(choice: SyncJoinChoice?) { joinChoice = choice }
    /** Off for the merge tests: two devices with data join without the question. */
    var asksToJoin = false
    override val hasOwnData get() = asksToJoin && rows.any { (key, row) -> key.table == "transactions" && !row.isDeleted }

    fun forgetPlace() {
        pullToken = null
        firstPullDone = false
        for ((key, row) in rows) dirty[key] = row.values.keys.toMutableSet()
    }

    override fun beginFresh(generation: String) {
        forgetPlace()
        knownGeneration = generation
        freshUploadPending = true
        freshWipePending = true
    }

    override fun freshWipeDone() { freshWipePending = false }
    override fun freshUploadDone() { freshUploadPending = false }

    override fun dropLocalDataForCloud(generation: String?): Set<SyncRowKey> {
        val gone = rows.keys.toSet()
        rows.clear()
        dirty.clear()
        forgetPlace()
        joinChoice = SyncJoinChoice.Done
        if (generation != null) {
            knownGeneration = generation
            freshUploadPending = false
            freshWipePending = false
        }
        return gone
    }
}

/**
 * A cloud that keeps one record per row and overwrites field by field in arrival order, with no
 * clock check: the worst case for both iCloud and Google Drive.
 */
class FakeSyncCloud : SyncCloud {
    var marker: String? = null
    val rows = mutableMapOf<SyncRowKey, Pair<SyncRowState, Int>>()
    var seq = 0
        private set
    val writesBy = mutableMapOf<String, Int>()

    override fun accountMarker() = marker
    override fun claim(account: String) { marker = account }

    fun put(key: SyncRowKey, row: SyncRowState) {
        seq += 1
        rows[key] = row to seq
    }

    override fun push(changes: List<SyncChange>, device: String) {
        for (change in changes) {
            val key = SyncRowKey(change.table, change.id)
            val row = rows[key]?.first ?: SyncRowState()
            put(key, SyncRowState(row.values + change.values, row.clocks + change.clocks))
            writesBy[device] = (writesBy[device] ?: 0) + 1
        }
    }

    override fun pull(after: String?, limit: Int): SyncPullPage {
        val from = after?.toIntOrNull() ?: 0
        val newer = rows.entries.filter { it.value.second > from }.sortedBy { it.value.second }
        val page = newer.take(limit)
        return SyncPullPage(
            page.map { (key, entry) -> SyncChange(key.table, key.id, entry.first.values, entry.first.clocks) },
            (page.lastOrNull()?.value?.second ?: from).toString(),
            newer.size > limit,
        )
    }
}

// ---- Runner ---------------------------------------------------------------------------------------

class SyncFixtureRunner(private val json: Map<String, Any?>) {
    companion object {
        const val START_MILLIS = 1_765_300_000_000L
        const val SHARED_DEVICE = "0000000c"

        fun caseFiles(): List<File> {
            var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
            while (dir != null && !File(dir, "sync-fixtures/cases").isDirectory) dir = dir.parentFile
            val cases = File(requireNotNull(dir) { "sync-fixtures not found" }, "sync-fixtures/cases")
            return cases.listFiles { f -> f.extension == "json" }!!.sortedBy { it.name }
        }
    }

    inner class Device(val name: String, val id: String, var store: InMemorySyncStore) {
        var offset = 0L
        val clock = HybridLogicalClockGenerator(id) { now + offset }
        lateinit var session: SyncSession
        val sideJobs = mutableSetOf<String>()
        var pulledRows = 0
        var pulledPages = 0
        val namedBackups = mutableMapOf<String, Map<SyncRowKey, SyncRowState>>()
    }

    private val label = json["case"] as? String ?: "?"
    private var now = START_MILLIS
    private val cloud = FakeSyncCloud()
    private val devices = mutableMapOf<String, Device>()
    private val failures = mutableListOf<String>()
    private var pageSize = 500
    private var pushBatchSize = 100

    /** Runs the case. Returns one line per failed check (empty = passed). */
    fun run(): List<String> {
        val settings = json["settings"].obj()
        pageSize = settings["pageSize"].int() ?: 500
        pushBatchSize = settings["pushBatchSize"].int() ?: 100
        cloud.marker = json["cloudAccount"] as? String

        val shared = json["shared"].list().map { parseRow(it.obj()) }
        val sharedClock = HybridLogicalClock(START_MILLIS, 0, SHARED_DEVICE)
        for ((key, values) in shared) cloud.put(key, SyncRowState(values, values.mapValues { sharedClock }))

        val specs = json["devices"].obj()
        for (name in specs.keys.sorted()) {
            val spec = specs[name].obj()
            val synced = spec["synced"] as? Boolean ?: false
            val id = "0000000" + name.lowercase(Locale.ROOT)
            val store = InMemorySyncStore(spec["account"] as? String ?: "acct-x", synced, if (synced) cloud.seq.toString() else null)
            val device = Device(name, id, store)
            if (synced) for ((key, values) in shared) store.rows[key] = SyncRowState(values, values.mapValues { sharedClock })
            for ((key, values) in spec["rows"].list().map { parseRow(it.obj()) }) store.write(key, values, device.clock.next())
            devices[name] = device
            makeSession(device)
        }

        json["steps"].list().forEachIndexed { index, step ->
            now += 1000
            perform(step.obj(), index)
        }
        check(json["expect"].list(), "end")
        return failures
    }

    private fun makeSession(device: Device) {
        device.session = SyncSession(device.store, cloud, device.clock, pageSize, pushBatchSize) { keys ->
            device.sideJobs += keys.map { it.id }
        }
    }

    private fun perform(step: Map<String, Any?>, index: Int) {
        val op = step["op"] as? String ?: ""
        val device = (step["on"] as? String)?.let { devices[it] }
        val table = step["t"] as? String ?: ""
        val key = SyncRowKey(table, step["id"] as? String ?: "")
        val at = "step ${index + 1} ($op)"

        when (op) {
            "edit" -> device!!.store.write(key, values(step["set"]), device.clock.next())
            "insert" -> device!!.store.write(key, values(step["v"]), device.clock.next())
            "generate" -> if (device!!.store.firstPullDone) device.store.write(key, values(step["v"]), device.clock.next())
            "delete", "undelete" -> device!!.store.write(key, mapOf(SYNC_DELETED_FIELD to SyncValue.Bool(op == "delete")), device.clock.next())
            "seed", "editMany", "deleteMany" -> {
                val prefix = step["prefix"] as? String ?: "S"
                for (n in 1..(step["count"].int() ?: 0)) {
                    val rowKey = SyncRowKey(table, prefix + String.format(Locale.ROOT, "%04d", n))
                    val v = when (op) {
                        "seed" -> mapOf("title" to SyncValue.Text("Seed $n"), "amount" to SyncValue.Int(n.toLong()))
                        "editMany" -> values(step["set"])
                        else -> mapOf(SYNC_DELETED_FIELD to SyncValue.Bool(true))
                    }
                    device!!.store.write(rowKey, v, device.clock.next())
                }
            }
            "dedupe" -> {
                val ids = step["ids"].list().map { it as String }.sorted()
                val clock = device!!.clock.next()
                for (id in ids.drop(1)) device.store.write(SyncRowKey(table, id), mapOf(SYNC_DELETED_FIELD to SyncValue.Bool(true)), clock)
            }
            "sync" -> {
                val report = device!!.session.run(
                    SyncRunOptions(
                        confirmDeletes = step["confirmDeletes"] as? Boolean ?: false,
                        stopAfterPages = step["stopAfterPages"].int(),
                        stopAfterPushBatches = step["stopAfterPushBatches"].int(),
                    )
                )
                device.pulledRows += report.pulledChanges
                device.pulledPages += report.pulledPages
                val expected = step["result"] as? String ?: "ok"
                if (report.status.wire != expected) failures += "$label $at on ${device.name}: status ${report.status.wire}, expected $expected"
            }
            "clockOffset" -> device!!.offset = step["ms"].int()?.toLong() ?: 0L
            "backup" -> device!!.namedBackups[step["name"] as String] = device.store.rows.toMap()
            "restoreAll" -> {
                device!!.store.rows.clear()
                device.store.rows += device.namedBackups[step["name"] as String].orEmpty()
                device.store.dirty.clear()
                device.session.prepareRestoreForAllDevices()
            }
            "switchAccount" -> {
                val store = InMemorySyncStore(step["account"] as String, false, null)
                for ((rowKey, values) in step["rows"].list().map { parseRow(it.obj()) }) store.write(rowKey, values, device!!.clock.next())
                device!!.store = store
                makeSession(device)
            }
            "check" -> check(step["expect"].list(), at)
            else -> failures += "$label $at: unknown op"
        }
    }

    // ---- Checks ----

    private fun check(checks: List<Any?>, at: String) {
        for (item in checks) {
            val check = item.obj()
            val on = check["on"] as? String ?: ""
            fun fail(text: String) { failures += "$label $at on $on: $text" }
            val rows: Map<SyncRowKey, SyncRowState> = when {
                on == "cloud" -> cloud.rows.mapValues { it.value.first }
                devices[on] != null -> devices[on]!!.store.rows
                else -> { fail("unknown place"); continue }
            }
            val table = check["t"] as? String
            val tableRows = rows.filterKeys { it.table == table }

            val id = check["id"] as? String
            if (id != null && table != null) {
                val row = rows[SyncRowKey(table, id)]
                if (row == null) { fail("$id is missing"); continue }
                for ((field, expected) in values(check["v"])) {
                    if (row.values[field] != expected) fail("$id.$field = ${row.values[field]}, expected $expected")
                }
                (check["deleted"] as? Boolean)?.let { if (row.isDeleted != it) fail("$id deleted = ${row.isDeleted}, expected $it") }
                continue
            }
            check["live"].int()?.let { n -> tableRows.values.count { !it.isDeleted }.let { if (it != n) fail("$table live = $it, expected $n") } }
            check["all"].int()?.let { n -> if (tableRows.size != n) fail("$table all = ${tableRows.size}, expected $n") }
            check["deleted"].int()?.let { n -> tableRows.values.count { it.isDeleted }.let { if (it != n) fail("$table deleted = $it, expected $n") } }
            (check["missing"] as? String)?.let { m -> if (tableRows.keys.any { it.id == m }) fail("$m exists, expected missing") }
            check["writesBy"].obj().forEach { (name, expected) ->
                val deviceId = devices[name]?.id ?: name
                val actual = cloud.writesBy[deviceId] ?: 0
                if (actual != expected.int()) fail("writes by $name = $actual, expected $expected")
            }
            val device = devices[on] ?: continue
            check["backups"].int()?.let { if (device.store.automaticBackups.size != it) fail("backups = ${device.store.automaticBackups}, expected $it") }
            (check["firstPullDone"] as? Boolean)?.let { if (device.store.firstPullDone != it) fail("firstPullDone = ${device.store.firstPullDone}") }
            check["sideJobs"].list().map { it as String }.let { if (!device.sideJobs.containsAll(it)) fail("side jobs ${device.sideJobs.sorted()}, expected $it") }
            check["pulledRows"].int()?.let { if (device.pulledRows != it) fail("pulled rows = ${device.pulledRows}, expected $it") }
            check["pulledPages"].int()?.let { if (device.pulledPages != it) fail("pulled pages = ${device.pulledPages}, expected $it") }
        }
    }

    // ---- JSON ----

    private fun parseRow(o: Map<String, Any?>) = SyncRowKey(o["t"] as String, o["id"] as String) to values(o["v"])

    private fun values(any: Any?): Map<String, SyncValue> = any.obj().mapValues { (_, v) ->
        when (v) {
            null -> SyncValue.Null
            is Boolean -> SyncValue.Bool(v)
            is Long -> SyncValue.Int(v)
            is String -> SyncValue.Text(v)
            else -> error("unsupported value $v")
        }
    }
}

@Suppress("UNCHECKED_CAST")
fun Any?.obj(): Map<String, Any?> = this as? Map<String, Any?> ?: emptyMap()

@Suppress("UNCHECKED_CAST")
fun Any?.list(): List<Any?> = this as? List<Any?> ?: emptyList()

fun Any?.int(): Int? = (this as? Long)?.toInt()

/** A small JSON reader for the shared test files: objects, arrays, strings, whole numbers, true/false/null. */
object MiniJson {
    fun parse(text: String): Any? = Reader(text).run { value().also { space(); require(pos == text.length) { "trailing text at $pos" } } }

    private class Reader(val s: String) {
        var pos = 0

        fun space() { while (pos < s.length && s[pos].isWhitespace()) pos++ }

        fun value(): Any? {
            space()
            return when (val c = s[pos]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> str()
                't' -> word("true", true)
                'f' -> word("false", false)
                'n' -> word("null", null)
                else -> if (c == '-' || c.isDigit()) num() else error("bad JSON at $pos")
            }
        }

        fun word(w: String, v: Any?): Any? { require(s.startsWith(w, pos)) { "bad JSON at $pos" }; pos += w.length; return v }

        fun num(): Long {
            val start = pos
            if (s[pos] == '-') pos++
            while (pos < s.length && s[pos].isDigit()) pos++
            require(pos >= s.length || s[pos] !in ".eE") { "only whole numbers are supported (at $pos)" }
            return s.substring(start, pos).toLong()
        }

        fun str(): String {
            pos++
            val out = StringBuilder()
            while (s[pos] != '"') {
                if (s[pos] == '\\') {
                    pos++
                    when (val e = s[pos]) {
                        'n' -> out.append('\n'); 't' -> out.append('\t'); 'r' -> out.append('\r')
                        'b' -> out.append('\b'); 'f' -> out.append('\u000C')
                        'u' -> { out.append(s.substring(pos + 1, pos + 5).toInt(16).toChar()); pos += 4 }
                        else -> out.append(e)
                    }
                } else out.append(s[pos])
                pos++
            }
            pos++
            return out.toString()
        }

        fun obj(): Map<String, Any?> {
            pos++
            val map = LinkedHashMap<String, Any?>()
            space()
            if (s[pos] == '}') { pos++; return map }
            while (true) {
                space(); val k = str(); space()
                require(s[pos] == ':') { "expected : at $pos" }; pos++
                map[k] = value(); space()
                if (s[pos] == ',') { pos++; continue }
                require(s[pos] == '}') { "expected } at $pos" }; pos++
                return map
            }
        }

        fun arr(): List<Any?> {
            pos++
            val list = mutableListOf<Any?>()
            space()
            if (s[pos] == ']') { pos++; return list }
            while (true) {
                list += value(); space()
                if (s[pos] == ',') { pos++; continue }
                require(s[pos] == ']') { "expected ] at $pos" }; pos++
                return list
            }
        }
    }
}
