package com.arthurrios.finova.data.sync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncEditTriggerTest {
    @Test fun anEditWithNoRunGoingSchedulesWithoutAsking() {
        var asked = false
        assertTrue(SyncEditTrigger.schedules(running = false) { asked = true; false })
        assertFalse(asked)
    }

    @Test fun anEditMadeDuringARunIsNotLost() {
        assertTrue(SyncEditTrigger.schedules(running = true) { true })
    }

    @Test fun aRunsOwnWritesDoNotStartAnother() {
        assertFalse(SyncEditTrigger.schedules(running = true) { false })
    }
}
