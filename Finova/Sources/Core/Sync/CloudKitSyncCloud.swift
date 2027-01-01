//
//  CloudKitSyncCloud.swift
//  Finova
//
//  The `SyncCloud` of iCloud, on `CKSyncEngine` (cloud sync plan step 5, Development only).
//
//  Layout (docs/sync-wire-format.md section 6):
//  - Container `iCloud.com.arthurrios.FinanceApp.sync`, private database, zone `FinovaSync`.
//    Never the old `iCloud.com.arthurrios.Finova` container.
//  - One record type for every table, `SyncRow`, named `<t>.<id>`. `payload` and `clocks` are
//    encrypted JSON of the whole row. The owner marker is the `SyncOwner` record `owner`.
//
//  Rules this file enforces:
//  - A record is never deleted. A delete is the `_deleted` field (plan R2). A record or zone that
//    disappears from the cloud deletes nothing on the device.
//  - When the server copy changed since this device last saw it, the two are merged field by
//    field by clock before the save is tried again. A whole row never overwrites a newer field.
//
//  `SyncSession` calls this class from its own background queue. Each call waits for CloudKit,
//  so it must never run on the main thread.
//

import CloudKit
import CryptoKit
import Foundation

enum CloudKitSyncError: Error, CustomStringConvertible {
    case onMainThread
    case notOwned(String)
    case sendFailed([String])
    case badRecord(String)

    var description: String {
        switch self {
        case .onMainThread: return "CloudKit sync must not run on the main thread"
        case .notOwned(let account): return "The iCloud sync space belongs to another account (\(account.prefix(6))…)"
        case .sendFailed(let reasons):
            return "iCloud could not save \(reasons.count) rows: \(reasons.prefix(2).joined(separator: "; "))"
        case .badRecord(let name): return "Unreadable sync record \(name)"
        }
    }
}

/// Pure helpers, kept apart so the tests can check them without CloudKit.
enum SyncCloudRecordFormat {
    static let containerId = "iCloud.com.arthurrios.FinanceApp.sync"
    static let zoneName = "FinovaSync"

    /// Each login has its own zone (Arthur, 2026-12-11: "own space per login"): a test login and a
    /// real login on one iCloud account never share rows. The uid is hashed, not stored in the name.
    static func zoneName(account: String) -> String {
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(zoneName)-\(digest.prefix(16))"
    }
    static let rowType = "SyncRow"
    static let ownerType = "SyncOwner"
    static let ownerName = "owner"
    static let wireVersion: Int64 = 1

    static func recordName(table: String, id: String) -> String { "\(table).\(id)" }

    /// `<t>.<id>`. The id may hold dots (`builtin.food`); the table never does.
    static func split(recordName: String) -> (table: String, id: String)? {
        guard let dot = recordName.firstIndex(of: ".") else { return nil }
        let table = String(recordName[..<dot])
        let id = String(recordName[recordName.index(after: dot)...])
        return table.isEmpty || id.isEmpty ? nil : (table, id)
    }

