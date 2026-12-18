package com.arthurrios.finova.data.sync

import androidx.work.WorkInfo.State
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pull-to-refresh spinner stops only when every run the pull started has ended. */
class HomeRefreshTest {
    @Test fun waitsWhileARunWaitsOrRuns() {
        assertFalse(HomeRefresh.settled(listOf(State.ENQUEUED)))
        assertFalse(HomeRefresh.settled(listOf(State.SUCCEEDED, State.RUNNING)))
        assertFalse("a run behind another one", HomeRefresh.settled(listOf(State.BLOCKED, State.SUCCEEDED)))
    }

    @Test fun aRunNotStoredYetStillCountsAsWaiting() {
        assertFalse(HomeRefresh.settled(listOf(null, State.SUCCEEDED)))
    }

    @Test fun stopsWhenEveryRunEnded() {
        assertTrue(HomeRefresh.settled(listOf(State.SUCCEEDED, State.SUCCEEDED)))
        assertTrue("a failed run ends the wait too", HomeRefresh.settled(listOf(State.FAILED, State.CANCELLED)))
        assertTrue("one run only (no Drive group)", HomeRefresh.settled(listOf(State.SUCCEEDED)))
    }
}
