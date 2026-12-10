//
//  SyncSession.swift
//  Finova
//
//  One sync run of one device: pull every page, check, apply, then send (cloud sync plan step 4).
//  Pure code over two protocols: the local store (the database in the app, memory in tests) and
//  the cloud (CloudKit and Google Drive in later steps, a fake in tests). Not wired to anything yet.
//
//  Rules this file enforces (plan sections 2 and 3):
//  - R2: nothing is sent before the first full pull is done; a stop in the middle of the pull
//    resumes from the last applied page.
//  - 3.4: an inbound batch that deletes many rows stops, takes a backup and asks.
//  - 3.5: a first sync on a device with data, or a big inbound change, takes a backup first.
//  - A cloud space that belongs to another account is never read into or written to.
//

import Foundation

struct SyncRowKey: Hashable {
    let table: String
    let id: String
}

/// One page of inbound changes. `nextToken` is where the next pull starts.
struct SyncPullPage {
    let changes: [SyncChange]
    let nextToken: String
    let hasMore: Bool
}

/// The cloud side of sync.
protocol SyncCloud: AnyObject {
    /// The account the cloud space belongs to, or nil when no device has sent anything yet.
    func accountMarker() throws -> String?
    /// Marks the cloud space as this account's. Called once, before the first send.
    func claim(account: String) throws
    func pull(after token: String?, limit: Int) throws -> SyncPullPage
    func push(_ changes: [SyncChange], from device: String) throws
}

/// The new state of one row after a merge, and which of its fields must (not) be sent.
struct SyncRowWrite {
    let key: SyncRowKey
    let row: SyncRowState
    /// Fields to send: local was newer, or kept with a new clock.
    let dirty: Set<String>
    /// Fields the cloud just set: nothing to send for them.
    let clean: Set<String>
}

/// The local side of sync, for one account.
protocol SyncLocalStore: AnyObject {
    var account: String { get }
    var firstPullDone: Bool { get }
    var pullToken: String? { get }

    func row(_ key: SyncRowKey) -> SyncRowState?
    /// Rows not marked deleted, in all synced tables.
    func liveRowCount() -> Int
    /// Writes the rows and the new pull position in ONE transaction.
    func commit(_ writes: [SyncRowWrite], pullToken: String, firstPullDone: Bool) throws
    /// One change per row that has fields not sent yet.
    func dirtyChanges() -> [SyncChange]
    /// The cloud has these changes. Clears a field's dirty mark only if its clock did not change since.
    func markSent(_ changes: [SyncChange]) throws
    func takeBackup(reason: String) throws
    /// After a local restore to all devices: every field gets a new clock and is sent, and the
    /// next pull starts from the beginning (so rows newer than the backup come back).
    func restampAll(newClock: () -> HybridLogicalClock) throws
}

enum SyncRunStatus: String {
    case ok
    /// The app stopped in the middle (test hook). The next run goes on from where it stopped.
    case interrupted
    /// Too many inbound deletes: a backup was taken and nothing was applied.
    case needsConfirmation
    /// The cloud space belongs to another account: nothing was read or sent.
    case accountMismatch
}

struct SyncRunOptions {
    /// The user said yes to "Another device deleted N items. Apply this?".
    var confirmDeletes = false
    /// Test hooks: act as if the app stopped after this many applied pages / sent batches.
    var stopAfterPages: Int?
    var stopAfterPushBatches: Int?
}

struct SyncRunReport {
    var status: SyncRunStatus = .ok
    var pulledChanges = 0
    var pulledPages = 0
    var pushedChanges = 0
    /// Rows waiting for the user's answer (status `needsConfirmation`).
    var deletesAwaitingConfirmation = 0
    /// Rows an inbound change wrote. The follow-up jobs (notifications, caches) ran for them.
    var changed: Set<SyncRowKey> = []
}

/// When an inbound change is big enough to take a backup first (plan case C18).
enum SyncBigChange {
    static let minRows = 10
    static let minShare = 0.30

    static func needsBackup(changedRows: Int, liveRows: Int) -> Bool {
        guard liveRows > 0, changedRows >= minRows else { return false }
        return Double(changedRows) / Double(liveRows) >= minShare
    }
}

final class SyncSession {
    let store: SyncLocalStore
    let cloud: SyncCloud
    let clock: HybridLogicalClockGenerator
    let pageSize: Int
    let pushBatchSize: Int
    /// Runs the same follow-up jobs as a local edit: notification reconcile, cache reset, balances.
    var onApplied: (Set<SyncRowKey>) -> Void