    static func encodePayload(_ values: [String: SyncValue]) -> String {
        let data = (try? JSONEncoder().encode(values)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func encodeClocks(_ clocks: [String: HybridLogicalClock]) -> String {
        let data = (try? JSONEncoder().encode(clocks.mapValues(\.description))) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func decode(payload: String, clocks: String) -> SyncRowState? {
        guard let values = try? JSONDecoder().decode([String: SyncValue].self, from: Data(payload.utf8)),
              let texts = try? JSONDecoder().decode([String: String].self, from: Data(clocks.utf8))
        else { return nil }
        return SyncRowState(values: values, clocks: texts.compactMapValues(HybridLogicalClock.init))
    }

    /// The row to save when the server copy changed meanwhile: per field, the newer clock wins.
    /// A field only one side has is kept. A field without a clock on our side is not sent.
    static func merge(server: SyncRowState, ours: SyncChange) -> SyncRowState {
        var merged = server
        for (field, value) in ours.values {
            guard let clock = ours.clocks[field] else { continue }
            if let theirs = server.clocks[field], theirs >= clock { continue }
            merged.values[field] = value
            merged.clocks[field] = clock
        }
        return merged
    }
}

final class CloudKitSyncCloud: SyncCloud, CKSyncEngineDelegate, @unchecked Sendable {
    private let container: CKContainer
    private let database: CKDatabase
    /// Private (personal zone, groups this login owns) or shared (groups this login joined).
    private let scope: CKDatabase.Scope
    private let zoneID: CKRecordZone.ID
    /// This login's zone name: other zones in the same iCloud database are never read or written.
    var zoneName: String { zoneID.zoneName }
    private let systemFields: SyncSystemFieldsCache

    private let lock = NSLock()
    private var engine: CKSyncEngine?
    /// The pull token the engine was made from, or the last one `pull` returned.
    private var engineToken: String?
    private var latestToken: String?
    private var fetched: [SyncChange] = []
    private var fetchedRemovals: Set<SyncRowKey> = []
    private var fetchProblems: [String] = []
    /// Called while a pull runs, with the number of records received so far (progress screen).
    /// Set from the sync queue, read on CloudKit's callback thread: always under `lock`.
    var onFetched: ((Int) -> Void)? {
        get { lock.withLock { fetchedHandler } }
        set { lock.withLock { fetchedHandler = newValue } }
    }
    private var fetchedHandler: ((Int) -> Void)?
    private var outgoing: [CKRecord.ID: SyncChange] = [:]
    private var serverCopies: [CKRecord.ID: CKRecord] = [:]
    private var sendFailures: [CKRecord.ID: String] = [:]
    private var storageFull = false
    /// The longest wait iCloud asked for on a refused record in the last send.
    private var throttledFor: TimeInterval = 0
    /// How often each record went back in the queue during this push (`sendAgain`).
    private var resends: [CKRecord.ID: Int] = [:]
    /// The engine's last event: a long download or upload that still reports is not a hung one.
    private var lastEvent = Date.distantPast

    /// The zone was deleted in iCloud (the user removed the app's iCloud data, or `wipe-cloud`).
    /// The next run sends every row again. Nothing local is deleted.
    private(set) var zoneWasDeleted = false
    /// The iCloud account changed or signed out. Sync stops; local data stays (case C20).
    private(set) var accountChanged = false

    #if DEMO
    @available(*, unavailable, message: "The Demo build has no iCloud: see DemoNoICloud.swift")
    #endif
    init(systemFields: SyncSystemFieldsCache, account: String) {
        zoneID = CKRecordZone.ID(zoneName: SyncCloudRecordFormat.zoneName(account: account))
        container = CKContainer(identifier: SyncCloudRecordFormat.containerId)
        database = container.privateCloudDatabase
        scope = .private
        self.systemFields = systemFields
    }

    /// A family group's zone (`Group-<groupId>`, docs/family-groups-build.md). The owner reaches it
    /// in the private database; a member in the shared database, with the zone ID from the share
    /// (owner name = the group owner). The same engine code runs; only a member never saves the
    /// zone (a shared zone can not be made by a participant). The per-account owner marker does not
    /// apply in a group (several accounts write the zone): `GroupGuardedCloud` hides it.
    #if DEMO
    @available(*, unavailable, message: "The Demo build has no iCloud: see DemoNoICloud.swift")
    #endif
    init(systemFields: SyncSystemFieldsCache, scope: CKDatabase.Scope, zoneID: CKRecordZone.ID) {
        self.zoneID = zoneID
        container = CKContainer(identifier: SyncCloudRecordFormat.containerId)
        database = scope == .shared ? container.sharedCloudDatabase : container.privateCloudDatabase
        self.scope = scope
        self.systemFields = systemFields
    }

    func clearFlags() {
        lock.withLock { zoneWasDeleted = false; accountChanged = false }
    }

    // MARK: - Waiting

    /// iCloud answers "slow down" during a big upload or download (real run, 2026-12-11: rate
    /// limited halfway through a 5,247-record first upload, and the run stopped). Wait the time it
    /// asks for and try again, up to `throttleBudget` in all, so one run ends the job.
    static let defaultThrottleBudget: TimeInterval = 300
    /// The wait budget of a run. With two clouds the controller makes it short: a cloud that asks
    /// to wait long is left for later, and the other cloud goes on (both-at-once sync).
    var throttleBudget: TimeInterval {
        get { lock.withLock { budget } }
        set { lock.withLock { budget = newValue } }
    }
    private var budget = CloudKitSyncCloud.defaultThrottleBudget
    static let throttleCodes: Set<CKError.Code> = [.requestRateLimited, .serviceUnavailable, .zoneBusy]

    static func throttleDelay(_ error: Error) -> TimeInterval? {
        guard let ck = error as? CKError, throttleCodes.contains(ck.code) else { return nil }
        return min(max(ck.retryAfterSeconds ?? 5, 1), 60)
    }

    /// Waiting done in this run, shared by every call: the budget is per run, not per call.
    private var throttleWaited: TimeInterval = 0
    /// Asked between waits: false (sync turned off, signed out) ends the wait at once.
    var shouldKeepWaiting: () -> Bool = { true }

    /// Starts a run's wait budget. The controller calls it before each run.
    func beginRun() { lock.withLock { throttleWaited = 0 } }

    /// Sleeps `delay` within the run's budget, in 1 s steps so a stop is seen quickly.
    /// False when the budget is spent or the run should stop: the caller gives up, and the next run
    /// goes on where this one ended (every saved record stays saved).
    private func throttleSleep(_ delay: TimeInterval) -> Bool {
        let allowed = lock.withLock { throttleWaited + delay <= budget }
        guard allowed, shouldKeepWaiting() else { return false }
        var left = delay
        while left > 0 {
            Thread.sleep(forTimeInterval: min(1, left))
            left -= 1
            if !shouldKeepWaiting() { return false }
        }
        lock.withLock { throttleWaited += delay }
        return true
    }

    /// The longest the sync engine may stay silent inside one fetch or send.
    static let engineSilence: TimeInterval = 120
    /// A delete of the whole space: giving up early would say "failed" while it still goes on.
    private static let deleteTimeout: TimeInterval = 300

    private func wait<T>(timeout: TimeInterval = GroupCloudWait.defaultTimeout,
                         _ work: @escaping @Sendable () async throws -> T) throws -> T {
        try retryingThrottle { try GroupCloudWait.run(timeout: timeout, work) }
    }

    /// A fetch or a send. Without a limit, one that never ended held the sync queue for good: the
    /// Sync screen kept loading and no family group synced either (Arthur, 2026-12-31). The silent
    /// engine is dropped; the next run makes a new one from the last SAVED pull position, so
    /// nothing is skipped and unsent rows are still unsent.
    private func waitForEngine(_ work: @escaping @Sendable () async throws -> Void) throws {
        try retryingThrottle {
            do {
                try GroupCloudWait.run(timeout: Self.engineSilence,
                                       lastSign: { self.lock.withLock { self.lastEvent } }, work)
            } catch let error as GroupCloudWait.TimedOut {
                lock.withLock { engine = nil; engineToken = nil; outgoing = [:]; serverCopies = [:] }
                throw error
            }
        }
    }

    private func retryingThrottle<T>(_ call: () throws -> T) throws -> T {
        while true {
            do {
                return try call()
            } catch {
                guard let delay = Self.throttleDelay(error) else { throw error }
                logWarning("[Sync] iCloud asked to wait \(Int(delay)) s")
                guard throttleSleep(delay) else { throw error }
            }
        }
    }

    func accountStatus() throws -> CKAccountStatus {
        try wait { try await self.container.accountStatus() }
    }

    // MARK: - Push

    static let subscriptionId = "nituva-sync-changes"
    private var subscribed = false

    /// Asks iCloud for a silent push to this device whenever the sync database changes, so an open
    /// app pulls another device's edit at once. Saving the same id again is harmless; it is saved
    /// once per launch.
    func ensureSubscription() throws {
        guard !lock.withLock({ subscribed }) else { return }
        let subscription = CKDatabaseSubscription(subscriptionID: Self.subscriptionId)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try wait { try await self.database.modifySubscriptions(saving: [subscription], deleting: []) }
        lock.withLock { subscribed = true }
    }

    /// True for a push from this sync container.
    static func isSyncPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: userInfo)?.containerIdentifier == SyncCloudRecordFormat.containerId
    }

    // MARK: - Owner marker

    private var ownerID: CKRecord.ID { CKRecord.ID(recordName: SyncCloudRecordFormat.ownerName, zoneID: zoneID) }

    func accountMarker() throws -> String? {
        do {
            let record = try wait { try await self.database.record(for: self.ownerID) }
            return record["account"] as? String
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    // MARK: - Space generation ("Start the cloud fresh")

    /// A second record of the owner type, its text in the same `account` field: the Production
    /// schema needs no new type or field.
    private var generationID: CKRecord.ID { CKRecord.ID(recordName: "generation", zoneID: zoneID) }

    func readGeneration() throws -> SyncSpaceGeneration? {
        do {
            let record = try wait { try await self.database.record(for: self.generationID) }
            return (record["account"] as? String).flatMap(SyncSpaceGeneration.init(text:))
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    func writeGeneration(_ generation: SyncSpaceGeneration) throws {
        let zone = CKRecordZone(zoneID: zoneID)
        _ = try wait { try await self.database.modifyRecordZones(saving: [zone], deleting: []) }
        let record = CKRecord(recordType: SyncCloudRecordFormat.ownerType, recordID: generationID)
        record["account"] = generation.text
        let id = generationID
        let results = try wait {
            try await self.database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        }
        if case .failure(let error) = results.saveResults[id] { throw error }
    }

    func claim(account: String) throws {
        let zone = CKRecordZone(zoneID: zoneID)
        _ = try wait { try await self.database.modifyRecordZones(saving: [zone], deleting: []) }
        let record = CKRecord(recordType: SyncCloudRecordFormat.ownerType, recordID: ownerID)
        record["account"] = account
        do {
            let results = try wait {
                try await self.database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
            }
            if case .failure(let error) = results.saveResults[ownerID] { throw error }
        } catch let error as CKError where error.code == .serverRecordChanged {
            let owner = error.serverRecord?["account"] as? String
            if owner != account { throw CloudKitSyncError.notOwned(owner ?? "?") }
        }
    }

    /// Deletes this login's sync zone (and only it). The test panel (Debug + Development) and
    /// "Start the cloud fresh" (the user confirms, a backup is taken first) call it.
    func deleteZone() throws {
        _ = try wait(timeout: Self.deleteTimeout) {
            try await self.database.modifyRecordZones(saving: [], deleting: [self.zoneID])
        }
        lock.withLock { engine = nil; engineToken = nil }
        systemFields.removeAll(zone: zoneID)
    }

    /// Send errors that mean "the saved copy of a record is wrong here": drop the copy, send again.
    static let sendRetryCodes: Set<CKError.Code> = [.unknownItem, .zoneNotFound, .partialFailure, .batchRequestFailed, .serverRecordChanged]

    /// The server's copies a send error carries: the error itself, or each row of a partial failure.
    static func conflictRecords(_ error: CKError) -> [CKRecord] {
        if error.code == .serverRecordChanged { return error.serverRecord.map { [$0] } ?? [] }
        guard let parts = error.partialErrorsByItemID else { return [] }
        return parts.values.compactMap { value in
            guard let ck = value as? CKError, ck.code == .serverRecordChanged else { return nil }
            return ck.serverRecord
        }
    }

    /// The records a send error names as missing on the server (all of them for a whole-batch error).
    static func staleRecordIDs(_ error: CKError) -> [CKRecord.ID] {
        guard let parts = error.partialErrorsByItemID else { return [] }
        return parts.compactMap { key, value in
            guard let id = key as? CKRecord.ID, let ck = value as? CKError,
                  ck.code == .unknownItem || ck.code == .zoneNotFound else { return nil }
            return id
        }
    }

    /// Apple's answer for one record, short enough for the Sync screen: the code's name and number.
    static func describe(_ error: CKError) -> String {
        let names: [CKError.Code: String] = [
            .unknownItem: "unknownItem", .zoneNotFound: "zoneNotFound", .serverRecordChanged: "serverRecordChanged",
            .batchRequestFailed: "batchRequestFailed", .invalidArguments: "invalidArguments",
            .permissionFailure: "permissionFailure", .constraintViolation: "constraintViolation",
            .serverRejectedRequest: "serverRejectedRequest", .limitExceeded: "limitExceeded",
            .quotaExceeded: "quotaExceeded", .notAuthenticated: "notAuthenticated", .badContainer: "badContainer",
            .missingEntitlement: "missingEntitlement", .assetFileNotFound: "assetFileNotFound",
            .referenceViolation: "referenceViolation", .requestRateLimited: "requestRateLimited",
            .userDeletedZone: "userDeletedZone", .internalError: "internalError",
        ]
        let name = names[error.code] ?? "code"
        return "\(name) \(error.code.rawValue): \(error.localizedDescription)"
    }

    // MARK: - Engine

    private func engine(for token: String?) -> CKSyncEngine {
        lock.lock()
        defer { lock.unlock() }
        if let engine, engineToken == token { return engine }
        engine = nil
        let state = token.flatMap(Self.decodeState)
        var configuration = CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self)
        configuration.automaticallySync = false
        let made = CKSyncEngine(configuration)
        engine = made
        engineToken = token
        latestToken = token
        return made
    }

    static func encodeState(_ state: CKSyncEngine.State.Serialization) -> String? {
        (try? JSONEncoder().encode(state)).map { $0.base64EncodedString() }
    }

    static func decodeState(_ token: String) -> CKSyncEngine.State.Serialization? {
        Data(base64Encoded: token).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
    }

    // MARK: - Pull

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let engine = engine(for: token)
        lock.withLock { fetched = []; fetchProblems = []; fetchedRemovals = [] }
        // Only this login's zone: another login's zone in the same iCloud is never fetched.
        try waitForEngine { try await engine.fetchChanges(.init(scope: .zoneIDs([self.zoneID]))) }
        return lock.withLock {
            if !fetchProblems.isEmpty { logError("[Sync] CloudKit fetch: \(fetchProblems.joined(separator: "; "))") }
            let next = latestToken ?? token ?? ""
            engineToken = next
            return SyncPullPage(changes: fetched.filter { !fetchedRemovals.contains(SyncRowKey(table: $0.table, id: $0.id)) },
                                nextToken: next, hasMore: false, removed: Array(fetchedRemovals))
        }
    }

    // MARK: - Push

    func push(_ changes: [SyncChange], from device: String) throws {
        guard !changes.isEmpty else { return }
        let engine = lock.withLock { self.engine } ?? self.engine(for: nil)
        let ids = changes.map { CKRecord.ID(recordName: SyncCloudRecordFormat.recordName(table: $0.table, id: $0.id), zoneID: zoneID) }
        lock.withLock {
            for (id, change) in zip(ids, changes) { outgoing[id] = change }
            sendFailures = [:]
            resends = [:]
            storageFull = false
        }
        if scope != .shared {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        engine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord($0) })

        // A conflict puts the record back in the queue with the merged copy; try a few times.
        // A record iCloud refused with "slow down" goes back too: wait, then send again.
        var conflictRounds = 0
        var gaveUpWaiting: TimeInterval?
        while conflictRounds < 4 {
            lock.withLock { throttledFor = 0 }
            do {
                try waitForEngine { try await engine.sendChanges() }
            } catch let error as CKError where Self.sendRetryCodes.contains(error.code) {
                // TestFlight 2.0 (43): the Sync screen showed a raw "iCloud 11" (unknownItem), and
                // Apple's log showed a RecordSave with NOT_FOUND and no rows saved: sendChanges threw,
                // and the push ended before any row was sent again. TestFlight 2.0 (44): the same
                // with "serverRecordChanged 14" - a conflict that reached us as a thrown error, not as
                // a row event, so its server copy was never kept and every retry conflicted again.
                let conflicts = Self.conflictRecords(error)
                lock.withLock { for server in conflicts { serverCopies[server.recordID] = server } }
                for server in conflicts { systemFields.save(server) }
                let named = Self.staleRecordIDs(error)
                if error.partialErrorsByItemID != nil && named.isEmpty && conflicts.isEmpty { throw error }
                let unsent = lock.withLock { ids.filter { outgoing[$0] != nil } }
                // Apple named missing rows: drop only their saved copy. A "not found" that names none:
                // drop the copy of every unsent row that has no fresh server copy (a conflict just
                // gave one; dropping it made the next save conflict again, without end).
                let stale: [CKRecord.ID]
                if !named.isEmpty {
                    stale = named
                } else if conflicts.isEmpty, error.code == .unknownItem || error.code == .zoneNotFound {
                    stale = lock.withLock { unsent.filter { serverCopies[$0] == nil } }
                } else {
                    stale = []
                }
                lock.withLock { for id in stale { serverCopies[id] = nil } }
                for id in stale { systemFields.remove(id) }
                if error.code == .zoneNotFound {
                    engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                }
                // Every unsent row goes again: the others failed only with the batch.
                engine.state.add(pendingRecordZoneChanges: unsent.map { .saveRecord($0) })
                logWarning("[Sync] iCloud send: \(Self.describe(error)); sending again, \(stale.count) without their saved copy, \(conflicts.count) with the server's")
                conflictRounds += 1
                continue
            }
            let pending = Set(engine.state.pendingRecordZoneChanges.compactMap { change -> CKRecord.ID? in
                if case .saveRecord(let id) = change { return id } else { return nil }
            })
            if pending.isDisjoint(with: ids) { break }
            let delay = lock.withLock { throttledFor }
            if delay > 0 {
                logWarning("[Sync] iCloud asked to wait \(Int(delay)) s on some records")
                guard throttleSleep(delay) else { gaveUpWaiting = delay; break }
            } else {
                conflictRounds += 1
            }
        }
        let failures = lock.withLock { () -> [String] in
            let left = ids.filter { outgoing[$0] != nil }
            for id in ids { outgoing[id] = nil; serverCopies[id] = nil }
            return left.map { "\(sendFailures[$0] ?? "not sent") [\($0.recordName)]" }
        }
        if !failures.isEmpty {
            engine.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
            if lock.withLock({ storageFull }) { throw SyncCloudError.storageFull }
            if let gaveUpWaiting { throw SyncCloudError.rateLimited(retryAfter: gaveUpWaiting) }
            throw CloudKitSyncError.sendFailed(failures)
        }
    }

    /// Takes records out of the zone for good. Only for a limited person's part of a family group
    /// (`FamilyPartService`): everywhere else a delete is a mark with a clock.
    func removeRows(_ keys: [SyncRowKey]) throws {
        let all = keys.map { CKRecord.ID(recordName: SyncCloudRecordFormat.recordName(table: $0.table, id: $0.id), zoneID: zoneID) }
        // CloudKit takes at most 400 records in one request.
        for start in stride(from: 0, to: all.count, by: 200) {
            let ids = Array(all[start..<min(start + 200, all.count)])
            let result = try wait { try await self.database.modifyRecords(saving: [], deleting: ids, atomically: false) }
            for id in ids {
                if case .failure(let error)? = result.deleteResults[id] {
                    guard let code = (error as? CKError)?.code, code == .unknownItem || code == .zoneNotFound else { throw error }
                }
                systemFields.remove(id)
            }
        }
    }

    private func record(for id: CKRecord.ID) -> CKRecord? {
        lock.withLock {
            guard let change = outgoing[id] else { return nil }
            let base = serverCopies[id] ?? systemFields.record(for: id) ??
                CKRecord(recordType: SyncCloudRecordFormat.rowType, recordID: id)
            var row = SyncRowState()
            if let payload = base.encryptedValues["payload"] as? String,
               let clocks = base.encryptedValues["clocks"] as? String,
               let server = SyncCloudRecordFormat.decode(payload: payload, clocks: clocks) {
                row = SyncCloudRecordFormat.merge(server: server, ours: change)
            } else {
                row = SyncCloudRecordFormat.merge(server: SyncRowState(), ours: change)
            }
            base["t"] = change.table
            base["s"] = SyncCloudRecordFormat.wireVersion
            base.encryptedValues["payload"] = SyncCloudRecordFormat.encodePayload(row.values)
            base.encryptedValues["clocks"] = SyncCloudRecordFormat.encodeClocks(row.clocks)
            return base
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isCurrent(syncEngine) else { return nil }
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: Array(pending)) { id in
            self.record(for: id)
        }
    }

    // MARK: - Events

    /// False for an engine given up as silent. Its late events must not move the new engine's
    /// pull position past rows that were never saved here.
    private func isCurrent(_ syncEngine: CKSyncEngine) -> Bool {
        lock.withLock {
            guard engine === syncEngine else { return false }
            lastEvent = Date()
            return true
        }
    }

    /// Times one record may go back in the queue in one push. The engine asks for the next batch
    /// inside the same send, so a record iCloud refuses for good would be sent without end.
    static let resendLimit = 8
    static let throttledResendLimit = 60

    private func sendAgain(_ id: CKRecord.ID, on syncEngine: CKSyncEngine, limit: Int = resendLimit) {
        let count = lock.withLock { () -> Int in
            resends[id, default: 0] += 1
            return resends[id] ?? 0
        }
        guard count <= limit else {
            logWarning("[Sync] iCloud refused one record \(count) times; left for the next run")
            return
        }
        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard isCurrent(syncEngine) else { return }
        switch event {
        case .stateUpdate(let update):
            let token = Self.encodeState(update.stateSerialization)
            lock.withLock { latestToken = token }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn: break
            default: lock.withLock { accountChanged = true }
            }

        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == zoneID }) {
                lock.withLock { zoneWasDeleted = true }
                systemFields.removeAll(zone: zoneID)
            }

        case .fetchedRecordZoneChanges(let changes):
            var decoded: [SyncChange] = []
            var problems: [String] = []
            for modification in changes.modifications {
                let record = modification.record
                // Another login's zone (fetch scope already limits this; never trust it alone).
                guard record.recordID.zoneID == zoneID,
                      record.recordType == SyncCloudRecordFormat.rowType else { continue }
                systemFields.save(record)
                guard let (table, id) = SyncCloudRecordFormat.split(recordName: record.recordID.recordName),
                      let payload = record.encryptedValues["payload"] as? String,
                      let clocks = record.encryptedValues["clocks"] as? String,
                      let row = SyncCloudRecordFormat.decode(payload: payload, clocks: clocks) else {
                    problems.append(CloudKitSyncError.badRecord(record.recordID.recordName).description)
                    continue
                }
                let schema = Int(record["s"] as? Int64 ?? 1)
                decoded.append(SyncChange(table: table, id: id, values: row.values, clocks: row.clocks, schema: schema,
                                          savedBy: record.lastModifiedUserRecordID?.recordName))
            }
            // A record deleted in the cloud deletes nothing here (plan R2). It is only reported: a
            // limited person's part of a group is the one place that acts on it.
            let gone = changes.deletions.filter { $0.recordID.zoneID == zoneID }.map(\.recordID)
            for id in gone { systemFields.remove(id) }
            let goneKeys = gone.compactMap { id in
                SyncCloudRecordFormat.split(recordName: id.recordName).map { SyncRowKey(table: $0.table, id: $0.id) }
            }
            let (received, report) = lock.withLock { () -> (Int, ((Int) -> Void)?) in
                // The last word on a record counts: taken out and put back is there.
                fetchedRemovals.subtract(decoded.map { SyncRowKey(table: $0.table, id: $0.id) })
                fetchedRemovals.formUnion(goneKeys)
                fetched.append(contentsOf: decoded)
                fetchProblems.append(contentsOf: problems)
                return (fetched.count, fetchedHandler)
            }
            report?(received)

        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords {
                systemFields.save(record)
                lock.withLock { outgoing[record.recordID] = nil; serverCopies[record.recordID] = nil }
            }
            for failure in sent.failedRecordSaves {
                let id = failure.record.recordID
                // Kept for every failure, also the ones sent again below: a row still unsent after
                // the last round shows Apple's real answer, not just "not sent" (TestFlight 2.0 (10):
                // every save failed with NOT_FOUND and the screen only said "failed").
                lock.withLock { sendFailures[id] = Self.describe(failure.error) }
                switch failure.error.code {
                case .serverRecordChanged:
                    if let server = failure.error.serverRecord {
                        systemFields.save(server)
                        lock.withLock { serverCopies[id] = server }
                    }
                    sendAgain(id, on: syncEngine)
                case .zoneNotFound where scope == .shared:
                    // A joined group's zone is gone (the owner deleted it or removed this login).
                    systemFields.remove(id)
                    lock.withLock {
                        zoneWasDeleted = true
                        sendFailures[id] = "zone not found"
                    }
                case .zoneNotFound:
                    systemFields.remove(id)
                    lock.withLock { serverCopies[id] = nil }
                    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                    sendAgain(id, on: syncEngine)
                case .unknownItem:
                    systemFields.remove(id)
                    lock.withLock { serverCopies[id] = nil }
                    sendAgain(id, on: syncEngine)
                case .batchRequestFailed:
                    // Failed only because another row of the same batch failed: send it again.
                    sendAgain(id, on: syncEngine)
                case let code where Self.throttleCodes.contains(code):
                    let delay = Self.throttleDelay(failure.error) ?? 5
                    lock.withLock { throttledFor = max(throttledFor, delay) }
                    sendAgain(id, on: syncEngine, limit: Self.throttledResendLimit)
                default:
                    lock.withLock {
                        if failure.error.code == .quotaExceeded { storageFull = true }
                    }
                }
            }

        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                logError("[Sync] CloudKit zone save failed: \(failure.error.localizedDescription)")
            }

