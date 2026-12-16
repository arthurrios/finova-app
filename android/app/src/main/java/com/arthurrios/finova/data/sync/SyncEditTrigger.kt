package com.arthurrios.finova.data.sync

/**
 * Whether a change in a synced table asks for a new run. A run writes these tables too, so while one
 * is going on only a field not sent yet counts: an edit the user made during the run. Before this, such
 * an edit was ignored and stayed on the phone until the next launch or edit.
 */
object SyncEditTrigger {
    fun schedules(running: Boolean, unsentFields: () -> Int): Boolean = !running || unsentFields() > 0
}
