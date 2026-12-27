//
//  CloudAccountEraser.swift
//  Finova
//
//  Deleting the Nituva account also deletes its sync copy (Arthur, 2026-12-11; the privacy text
//  promises it). Only this login's OWN space is touched:
//  - iCloud: the zone `SyncCloudRecordFormat.zoneName(account:)` in the private database of
//    `iCloud.com.arthurrios.FinanceApp.sync`. Never another zone, never the shared database (group
//    spaces: see `OwnedGroupSpaces`), never the old `iCloud.com.arthurrios.Finova` container.
//  - Google Drive: the app data folder files whose `space` property is this uid.
//  A space whose owner marker names another login is left alone and reported.
//
//  A failure is never hidden: the result lists each cloud that still holds data and why, so the
//  screen can offer "Try again" or the steps to delete it by hand.
//

import CloudKit
import Foundation

/// Why one cloud's copy could not be deleted.
enum CloudEraseProblem: Equatable {
    /// No network, or the cloud did not answer.
    case offline
    /// iCloud is signed out on this device, or Google Drive is not connected.
    case signedOut
    /// The space's owner marker names another login. Nothing was deleted.
    case otherAccount
    /// Anything else, with the cloud's own words (logs only).
    case failed(String)
}

struct CloudEraseResult: Equatable {
    /// Clouds whose copy is gone now (or that never had one).
    var erased: [SyncPlace] = []
    /// Clouds this device never used and cannot reach: nothing known to delete there.
    var skipped: [SyncPlace] = []
    /// Clouds that may still hold the account's data.
    var failed: [SyncPlace: CloudEraseProblem] = [:]
    /// The cloud account seen during the delete (iCloud user record name, Google email), so a
    /// later retry only runs against that same cloud account.
    var identities: [SyncPlace: String] = [:]

    var succeeded: Bool { failed.isEmpty }
}

/// The name a deleted account's marker carries: the hashed zone name, the same on iOS, Android,
/// iCloud and Drive. Never the uid itself.
enum AccountDeletedMarker {
    static func tag(account: String) -> String { SyncCloudRecordFormat.zoneName(account: account) }
}

/// One cloud's side of the account delete. The app uses iCloud and Google Drive; tests use fakes.
/// Every call may wait on the network: never on the main thread.
protocol CloudSpaceEraser: AnyObject {
    var place: SyncPlace { get }
    /// iCloud signed in / Google Drive connected on this device.
    func isReachable() throws -> Bool
    /// The login written in the space's owner marker, or nil when there is none (or no space).
    func ownerMarker() throws -> String?
    /// Deletes the whole space. A space that does not exist counts as deleted.
    func eraseSpace() throws
    /// True when nothing of the space is left (checked after `eraseSpace`).
    func spaceIsGone() throws -> Bool
    /// The cloud account this device uses there (iCloud user record name, Google email), or nil.
    func cloudIdentity() throws -> String?
    /// Writes the "account deleted" marker OUTSIDE the space, before the space is deleted. Other
    /// devices of the login check it before every run and stop (`DeletedAccountGuard`), so a push
    /// from a device that is still signed in can not bring the copy back.
    func writeDeletedMarker() throws
    func hasDeletedMarker() throws -> Bool
}