        default:
            break
        }
    }

    // MARK: - Debug

    /// Every `SyncRow` in the zone, for the cloud dump.
    func allRecords() throws -> [SyncChange] {
        var result: [SyncChange] = []
        var cursor: CKQueryOperation.Cursor?
        let query = CKQuery(recordType: SyncCloudRecordFormat.rowType, predicate: NSPredicate(value: true))
        repeat {
            let page = try wait { [cursor] in
                if let cursor {
                    return try await self.database.records(continuingMatchFrom: cursor)
                }
                return try await self.database.records(matching: query, inZoneWith: self.zoneID)
            }
            for (id, outcome) in page.matchResults {
                guard case .success(let record) = outcome,
                      let (table, rowId) = SyncCloudRecordFormat.split(recordName: id.recordName),
                      let payload = record.encryptedValues["payload"] as? String,
                      let clocks = record.encryptedValues["clocks"] as? String,
                      let row = SyncCloudRecordFormat.decode(payload: payload, clocks: clocks) else { continue }
                result.append(SyncChange(table: table, id: rowId, values: row.values, clocks: row.clocks, schema: 1))
            }
            cursor = page.queryCursor
        } while cursor != nil
        return result
    }
}

/// The server's system fields (change tag) of each record, so a save is not a conflict every time.
/// Only a cache: losing it costs one conflict round per record, never data.
final class SyncSystemFieldsCache: @unchecked Sendable {
    private let db: DBHelper

