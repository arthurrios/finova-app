package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pure part of iOS `GroupChangeLogTests.swift`. The iOS tests of the SQLite trigger, the edit
 * save and the read side need the iOS database; these check what the log must hold.
 */
class GroupChangeLogTest {
    private val me = "uid-me"
    private val group = "group-log"
    private val key = SyncRowKey("transactions", "row-1")

    /** Second half of iOS `testInboundApplyIsNotLoggedByTheTriggerButByRecord`. */
    @Test fun inboundApplyIsLoggedByRecord() {
        val before = SyncRowState(mapOf("amount" to SyncValue.Int(1000), "title" to SyncValue.Text("Market"), "has_installments" to SyncValue.Null))
        val after = SyncRowState(
            mapOf("amount" to SyncValue.Int(9999), "title" to SyncValue.Text("Market"), "has_installments" to SyncValue.Bool(false)),
            mapOf("amount" to HybridLogicalClock.parse("0001797256441260-0000-b51e461b")!!),
        )
        val run = GroupRunChanges(group, me, setOf(key), mapOf(key to "uid-other"), wasFirstPull = false,
            before = mapOf(key to before), after = mapOf(key to after))

        val lines = GroupChangeLog.linesToRecord(run).map { it.second }
        assertEquals(1, lines.size)
        assertEquals("amount", lines[0].field)
        assertEquals("uid-other", lines[0].whoUid)
        assertEquals("1000", lines[0].old)
        assertEquals("9999", lines[0].new)
        assertEquals(1797256441260L, lines[0].atMillis)
        assertEquals("b51e461b", lines[0].device)
    }

    @Test fun newRowsFirstPullsAndOtherTablesAreNotLogged() {
        val after = SyncRowState(mapOf("amount" to SyncValue.Int(1)))
        val newRow = GroupRunChanges(group, me, setOf(key), emptyMap(), false, before = mapOf(key to null), after = mapOf(key to after))
        assertTrue(GroupChangeLog.linesToRecord(newRow).isEmpty())
        val before = SyncRowState(mapOf("amount" to SyncValue.Int(2)))
        val firstPull = GroupRunChanges(group, me, setOf(key), emptyMap(), true, mapOf(key to before), mapOf(key to after))
        assertTrue(GroupChangeLog.linesToRecord(firstPull).isEmpty())
        val budget = SyncRowKey("budgets", "b-1")
        val other = GroupRunChanges(group, me, setOf(budget), emptyMap(), false, mapOf(budget to before), mapOf(budget to after))
        assertTrue(GroupChangeLog.linesToRecord(other).isEmpty())
    }

    @Test fun flagsCountNullAsNoAndValuesAreText() {
        val before = SyncRowState(mapOf("is_recurring" to SyncValue.Null, "date" to SyncValue.Int(5), "category" to SyncValue.Text("market")))
        val after = SyncRowState(mapOf("is_recurring" to SyncValue.Int(0), SYNC_DELETED_FIELD to SyncValue.Bool(true), "date" to SyncValue.Int(5), "category" to SyncValue.Null))
        val lines = GroupChangeLog.changedLines(before, after, "uid-x") { 42L }
        assertEquals(listOf("category", SYNC_DELETED_FIELD), lines.map { it.field })
        assertEquals(listOf("market", "0"), lines.map { it.old })
        assertEquals(listOf(null, "1"), lines.map { it.new })
        assertEquals(listOf(42L, 42L), lines.map { it.atMillis })
    }
}
