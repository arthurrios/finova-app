//
//  SyncTransport.swift
//  Finova
//
//  What the sync controller needs from a sync place (iCloud or Google Drive) on top of `SyncCloud`.
//

import Foundation

protocol SyncTransport: SyncCloud {
    /// Shown to the user and in the test panel: "iCloud" or "Google Drive".
    var placeName: String { get }
    /// Whether this device can reach the place now (iCloud signed in; Google Drive connected).
    func isReachable() throws -> Bool
    /// Real-time updates from other devices, where the place has them (iCloud push). Optional.
    func ensureRealtime() throws
    /// The place's whole space was removed since the last run: every row must be sent again.
    var spaceWasReset: Bool { get }
    func clearFlags()
    /// The account behind the place changed during the run: sync stops.
    var accountChanged: Bool { get }
    /// Called while a pull receives records, with the count so far.
    var onFetched: ((Int) -> Void)? { get set }
    /// Starts a run (wait budgets).
    func beginRun()
    /// Asked during long waits: false ends the wait (sync off, paused, signed out).
    var shouldKeepWaiting: () -> Bool { get set }
    /// Test runs only: removes this account's whole space.
    func deleteSpace() throws
    /// The most a run waits on "slow down" answers, in seconds.
    var waitBudget: TimeInterval { get set }
}

extension CloudKitSyncCloud: SyncTransport {
    var placeName: String { "iCloud" }
    func isReachable() throws -> Bool { try accountStatus() == .available }
    func ensureRealtime() throws { try ensureSubscription() }
    var spaceWasReset: Bool { zoneWasDeleted }
    func deleteSpace() throws { try deleteZone() }
    var waitBudget: TimeInterval {
        get { throttleBudget }
        set { throttleBudget = newValue }
    }
}
