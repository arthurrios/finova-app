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
    /// Records taken out of the cloud space, not marked deleted. Only a limited person's part of a family
    /// group uses them (`FamilyParts`); everywhere else a missing record deletes nothing (plan R2).
    var removed: [SyncRowKey] = []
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
    /// The clocks the cloud this write came from holds, per field. That cloud has these, so they
    /// count as sent to it, and only to it: the other cloud still gets them (both-at-once sync).
    var inbound: [String: HybridLogicalClock] = [:]
    /// Nothing changes here: the cloud sent what this device already has. Only `inbound` is kept,
    /// so the row is not sent back to a cloud that already holds it.
    var cloudClocksOnly = false
}

/// The local side of sync, for one account.
protocol SyncLocalStore: AnyObject {
    var account: String { get }
    /// This store's cloud was read in full once (sending to it is allowed from then on).
    var firstPullDone: Bool { get }
    /// Any cloud was read in full once: this device holds the whole ledger.
    var anyPlacePulled: Bool { get }
    var pullToken: String? { get }

    func row(_ key: SyncRowKey) -> SyncRowState?
    /// Rows not marked deleted, in all synced tables.
    func liveRowCount() -> Int
    /// Writes the rows in short transactions; the new pull position goes in with the last one.
    func commit(_ writes: [SyncRowWrite], pullToken: String, firstPullDone: Bool) throws
    /// One change per row that has fields not sent yet.
    func dirtyChanges() -> [SyncChange]
    func unsentFields(_ key: SyncRowKey) -> Set<String>?
    /// The cloud has these changes. Clears a field's dirty mark only if its clock did not change since.
    func markSent(_ changes: [SyncChange]) throws
    func takeBackup(reason: String) throws
    /// After a local restore to all devices: every field gets a new clock and is sent, and the
    /// next pull starts from the beginning (so rows newer than the backup come back).
    func restampAll(newClock: () -> HybridLogicalClock) throws
    /// The user's answer for joining a space that already has data; nil before they answer.
    var joinChoice: SyncJoinChoice? { get }
    func setJoinChoice(_ choice: SyncJoinChoice?) throws
    /// This device holds data the user made (transactions, budgets, cards, wallet entries).
    var hasOwnData: Bool { get }
    /// Removes this login's synced rows and their clocks without recording a delete to send, and
    /// forgets every pull position. Built-in categories and settings rows stay (settings lose their
    /// clocks, so the cloud's settings win). Returns the removed rows.
    func dropLocalDataForCloud() throws -> Set<SyncRowKey>
    /// The delete notes of this space this device already holds (`DeleteAct`).
    func deleteNotes() -> [DeleteAct.Cover]
}

extension SyncLocalStore {
    /// The fields of one row this store's cloud does not hold yet ("*" = the whole row is new to
    /// it). Nil when the store can not tell. Read BEFORE a push: `dirtyChanges` sends whole rows.
    func unsentFields(_ key: SyncRowKey) -> Set<String>? { nil }
    var anyPlacePulled: Bool { firstPullDone }
    var joinChoice: SyncJoinChoice? { nil }
    func setJoinChoice(_ choice: SyncJoinChoice?) throws {}
    var hasOwnData: Bool { false }
    func dropLocalDataForCloud() throws -> Set<SyncRowKey> { [] }
    func deleteNotes() -> [DeleteAct.Cover] { [] }
}

enum SyncRunStatus: String {
    case ok
    /// The app stopped in the middle (test hook). The next run goes on from where it stopped.
    case interrupted
    /// Too many inbound deletes: a backup was taken and nothing was applied.
    case needsConfirmation
    /// The cloud space belongs to another account: nothing was read or sent.
    case accountMismatch
    /// This device has its own data and joins a space that already holds this login's data. The
    /// user picks first: take the cloud's data, or add this device's data to it. Nothing was read
    /// or sent (Arthur, 2026-12-11: a device with old data must not bring old rows back).
    case needsJoinChoice
}

