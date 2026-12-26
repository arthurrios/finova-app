//
//  DemoNoICloud.swift
//  Finova
//
//  iCloud in the Finova Demo build. FinovaDemo.entitlements has no iCloud on purpose, and
//  `CKContainer(identifier:)` ends an app without that entitlement (SIGTRAP). So the Demo build
//  never makes a container: every iCloud call answers "not signed in to iCloud", an answer the
//  sync already handles, and nothing local is lost.
//
//  The initializers that make a container are marked unavailable in Demo
//  (`CloudKitSyncCloud`, `CloudKitGroupBackend`, `CloudKitSpaceEraser`): a new path that forgets
//  this file does not compile in Demo. Not compiled in Debug and Release.
//

#if DEMO
import CloudKit
import Foundation

enum DemoNoICloud {
    static var error: Error { CKError(.notAuthenticated) }
}

/// The personal space and a family group's zone.
final class DemoNoICloudCloud: SyncTransport, GroupZoneCloud {
    let placeName = SyncPlace.icloud.displayName
    let spaceWasReset = false
    let zoneWasDeleted = false
    let accountChanged = false
    var onFetched: ((Int) -> Void)?
    var shouldKeepWaiting: () -> Bool = { true }
    var waitBudget: TimeInterval = 0

    func isReachable() throws -> Bool { false }
    func clearFlags() {}
    func beginRun() {}
    func accountMarker() throws -> String? { throw DemoNoICloud.error }
    func claim(account: String) throws { throw DemoNoICloud.error }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { throw DemoNoICloud.error }
    func push(_ changes: [SyncChange], from device: String) throws { throw DemoNoICloud.error }
    func ensureRealtime() throws { throw DemoNoICloud.error }
    func deleteSpace() throws { throw DemoNoICloud.error }
    func readGeneration() throws -> SyncSpaceGeneration? { throw DemoNoICloud.error }
    func writeGeneration(_ generation: SyncSpaceGeneration) throws { throw DemoNoICloud.error }
}

/// The account-delete side.
final class DemoNoICloudEraser: CloudSpaceEraser {
    let place = SyncPlace.icloud
    func isReachable() throws -> Bool { false }
    func ownerMarker() throws -> String? { throw DemoNoICloud.error }
    func eraseSpace() throws { throw DemoNoICloud.error }
    func spaceIsGone() throws -> Bool { throw DemoNoICloud.error }
    func cloudIdentity() throws -> String? { nil }
    func writeDeletedMarker() throws { throw DemoNoICloud.error }
    func hasDeletedMarker() throws -> Bool { throw DemoNoICloud.error }
}

/// Family groups without `-GroupsDemo` (which has its own in-memory cloud).
final class DemoNoICloudGroupBackend: GroupCloudBackend {
    func currentUserRecordName() throws -> String { throw DemoNoICloud.error }
    func createZone(_ zoneID: CKRecordZone.ID) throws { throw DemoNoICloud.error }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws { throw DemoNoICloud.error }
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { throw DemoNoICloud.error }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { throw DemoNoICloud.error }
    func leaveShare(zoneID: CKRecordZone.ID) throws { throw DemoNoICloud.error }
    func accept(_ metadata: CKShare.Metadata) throws { throw DemoNoICloud.error }
    func sharedZoneIDs() throws -> [CKRecordZone.ID] { throw DemoNoICloud.error }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { throw DemoNoICloud.error }
    func ensureSharedSubscription() throws { throw DemoNoICloud.error }

    /// Only the invite sheet asks for it, after `fetchShare` gave a share: never here.
    var container: CKContainer { fatalError("The Demo build has no iCloud container.") }
}
#endif
