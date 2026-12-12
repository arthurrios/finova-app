//
//  GroupCloudKitBackend.swift
//  Finova
//
//  The CloudKit calls of family groups (zones, the zone-wide share, accept, leave), behind a
//  protocol so `GroupCloudKitService` can be tested with a fake. CloudKit can not run in tests.
//
//  Every call waits for CloudKit, so none may run on the main thread.
//

import CloudKit
import Foundation

protocol GroupCloudBackend: AnyObject {
    /// This iCloud user's record name in the sync container (the `cloud_id` of member rows).
    func currentUserRecordName() throws -> String
    func createZone(_ zoneID: CKRecordZone.ID) throws
    /// Deletes a zone this user owns (delete group). The one explicit bulk delete of groups.
    func deleteZone(_ zoneID: CKRecordZone.ID) throws
    /// The zone-wide share of a group zone, nil when there is none.
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare?
    @discardableResult
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare
    /// A participant leaves: deletes the share from its shared database.
    func leaveShare(zoneID: CKRecordZone.ID) throws
    func accept(_ metadata: CKShare.Metadata) throws
    /// Zones in the shared database (groups this user joined).
    func sharedZoneIDs() throws -> [CKRecordZone.ID]
    /// `Group-*` zones in the private database (groups this user owns).
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID]
    /// A silent push when anything in the shared database changes (members' devices).
    func ensureSharedSubscription() throws
    var container: CKContainer { get }
}

enum GroupCloudWait {
    struct OnMainThread: Error {}

    /// Runs async CloudKit work and waits for it on the calling (background) thread.
    static func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        if Thread.isMainThread { throw OnMainThread() }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        return try result.get()
    }
}

final class CloudKitGroupBackend: GroupCloudBackend, @unchecked Sendable {
    static let sharedSubscriptionId = "nituva-group-changes"
    /// Made on first use: creating a container is not free, and most launches never touch groups.
    lazy var container = CKContainer(identifier: SyncCloudRecordFormat.containerId)
    private let lock = NSLock()
    private var cachedUserRecordName: String?
    private var subscribed = false

    private func database(_ scope: CKDatabase.Scope) -> CKDatabase {
        scope == .shared ? container.sharedCloudDatabase : container.privateCloudDatabase
    }

    func currentUserRecordName() throws -> String {
        if let cached = lock.withLock({ cachedUserRecordName }) { return cached }
        let name = try GroupCloudWait.run { try await self.container.userRecordID().recordName }
        lock.withLock { cachedUserRecordName = name }
        return name
    }

    func createZone(_ zoneID: CKRecordZone.ID) throws {
        let db = container.privateCloudDatabase
        let result = try GroupCloudWait.run { try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: []) }
        if case .failure(let error)? = result.saveResults[zoneID] { throw error }
    }

    func deleteZone(_ zoneID: CKRecordZone.ID) throws {
        let db = container.privateCloudDatabase
        let result = try GroupCloudWait.run { try await db.modifyRecordZones(saving: [], deleting: [zoneID]) }
        if case .failure(let error)? = result.deleteResults[zoneID] {
            if (error as? CKError)?.code == .zoneNotFound { return }
            throw error
        }
    }

    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? {
        let db = database(scope)
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        do {
            return try GroupCloudWait.run { try await db.record(for: id) } as? CKShare
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare {
        let db = database(scope)
        let result = try GroupCloudWait.run {
            try await db.modifyRecords(saving: [share], deleting: [], savePolicy: .changedKeys)
        }
        switch result.saveResults[share.recordID] {
        case .success(let saved)?: return saved as? CKShare ?? share
        case .failure(let error)?: throw error
        case nil: return share
        }
    }

    func leaveShare(zoneID: CKRecordZone.ID) throws {
        let db = container.sharedCloudDatabase
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        let result = try GroupCloudWait.run { try await db.modifyRecords(saving: [], deleting: [id]) }
        if case .failure(let error)? = result.deleteResults[id] {
            let code = (error as? CKError)?.code
            if code == .unknownItem || code == .zoneNotFound { return }
            throw error
        }
    }

    func accept(_ metadata: CKShare.Metadata) throws {
        let container = self.container
        _ = try GroupCloudWait.run { try await container.accept(metadata) }
    }

    func sharedZoneIDs() throws -> [CKRecordZone.ID] {
        let db = container.sharedCloudDatabase
        return try GroupCloudWait.run { try await db.allRecordZones() }.map(\.zoneID)
    }

    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] {
        let db = container.privateCloudDatabase
        return try GroupCloudWait.run { try await db.allRecordZones() }.map(\.zoneID)
            .filter { $0.zoneName.hasPrefix("Group-") }
    }

    func ensureSharedSubscription() throws {
        guard !lock.withLock({ subscribed }) else { return }
        let subscription = CKDatabaseSubscription(subscriptionID: Self.sharedSubscriptionId)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        let db = container.sharedCloudDatabase
        _ = try GroupCloudWait.run { try await db.modifySubscriptions(saving: [subscription], deleting: []) }
        lock.withLock { subscribed = true }
    }
}
