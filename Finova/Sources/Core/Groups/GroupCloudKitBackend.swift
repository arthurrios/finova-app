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
    /// Owner: adds an iCloud user (by their record name in the sync container) to the zone-wide
    /// share of an owned group zone, read-only or read-write. Moving a Drive group to iCloud.
    func addShareParticipant(userRecordName: String, readOnly: Bool, zoneID: CKRecordZone.ID) throws
    /// A participant: accepts the share behind an iCloud share URL. Fails until the owner added
    /// this user (`isNotAParticipantYet`). Returns the group zone the share opens.
    func acceptShare(url: URL) throws -> CKRecordZone.ID
    /// Owner: the URL of the zone-wide share of an owned group zone, made if missing (no one is
    /// added to it).
    func groupShareURL(zoneID: CKRecordZone.ID, title: String) throws -> URL
    /// Owner: this iCloud user took the share of an owned zone.
    func hasAccepted(userRecordName: String, zoneID: CKRecordZone.ID) throws -> Bool
    /// Owner: takes an iCloud user out of the share of an owned zone.
    func removeShareParticipant(userRecordName: String, zoneID: CKRecordZone.ID) throws
    /// Owner: the zones made for the limited people of a group (`FamilyParts`).
    func ownPartZoneIDs(groupId: String) throws -> [CKRecordZone.ID]
}

extension GroupCloudBackend {
    private func participant(_ name: String, in share: CKShare?) -> CKShare.Participant? {
        share?.participants.first { $0.role != .owner && $0.userIdentity.userRecordID?.recordName == name }
    }

    func hasAccepted(userRecordName: String, zoneID: CKRecordZone.ID) throws -> Bool {
        participant(userRecordName, in: try fetchShare(zoneID: zoneID, scope: .private))?.acceptanceStatus == .accepted
    }

    func removeShareParticipant(userRecordName: String, zoneID: CKRecordZone.ID) throws {
        guard let share = try fetchShare(zoneID: zoneID, scope: .private),
              let person = participant(userRecordName, in: share) else { return }
        share.removeParticipant(person)
        try saveShare(share, scope: .private)
    }

    func ownPartZoneIDs(groupId: String) throws -> [CKRecordZone.ID] { [] }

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
    /// `timeout` seconds. `lastSign`: when the work last showed it is still going (a long upload
    /// reports every batch); the limit then counts from that moment, so slow work is never cut.
    static func run<T>(timeout: TimeInterval = defaultTimeout, lastSign: (() -> Date)? = nil,
                       _ work: @escaping @Sendable () async throws -> T) throws -> T {
        if Thread.isMainThread { throw OnMainThread() }
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box<T>()
        let task = Task.detached {
            do { box.set(.success(try await work())) } catch { box.set(.failure(error)) }
            semaphore.signal()
        }
        let started = Date()
        var left = timeout
        while left > 0, semaphore.wait(timeout: .now() + left) != .success {
            guard let lastSign else { break }
            left = timeout - Date().timeIntervalSince(max(started, lastSign()))
        }
        guard let result = box.get() else {
            task.cancel()
            logWarning("[Groups] CloudKit call gave no answer in \(Int(timeout)) s")
            throw TimedOut()
        }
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

    #if DEMO
    @available(*, unavailable, message: "The Demo build has no iCloud: see DemoNoICloud.swift")
    #endif
    init() {}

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

    func ownPartZoneIDs(groupId: String) throws -> [CKRecordZone.ID] {
        let db = container.privateCloudDatabase
        return try GroupCloudWait.run { try await db.allRecordZones() }.map(\.zoneID)
            .filter { FamilyParts.groupId(ofZone: $0.zoneName) == groupId }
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