    init(db: DBHelper) {
        self.db = db
        // Keys are "zone|record" since each login has its own zone: a record name alone matched the
        // copy in another zone. Rows from before carry no zone and are dropped (only a cache).
        db.runStatement("""
            CREATE TABLE IF NOT EXISTS SyncCloudRecords (
                name TEXT PRIMARY KEY NOT NULL,
                system_fields TEXT NOT NULL
            ) WITHOUT ROWID;
            """, [])
        db.runStatement("DELETE FROM SyncCloudRecords WHERE instr(name, '|') = 0;", [])
    }

    private static func key(_ id: CKRecord.ID) -> String { "\(id.zoneID.zoneName)|\(id.recordName)" }

    func save(_ record: CKRecord) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        db.runStatement("INSERT OR REPLACE INTO SyncCloudRecords (name, system_fields) VALUES (?, ?);",
                        [Self.key(record.recordID), coder.encodedData.base64EncodedString()])
    }

    func record(for id: CKRecord.ID) -> CKRecord? {
        guard let text = db.queryRows("SELECT system_fields FROM SyncCloudRecords WHERE name = ?;", [Self.key(id)])
                .first?["system_fields"] as? String,
              let data = Data(base64Encoded: text),
              let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        guard let record = CKRecord(coder: coder), record.recordID == id else { return nil }
        return record
    }

    func remove(_ id: CKRecord.ID) {
        db.runStatement("DELETE FROM SyncCloudRecords WHERE name = ?;", [Self.key(id)])
    }

    func removeAll(zone: CKRecordZone.ID) {
        db.runStatement("DELETE FROM SyncCloudRecords WHERE substr(name, 1, ?) = ?;",
                        [zone.zoneName.count + 1, zone.zoneName + "|"])
    }
}