enum CloudAccountEraser {
    /// Deletes `account`'s space in each cloud. `usedPlaces` are the clouds this device synced with
    /// for this login: those must be reachable, or the delete counts as failed. Another cloud is
    /// still cleaned when it can be reached (another device may have used it), and skipped quietly
    /// when not (most users never turned sync on).
    ///
    /// `expectedIdentities` (a retry): a cloud whose account is not the one seen at the delete is
    /// not touched (another Apple ID or Google account on the phone now) and stays to do.
    static func erase(account: String, erasers: [CloudSpaceEraser], usedPlaces: Set<SyncPlace>,
                      expectedIdentities: [SyncPlace: String] = [:]) -> CloudEraseResult {
        var result = CloudEraseResult()
        for eraser in erasers {
            let place = eraser.place
            let used = usedPlaces.contains(place)
            do {
                guard try eraser.isReachable() else {
                    if used { result.failed[place] = .signedOut } else { result.skipped.append(place) }
                    continue
                }
                let identity = try eraser.cloudIdentity()
                if let identity { result.identities[place] = identity }
                if let expected = expectedIdentities[place], expected != identity {
                    result.identities[place] = expected
                    result.failed[place] = .signedOut
                    continue
                }
                if let owner = try eraser.ownerMarker(), owner != account {
                    // Should never happen (the space is named after this uid). Never delete it.
                    logWarning("[AccountDelete] \(place.displayName) space has another owner; left alone")
                    if used { result.failed[place] = .otherAccount } else { result.skipped.append(place) }
                    continue
                }
                try eraser.writeDeletedMarker()
                try eraser.eraseSpace()
                guard try eraser.spaceIsGone() else {
                    if used { result.failed[place] = .failed("files are still there after the delete") } else { result.skipped.append(place) }
                    continue
                }
                result.erased.append(place)
            } catch {
                let problem = classify(error)
                // A cloud this device never synced with is best effort: any failure there (no
                // network, the SyncDeleted type missing in Production, Drive refusing the marker)
                // is logged only. A user who never synced is never blocked from deleting.
                if !used {
                    result.skipped.append(place)
                } else {
                    result.failed[place] = problem
                }
                logWarning("[AccountDelete] \(place.displayName) copy not deleted: \(error)")
            }
        }
        return result
    }

    static func classify(_ error: Error) -> CloudEraseProblem {
        if let ck = error as? CKError {
            switch ck.code {
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                return .offline
            case .notAuthenticated:
                return .signedOut
            default:
                return .failed("iCloud \(ck.code.rawValue): \(ck.localizedDescription)")
            }
        }
        if let drive = error as? DriveSyncError {
            switch drive {
            case .notConnected: return .signedOut
            case .http(let code, _) where code == 401: return .signedOut
            case .http(let code, _) where code == 429 || code >= 500: return .offline
            default: return .failed(drive.localizedDescription)
            }
        }
        if (error as NSError).domain == NSURLErrorDomain { return .offline }
        return .failed("\(error)")
    }
}

// MARK: - Other devices of a deleted account

/// Checked before every sync run on every device. A device that is still signed in to a deleted
/// account (an iPad, a Mac, an Android phone) would otherwise send its rows again and rebuild the
/// copy: a device before its first full download may still send inserts, and pending rows are
/// sent whatever the cloud holds. With the marker found, nothing is sent: the space is deleted
/// again (a push that raced the delete) and sync stops.
enum DeletedAccountGuard {
    /// True when the account was deleted: the caller turns sync off and signs out.
    static func accountWasDeleted(eraser: CloudSpaceEraser) throws -> Bool {
        guard try eraser.hasDeletedMarker() else { return false }
        do { try eraser.eraseSpace() } catch {
            logWarning("[AccountDelete] \(eraser.place.displayName) space of a deleted account not removed again: \(error)")
        }
        return true
    }
}

// MARK: - Family groups

enum OwnedGroupSpaces {
    /// Arthur's rule (2026-12-11). When the OWNER deletes the account, the app warns first and then
    /// deletes each iCloud group zone it owns (the CKShare goes with it, so members lose access).
    /// A MEMBER's account delete deletes nothing of the group: the member's rows stay, shown as
    /// "Former member", and the share is left. Drive groups (testers only in 2.0) work the same way:
    /// an owned folder goes to the owner's Drive trash, a joined one is left.
    /// The plan is made before the account delete (`prepareForAccountDeletion`). Returns nil when
    /// nothing is left to do.
    static func deleteOwnedGroupSpaces(account: String, defaults: PendingJobStore = SyncedKeychainJobs.shared,
                                       service: () -> GroupCloudKitService = { .shared }) -> CloudEraseProblem? {
        guard PendingGroupExits(defaults: defaults).all[account] != nil else { return nil }
        return service().finishAccountDeletion(account: account).map(CloudAccountEraser.classify)
    }
}

// MARK: - iCloud

