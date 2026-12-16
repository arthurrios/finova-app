package com.arthurrios.finova.data.sync

/**
 * Whether a change in a synced table asks for a new run. A run writes these tables too, so while one
 * is going on only an edit made after it started counts. Before this, every change during a run was
 * ignored, and the user's edit stayed on the phone until the next launch or edit.
 *
 * "Made after it started" and not just "not sent yet": the fields a run is sending are still unsent
 * while it writes what it pulled, and that would queue one more run after every such run.
 */
object SyncEditTrigger {
    const val CLOCK_NOW = "SELECT printf('%016d-%04x-%s', last_ms, counter, device) FROM SyncClock WHERE id = 1"
    const val EDITED_AFTER = "SELECT COUNT(*) FROM SyncFieldState WHERE dirty = 1 AND clock > ?"

    fun schedules(running: Boolean, editedSinceRunStart: () -> Boolean): Boolean = !running || editedSinceRunStart()
}
