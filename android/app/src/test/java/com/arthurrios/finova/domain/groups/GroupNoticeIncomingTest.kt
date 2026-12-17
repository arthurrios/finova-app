package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.Base64

/** Plan step 7c: what a received group alert shows (twin of the iOS notice extension rules). */
class GroupNoticeIncomingTest {
    private var saved: String? = null
    private val shown = ShownNotices({ saved }, { saved = it })
    private val now = 1_766_000_000L
    private val key = ByteArray(32) { 3 }
    private val otherKey = ByteArray(32) { 4 }

    private fun box(content: GroupNoticeContent, with: ByteArray = key) = GroupNoticeBox.seal(content, with)
    private fun notice(box: String) = mapOf("type" to "group-notice", "nb" to box)

    @Test fun oneChangeShowsItsSentenceUnderTheAppName() {
        val content = GroupNoticeContent(g = "G1", id = "N1", b = "Ana added Groceries, R$ 50.00 in Casa", r = listOf("transactions|T1"))
        val shownNotice = GroupNoticeIncoming.classify(notice(box(content)), listOf(otherKey, key), shown, now) as IncomingNotice.Show
        assertEquals("", shownNotice.title)
        assertEquals("Ana added Groceries, R$ 50.00 in Casa", shownNotice.body)
        assertEquals("G1", shownNotice.groupId)
        assertEquals(setOf("transactions|T1"), shown.shownRows(now))
    }

    @Test fun aBoxSealedOnTheIphoneShowsTheSummaryAndEachLine() {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null && !File(dir, "sync-fixtures").isDirectory) dir = dir.parentFile
        @Suppress("UNCHECKED_CAST")
        val fixture = SyncJson.parse(File(dir, "sync-fixtures/group-notices/ios.json").readText()) as Map<String, Any?>
        val iosKey = Base64.getDecoder().decode(fixture["noticeKey"] as String)
        val result = GroupNoticeIncoming.classify(notice(fixture["box"] as String), listOf(iosKey), shown, now) as IncomingNotice.Show
        @Suppress("UNCHECKED_CAST")
        val content = fixture["content"] as Map<String, Any?>
        assertEquals(content["b"], result.title)
        assertEquals((content["d"] as List<*>).joinToString("\n"), result.body)
    }

    @Test fun anyFailureShowsTheGenericText() {
        val content = GroupNoticeContent(g = "G1", id = "N1", b = "Ana added Groceries")
        assertEquals("no key yet / a changed key", IncomingNotice.Generic, GroupNoticeIncoming.classify(notice(box(content)), listOf(otherKey), shown, now))
        assertEquals(IncomingNotice.Generic, GroupNoticeIncoming.classify(notice("not a box"), listOf(key), shown, now))
        assertEquals(IncomingNotice.Generic, GroupNoticeIncoming.classify(mapOf("type" to "group-notice"), listOf(key), shown, now))
        val address = content.copy(b = "", a = GroupNoticeAddress(u = "uid-carla", d = "0000000c", t = "token"))
        assertEquals("an address box is never an alert", IncomingNotice.Generic, GroupNoticeIncoming.classify(notice(box(address)), listOf(key), shown, now))
        assertEquals(IncomingNotice.Ignore, GroupNoticeIncoming.classify(mapOf("type" to "other", "nb" to box(content)), listOf(key), shown, now))
        assertEquals(IncomingNotice.Address("abc"), GroupNoticeIncoming.classify(mapOf("type" to "group-address", "nb" to "abc"), listOf(key), shown, now))
    }

    @Test fun aNoticeIsNeverShownTwice() {
        val data = notice(box(GroupNoticeContent(g = "G1", id = "N1", b = "Ana added Groceries")))
        assertTrue(GroupNoticeIncoming.classify(data, listOf(key), shown, now) is IncomingNotice.Show)
        assertEquals(IncomingNotice.Duplicate, GroupNoticeIncoming.classify(data, listOf(key), shown, now + 60))
        val again = notice(box(GroupNoticeContent(g = "G1", id = "N1", b = "Ana added Groceries")))
        assertEquals("same id in a new box", IncomingNotice.Duplicate, GroupNoticeIncoming.classify(again, listOf(key), shown, now + 120))
    }

    @Test fun theShownListForgetsOldNoticesAndKeeps300() {
        shown.record("old", listOf("transactions|OLD"), now - ShownNotices.MEMORY_SECONDS)
        shown.record("new", listOf("transactions|NEW"), now)
        assertEquals(listOf("new"), shown.all(now).map { it.id })
        for (n in 1..310) shown.record("n$n", emptyList(), now)
        assertEquals(ShownNotices.LIMIT, shown.all(now).size)
        assertEquals("n310", shown.all(now).last().id)
    }
}
