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
//  - Without it, after that download: the cloud is paused. No sync call (only the Drive "plus until"
//    read, SyncPlusRecord, at most every 6 h or on a tap). Local data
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

/// The "plus until" record (Decision 7, Arthur 2026-12-10, option A): Plus bought on one platform
/// unlocks sync on the other. A device with Plus from its own store (or a Founder) writes one small
/// file into the login's Google Drive space: `kind=plus`, its device id, and `until` (a date in ms, or
/// "never" for lifetime and Founders). Every device reads all of them; sync runs while any is valid.
///
/// - It is not a user record: `pull` reads only `kind=changes`, so it never reaches the database, the
///   screens or any total, and sync never deletes it. Only an account delete or "Start the cloud
///   fresh" (which empty the whole space) remove it; the next run of a paying device writes it again.
/// - Lapse: never deleted; the date runs out. A Play subscription's date is its 3-day trust horizon,
///   renewed (at most once a day) while that phone syncs.
/// - Drive only. Devices that sync through iCloud share one Apple ID, so they see the same App Store
///   purchases; a cross-platform pair always meets on Drive. Known weakness (accepted): a technical
///   user can write the file by hand.
enum SyncPlusRecord {
    /// "No end" (lifetime, Founder). Written as `never`.
    static let noEnd = Date.distantFuture
    static let never = "never"
    /// A new date within this much of the written one is not written again (Play's horizon moves).
    static let rewriteTolerance: TimeInterval = 24 * 60 * 60
    /// A paused device (no Plus, first download done) looks for a new record at most this often,
    /// unless the user taps.
    static let pausedReadInterval: TimeInterval = 6 * 60 * 60

    static func encode(_ until: Date) -> String {
        until >= noEnd ? never : String(Int64((until.timeIntervalSince1970 * 1000).rounded()))
    }

    static func decode(_ text: String?) -> Date? {
        guard let text else { return nil }
        if text == never { return noEnd }
        return Int64(text).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// The date `canSync` gets: the latest record of any device (expired ones too; `canSync` checks).
    static func best(_ records: [Date]) -> Date? { records.max() }

    /// Write only when the value changes: none yet, or a date that moved by a day or more (renewal,
    /// refund, lifetime bought). Nothing to write (lapse, Free) never writes and never deletes.
    static func needsWrite(own: Date?, wanted: Date?) -> Bool {
        guard let wanted else { return false }
        guard let own else { return true }
        if own >= noEnd || wanted >= noEnd { return (own >= noEnd) != (wanted >= noEnd) }
        return abs(wanted.timeIntervalSince(own)) >= rewriteTolerance
    }

    /// A paused device reads the records now: on a user tap, or when the last read is old.
    static func pausedReadDue(lastRead: Date?, now: Date, userStarted: Bool) -> Bool {
        guard !userStarted, let lastRead else { return true }
        return now.timeIntervalSince(lastRead) >= pausedReadInterval
    }
}
