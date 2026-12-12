package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

/** An in-memory Drive app data folder. `hidden` files exist but the list does not show them yet. */
class FakeDriveFolder : DriveApi {
    val files = mutableListOf<DriveFile>()
    private val contents = mutableMapOf<String, ByteArray>()
    var hidden: Set<String> = emptySet()
    /** The download with this number (1 = the first) fails once, like a dropped connection. */
    var failDownloadNumber: Int? = null
    @Volatile var downloads = 0
        private set

    @Synchronized
    override fun list(properties: Map<String, String>) = files.filter { file ->
        file.id !in hidden && properties.all { (k, v) -> file.appProperties?.get(k) == v }
    }

    @Synchronized
    override fun download(id: String): ByteArray {
        downloads += 1
        if (downloads == failDownloadNumber) throw DriveSyncException("dropped", 503)
        return contents[id] ?: throw DriveSyncException("not found", 404)
    }

    @Synchronized
    override fun create(name: String, properties: Map<String, String>, data: ByteArray): DriveFile {
        val file = DriveFile(UUID.randomUUID().toString(), name, properties)
        files += file
        contents[file.id] = data
        return file
    }

    @Synchronized
    override fun delete(id: String) {
        files.removeAll { it.id == id }
        contents.remove(id)
    }

    fun text(file: DriveFile) = String(contents.getValue(file.id), Charsets.UTF_8)
}

class MemoryDriveSeqStore : DriveSeqStore {
    var next: Int? = null
    override fun load() = next
    override fun save(next: Int) { this.next = next }
}

class MemoryDriveCache : DriveFileCache {
    private val kept = mutableMapOf<String, Triple<String, Int, ByteArray>>()
    val count: Int @Synchronized get() = kept.size

    @Synchronized override fun data(device: String, seq: Int, id: String) = kept[id]?.third
    @Synchronized override fun store(data: ByteArray, device: String, seq: Int, id: String) { kept[id] = Triple(device, seq, data) }
    @Synchronized override fun dropApplied(applied: Map<String, Int>) {
        kept.entries.removeAll { (_, v) -> v.second <= (applied[v.first] ?: 0) }
    }
}

class DriveSyncCloudTest {
    private val account = "sync_${UUID.randomUUID()}"
    private val folder = FakeDriveFolder()
    private var now = 1_765_300_000_000L

    private inner class Device(val id: String, val store: InMemorySyncStore, var cloud: DriveSyncCloud) {
        val clock = HybridLogicalClockGenerator(id) { now }

        fun sync(pageSize: Int = 500, pushBatchSize: Int = 100): SyncRunReport {
            now += 10
            return SyncSession(store, cloud, clock, pageSize, pushBatchSize).run()
        }

        fun add(title: String, amount: Long = 5_000): String {
            now += 1
            val uuid = UUID.randomUUID().toString().uppercase()
            store.write(SyncRowKey("transactions", uuid), mapOf("title" to SyncValue.Text(title), "amount" to SyncValue.Int(amount)), clock.next())
            return uuid
        }

        fun title(uuid: String) = (store.row(SyncRowKey("transactions", uuid))?.values?.get("title") as? SyncValue.Text)?.value
        fun count(prefix: String) = store.rows.values.count { (it.values["title"] as? SyncValue.Text)?.value?.startsWith(prefix) == true }
    }

    private fun device(id: String, cache: DriveFileCache? = null, seqs: DriveSeqStore? = null) =
        Device(id, InMemorySyncStore(account, firstPullDone = false, pullToken = null), DriveSyncCloud(folder, account, id, cache, seqs))

    private fun numbers(device: String) =
        folder.files.filter { it.appProperties?.get("device") == device }.mapNotNull { it.appProperties?.get("seq")?.toInt() }.sorted()

    /** The iPhone's "Start the cloud fresh" file, as iOS writes it: the newest one wins. */
    @Test fun aSpaceGenerationWrittenByTheIphoneIsRead() {
        val cloud = DriveSyncCloud(folder, account, "aaaaaaaa")
        assertEquals(null, cloud.readGeneration())
        fun write(id: String, ready: String, at: String) = folder.create("$account.generation.json", mapOf(
            "space" to account, "kind" to "generation", "generation" to id, "device" to "0b56b135",
            "ready" to ready, "at" to at,
        ), "{}".toByteArray())
        write("g1", "0", "1000")
        write("g2", "1", "2000")
        assertEquals(SyncSpaceGeneration("g2", "0b56b135", true), cloud.readGeneration())
    }

    @Test fun rowsTravelBetweenTwoDevices() {
        val a = device("aaaaaaaa"); val b = device("bbbbbbbb")
        val rent = a.add("Rent", 150_000)
        assertTrue(a.sync().pushedChanges > 0)
        b.sync()
        assertEquals(SyncValue.Int(150_000), b.store.row(SyncRowKey("transactions", rent))?.values?.get("amount"))
        assertEquals(1, folder.files.count { it.appProperties?.get("kind") == "owner" })
        assertTrue(folder.files.filter { it.appProperties?.get("kind") == "changes" }.all { it.appProperties?.get("device") == "aaaaaaaa" })
    }