    init(store: SyncLocalStore, cloud: SyncCloud, clock: HybridLogicalClockGenerator,
         pageSize: Int = 500, pushBatchSize: Int = 100,
         onApplied: @escaping (Set<SyncRowKey>) -> Void = { _ in }) {
        self.store = store
        self.cloud = cloud
        self.clock = clock
        self.pageSize = pageSize
        self.pushBatchSize = pushBatchSize
        self.onApplied = onApplied
    }

    func run(_ options: SyncRunOptions = SyncRunOptions()) throws -> SyncRunReport {
        var report = SyncRunReport()

        let marker = try cloud.accountMarker()
        if let marker, marker != store.account {
            report.status = .accountMismatch
            return report
        }

        // 1. Fetch every page first, so the checks below see the whole inbound batch.
        var pages: [SyncPullPage] = []
        var token = store.pullToken
        repeat {
            let page = try cloud.pull(after: token, limit: pageSize)
            pages.append(page)
            token = page.nextToken
        } while pages.last?.hasMore == true
        report.pulledPages = pages.count
        report.pulledChanges = pages.reduce(0) { $0 + $1.changes.count }

        // 2. Merge in memory, page by page.
        var working: [SyncRowKey: SyncRowState] = [:]
        var before: [SyncRowKey: SyncRowState?] = [:]
        var pageWrites: [[SyncRowWrite]] = []
        var pageChanged: [Set<SyncRowKey>] = []
        for page in pages {
            var writes: [SyncRowWrite] = []
            var changed: Set<SyncRowKey> = []
            for change in page.changes {
                for inboundClock in change.clocks.values { clock.observe(inboundClock) }
                let key = SyncRowKey(table: change.table, id: change.id)
                if before[key] == nil { before[key] = .some(store.row(key)) }
                let local = working[key] ?? store.row(key)
                let outcome = SyncFieldMerge.merge(local: local, inbound: change)
                let dirty = outcome.resend.union(outcome.stampAndResend)
                guard outcome.changesLocalRow || !dirty.isEmpty || !outcome.adoptClock.isEmpty else { continue }
                let merged = SyncFieldMerge.applying(outcome, to: local, newClock: clock.next)
                working[key] = merged
                writes.append(SyncRowWrite(key: key, row: merged, dirty: dirty, clean: Set(outcome.apply.keys)))
                if outcome.changesLocalRow { changed.insert(key) }
            }
            pageWrites.append(writes)
            pageChanged.append(changed)
        }

        // 3. Checks before anything is written.
        let liveRows = store.liveRowCount()
        let deletes = working.filter { key, row in
            guard row.isDeleted, case .some(.some(let old)) = before[key] else { return false }
            return !old.isDeleted
        }.count
        if !options.confirmDeletes, SyncDeleteBrake.mustAsk(deletes: deletes, liveRows: liveRows) {
            try store.takeBackup(reason: "pre-sync-deletes")
            report.status = .needsConfirmation
            report.deletesAwaitingConfirmation = deletes
            return report
        }
        let changedRows = pageChanged.reduce(into: Set<SyncRowKey>()) { $0.formUnion($1) }.count
        if !store.firstPullDone, liveRows > 0 {
            try store.takeBackup(reason: "pre-first-sync")
        } else if SyncBigChange.needsBackup(changedRows: changedRows, liveRows: liveRows) {
            try store.takeBackup(reason: "pre-big-change")
        }

        // 4. Apply, one transaction per page, each with its pull position.
        for (index, page) in pages.enumerated() {
            let isLast = index == pages.count - 1
            try store.commit(pageWrites[index], pullToken: page.nextToken,
                             firstPullDone: store.firstPullDone || isLast)
            report.changed.formUnion(pageChanged[index])
            if !isLast, let stop = options.stopAfterPages, index + 1 >= stop {
                onApplied(report.changed)
                report.status = .interrupted
                return report
            }
        }
        if !report.changed.isEmpty { onApplied(report.changed) }

        // 5. Send. Only now: the first full pull is done.
        guard store.firstPullDone else { return report }
        if marker == nil { try cloud.claim(account: store.account) }
        let outbound = store.dirtyChanges()
        var batchCount = 0
        for start in stride(from: 0, to: outbound.count, by: pushBatchSize) {
            let batch = Array(outbound[start..<min(start + pushBatchSize, outbound.count)])
            try cloud.push(batch, from: clock.device)
            try store.markSent(batch)
            report.pushedChanges += batch.count
            batchCount += 1
            if let stop = options.stopAfterPushBatches, batchCount >= stop,
               start + pushBatchSize < outbound.count {
                report.status = .interrupted
                return report
            }
        }
        return report
    }

    /// After the user restored a backup and chose "All devices": the restored rows win everywhere.
    func prepareRestoreForAllDevices() throws {
        try store.restampAll(newClock: clock.next)
    }
}
