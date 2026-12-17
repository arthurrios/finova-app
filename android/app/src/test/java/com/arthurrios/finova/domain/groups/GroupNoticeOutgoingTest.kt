package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The run as the other phones see it (iOS 2026-12-16: an edit looked like a new row). */
class GroupNoticeOutgoingTest {
    private val clock = HybridLogicalClockGenerator("0000000a")
    private val key = SyncRowKey("transactions", "T1")
    private val row = SyncRowState(
        values = mapOf("title" to SyncValue.Text("Groceries 2"), "amount" to SyncValue.Int(5000)),
        clocks = mapOf("title" to clock.next(), "amount" to clock.next()),
    )
    private fun change() = SyncChange(key.table, key.id, row.values, row.clocks)

    @Test fun anEditIsAnEditNotANewRow() {
        val run = GroupNoticeOutgoing.run("G1", listOf(change()), "uid-ana", mapOf(key to setOf("title"))) { row }
        assertEquals(setOf("amount"), run.before[key]!!.values.keys)
        assertEquals(row, run.after[key])
        assertEquals(mapOf(key to "uid-ana"), run.makers)
        assertEquals("", run.account)
    }

    @Test fun aWholeNewRowHasNoBefore() {
        val run = GroupNoticeOutgoing.run("G1", listOf(change()), "uid-ana", mapOf(key to setOf("*"))) { row }
        assertNull(run.before[key])
        assertEquals(true, run.before.containsKey(key))
        val noFields = GroupNoticeOutgoing.run("G1", listOf(change()), "uid-ana") { row }
        assertNull("no field list: the sent fields", noFields.before[key])
    }

    @Test fun theRowKeysRideOnTheFirstBoxOnly() {
        val notices = listOf(GroupActivityNotice("G1", "a", "one"), GroupActivityNotice("G1", "a", "two"))
        var n = 0
        val contents = GroupNoticeOutgoing.contents("G1", notices, setOf(SyncRowKey("b", "2"), SyncRowKey("a", "1"))) { "id${n++}" }
        assertEquals(listOf("a|1", "b|2"), contents[0].r)
        assertEquals(emptyList<String>(), contents[1].r)
        assertEquals(listOf("id0", "id1"), contents.map { it.id })
    }
}
