package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.R
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.ui.groups.GroupHistoryText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Who added a group row and who changed what, from the clocks (iOS `GroupRowHistoryTests`). */
class GroupRowHistoryTest {
    private val group = FamilyGroup(id = "g", name = "Casa", ownerUid = "ana", ownerName = "Ana", createdAtMillis = 0).let {
        it.copy(members = listOf(
            it.members[0].copy(deviceIds = setOf("aaaaaaaa", "a2a2a2a2")),
            GroupMember(uid = "bruno", name = "Bruno", deviceIds = setOf("bbbbbbbb")),
            GroupMember(uid = "lucas", name = "Lucas", isRemoved = true, deviceIds = setOf("cccccccc")),
        ))
    }
    private fun clock(ms: Long, device: String) = HybridLogicalClock(ms, 0, device)
    private fun build(maker: String?, vararg clocks: Pair<String, HybridLogicalClock>) = GroupRowHistory.build(maker, clocks.toMap(), group, "ana")

    @Test fun `on the maker's phone the star clock is when it was added`() {
        val edit = clock(2_000_000, "aaaaaaaa")
        val history = build("bruno", "*" to clock(1_000_000, "bbbbbbbb"), "amount" to edit, "date" to edit, "title" to clock(3_000_000, "a2a2a2a2"))
        assertEquals("Bruno", history.addedBy?.name)
        assertEquals(1_000_000L, history.addedAtMillis)
        assertEquals(listOf(listOf("title"), listOf("amount", "date")), history.changes.map { it.fields })
        assertTrue(history.changes.all { it.who.isMe })
    }

    @Test fun `on another phone every field carries the making clock`() {
        val made = clock(1_000_000, "bbbbbbbb")
        val later = clock(5_000_000, "bbbbbbbb")
        val history = build("bruno", "title" to made, "amount" to later, GroupWire.CREATED_BY to made, "budget_month_date" to later)
        assertEquals(1_000_000L, history.addedAtMillis)
        assertEquals(listOf(listOf("amount")), history.changes.map { it.fields })
    }

    @Test fun `a former member and an unknown phone are named safely`() {
        val history = build("lucas", "*" to clock(1_000, "cccccccc"), "amount" to clock(2_000, "cccccccc"), "title" to clock(3_000, "99999999"))
        assertEquals(true, history.addedBy?.isFormer)
        assertNull(history.changes[0].who.uid)
        assertNull(history.changes[0].who.name)
        assertEquals("Lucas", history.changes[1].who.name)
        assertEquals(GroupRowHistory(null, null, emptyList()), build(null))
    }

    @Test fun `the log joins one save and drops a change that went back`() {
        fun line(at: Long, field: String, old: String?, new: String?) = GroupChangeLog.Line(at, "bbbbbbbb", null, field, old, new)
        val history = GroupRowHistory.withLog(build("ana"), listOf(
            line(1_000, "amount", "1", "2"), line(3_000, "amount", "2", "3"), line(3_500, "title", "a", "b"),
            line(60_000, "title", "b", "c"), line(61_000, "title", "c", "b"),
        ), group, "ana")
        assertEquals(1, history.changes.size)
        assertEquals(listOf("title", "amount"), history.changes[0].fields)
        assertEquals(GroupRowHistory.ValueChange("amount", "1", "3"), history.changes[0].values[1])
        assertEquals(mapOf("amount" to "1", "title" to "a"), history.firstValues)
    }

    @Test fun `each kind of field has one word`() {
        assertEquals(listOf(R.string.groups_history_field_amount, R.string.groups_history_field_date), GroupHistoryText.fieldWords(listOf("amount", "fx_amount", "date")))
        assertEquals(listOf(R.string.groups_history_field_details), GroupHistoryText.fieldWords(listOf("fx_rate_micros", "fx_fee_bps")))
        assertEquals(emptyList<Int>(), GroupHistoryText.fieldWords(listOf(SYNC_DELETED_FIELD)))
    }
}
