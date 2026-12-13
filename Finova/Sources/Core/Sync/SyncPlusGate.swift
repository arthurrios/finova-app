//
//  SyncPlusGate.swift
//  Finova
//
//  Cloud sync is part of Nituva Plus (Arthur, 2026-12-10; docs/subscription-plan.md 5f). Pure rules,
//  unit tested, the same on Android (`SyncPlusGate.kt`):
//  - With `canSync` (Plus, Family, Founder, or a valid "plus until" record): normal sync.
//  - Without it, a cloud whose first full download has not ended may still download once
//    (restore is never paywalled: a Free or lapsed user on a new phone gets their own data back).
//    Nothing is sent.
//  - Without it, after that download: the cloud is paused. No call to the cloud at all. Local data
//    stays, the cloud copy stays, and unsent changes stay marked for the day Plus comes back.
//

import Foundation

enum SyncPlusGate {
    enum Mode: Equatable {
        /// Pull and push, as always.
        case full
        /// Pull only, until the first full download of this cloud ends. Nothing is sent.
        case restoreOnly
        /// No run for this cloud.
        case paused
    }

    static func mode(canSync: Bool, firstPullDone: Bool) -> Mode {
        if canSync { return .full }
        return firstPullDone ? .paused : .restoreOnly
    }

    /// Debug builds keep their test-login behaviour: a test login (`sync-test…`) syncs whatever its
    /// plan, unless the `plus-gate on` debug command asked to try the gate. Release: `canSync` only.
    static func allows(canSync: Bool, isDebugTestLogin: Bool, enforceInDebug: Bool) -> Bool {
        canSync || (isDebugTestLogin && !enforceInDebug)
    }

    /// A run left work for a later run (a resume task). A paused cloud's unsent changes wait for
    /// Plus, not for a run: counting them would wake the app for nothing, again and again.
    static func workLeft(mode: Mode, firstPullDone: Bool, unsentFields: Int) -> Bool {
        switch mode {
        case .full: return !firstPullDone || unsentFields > 0
        case .restoreOnly: return !firstPullDone
        case .paused: return false
        }
    }

    /// Plus came back (purchase, restore, family, a valid "plus until"): sync starts again by itself.
    static func resumes(before: Bool, after: Bool) -> Bool { !before && after }
}
