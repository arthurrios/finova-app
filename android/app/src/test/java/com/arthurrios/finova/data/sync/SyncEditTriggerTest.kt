package com.arthurrios.finova.data.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncEditTriggerTest {
    @Test fun anEditWithNoRunGoingSchedulesWithoutCounting() {
        var counted = 0
        assertTrue(SyncEditTrigger.schedules(running = false) { counted++; 0 })
        assertEquals(0, counted)
    }

    @Test fun anEditMadeDuringARunIsNotLost() {
        assertTrue(SyncEditTrigger.schedules(running = true) { 1 })
    }

    @Test fun aRunsOwnWritesDoNotStartAnother() {
        assertFalse(SyncEditTrigger.schedules(running = true) { 0 })
    }
}
