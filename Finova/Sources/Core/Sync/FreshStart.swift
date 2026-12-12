//
//  FreshStart.swift
//  Finova
//
//  "Start the cloud fresh from this device" (2026-12-12): the steps the controller and the tests
//  share. docs/sync-wire-format.md "Space generation".
//

import Foundation

enum FreshStart {
    enum GateOutcome: Equatable {
        /// Sync this cloud as usual.
        case proceed
        /// Another device's fresh copy was taken: this device's rows were dropped (backup first).
        case adopted(dropped: Set<SyncRowKey>)
        /// Another device is still uploading its fresh copy: read and send nothing.
        case wait
        /// A fresh start left this cloud out: disconnect it, never read it.
        case leftOut
    }

    /// Before each run of one cloud. `remote` is the cloud's marker (nil: none). `storeFor` gives
    /// this device's store for any cloud.
    static func gate(remote: SyncSpaceGeneration?, store: DatabaseSyncStore, deviceId: String,
                     storeFor: (SyncPlace) -> DatabaseSyncStore) throws -> GateOutcome {
        if let wanted = store.requiredGeneration {
            guard remote?.id == wanted else { return .leftOut }
            try store.setRequiredGeneration(nil)
        }
        guard let remote, remote.id != store.knownGeneration else { return .proceed }
        let mine = remote.device == deviceId
        if !remote.ready && !mine { return .wait }
        // New here: no sync state for this cloud AND never part of a fresh start of it. A device
        // whose own fresh start did not end also has no sync state, but its rows must not mix in.
        if mine || (store.isNewToPlace && store.knownGeneration == nil) {
            // A new device joins it like any space (the join question asks first).
            try store.setKnownGeneration(remote.id)
            return .proceed
        }
        let dropped = try store.adoptFreshSpace()
        try store.setKnownGeneration(remote.id)
        // Adopting reads every cloud from the start: each other cloud must hold this generation.
        for other in SyncPlace.allCases where other != store.place {
            try storeFor(other).setRequiredGeneration(remote.id)
        }
        return .adopted(dropped: dropped)
    }

    /// Empties one cloud and marks it as this device's fresh copy (not ready yet).
    static func reset(cloud: any SyncTransport, store: DatabaseSyncStore, account: String,
                      generation: SyncSpaceGeneration, pauseAfterDelete: TimeInterval = 0) throws {
        try cloud.deleteSpace()
        if pauseAfterDelete > 0 { Thread.sleep(forTimeInterval: pauseAfterDelete) }
        try cloud.claim(account: account)
        try cloud.writeGeneration(generation)
        try store.forgetPlace()
        try store.setKnownGeneration(generation.id)
        try store.setFreshUploadPending(true)
        cloud.clearFlags()
    }

    /// After a run that ended well: when this device's fresh copy is complete, mark it ready.
    /// True when it did.
    @discardableResult
    static func markReadyIfComplete(cloud: any SyncTransport, store: DatabaseSyncStore, deviceId: String) throws -> Bool {
        guard store.freshUploadPending, store.dirtyFieldCount() == 0, let id = store.knownGeneration else { return false }
        try cloud.writeGeneration(SyncSpaceGeneration(id: id, device: deviceId, ready: true))
        try store.setFreshUploadPending(false)
        return true
    }
}
