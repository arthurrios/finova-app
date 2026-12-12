package com.arthurrios.finova.data.sync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** No sync starts on its own behind the login screen (2026-12-12, a real Drive got 173 rows that way). */
class SyncLoginGateTest {
    @Test fun closedAtLaunchOpensOnceAndClosesAtTheLoginScreen() {
        val gate = SyncLoginGate()
        assertFalse("a launch starts behind the login screen", gate.isOpen)
        assertTrue("the first signed-in screen is the launch's sync", gate.open())
        assertFalse("every later screen does not ask again", gate.open())
        assertTrue(gate.isOpen)
        gate.close()
        assertFalse("back at the login screen", gate.isOpen)
        assertTrue("signed in again: one sync", gate.open())
    }
}
