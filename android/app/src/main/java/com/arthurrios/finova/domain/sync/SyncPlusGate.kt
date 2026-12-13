package com.arthurrios.finova.domain.sync

/**
 * Cloud sync is part of Nituva Plus (Arthur, 2026-12-10; docs/subscription-plan.md 5f). Pure rules,
 * unit tested, the same as iOS `SyncPlusGate.swift`:
 * - With `canSync` (Plus, Family, Founder, or a valid "plus until" record): normal sync.
 * - Without it, a space whose first full download has not ended may still download once (restore is
 *   never paywalled: a Free or lapsed user on a new phone gets their own data back). Nothing is sent.
 * - Without it, after that download: paused. No call to Drive at all. Local data stays, the Drive copy
 *   stays, and unsent changes stay marked for the day Plus comes back.
 */
object SyncPlusGate {
    enum class Mode {
        /** Pull and push, as always. */
        FULL,
        /** Pull only, until the first full download ends. Nothing is sent. */
        RESTORE_ONLY,
        /** No run. */
        PAUSED,
    }

    fun mode(canSync: Boolean, firstPullDone: Boolean): Mode = when {
        canSync -> Mode.FULL
        firstPullDone -> Mode.PAUSED
        else -> Mode.RESTORE_ONLY
    }

    /**
     * Debug builds keep their test-login behaviour: a test login (`sync-test…`) syncs whatever its plan,
     * unless the test tools turned the gate on. Release: `canSync` only.
     */
    fun allows(canSync: Boolean, isDebugTestLogin: Boolean, enforceInDebug: Boolean): Boolean =
        canSync || (isDebugTestLogin && !enforceInDebug)

    /** Plus came back (purchase, restore, a valid "plus until"): sync starts again by itself. */
    fun resumes(before: Boolean, after: Boolean): Boolean = !before && after
}

/**
 * The "plus until" record (Decision 7, Arthur 2026-12-10, option A): Plus bought on one platform
 * unlocks sync on the other. Same as iOS `SyncPlusRecord`. A device with Plus from its own store (or a
 * Founder) writes one small file into the login's Drive space: `kind=plus`, its device id, and `until`
 * (ms, or "never" for lifetime and Founders). Every device reads all of them; sync runs while any is valid.
 *
 * Not a user record: `pull` reads only `kind=changes`, so it never reaches Room, the screens or any
 * total, and sync never deletes it. Lapse: never deleted, the date runs out. A Play subscription's date
 * is its 3-day trust horizon, renewed at most once a day while this phone syncs.
 */
object SyncPlusRecord {
    /** "No end" (lifetime, Founder). Written as [NEVER]. */
    const val NO_END = Long.MAX_VALUE
    const val NEVER = "never"
    /** A new date within this much of the written one is not written again (Play's horizon moves). */
    const val REWRITE_TOLERANCE_MILLIS = 24L * 60 * 60 * 1000
    /** A paused phone looks for a new record at most this often, unless the user taps. */
    const val PAUSED_READ_INTERVAL_MILLIS = 6L * 60 * 60 * 1000

    fun encode(until: Long): String = if (until == NO_END) NEVER else until.toString()

    fun decode(text: String?): Long? = when (text) {
        null -> null
        NEVER -> NO_END
        else -> text.toLongOrNull()
    }

    /** The date `canSync` gets: the latest record of any device (expired ones too; `canSync` checks). */
    fun best(records: Collection<Long>): Long? = records.maxOrNull()

    /** Write only when the value changes. Nothing to write (lapse, Free) never writes and never deletes. */
    fun needsWrite(own: Long?, wanted: Long?): Boolean {
        if (wanted == null) return false
        if (own == null) return true
        if (own == NO_END || wanted == NO_END) return (own == NO_END) != (wanted == NO_END)
        return kotlin.math.abs(wanted - own) >= REWRITE_TOLERANCE_MILLIS
    }

    /** A paused phone reads the records now: on a user tap, or when the last read is old. */
    fun pausedReadDue(lastReadMillis: Long?, nowMillis: Long, userStarted: Boolean): Boolean =
        userStarted || lastReadMillis == null || nowMillis - lastReadMillis >= PAUSED_READ_INTERVAL_MILLIS
}