    @Test fun theFileLinesUseTheWireFormat() {
        // The same line the iOS test `testTheFileLinesUseTheWireFormat` expects, byte for byte.
        val clock = HybridLogicalClock.parse("0001765300000000-0003-a1b2c3d4")!!
        val change = SyncChange("transactions", "U1", mapOf("amount" to SyncValue.Int(5000)), mapOf("amount" to clock), 1)
        val line = String(DriveSyncCloud.encodeLines(listOf(change)), Charsets.UTF_8)
        assertEquals("""{"c":{"amount":"0001765300000000-0003-a1b2c3d4"},"id":"U1","s":1,"t":"transactions","v":{"amount":5000}}""", line)
        assertEquals(listOf(change), DriveSyncCloud.decodeLines(line.toByteArray(), "x"))
    }

    @Test fun textIsEscapedLikeTheIosEncoder() {
        val clock = HybridLogicalClock.parse("0001765300000000-0000-a1b2c3d4")!!
        val change = SyncChange(
            "transactions", "U2",
            mapOf("title" to SyncValue.Text("Café \"A\"/B\n"), "_deleted" to SyncValue.Bool(false), "note" to SyncValue.Null),
            mapOf("title" to clock, "_deleted" to clock, "note" to clock),
        )
        val line = DriveSyncCloud.encodeChange(change)
        assertEquals(
            """{"c":{"_deleted":"0001765300000000-0000-a1b2c3d4","note":"0001765300000000-0000-a1b2c3d4","title":"0001765300000000-0000-a1b2c3d4"},""" +
                """"id":"U2","s":1,"t":"transactions","v":{"_deleted":false,"note":null,"title":"Café \"A\"\/B\n"}}""",
            line,
        )
        assertEquals(change, DriveSyncCloud.decodeChange(line))
    }

    @Test fun fileNamesAndPropertiesMatchIos() {
        val a = device("aaaaaaaa")
        a.add("One")
        a.sync()
        val change = folder.files.first { it.appProperties?.get("kind") == "changes" }
        assertEquals("$account.aaaaaaaa.changes.0000000001.jsonl", change.name)
        assertEquals(mapOf("space" to account, "kind" to "changes", "device" to "aaaaaaaa", "seq" to "1"), change.appProperties)
        val owner = folder.files.first { it.appProperties?.get("kind") == "owner" }
        assertEquals("$account.owner.json", owner.name)
        assertEquals("""{"account":"$account"}""", folder.text(owner))
        assertEquals("""{"aaaaaaaa":1,"bbbbbbbb":12}""", DriveSyncCloud.encodeToken(mapOf("bbbbbbbb" to 12, "aaaaaaaa" to 1)))
    }

    @Test fun editsFromBothDevicesMerge() {
        val a = device("aaaaaaaa"); val b = device("bbbbbbbb")
        val row = a.add("Gym", 9_000)
        a.sync(); b.sync()
        now += 5
        a.store.write(SyncRowKey("transactions", row), mapOf("amount" to SyncValue.Int(9_900)), a.clock.next())
        b.store.write(SyncRowKey("transactions", row), mapOf("title" to SyncValue.Text("Gym plus")), b.clock.next())
        a.sync(); b.sync(); a.sync()
        for (d in listOf(a, b)) {
            assertEquals(SyncValue.Int(9_900), d.store.row(SyncRowKey("transactions", row))?.values?.get("amount"))
            assertEquals("Gym plus", d.title(row))
        }
    }

    @Test fun theUploadingRunTakesItsOwnFilesBack() {
        val a = device("aaaaaaaa")
        a.add("Rent")
        val first = a.sync()
        assertTrue(first.pushedChanges > 0)
        assertEquals(first.pushedChanges, first.ownUploadsReceived)
        val before = folder.downloads
        assertEquals(0, a.sync().pulledChanges)
        assertEquals(before, folder.downloads)
    }

    @Test fun aBigUploadIsSplitIntoNumberedFiles() {
        val a = device("aaaaaaaa")
        repeat(1_100) { a.add("Row $it") }
        a.sync()
        val seqs = numbers("aaaaaaaa")
        assertEquals((1..seqs.size).toList(), seqs)
        assertTrue(seqs.size >= 3)
        val b = device("bbbbbbbb")
        b.sync()
        assertEquals(1_100, b.count("Row "))
    }

    @Test fun aFileTheListDoesNotShowYetIsNotSkipped() {
        val a = device("aaaaaaaa"); val b = device("bbbbbbbb")
        val one = a.add("One"); a.sync()
        val two = a.add("Two"); a.sync()
        val three = a.add("Three"); a.sync()
        folder.hidden = setOf(folder.files.first { it.appProperties?.get("seq") == "2" }.id)
        b.sync()
        assertNotNull(b.title(one))
        assertNull("3 waits for 2", b.title(three))
        folder.hidden = emptySet()
        b.sync()
        assertEquals("Two", b.title(two))
        assertEquals("Three", b.title(three))
    }

