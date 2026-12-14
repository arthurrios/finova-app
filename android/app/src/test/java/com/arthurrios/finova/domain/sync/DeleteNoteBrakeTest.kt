package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Delete notes (iOS `DeleteAct`): a big delete made on purpose passes the brake; any other still asks. */
class DeleteNoteBrakeTest {
    private val cloud = FakeSyncCloud()
    private var now = 1_765_300_000_000L

    private inner class Phone(id: String) {
        val store = InMemorySyncStore("acct", false, null)
        val clock = HybridLogicalClockGenerator(id) { now++ }
        val session = SyncSession(store, cloud, clock)
        fun run() = session.run()
    }

    private lateinit var a: Phone
    private lateinit var b: Phone

    private fun tx(n: Int) = SyncRowKey("transactions", "TX-$n")

    @Before fun setUp() {
        a = Phone("0000000a")
        b = Phone("0000000b")
        for (n in 1..120) a.store.write(tx(n), mapOf("title" to SyncValue.Text("Row $n"), SYNC_DELETED_FIELD to SyncValue.Bool(false)), a.clock.next())
        a.run()
        b.run()
        assertEquals(120, b.store.liveRowCount())
    }

    private fun delete(phone: Phone, rows: IntRange, extra: Map<String, SyncValue> = emptyMap()) {
        for (n in rows) phone.store.write(tx(n), mapOf(SYNC_DELETED_FIELD to SyncValue.Bool(true)) + extra, phone.clock.next())
    }

    /** What `DeleteAct.run` does on a phone: the clock before, the deletes, then a note with the range. */
    private fun deleteWithNote(phone: Phone, rows: IntRange) {
        val first = phone.clock.next().toString()
        delete(phone, rows)
        val last = phone.store.rows[tx(rows.last)]!!.clocks[SYNC_DELETED_FIELD].toString()
        phone.store.write(
            SyncRowKey(DeleteActCover.WIRE, "NOTE-${rows.first}"),
            mapOf(
                "rows" to SyncValue.Int(rows.count().toLong()), "device" to SyncValue.Text(phone.clock.device),
                "first_clock" to SyncValue.Text(first), "last_clock" to SyncValue.Text(last),
                SYNC_DELETED_FIELD to SyncValue.Bool(false),
            ),
            phone.clock.next(),
        )
    }

    @Test fun aBigDeleteWithANoteReachesTheOtherPhone() {
        deleteWithNote(a, 1..60)
        a.run()
        assertEquals(SyncRunStatus.Ok, b.run().status)
        assertTrue(b.store.rows[tx(1)]!!.isDeleted)
    }

    @Test fun aBigDeleteWithNoNoteStillAsks() {
        delete(a, 1..60)
        a.run()
        assertEquals(SyncRunStatus.NeedsConfirmation, b.run().status)
        assertFalse(b.store.rows[tx(1)]!!.isDeleted)
    }

    @Test fun aNoteCoversOnlyItsOwnDeletes() {
        deleteWithNote(a, 1..60)
        delete(a, 61..120)   // a "bug": later clocks, no note
        a.run()
        assertEquals(SyncRunStatus.NeedsConfirmation, b.run().status)
    }

    @Test fun aNoteFromAnotherDeviceCoversNothing() {
        deleteWithNote(a, 1..60)
        val note = a.store.rows.keys.first { it.table == DeleteActCover.WIRE }
        a.store.write(note, mapOf("device" to SyncValue.Text("0000000f")), a.clock.next())
        a.run()
        assertEquals(SyncRunStatus.NeedsConfirmation, b.run().status)
    }

    @Test fun aDeletedSeriesCountsAsOneDelete() {
        for (n in 121..300) a.store.write(tx(n), mapOf("title" to SyncValue.Text("Row $n"), SYNC_DELETED_FIELD to SyncValue.Bool(false)), a.clock.next())
        for (n in 1..72) a.store.write(tx(n), mapOf("parent_transaction_uuid" to SyncValue.Text("TX-1")), a.clock.next())
        a.run()
        b.run()
        delete(a, 1..72)
        a.run()
        assertEquals("72 months of one series, 300 rows: one act", SyncRunStatus.Ok, b.run().status)
    }

    @Test fun moreThanHalfOfAllRowsStillAsksEvenAsOneSeries() {
        for (n in 1..120) a.store.write(tx(n), mapOf("parent_transaction_uuid" to SyncValue.Text("TX-1")), a.clock.next())
        a.run()
        b.run()
        delete(a, 1..100)
        a.run()
        assertEquals(SyncRunStatus.NeedsConfirmation, b.run().status)
    }
}
