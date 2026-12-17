package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Twin of the iOS `GroupStackedAlertTests` (2026-12-17, approved by Arthur): many changes by one
 * person make ONE stacked alert. Builder, edit time, box size and old/new box compatibility.
 */
class GroupStackedAlertTest {
    private val maker = "uid-arthur"
    private val me = "uid-julia"
    private val t0 = 1_797_000_000L
    private val pt = GroupActivityText.ptBR
    private val en = GroupActivityText.en

    private val group: FamilyGroup
        get() {
            val base = FamilyGroup(id = "g-rios", name = "Rios Family", ownerUid = me, ownerName = "Julia")
            return base.copy(members = base.members + GroupMember.create(maker, "Arthur"))
        }

    /** Java puts a no-break space in "R$ 28,90"; the design's lines use a plain one. */
    private fun plain(text: String) = text.replace(' ', ' ').replace(' ', ' ')

    private fun clocks(values: Map<String, SyncValue>, time: Long) =
        values.mapValues { HybridLogicalClock(time * 1000, 0, "0000000b") }

    private data class Change(val id: String, val before: Map<String, SyncValue>?, val after: Map<String, SyncValue>?, val time: Long)

    private fun run(changes: List<Change>): GroupRunChanges {
        val keys = changes.map { SyncRowKey("transactions", it.id) }
        return GroupRunChanges(
            groupId = "g-rios", account = me, changed = keys.toSet(), makers = keys.associateWith { maker }, wasFirstPull = false,
            before = changes.associate { c -> SyncRowKey("transactions", c.id) to c.before?.let { SyncRowState(it, clocks(it, c.time - 600)) } },
            after = changes.associate { c ->
                val now = c.after ?: ((c.before ?: emptyMap()) + (SYNC_DELETED_FIELD to SyncValue.Bool(true)))
                SyncRowKey("transactions", c.id) to SyncRowState(now, clocks(now, c.time))
            },
        )
    }

    private fun row(title: String, amount: Long, parent: String? = null): Map<String, SyncValue> = buildMap {
        put("title", SyncValue.Text(title)); put("amount", SyncValue.Int(amount))
        if (parent != null) put("parent_transaction_uuid", SyncValue.Text(parent))
    }

    /** 28 BTG transfers, Uber and Farmácia deleted; Netflix and 12 months of Chargeblast edited: 32 things. */
    private val workedExample: GroupRunChanges
        get() = run(
            (1..28).map { Change("btg-$it", row("To BTG Internacional", 10_010), null, t0) } +
                Change("netflix", row("Netflix", 2_590), row("Netflix", 2_890), t0 - 60) +
                Change("uber", row("Uber", 3_210), null, t0 - 120) +
                Change("farmacia", row("Farmácia", 5_400), null, t0 - 180) +
                (1..12).map { Change("cb-$it", row("Chargeblast", 9_900, "cb"), row("Chargeblast", 12_900, "cb"), t0 - 240) },
        )

    @Test fun theWorkedExampleInPortuguese() {
        val notice = GroupActivityNotifier.notices(workedExample, group, pt).single()
        assertEquals(
            listOf(
                "Arthur fez 32 alterações",
                "30 apagadas · 2 editadas",
                "To BTG Internacional ×28 · Netflix, R$ 28,90 · Uber, R$ 32,10 · e mais 2",
            ),
            (listOf(notice.headline ?: "") + notice.stack).map(::plain),
        )
        assertEquals("Rios Family", notice.groupName)
        assertEquals("Arthur fez 32 alterações em Rios Family", notice.body)
        assertEquals(t0, notice.time)
        assertEquals(
            listOf(
                GroupNoticeLine("h", "APAGADAS (30)"),
                GroupNoticeLine("d", "To BTG Internacional ×28, R$ 2.802,80"),
                GroupNoticeLine("d", "Uber, R$ 32,10"),
                GroupNoticeLine("d", "Farmácia, R$ 54,00"),
                GroupNoticeLine("h", "EDITADAS (2)"),
                GroupNoticeLine("e", "Netflix, R$ 28,90", "transactions|netflix"),
                GroupNoticeLine("e", "Chargeblast (recorrência, 12 meses), R$ 129,00", "transactions|cb-1"),
            ),
            notice.details.map { it.copy(x = plain(it.x)) },
        )
        val (title, body) = notice.content("n1", emptyList()).shown(null)
        assertEquals("Rios Family", title)
        assertEquals(3, body.lines().size)
    }