/// This login's zone in the sync container's PRIVATE database. Nothing else.
final class CloudKitSpaceEraser: CloudSpaceEraser, @unchecked Sendable {
    let place = SyncPlace.icloud
    private let container: CKContainer
    private let database: CKDatabase
    let zoneID: CKRecordZone.ID

    #if DEMO
    @available(*, unavailable, message: "The Demo build has no iCloud: see DemoNoICloud.swift")
    #endif
    init(account: String) {
        container = CKContainer(identifier: SyncCloudRecordFormat.containerId)
        database = container.privateCloudDatabase
        zoneID = CKRecordZone.ID(zoneName: SyncCloudRecordFormat.zoneName(account: account))
    }

    private func wait<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        if Thread.isMainThread { throw CloudKitSyncError.onMainThread }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        return try result.get()
    }

    func isReachable() throws -> Bool {
        try wait { try await self.container.accountStatus() } == .available
    }

    func ownerMarker() throws -> String? {
        let ownerID = CKRecord.ID(recordName: SyncCloudRecordFormat.ownerName, zoneID: zoneID)
        do {
            let record = try wait { try await self.database.record(for: ownerID) }
            return record["account"] as? String
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    func eraseSpace() throws {
        let zoneID = zoneID
        do {
            let results = try wait { try await self.database.modifyRecordZones(saving: [], deleting: [zoneID]) }
            if case .failure(let error) = results.deleteResults[zoneID] {
                if let ck = error as? CKError, ck.code == .zoneNotFound { return }
                throw error
            }
        } catch let error as CKError where error.code == .zoneNotFound {
            return
        }
    }

    static let deletedType = "SyncDeleted"

    /// In the DEFAULT zone of the private database: outside the deleted zone, so it survives it.
    private var markerID: CKRecord.ID {
        CKRecord.ID(recordName: "deleted-\(zoneID.zoneName)", zoneID: CKRecordZone.default().zoneID)
    }

    func cloudIdentity() throws -> String? {
        try wait { try await self.container.userRecordID() }.recordName
    }

    func writeDeletedMarker() throws {
        let record = CKRecord(recordType: Self.deletedType, recordID: markerID)
        record["space"] = zoneID.zoneName
        record["deletedAt"] = Date()
        let id = markerID
        let results = try wait {
            try await self.database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        }
        if case .failure(let error) = results.saveResults[id] { throw error }
    }

    func hasDeletedMarker() throws -> Bool {
        let id = markerID
        do {
            _ = try wait { try await self.database.record(for: id) }
            return true
        } catch let error as CKError where error.code == .unknownItem {
            return false
        }
    }

    func spaceIsGone() throws -> Bool {
        let zoneID = zoneID
        do {
            _ = try wait { try await self.database.recordZone(for: zoneID) }
            return false
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
            return true
        }
    }
}

// MARK: - Google Drive

/// The app data folder files of this login's space (`space = uid`). Nothing else.
final class DriveSpaceEraser: CloudSpaceEraser {
    let place = SyncPlace.drive
    private let api: DriveAPI
    private let space: String
    private let connected: () -> Bool

    private let identity: () -> String?

    init(api: DriveAPI, space: String, connected: @escaping () -> Bool, identity: @escaping () -> String? = { nil }) {
        self.api = api
        self.space = space
        self.connected = connected
        self.identity = identity
    }

    func isReachable() throws -> Bool { connected() }
    func cloudIdentity() throws -> String? { identity() }

    /// No `space` property, so deleting the space never removes it. Same form on Android.
    private var markerProperties: [String: String] {
        ["kind": "deleted", "deleted": AccountDeletedMarker.tag(account: space)]
    }

    func writeDeletedMarker() throws {
        guard try !hasDeletedMarker() else { return }
        let body = try JSONEncoder().encode(["deletedAt": ISO8601DateFormatter().string(from: Date())])
        _ = try api.create(name: "deleted.\(AccountDeletedMarker.tag(account: space)).json",
                           properties: markerProperties, data: body)
    }

    func hasDeletedMarker() throws -> Bool { try !api.list(properties: markerProperties).isEmpty }

    func ownerMarker() throws -> String? {
        try api.list(properties: ["space": space, "kind": "owner"]).first?.appProperties?["account"]
    }

    func eraseSpace() throws {
        // A file already gone (another device deleting at the same time) is fine: the list after
        // the delete decides.
        var lastError: Error?
        for file in try api.list(properties: ["space": space]) {
            do { try api.delete(id: file.id) } catch DriveSyncError.http(404, _) {} catch { lastError = error }
        }
        if let lastError { throw lastError }
    }

    func spaceIsGone() throws -> Bool { try api.list(properties: ["space": space]).isEmpty }
}

// MARK: - Retry after a failure

/// Where the account-delete jobs wait (`PendingCloudErase`, `PendingGroupExits`). The app: this
/// login's iCloud Keychain (`SyncedKeychainJobs`), so a job survives reinstall and a lost phone (the
/// login's other phones finish it). Tests: a `UserDefaults` suite.
protocol PendingJobStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: PendingJobStore {}

/// Account-delete jobs in the synced iCloud Keychain (one item per job list, synchronizable, after
/// first unlock). A list an older build kept in UserDefaults moves here on first read.
final class SyncedKeychainJobs: PendingJobStore {
    static let shared = SyncedKeychainJobs()
    private let service = "com.arthurrios.finova.accountdelete"
    private let lock = NSLock()
    private let legacy: UserDefaults

    init(legacy: UserDefaults = .standard) { self.legacy = legacy }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: key, kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }

    func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        var read = query(key)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data { return data }
        guard let old = legacy.data(forKey: key) else { return nil }
        if write(old, key) { legacy.removeObject(forKey: key) }
        return old
    }

    func set(_ value: Any?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let data = value as? Data {
            write(data, key)
        } else {
            SecItemDelete(query(key) as CFDictionary)
        }
        legacy.removeObject(forKey: key)
    }

    @discardableResult
    private func write(_ data: Data, _ key: String) -> Bool {
        let found = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if found == errSecSuccess { return true }
        guard found == errSecItemNotFound else { return false }
        var add = query(key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// Accounts whose cloud copy is not deleted yet: the OLD uid, the clouds it used, and the cloud
/// accounts seen at the delete. Written BEFORE the Firebase delete (waiting for it), confirmed when
/// Firebase says the account is gone, and kept until the cloud delete works, so a launch tries
/// again quietly. In the synced keychain (`SyncedKeychainJobs`).
struct PendingCloudErase {
    struct Entry: Codable, Equatable {
        var places: Set<SyncPlace>
        var identities: [SyncPlace: String] = [:]
        /// True from just before the Firebase delete until Firebase answers. Such an entry never
        /// deletes anything: the account may still exist (a refused delete, a crash before the answer).
        var waitingForAccountDelete: Bool?
    }

    static let key = "account.delete.pendingCloudErase.v2"
    let defaults: PendingJobStore

    init(defaults: PendingJobStore = SyncedKeychainJobs.shared) { self.defaults = defaults }

    /// The launch retry: which stored accounts run now, and which waiting entries go (their account
    /// is signed in here, so its delete did not happen). `firebaseUid`: Firebase's signed-in user, if
    /// any. A confirmed entry runs unless Firebase is signed in AS that account; the remembered uid
    /// does not matter (a deleted account stays remembered until sign-out).
    static func retryPlan(_ entries: [String: Entry], firebaseUid: String?) -> (run: [String], drop: [String]) {
        var run: [String] = []
        var drop: [String] = []
        for (account, entry) in entries.sorted(by: { $0.key < $1.key }) {
            if entry.waitingForAccountDelete == true {
                if account == firebaseUid { drop.append(account) }
            } else if account != firebaseUid {
                run.append(account)
            }
        }
        return (run, drop)
    }

    var all: [String: Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded
    }

    func set(_ account: String, _ entry: Entry) {
        var map = all
        map[account] = entry
        save(map)
    }

    func remove(_ account: String) {
        var map = all
        map[account] = nil
        save(map)
    }

    private func save(_ map: [String: Entry]) {
        defaults.set(try? JSONEncoder().encode(map), forKey: Self.key)
    }
}
