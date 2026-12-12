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
    /// Removes this account's whole space (test runs, and "Start the cloud fresh").
    func deleteSpace() throws
    /// The most a run waits on "slow down" answers, in seconds.
    var waitBudget: TimeInterval { get set }
    /// The space's generation: set when a device starts the space fresh ("Start the cloud fresh").
    func readGeneration() throws -> SyncSpaceGeneration?
    func writeGeneration(_ generation: SyncSpaceGeneration) throws
}

/// A device emptied the space and sends its own data as the new copy (Settings → Sync → "Start
/// the cloud fresh", 2026-12-12). Another device that synced with the space before takes that copy
/// and drops its own rows (a backup is taken first), so its old rows never come back. While
/// `ready` is false the resetting device is still uploading: the others wait.
/// docs/sync-wire-format.md "Space generation".
struct SyncSpaceGeneration: Equatable {
    let id: String
    let device: String
    var ready: Bool

    /// iCloud keeps it in the owner record type's one text field (no schema change).
    var text: String { "gen:\(id)|\(device)|\(ready ? 1 : 0)" }

    init(id: String, device: String, ready: Bool) {
        self.id = id
        self.device = device
        self.ready = ready
    }

    init?(text: String) {
        guard text.hasPrefix("gen:") else { return nil }
        let parts = text.dropFirst(4).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, parts[2] == "0" || parts[2] == "1" else { return nil }
        self.init(id: parts[0], device: parts[1], ready: parts[2] == "1")
    }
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