    @Test fun manyFilesArriveAcrossPages() {
        val a = device("aaaaaaaa")
        repeat(40) { a.add("Row $it") }
        a.sync(pushBatchSize = 1)
        assertEquals(40, folder.files.count { it.appProperties?.get("kind") == "changes" })
        val b = device("bbbbbbbb")
        val report = b.sync(pageSize = 7)
        assertTrue(report.pulledPages > 1)
        assertEquals(40, b.count("Row "))
        val before = folder.downloads
        b.sync()
        assertEquals(before, folder.downloads)
    }

    @Test fun aStoppedFirstDownloadGoesOnFromTheFilesItHas() {
        val a = device("aaaaaaaa")
        repeat(30) { a.add("Row $it") }
        a.sync(pushBatchSize = 1)
        val cache = MemoryDriveCache()
        val b = device("bbbbbbbb", cache)
        val start = folder.downloads
        folder.failDownloadNumber = start + 20
        runCatching { b.sync() }.also { assertTrue(it.isFailure) }
        assertEquals(0, b.count("Row "))
        val gotFirstTime = cache.count
        assertTrue(gotFirstTime > 0)
        folder.failDownloadNumber = null
        val retry = folder.downloads
        b.sync()
        assertEquals(30 - gotFirstTime, folder.downloads - retry)
        assertEquals(30, b.count("Row "))
        b.sync()
        assertEquals(0, cache.count)
    }

    @Test fun pagesStopAtTheLimitWithParallelDownloads() {
        val a = device("aaaaaaaa")
        repeat(20) { a.add("Row $it") }
        a.sync(pushBatchSize = 1)
        val b = device("bbbbbbbb")
        val first = b.cloud.pull(null, 4)
        assertEquals(4, first.changes.size)
        assertTrue(first.hasMore)
        val second = b.cloud.pull(first.nextToken, 4)
        assertTrue(second.changes.map { it.id }.intersect(first.changes.map { it.id }.toSet()).isEmpty())
    }

    @Test fun aNumberIsNotTakenTwiceWhenTheListLags() {
        val seqs = MemoryDriveSeqStore()
        val a = device("aaaaaaaa", seqs = seqs)
        a.add("One"); a.sync()
        a.add("Two"); a.sync()
        assertEquals(listOf(1, 2), numbers("aaaaaaaa"))
        folder.hidden = setOf(folder.files.first { it.appProperties?.get("seq") == "2" }.id)
        a.cloud = DriveSyncCloud(folder, account, "aaaaaaaa", seqStore = seqs)
        a.add("Three"); a.sync()
        folder.hidden = emptySet()
        assertEquals(listOf(1, 2, 3), numbers("aaaaaaaa"))
    }

    @Test fun twoFilesWithTheSameNumberAreBothRead() {
        val a = device("aaaaaaaa"); val b = device("bbbbbbbb")
        val one = a.add("One"); a.sync()
        val two = a.add("Two"); a.sync()
        folder.hidden = setOf(folder.files.first { it.appProperties?.get("seq") == "2" }.id)
        a.cloud = DriveSyncCloud(folder, account, "aaaaaaaa")
        val three = a.add("Three"); a.sync()
        folder.hidden = emptySet()
        assertEquals(listOf(1, 2, 2), numbers("aaaaaaaa"))
        b.sync()
        assertEquals("One", b.title(one)); assertEquals("Two", b.title(two)); assertEquals("Three", b.title(three))
    }

    @Test fun deletingTheSpaceStartsAtFileOne() {
        val seqs = MemoryDriveSeqStore()
        val a = device("aaaaaaaa", seqs = seqs)
        a.add("One"); a.sync()
        a.add("Two"); a.sync()
        a.cloud.deleteSpace()
        a.add("Three"); a.sync()
        assertEquals(1, numbers("aaaaaaaa").first())
    }

    @Test fun anotherAccountsSpaceIsNeverRead() {
        val a = device("aaaaaaaa")
        a.add("Mine"); a.sync()
        val stranger = Device("cccccccc", InMemorySyncStore("someone-else", false, null), DriveSyncCloud(folder, account, "cccccccc"))
        assertEquals(SyncRunStatus.AccountMismatch, stranger.sync().status)
        assertTrue(stranger.store.rows.isEmpty())
    }

    @Test fun jsonReadsWhatItWrites() {
        val value = mapOf("a" to listOf(1L, "x", true, null), "b" to mapOf("ü" to "\u0001"))
        val text = SyncJson.write(value)
        assertEquals("""{"a":[1,"x",true,null],"b":{"ü":"\u0001"}}""", text)
        assertEquals(value, SyncJson.parse(text))
        assertArrayEquals(text.toByteArray(), SyncJson.write(SyncJson.parse(text)).toByteArray())
    }
}