/// The answer to "This device has its own data. What should sync do?" (asked once per device).
enum SyncJoinChoice: String {
    /// This device takes the cloud's data. Its own rows are removed (after a backup) before the
    /// first download, so none of them is sent.
    case useCloud = "cloud"
    /// This device's rows are added to the cloud's (the merge).
    case addMine = "merge"
    /// `useCloud` was applied. Later runs are normal runs.
    case done
}

struct SyncRunOptions {
    /// The user said yes to "Another device deleted N items. Apply this?".
    var confirmDeletes = false
    /// Test hooks: act as if the app stopped after this many applied pages / sent batches.
    var stopAfterPages: Int?
    var stopAfterPushBatches: Int?
    /// iOS is about to take the background time away (SyncBackgroundRunner). The run stops at the
    /// next batch edge: a page is saved whole with its pull position, a sent batch is marked sent,
    /// never half of either. The next run goes on from there.
    var shouldStop: () -> Bool = { false }
    /// Download only: nothing is sent and the cloud is not claimed (`SyncPlusGate.restoreOnly`,
    /// a Free or lapsed user restoring their cloud copy).
    var pullOnly = false
}

struct SyncRunReport {
    var status: SyncRunStatus = .ok
    var pulledChanges = 0
    var pulledPages = 0
    var pushedChanges = 0
    /// This device's own records the cloud sent back right after the upload (step 6).
    var ownUploadsReceived = 0
    /// Rows waiting for the user's answer (status `needsConfirmation`).
    var deletesAwaitingConfirmation = 0
    /// Rows an inbound change wrote. The follow-up jobs (notifications, caches) ran for them.
    var changed: Set<SyncRowKey> = []
    /// Seconds per stage, to see where a long first sync spends its time.
    var seconds = SyncStageSeconds()
}

struct SyncStageSeconds {
    var download = 0.0
    var merge = 0.0
    var save = 0.0
    var send = 0.0
    var summary: String {
        String(format: "download %.1fs, merge %.1fs, save %.1fs, send %.1fs", download, merge, save, send)
    }
}

/// Where a run is, for the first-sync progress screen.
enum SyncProgress: Equatable {
    /// Started before the first full pull of this device.
    case started(firstSync: Bool)
    case downloading(received: Int)
    case saving(saved: Int, total: Int)
    case sending(sent: Int, total: Int)
    case finished
}

/// When the full progress screen shows (Arthur, 2026-12-10): a device's first sync, or a run that
/// brings in more than 1,000 records (raised from 200 on 2026-12-11: a ~300-change catch-up showed
/// the big screen; small amounts keep the toast). Day-to-day syncs keep the skeletons.
enum SyncProgressScreen {
    static let minIncoming = 1_000

    static func shows(firstSync: Bool, incoming: Int?) -> Bool {
        firstSync || (incoming ?? 0) > minIncoming
    }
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
    /// Called on the sync queue as the run moves on.
    var onProgress: (SyncProgress) -> Void = { _ in }
    /// How many rows will be sent, before the first ones go.
    var onSendStart: (Int) -> Void = { _ in }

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

    /// A live row the user made: the tables `hasOwnData` counts.
    static func isUserData(_ change: SyncChange) -> Bool {
        ["transactions", "budgets", "credit_cards", "budget_allocations", "wallet_entries"].contains(change.table)
            && !SyncRowState(values: change.values, clocks: change.clocks).isDeleted
    }