    @Test fun theWorkedExampleInEnglish() {
        // The design's English amounts ("R$ 28.90"): English words, a Brazilian-real format with a space.
        val enDesign = GroupActivityText.forLanguage("en", Locale.US)
        val notice = GroupActivityNotifier.notices(workedExample, group, enDesign).single()
        fun design(text: String) = text.replace("R$", "R$ ").replace("R$  ", "R$ ")
        assertEquals(
            listOf(
                "Arthur made 32 changes",
                "30 deleted · 2 edited",
                "To BTG Internacional ×28 · Netflix, R$ 28.90 · Uber, R$ 32.10 · and 2 more",
            ),
            (listOf(notice.headline ?: "") + notice.stack).map { design(plain(it)) },
        )
        assertEquals(listOf("DELETED (30)", "EDITED (2)"), notice.details.filter { it.isHeader }.map { it.x })
    }

    @Test fun countsComeDeletedEditedAddedWithNoZeroKindAndNoAndZeroMore() {
        val notice = GroupActivityNotifier.notices(run(listOf(
            Change("x1", row("Gym", 9_000), null, t0),
            Change("x2", null, row("Rent", 100_000), t0 - 10),
            Change("x3", null, row("Water", 8_000), t0 - 20),
        )), group, en).single()
        assertEquals("1 deleted · 2 added", notice.stack[0])
        assertFalse(notice.stack[1].contains("more"))
        assertEquals(listOf("DELETED (1)", "ADDED (2)"), notice.details.filter { it.isHeader }.map { it.x })
        assertNull("a deleted line opens nothing", notice.details.first { it.k == "d" }.r)
    }

    @Test fun oneThingKeepsTodaysSentence() {
        val notice = GroupActivityNotifier.notices(run(listOf(Change("x1", null, row("Rent", 100_000), t0))), group, en).single()
        assertEquals("Arthur added Rent, ${en.money(100_000, "BRL")} in Rios Family", notice.body)
        assertNull(notice.headline)
        assertTrue(notice.details.isEmpty())
        assertEquals(t0, notice.time)
        assertEquals("" to notice.body + " (yesterday, 10:04 PM)", notice.content("n", emptyList()).shown("(yesterday, 10:04 PM)"))
    }

    @Test fun overTwentyOfAKindEndWithAndMore() {
        val notice = GroupActivityNotifier.notices(run((1..25).map { Change("r$it", row("Row $it", 1_000L + it), null, t0 - it) }), group, pt).single()
        assertEquals(22, notice.details.size)
        assertEquals(GroupNoticeLine("d", "e mais 5"), notice.details.last())
        assertEquals("Row 1, R$ 10,01", plain(notice.details[1].x))
        assertEquals("Row 1, R$ 10,01 · Row 2, R$ 10,02 · Row 3, R$ 10,03 · e mais 22", plain(notice.stack[1]))
    }

    // ---- Edit time

    private val zone = ZoneId.of("America/Sao_Paulo")
    private fun at(day: Int, hour: Int, minute: Int) = LocalDateTime.of(2026, 12, day, hour, minute).atZone(zone).toEpochSecond()

    @Test fun lineOneSaysWhenAnOldChangeWasMade() {
        val now = at(14, 12, 0)
        assertEquals("(hoje, 09:15)", GroupNoticeTime.suffix(at(14, 9, 15), now, zone, pt))
        assertEquals("(today, 9:15 AM)", GroupNoticeTime.suffix(at(14, 9, 15), now, zone, en))
        assertEquals("(ontem, 22:04)", GroupNoticeTime.suffix(at(13, 22, 4), now, zone, pt))
        assertEquals("(yesterday, 10:04 PM)", GroupNoticeTime.suffix(at(13, 22, 4), now, zone, en))
        assertEquals("(12/12, 22:04)", GroupNoticeTime.suffix(at(12, 22, 4), now, zone, pt))
        assertEquals("(Dec 12, 10:04 PM)", GroupNoticeTime.suffix(at(12, 22, 4), now, zone, en))
        assertNull("under an hour", GroupNoticeTime.suffix(at(14, 11, 1), now, zone, en))
        assertNull("an older box has no time", GroupNoticeTime.suffix(null, now, zone, en))
        assertFalse(GroupNoticeTime.isStale(now - (6.9 * 86_400).toLong(), now))
        assertTrue(GroupNoticeTime.isStale(now - (7.1 * 86_400).toLong(), now))
        assertFalse(GroupNoticeTime.isStale(null, now))
    }

    private val key = ByteArray(32) { 3 }

