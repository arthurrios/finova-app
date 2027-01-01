package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File
import java.time.YearMonth
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Base64

/**
 * The made-up sample that the website is built against (`docs/samples/group-part-in-drive.json`, format:
 * docs/sync-wire-format.md, "A limited person's part in Google Drive"). `NITUVA_WRITE_SAMPLES=1` writes it again.
 */
class FamilyPartSampleTest {
    private val sample = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "docs/samples/group-part-in-drive.json") }
        .first { it.parentFile.isDirectory }

    private val group = "22222222-3333-4444-8555-666666666666"
    private val dad = "uid-dad"
    private val ana = "uid-ana"
    private val key = ByteArray(32) { (it + 64).toByte() }

    private fun clock(millis: Long, device: String) = HybridLogicalClock.parse("%016d-0000-%s".format(1798800000000 + millis, device))!!

    private fun row(table: String, id: String, at: Long, device: String, vararg values: Pair<String, SyncValue>) =
        SyncRowKey(table, id) to SyncRowState(values.toMap(), values.associate { it.first to clock(at, device) })

    private fun expense(id: String, title: String, category: String, amount: Long, maker: String, at: Long, device: String) = row(
        "transactions", id, at, device, "title" to SyncValue.Text(title), "category" to SyncValue.Text(category), "type" to SyncValue.Text("expense"),
        "amount" to SyncValue.Int(amount), "date" to SyncValue.Int(1799236800), "budget_month_date" to SyncValue.Int(202701),
        GroupWire.CREATED_BY to SyncValue.Text(maker), SYNC_DELETED_FIELD to SyncValue.Bool(false),
    )

    private val access = FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.OwnLimit(20000), "groceries").withShare(FamilyShare.Progress, "transportation")
    private val person = FamilyPerson(ana, "", access = access)
    private val invite = DriveGroupInvite(group, "slots:PARTFOLDER,PARTSLOT1,PARTSLOT2", "1001", 0, key, "Sample family", "Dad")

    private fun write() {
        fun entry(id: String, title: String, category: String, amount: Long, maker: String) =
            FamilyEntry(id, title, category, amount, authorId = maker, date = LocalDate.of(2027, 1, 6))
        val ledger = FamilyLedger(
            balance = 500000, forecast = 400000,
            allocations = listOf(FamilyAllocation("groceries", "", 80000), FamilyAllocation("transportation", "", 40000), FamilyAllocation("housing", "", 200000)),
            entries = listOf(entry("P-1", "Snacks", "groceries", 1500, ana), entry("X-1", "Gas", "transportation", 10000, dad)),
        )
        val view = FamilyPartView.make(person, mapOf("2027-01" to ledger)).text(ZoneOffset.UTC)
        fun copy(rows: List<Pair<SyncRowKey, SyncRowState>>, at: Long) = FamilyPartCopy.write(
            rows.toMap(), group, key, 0, FamilyPartCopy.digest(rows.toMap()), FamilyPartCopy.hash(view), clock(at, "0000aaaa"), 1798800000000 + at,
        )
        val base = listOf(
            row("groups", group, 10, "0000aaaa", "name" to SyncValue.Text("Sample family"), "currency" to SyncValue.Text("BRL"), "owner_uid" to SyncValue.Text(dad),
                GroupWire.PART_VIEW to SyncValue.Text(view)),
            row("group_members", GroupWire.memberRowUuid(group, dad), 10, "0000aaaa", "uid" to SyncValue.Text(dad), "display_name" to SyncValue.Text("Dad")),
            row("group_members", GroupWire.memberRowUuid(group, ana), 10, "0000aaaa", "uid" to SyncValue.Text(ana), "display_name" to SyncValue.Text("Ana"),
                GroupWire.ACCESS to SyncValue.Text(access.text), GroupWire.PLACE to SyncValue.Text(FamilyPlace(FamilyParts.zoneName(group, ana), invite.url).text)),
        )
        val old = copy(base + expense("X-9", "Shown once, hidden now", "housing", 7000, dad, 20, "0000aaaa"), 1000)
        val newest = copy(base + expense("P-1", "Snacks", "groceries", 1500, ana, 3000, "0000bbbb"), 5000)
        val space = DriveGroupCloud.space(group)
        // Ana's phone: an expense the owner's copy has, and one it does not have yet.
        val mine = listOf(
            expense("P-1", "Snacks", "groceries", 1500, ana, 3000, "0000bbbb"), expense("P-2", "Bus", "transportation", 500, ana, 6000, "0000bbbb"),
            // Not hers and not in the newest copy: a row her phone once had. It does not count.
            expense("X-9", "Shown once, hidden now", "housing", 7000, dad, 20, "0000aaaa"),
        ).map { (k, r) -> SyncChange(k.table, k.id, r.values, r.clocks) }
        val hers = DriveSlotContent(listOf(DriveSlotEntry(
            "e-ana-1", "$space.0000bbbb.changes.0000000001.jsonl", mapOf("space" to space, "kind" to "changes", "device" to "0000bbbb", "seq" to "1"),
            GroupDriveCrypto.seal(GroupDrivePacking.pack(DriveSyncCloud.encodeLines(mine)), key, 0, group),
        )))
        fun slot(id: String, who: String, content: DriveSlotContent) = linkedMapOf(
            "id" to id, "appProperties" to mapOf("person" to who), "lastWriter" to who, "content" to SyncJson.parse(String(content.encoded())),
        )
        sample.writeText(SyncJson.write(linkedMapOf(
            "note" to "Made-up part of a made-up group for tests. Keys and data are not real.",
            "me" to ana,
            "record" to linkedMapOf(
                "v" to 1L, "group" to group, "name" to "Sample family", "place" to invite.folderId, "owner" to "1001",
                "keys" to mapOf("0" to Base64.getEncoder().encodeToString(key)), "current" to 0L,
            ),
            "slots" to listOf(slot("PARTSLOT1", "1001", newest.copy(entries = old.entries + newest.entries)), slot("PARTSLOT2", "1002", hers)),
            "expected" to linkedMapOf(
                "transactions" to mapOf("P-1" to mapOf("title" to "Snacks", "amount" to 1500L), "P-2" to mapOf("title" to "Bus", "amount" to 500L)),
                "view" to mapOf("2027-01" to mapOf(
                    "limits" to listOf(mapOf("key" to "groceries", "limit" to 20000L, "used" to 1500L)), "progress" to listOf(mapOf("key" to "transportation", "percent" to 30L)),
                )),
            ),
        )) + "\n")
    }

    @Test fun theSampleReadsAsExpected() {
        if (System.getenv("NITUVA_WRITE_SAMPLES") == "1") write()
        @Suppress("UNCHECKED_CAST") val all = SyncJson.parse(sample.readText()) as Map<String, Any?>
        fun Any?.map() = this as Map<*, *>
        val keys = all["record"].map()["keys"].map().entries.associate { (it.key as String).toInt() to Base64.getDecoder().decode(it.value as String) }
        val (owner, hers) = (all["slots"] as List<*>).map { DriveSlotContent.decode(SyncJson.write(it.map()["content"]).toByteArray(), "sample") }
        val rows = FamilyPartCopy.rows(owner, group, keys)!!.toMutableMap()
        for (entry in hers.entries) for (change in DriveSyncCloud.decodeLines(GroupDrivePacking.unpack(GroupDriveCrypto.open(entry.data, keys, group)), entry.name)) {
            if (change.values[GroupWire.CREATED_BY] != SyncValue.Text(ana)) continue
            SyncRowKey(change.table, change.id).let { rows[it] = FamilyParts.merged(rows[it], change) }
        }
        val transactions = rows.filterKeys { it.table == "transactions" }
        assertEquals(
            all["expected"].map()["transactions"].map(),
            transactions.entries.associate { (k, r) -> k.id to mapOf("title" to (r.values["title"] as SyncValue.Text).value, "amount" to (r.values["amount"] as SyncValue.Int).value) },
        )
        val entries = transactions.map { (k, r) ->
            fun text(name: String) = (r.values[name] as SyncValue.Text).value
            FamilyEntry(k.id, text("title"), text("category"), (r.values["amount"] as SyncValue.Int).value, authorId = text(GroupWire.CREATED_BY), date = LocalDate.of(2027, 1, 6))
        }
        val text = (rows[SyncRowKey("groups", group)]!!.values[GroupWire.PART_VIEW] as SyncValue.Text).value
        val view = FamilyPartView.read(text, ZoneOffset.UTC).view(YearMonth.of(2027, 1), person, entries) { it }
        val expected = all["expected"].map()["view"].map()["2027-01"].map()
        assertEquals(expected["limits"], view.limits.map { mapOf("key" to it.key, "limit" to it.limit, "used" to it.used) })
        assertEquals(expected["progress"], view.progress.map { mapOf("key" to it.key, "percent" to it.percent.toLong()) })
    }
}