    func run(_ options: SyncRunOptions = SyncRunOptions()) throws -> SyncRunReport {
        var report = SyncRunReport()

        let marker = try cloud.accountMarker()
        if let marker, marker != store.account {
            report.status = .accountMismatch
            return report
        }
        // The user chose "use the cloud's data" (asked below, only when the cloud holds user data).
        // Only this device's rows go; the cloud is not touched. Nothing is sent before the first
        // full download ends, so the cloud never learns of these removals.
        if marker != nil, !store.anyPlacePulled, store.joinChoice == .useCloud {
            try store.takeBackup(reason: "pre-use-cloud")
            report.changed.formUnion(try store.dropLocalDataForCloud())
            try store.setJoinChoice(.done)
        }

        onProgress(.started(firstSync: !store.anyPlacePulled))
        defer { onProgress(.finished) }
        var stageStart = Date()
        func endStage(_ keyPath: WritableKeyPath<SyncStageSeconds, Double>) {
            report.seconds[keyPath: keyPath] += Date().timeIntervalSince(stageStart)
            stageStart = Date()
        }

        // 1. Fetch every page first, so the checks below see the whole inbound batch.
        var pages: [SyncPullPage] = []
        var token = store.pullToken
        var received = 0
        repeat {
            let page = try cloud.pull(after: token, limit: pageSize)
            pages.append(page)
            token = page.nextToken
            received += page.changes.count
            onProgress(.downloading(received: received))
            if page.hasMore, options.shouldStop() {
                // Nothing saved yet: the pull position stays, the next run fetches these again.
                report.status = .interrupted
                return report
            }
        } while pages.last?.hasMore == true
        report.pulledPages = pages.count
        report.pulledChanges = received
        endStage(\.download)

        // A device that never synced, with its own data, joins a space whose download holds user
        // data (not only built-in categories or settings): ask first. Nothing is written yet, and
        // the pull position is not saved, so the next run downloads again (Arthur, 2026-12-11).
        if !store.anyPlacePulled, store.joinChoice == nil, store.hasOwnData,
           pages.contains(where: { $0.changes.contains(where: Self.isUserData) }) {
            report.status = .needsJoinChoice
            return report
        }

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
                guard outcome.changesLocalRow || !dirty.isEmpty || !outcome.adoptClock.isEmpty else {
                    // Nothing new here, but this cloud holds these clocks now: note it, so the row
                    // is not sent back to it (the other cloud's copy may have brought it first).
                    if let local, !change.clocks.isEmpty {
                        writes.append(SyncRowWrite(key: key, row: local, dirty: [], clean: [],
                                                   inbound: change.clocks, cloudClocksOnly: true))
                    }
                    continue
                }
                let merged = SyncFieldMerge.applying(outcome, to: local, newClock: clock.next)
                working[key] = merged
                writes.append(SyncRowWrite(key: key, row: merged, dirty: dirty, clean: Set(outcome.apply.keys),
                                           inbound: change.clocks))
                if outcome.changesLocalRow { changed.insert(key) }
            }
            pageWrites.append(writes)
            pageChanged.append(changed)
        }
        endStage(\.merge)

        // 3. Checks before anything is written.
        let liveRows = store.liveRowCount()
        // A whole series (the months of a repeating transaction, the installments of a purchase)
        // counts as ONE delete: deleting a 3-year repeat is one act, not a wipe (2026-12-14, the
        // iPad stopped on 72 deleted months and never asked).
        let deletedKeys = working.compactMap { key, row -> (SyncRowKey, SyncRowState)? in
            guard row.isDeleted, case .some(.some(let old)) = before[key], !old.isDeleted else { return nil }
            return (key, old)
        }
        // Deletes a person made on purpose come with a note (`DeleteAct`) that covers exactly them:
        // same device, clock inside the note's range. Only deletes no note covers can stop the run.
        let notes = working.compactMap { key, row -> DeleteAct.Cover? in
            key.table == DeleteAct.wire && !row.isDeleted ? DeleteAct.Cover(row.values) : nil
        } + store.deleteNotes()
        let unexplained = deletedKeys.filter { key, _ in
            let clock = working[key]?.clocks[syncDeletedField]
            return !notes.contains { $0.covers(clock) }
        }
        let deletes = SyncDeleteBrake.deleteUnits(unexplained)
        if !options.confirmDeletes, !unexplained.isEmpty,
           SyncDeleteBrake.mustAsk(deletes: deletes, liveRows: liveRows, rawDeletes: unexplained.count) {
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
        var saved = 0
        for (index, page) in pages.enumerated() {
            let isLast = index == pages.count - 1
            try store.commit(pageWrites[index], pullToken: page.nextToken,
                             firstPullDone: store.firstPullDone || isLast)
            report.changed.formUnion(pageChanged[index])
            saved += page.changes.count
            onProgress(.saving(saved: saved, total: received))
            let testStop = options.stopAfterPages.map { index + 1 >= $0 } ?? false
            if !isLast, testStop || options.shouldStop() {
                onApplied(report.changed)
                report.status = .interrupted
                return report
            }
        }
        if !report.changed.isEmpty { onApplied(report.changed) }
        endStage(\.save)

        // 5. Send. Only now: the first full pull is done.
        guard store.firstPullDone, !options.pullOnly else { return report }
        if marker == nil { try cloud.claim(account: store.account) }
        let outbound = store.dirtyChanges()
        if !outbound.isEmpty { onSendStart(outbound.count) }
        var batchCount = 0
        for start in stride(from: 0, to: outbound.count, by: pushBatchSize) {
            let batch = Array(outbound[start..<min(start + pushBatchSize, outbound.count)])
            try cloud.push(batch, from: clock.device)
            try store.markSent(batch)
            report.pushedChanges += batch.count
            onProgress(.sending(sent: report.pushedChanges, total: outbound.count))
            batchCount += 1
            let testStop = options.stopAfterPushBatches.map { batchCount >= $0 } ?? false
            if testStop || options.shouldStop(), start + pushBatchSize < outbound.count {
                endStage(\.send)
                report.status = .interrupted
                return report
            }
        }
        endStage(\.send)

        // 6. iCloud sends a device its own uploads back once. Take them now, inside the upload
        //    step, so the next run does not show a second "Bringing your data" screen for records
        //    this device already has (real run, 2026-12-11: 5,247 of them after the first upload).
        if report.pushedChanges > 0, !options.shouldStop() {
            receivingOwnUploads = true
            defer { receivingOwnUploads = false }
            try takeOwnUploads(&report)
            endStage(\.send)
        }
        return report
    }

    /// True while step 6 runs: its download is part of the upload, not news for the user.
    private(set) var receivingOwnUploads = false

    /// Pulls what the cloud holds after this run's upload and keeps only pages that change nothing
    /// here (this device's own records). A page with any real change from another device is left
    /// unsaved, so the next run takes it with every check (delete brake, backups, follow-up jobs).
    private func takeOwnUploads(_ report: inout SyncRunReport) throws {
        var token = store.pullToken
        while true {
            let page = try cloud.pull(after: token, limit: pageSize)
            var writes: [SyncRowWrite] = []
            for change in page.changes {
                let key = SyncRowKey(table: change.table, id: change.id)
                let local = store.row(key)
                let outcome = SyncFieldMerge.merge(local: local, inbound: change)
                if outcome.changesLocalRow || !outcome.resend.isEmpty || !outcome.stampAndResend.isEmpty
                    || !outcome.rejected.isEmpty {
                    return
                }
                if !outcome.adoptClock.isEmpty {
                    let merged = SyncFieldMerge.applying(outcome, to: local, newClock: clock.next)
                    writes.append(SyncRowWrite(key: key, row: merged, dirty: [], clean: [], inbound: change.clocks))
                }
            }
            for change in page.changes {
                for inboundClock in change.clocks.values { clock.observe(inboundClock) }
            }
            try store.commit(writes, pullToken: page.nextToken, firstPullDone: true)
            report.ownUploadsReceived += page.changes.count
            token = page.nextToken
            if !page.hasMore { return }
        }
    }

    /// After the user restored a backup and chose "All devices": the restored rows win everywhere.
    func prepareRestoreForAllDevices() throws {
        try store.restampAll(newClock: clock.next)
    }
}