    @Test fun aReceivedStackedAlertShowsTheTimeAndIsListedByIt() {
        val notice = GroupActivityNotifier.notices(workedExample, group, pt).single()
        val box = GroupNoticeBox.seal(notice.content("N1", emptyList()), key)
        var saved: String? = null
        val shown = ShownNotices({ saved }, { saved = it })
        val dayLater = t0 + 86_400
        val result = GroupNoticeIncoming.classify(mapOf("type" to "group-notice", "nb" to box), listOf(key), shown, dayLater, pt, zone)
            as IncomingNotice.Show
        assertEquals("Rios Family", result.title)
        assertTrue(result.body, result.body.lines()[0].startsWith("Arthur fez 32 alterações (ontem, "))
        assertFalse(result.listOnly)
        assertEquals(t0, result.time)
        val (title, body) = result.listEntry
        assertEquals("Arthur fez 32 alterações em Rios Family", title)
        assertEquals("30 apagadas · 2 editadas", plain(body.lines()[0]))
        assertEquals("APAGADAS (30)", body.lines()[1])

        // Over a week old: no phone alert, only the list.
        var saved2: String? = null
        val late = GroupNoticeIncoming.classify(mapOf("type" to "group-notice", "nb" to GroupNoticeBox.seal(notice.content("N2", emptyList()), key)),
            listOf(key), ShownNotices({ saved2 }, { saved2 = it }), t0 + 8 * 86_400, pt, zone) as IncomingNotice.Show
        assertTrue(late.listOnly)
    }

    // ---- Box size and compatibility

    private fun assertFits(things: Int) {
        val changes = (1..things).map { n ->
            if (n % 3 == 0) Change("row-$n-${java.util.UUID.randomUUID()}", row("Some longer title number $n", 12_345L + n),
                row("Some longer title number $n", 22_345L + n), t0 - n)
            else Change("row-$n-${java.util.UUID.randomUUID()}", row("Payment to somebody $n", 1_000L + n), null, t0 - n)
        }
        val run = run(changes)
        val notice = GroupActivityNotifier.notices(run, group, pt).single()
        val full = notice.content(java.util.UUID.randomUUID().toString(), run.changed.map { "${it.table}|${it.id}" }.sorted())
        assertTrue("too big as is", SyncJson.write(full.toMap()).toByteArray().size > GroupNoticeBox.PADDED_SIZE)
        val opened = GroupNoticeBox.open(GroupNoticeBox.seal(full, key), key)
        assertEquals(full.b, opened.b)
        assertEquals("line 1 whole", full.w, opened.w)
        assertEquals("counts and examples whole", full.d, opened.d)
        assertEquals("Rios Family", opened.n)
        assertEquals(t0 - 1, opened.t)
        assertEquals(3, opened.shown(null).second.lines().size)
        val kept = opened.e ?: emptyList()
        assertEquals("the sublist is cut from the end", full.e!!.take(kept.size), kept)
        assertNotEquals("no header left alone", true, kept.lastOrNull()?.isHeader)
        assertTrue(full.d[0], full.d[0].startsWith("${things - things / 3} apagadas"))
    }

    @Test fun sixtyNineChangesFitTheBox() = assertFits(69)

    @Test fun fiveHundredChangesFitTheBox() = assertFits(500)

    @Test fun oldAndNewBuildsOpenEachOthersBoxes() {
        // A box from an older maker (no t, n, w, e) opens and shows as before.
        val oldJson = """{"v":1,"g":"G1","id":"n2","b":"Ana made 2 changes in Casa","d":["Ana added Gym","Ana deleted Rent"],"r":[]}"""
        val old = GroupNoticeContent.fromMap(SyncJson.parse(oldJson) as Map<*, *>)
        assertNull(old.t)
        assertNull(old.w)
        assertNull(old.e)
        assertEquals("Ana made 2 changes in Casa" to "Ana added Gym\nAna deleted Rent", old.shown(null))

        // A new box keeps the old fields as they were, so an older build (which skips keys it does
        // not know) shows the summary over the counts and the examples.
        val stacked = GroupNoticeContent(
            g = "G1", id = "n1", b = "Ana made 32 changes in Casa", d = listOf("30 deleted · 2 edited", "Gym, R$ 90.00 · and 31 more"),
            r = listOf("transactions|t1"), t = 1_797_000_000L, n = "Casa", w = "Ana made 32 changes",
            e = listOf(GroupNoticeLine("h", "DELETED (30)"), GroupNoticeLine("e", "Gym, R$ 90.00", "transactions|t1")),
        )
        @Suppress("UNCHECKED_CAST")
        val map = SyncJson.parse(SyncJson.write(stacked.toMap())) as Map<String, Any?>
        assertEquals(stacked.b, map["b"])
        assertEquals(stacked.d, map["d"])
        assertEquals(stacked, GroupNoticeBox.open(GroupNoticeBox.seal(stacked, key), key))
        assertEquals("Casa" to "Ana made 32 changes (today, 9:15 AM)\n30 deleted · 2 edited\nGym, R$ 90.00 · and 31 more",
            stacked.shown("(today, 9:15 AM)"))
        // Null fields stay out of the JSON.
        val single = SyncJson.write(GroupNoticeContent(g = "G", id = "1", b = "x").toMap())
        listOf("\"t\"", "\"n\"", "\"w\"", "\"e\"").forEach { assertFalse(it, single.contains(it)) }
    }
}
