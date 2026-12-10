package com.arthurrios.finova.domain.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The clock and the field merge alone. Ports of the iOS HybridLogicalClockTests / SyncFieldMergeTests basics. */
class SyncFieldMergeTest {
    private fun clock(ms: Long, device: String = "0000000a", counter: Int = 0) = HybridLogicalClock(ms, counter, device)
    private fun change(values: Map<String, SyncValue>, clocks: Map<String, HybridLogicalClock>) = SyncChange("transactions", "row-1", values, clocks)

    @Test fun textFormHasFixedWidthsAndRoundTrips() {
        val c = clock(1_765_300_000_000, counter = 0x1a)
        assertEquals("0001765300000000-001a-0000000a", c.toString())
        assertEquals(c, HybridLogicalClock.parse(c.toString()))
    }

    @Test fun textOrderEqualsValueOrder() {
        val clocks = listOf(clock(5), clock(5, counter = 2), clock(5, "0000000b"), clock(40), clock(1_000_000_000_000))
        assertEquals(clocks.sorted().map { it.toString() }, clocks.map { it.toString() }.sorted())
    }

    /** Real-device run 4: two app-decided values must not be ordered by device id; the cloud wins. */
    @Test fun twoOldestClocksTakeTheCloudValue() {
        for ((localDevice, cloudDevice) in listOf("2d0f37b5" to "fffe7874", "fffe7874" to "2d0f37b5")) {
            val local = SyncRowState(mapOf("value" to SyncValue.Int(-1)), mapOf("value" to clock(0, localDevice)))
            val out = SyncFieldMerge.merge(local, change(mapOf("value" to SyncValue.Int(23)), mapOf("value" to clock(0, cloudDevice))))
            assertEquals(SyncValue.Int(23), out.apply["value"]?.first)
            assertTrue(out.resend.isEmpty())
        }
    }

    @Test fun damagedTextIsRejected() {
        listOf("", "1-0000-0000000a", "0001765300000000-0000-ABCDEF12", "0001765300000000-00G0-0000000a", "0001765300000000-0000-0000000a-x")
            .forEach { assertNull(it, HybridLogicalClock.parse(it)) }
    }

    @Test fun nextNeverGoesBackAndObservingMovesItForward() {
        var wall = 1000L
        val gen = HybridLogicalClockGenerator("0000000a") { wall }
        val first = gen.next()
        wall = 500
        assertTrue(gen.next() > first)
        gen.observe(clock(5000, "0000000b", counter = 3))
        val after = gen.next()
        assertEquals(5000L, after.millis)
        assertEquals(4, after.counter)
    }

    @Test fun aFarFutureClockIsNotAdopted() {
        val gen = HybridLogicalClockGenerator("0000000a") { 1000L }
        gen.observe(clock(1000L + HybridLogicalClockGenerator.MAX_ADOPTED_DRIFT_MILLIS + 1, "0000000b"))
        assertEquals(1000L, gen.next().millis)
    }

    @Test fun counterOverflowMovesToTheNextMillisecond() {
        val gen = HybridLogicalClockGenerator("0000000a") { 7L }
        repeat(HybridLogicalClock.MAX_COUNTER + 1) { gen.next() }
        assertEquals(clock(8), gen.next())
    }

    @Test fun mergeTakesNewerKeepsOlderAndIgnoresEqual() {
        val local = SyncRowState(mapOf("amount" to SyncValue.Int(10)), mapOf("amount" to clock(5)))
        assertEquals(SyncValue.Int(20), SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(20)), mapOf("amount" to clock(6)))).apply["amount"]?.first)
        assertEquals(setOf("amount"), SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(20)), mapOf("amount" to clock(2)))).resend)
        assertEquals(SyncMergeOutcome(), SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(10)), mapOf("amount" to clock(5)))))
    }

    @Test fun legacyLocalValuesWithoutAClock() {
        val local = SyncRowState(mapOf("amount" to SyncValue.Int(10)))
        assertEquals(setOf("amount"), SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(20)), mapOf("amount" to clock(9)))).stampAndResend)
        assertEquals(mapOf("amount" to clock(9)), SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(10)), mapOf("amount" to clock(9)))).adoptClock)
    }

    @Test fun aFieldWithoutAClockIsRejectedAndAMissingFieldDeletesNothing() {
        val local = SyncRowState(mapOf("amount" to SyncValue.Int(10), "title" to SyncValue.Text("a")), mapOf("amount" to clock(1), "title" to clock(1)))
        val outcome = SyncFieldMerge.merge(local, change(mapOf("amount" to SyncValue.Int(3)), emptyMap()))
        assertEquals(setOf("amount"), outcome.rejected)
        assertFalse(outcome.changesLocalRow)
        val merged = SyncFieldMerge.applying(SyncFieldMerge.merge(local, change(mapOf("title" to SyncValue.Text("b")), mapOf("title" to clock(2)))), local) { clock(99) }
        assertEquals(SyncValue.Int(10), merged.values["amount"])
    }

    @Test fun deleteBrakeAndBigChange() {
        assertFalse(SyncDeleteBrake.mustAsk(1, 4))
        assertFalse(SyncDeleteBrake.mustAsk(10, 100))
        assertTrue(SyncDeleteBrake.mustAsk(21, 100))
        assertTrue(SyncDeleteBrake.mustAsk(51, 100_000))
        assertFalse(SyncBigChange.needsBackup(9, 10))
        assertTrue(SyncBigChange.needsBackup(40, 100))
        assertFalse(SyncBigChange.needsBackup(29, 100))
    }
}
