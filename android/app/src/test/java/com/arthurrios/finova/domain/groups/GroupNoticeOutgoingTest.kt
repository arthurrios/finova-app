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

    /** Seen 2027-01-02: the phone that deleted one month told the others "deleted the repeating Pilates". */
    @Test fun onlyTheFirstMonthDeletedIsToldAsThatMonth() {
        val group = FamilyGroup(id = "G1", name = "Home", ownerUid = "uid-ana", ownerName = "Ana")
        val en = GroupActivityText.en
        fun state(vararg values: Pair<String, SyncValue>) = values.toMap().let { SyncRowState(it, it.mapValues { clock.next() }) }
        fun month(parent: String?, recurring: Boolean, vararg more: Pair<String, SyncValue>, title: String = "Pilates") = state(
            "title" to SyncValue.Text(title), "amount" to SyncValue.Int(9000), "is_recurring" to SyncValue.Bool(recurring),
            *listOfNotNull(parent?.let { "parent_transaction_uuid" to SyncValue.Text(it) }).toTypedArray(), *more,
        )
        fun told(rows: Map<String, SyncRowState>, new: Map<String, Set<String>>): List<String> {
            val sent = rows.map { (id, row) -> SyncChange("transactions", id, row.values, row.clocks) }
            val run = GroupNoticeOutgoing.run("G1", sent, "uid-ana", new.mapKeys { SyncRowKey("transactions", it.key) }) { rows[it.id] }
            return GroupActivityNotifier.notices(run, group, en).map { it.body }
        }
        val gone = com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
        val link = setOf("parent_transaction_uuid")
        val others = (2..11).associate { "m$it" to month("m1", false) }
        for (headParent in listOf(null, "head")) {
            val rows = mapOf("head" to month(headParent, true, gone to SyncValue.Bool(true)), "m1" to month("m1", true)) + others
            val new = mapOf("head" to setOf(gone), "m1" to link + "is_recurring") + others.mapValues { link }
            assertEquals(listOf("Ana deleted Pilates, ${en.money(9000, group.currency)} in Home"), told(rows, new))
        }
        // The new first month also got another amount: that is an edit, and is still told.
        val edited = mapOf("head" to month(null, true, gone to SyncValue.Bool(true)), "m1" to month("m1", true))
        val said = told(edited, mapOf("head" to setOf(gone), "m1" to link + "is_recurring" + "amount"))
        assertEquals(listOf("Ana deleted the repeating Pilates in Home"), said)
        // A month of another repeat is not this one's.
        val other = mapOf("head" to month(null, true, gone to SyncValue.Bool(true)), "x" to month("x", true, title = "Gym"))
        assertEquals(1, told(other, mapOf("head" to setOf(gone), "x" to link + "is_recurring")).count { "2 changes" in it || "Gym" in it })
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
