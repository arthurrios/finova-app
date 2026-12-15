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
    /// A push (alert + content-available) when anything in the shared database changes (members'
    /// devices). `GroupPushAlert`.
    func ensureSharedSubscription() throws
    /// Owner: the same push for each owned group zone in the private database. `GroupPushAlert`.
    func ensureOwnedZoneSubscriptions(_ zoneIDs: [CKRecordZone.ID]) throws
    var container: CKContainer { get }
    /// Owner: adds an iCloud user (by their record name in the sync container) to the zone-wide
    /// share of an owned group zone, read-only or read-write. Moving a Drive group to iCloud.
    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws
    /// A participant: accepts the share behind an iCloud share URL. Fails until the owner added
    /// this user (`isNotAParticipantYet`). Returns the group zone the share opens.
    func acceptShare(url: URL) throws -> CKRecordZone.ID
    /// Owner: the URL of the zone-wide share of an owned group zone, made if missing (no one is
    /// added to it).
    func groupShareURL(zoneID: CKRecordZone.ID, title: String) throws -> URL
}

extension GroupCloudBackend {
    func ensureOwnedZoneSubscriptions(_ zoneIDs: [CKRecordZone.ID]) throws {}

    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws {
        throw GroupServiceError.noShare
    }

    func acceptShare(url: URL) throws -> CKRecordZone.ID { throw GroupServiceError.noShare }

    func groupShareURL(zoneID: CKRecordZone.ID, title: String) throws -> URL {
        let share = try fetchShare(zoneID: zoneID, scope: .private) ?? {
            let share = CKShare(recordZoneID: zoneID)
            share[CKShare.SystemFieldKey.title] = title
            share.publicPermission = .none
            return share
        }()
        if let url = share.url { return url }
        guard let url = try saveShare(share, scope: .private).url else { throw GroupServiceError.noShare }
        return url
    }
}

extension CKError {
    /// The share is not open to this user yet (the owner's phone has not added them).
    var isNotAParticipantYet: Bool {
        [.participantMayNeedVerification, .permissionFailure, .unknownItem, .notAuthenticated].contains(code)
    }
}

enum GroupCloudWait {
    struct OnMainThread: Error {}
    /// CloudKit did not answer in time. The call may still finish later; the next run sees it.
    struct TimedOut: Error {}

    /// The longest one CloudKit call may block a run. Without a limit, a call that never answered
    /// held the sync queue (and its background time) forever, and iOS ended the app.
    static let defaultTimeout: TimeInterval = 60

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<T, Error>?
        func set(_ result: Result<T, Error>) { lock.withLock { value = result } }
        func get() -> Result<T, Error>? { lock.withLock { value } }
    }

    /// Runs async CloudKit work and waits for it on the calling (background) thread, at most
    /// `timeout` seconds.
    static func run<T>(timeout: TimeInterval = defaultTimeout,
                       _ work: @escaping @Sendable () async throws -> T) throws -> T {
        if Thread.isMainThread { throw OnMainThread() }
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box<T>()
        let task = Task.detached {
            do { box.set(.success(try await work())) } catch { box.set(.failure(error)) }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success, let result = box.get() else {
            task.cancel()
            logWarning("[Groups] CloudKit call gave no answer in \(Int(timeout)) s")
            throw TimedOut()
        }
        return try result.get()
    }
}

final class CloudKitGroupBackend: GroupCloudBackend, @unchecked Sendable {
    /// Made on first use: creating a container is not free, and most launches never touch groups.
    lazy var container = CKContainer(identifier: SyncCloudRecordFormat.containerId)
    private let lock = NSLock()
    private var cachedUserRecordName: String?
    private var subscribed = false
    /// Owned group zones whose zone subscription was saved in this process.
    private var subscribedZones: Set<String> = []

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

    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws {
        guard let share = try fetchShare(zoneID: zoneID, scope: .private) else { throw GroupServiceError.noShare }
        let container = self.container
        let id = CKRecord.ID(recordName: userRecordName)
        let participant = try GroupCloudWait.run { try await container.shareParticipant(forUserRecordID: id) }
        let permission: CKShare.ParticipantPermission = readOnly ? .readOnly : .readWrite
        if let existing = share.participants.first(where: { $0.userIdentity.userRecordID?.recordName == userRecordName }) {
            guard existing.permission != permission else { return }
            existing.permission = permission
        } else {
            participant.permission = permission
            share.addParticipant(participant)
        }
        try saveShare(share, scope: .private)
    }

    func acceptShare(url: URL) throws -> CKRecordZone.ID {
        let container = self.container
        let metadata = try GroupCloudWait.run { try await container.shareMetadata(for: url) }
        try accept(metadata)
        return metadata.share.recordID.zoneID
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
        let subscription = CKDatabaseSubscription(subscriptionID: GroupPushAlert.memberSubscriptionId)
        subscription.notificationInfo = GroupPushAlert.notificationInfo()
        let db = container.sharedCloudDatabase
        // The old silent one goes in the same call; "not there" for it is fine.
        let result = try GroupCloudWait.run {
            try await db.modifySubscriptions(saving: [subscription],
                                             deleting: [GroupPushAlert.legacyMemberSubscriptionId])
        }
        if case .failure(let error)? = result.saveResults[GroupPushAlert.memberSubscriptionId] { throw error }
        lock.withLock { subscribed = true }
    }

    func ensureOwnedZoneSubscriptions(_ zoneIDs: [CKRecordZone.ID]) throws {
        let missing = lock.withLock { zoneIDs.filter { !subscribedZones.contains($0.zoneName) } }
        guard !missing.isEmpty else { return }
        let subscriptions = missing.map { zoneID -> CKRecordZoneSubscription in
            let subscription = CKRecordZoneSubscription(
                zoneID: zoneID, subscriptionID: GroupPushAlert.ownerSubscriptionId(zoneName: zoneID.zoneName))
            subscription.notificationInfo = GroupPushAlert.notificationInfo()
            return subscription
        }
        let db = container.privateCloudDatabase
        let result = try GroupCloudWait.run { try await db.modifySubscriptions(saving: subscriptions, deleting: []) }
        var firstError: Error?
        for zoneID in missing {
            switch result.saveResults[GroupPushAlert.ownerSubscriptionId(zoneName: zoneID.zoneName)] {
            case .success?: lock.withLock { _ = subscribedZones.insert(zoneID.zoneName) }
            case .failure(let error)?: firstError = firstError ?? error
            case nil: break
            }
        }
        if let firstError { throw firstError }
    }
}
