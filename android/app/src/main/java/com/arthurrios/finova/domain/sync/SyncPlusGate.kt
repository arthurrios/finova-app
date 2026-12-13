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
