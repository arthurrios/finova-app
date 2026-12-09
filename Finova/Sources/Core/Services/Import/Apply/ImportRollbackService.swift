//
//  ImportRollbackService.swift
//  Finova
//
//  Undoing one CSV import.
//
//  The guarantee this file exists to provide is that an undo is correct on LOCAL state alone:
//  offline, with sync disabled, on a device that has never completed a full pull. That holds because
//  the gates that could block it — `syncFullPullVerified_v2` and `mayPushDeleteForGroupRecord` — sit
//  on the PUSH inside `SyncEngine.pushLocalChanges`, never on the local write, and every read path in
//  `DBHelper` filters `is_deleted`. So the rows leave the user's ledger the moment this returns; the
//  cloud finds out whenever it next can.
//
//  An import is insert-only with ONE exception (B6, 2.0): a fatura's "Loja 4/10" can MATCH the 4/10
//  an earlier import or the user already planned, and correct its amount and statement. That row is
//  not the batch's to delete. Its before-image is in `ImportMatchedRows`, and undo writes it back
//  (unless the user edited the row after the match and asked to keep edits). Undo of a batch whose
//  rows a later, still-applied batch matched or joined is BLOCKED: undo the later one first.
//

import Foundation

final class ImportRollbackService {

    private let db: DBHelper
    private let transactionRepo: TransactionRepository
    private let batchRepo: ImportBatchRepository
    private let isSyncInProgress: () -> Bool
    /// The delete itself. Injected so a failure half way is testable (B13).
    private let deleteRows: ([Int]) throws -> Void
    private let recalculateStatement: (Int) -> Void
    private let rebuildReminders: (Set<Int>) -> Void

    /// `isSyncInProgress` is injected so the deferral path is testable without a live sync.
    init(
        db: DBHelper = .shared,
        transactionRepo: TransactionRepository? = nil,
        batchRepo: ImportBatchRepository? = nil,
        isSyncInProgress: @escaping () -> Bool = { false },
        deleteRows: (([Int]) throws -> Void)? = nil,
        recalculateStatement: ((Int) -> Void)? = nil,
        rebuildReminders: ((Set<Int>) -> Void)? = nil
    ) {
        self.db = db
        self.recalculateStatement = recalculateStatement
            ?? { CreditCardService().recalculateStatementTotal(statementId: $0) }
        self.rebuildReminders = rebuildReminders
            ?? { ImportInstallmentReminders.rebuild(months: $0, db: db) }
        let repo = transactionRepo ?? TransactionRepository(db: db)
        self.transactionRepo = repo
        self.batchRepo = batchRepo ?? ImportBatchRepository(db: db)
        self.isSyncInProgress = isSyncInProgress
        self.deleteRows = deleteRows ?? { try repo.deleteBatch(ids: $0) }
    }

    /// Removes the rows a batch created.
    ///
    /// Rows are classified against the batch's `applied_at`, which every row in the batch carries
    /// verbatim in `updated_at`. That turns "has the user touched this since importing?" into an
    /// exact equality test rather than a tolerance comparison.
    ///
    /// `updated_at` is the right sentinel and `rev` is not. Every local edit bumps `updated_at`;
    /// `markAsSynced` deliberately does not, so merely pushing a row produces no false positive; and
    /// `executeCloudUpdate` does, so an edit arriving from another device correctly counts as
    /// touched. `rev` only ever moves inside the sync engine, and would miss the common case
    /// entirely.
    @discardableResult
    func rollback(
        batchUuid: String,
        policy: EditedRowPolicy = .keepEdited
    ) -> ImportRollbackOutcome {
        guard var batch = batchRepo.fetch(uuid: batchUuid) else { return .notFound }

        if batch.status == .rolledBack {
            return .alreadyRolledBack(ImportRollbackReport(hardDeleted: 0, softDeleted: 0,
                                                           alreadyGone: batch.rowsRemoved))
        }

        // B6: a later import that is still applied matched or joined rows this one created.
        // Removing them now would pull rows out from under it. Nothing changes.
        if let blocker = db.blockingImportBatch(forOwner: batchUuid) {
            let name = batchRepo.fetch(uuid: blocker)?.sourceFilename ?? blocker
            return .blocked(byFilename: name)
        }

        // A row that is mid-push still reads `ck_record_id IS NULL`, because `SyncEngine` only
        // assigns the record name in the per-record SUCCESS callback (`pendingCKIdAssignments`).
        // Classifying now would hard-delete a row that is about to exist in the cloud, leaving an
        // orphaned record that returns on the next full pull as an untracked transaction. So the
        // intent is persisted and executed once the cycle settles — deferred rather than refused,
        // because a large push runs for minutes and "try again later" would leave undo dead for the
        // whole window. `ImportOrphanSweep` is the backstop if this is ever wrong.
        if isSyncInProgress() {
            batch.status = .rollbackDeferred
            try? batchRepo.update(batch)
            logWarning("[Import] Rollback of \(batchUuid) deferred until the in-flight sync finishes")
            NotificationCenter.default.post(name: .importBatchesDidChange, object: nil)
            return .deferred
        }

        let statusBefore = batch.status
        batch.status = .rollingBack
        try? batchRepo.update(batch)

        let (report, remaining) = removeRows(ofBatch: batchUuid, policy: policy)

        // B13: the delete failed part way. Do not claim success: keep the batch undoable (its status
        // goes back to what it was) and say how many rows are still there.
        if remaining > 0 {
            batch.rowsRemoved += report.totalRemoved
            batch.status = statusBefore == .rollingBack ? .applied : statusBefore
            batch.notes = appendNote(
                to: batch.notes, "Undo stopped: \(remaining) row(s) could not be removed.")
            try? batchRepo.update(batch)
            logWarning("[Import] Rollback of \(batchUuid) incomplete: \(remaining) row(s) left")
            NotificationCenter.default.post(name: .importBatchesDidChange, object: nil)
            return .incomplete(report, remaining: remaining)
        }

        batch.rowsRemoved += report.totalRemoved
        batch.rolledBackAt = Date()
        batch.status = .rolledBack
        if report.editedKept > 0 {
            batch.notes = appendNote(
                to: batch.notes,
                "\(report.editedKept) row(s) kept because they were edited after importing.")
        }
        try? batchRepo.update(batch)

        logWarning("""
            [Import] Rolled back \(batchUuid): \(report.hardDeleted) hard-deleted, \
            \(report.softDeleted) tombstoned, \(report.editedKept) kept as edited, \
            \(report.alreadyGone) already gone
            """)
        NotificationCenter.default.post(name: .importBatchesDidChange, object: nil)
        return .completed(report)
    }

    /// Re-runs any rollback that was deferred while a sync was in flight, plus any that a crash left
    /// half-done. Safe to call on every sync cycle: it is a no-op when there is nothing to do, and
    /// the rollback itself is idempotent.
    @discardableResult
    func runDeferredRollbacks() -> Int {
        let pending = batchRepo.history(limit: 500).filter {
            $0.status == .rollbackDeferred || $0.status == .rollingBack || $0.status == .cancelling
        }
        guard !pending.isEmpty else { return 0 }

        var completed = 0
        for batch in pending {
            // `rollbackDeferred` is a persisted intent, so it must not be re-deferred forever if
            // this fires while another cycle is starting; the caller runs us after the cycle's
            // `group.notify`, where `isSyncInProgress` is already false.
            if case .completed = rollback(batchUuid: batch.uuid) { completed += 1 }
        }
        return completed
    }

    // MARK: - Classification

    /// Returns what was removed, and how many rows meant for removal are still live (B13).
    private func removeRows(
        ofBatch batchUuid: String, policy: EditedRowPolicy
    ) -> (ImportRollbackReport, remaining: Int) {
        guard let batch = batchRepo.fetch(uuid: batchUuid), let appliedAt = batch.appliedAt else {
            return (ImportRollbackReport(), 0)
        }
        let stamped = Int(appliedAt.timeIntervalSince1970)
        let states = db.fetchImportedRowStates(importBatchUuid: batchUuid)
        // Stamps written by an undone import's restore: still carrying one = never edited by hand.
        let restoreStamps = db.importRestoreStamps()

        var report = ImportRollbackReport()
        var touchedStatements: Set<Int> = []
        var touchedMonths: Set<Int> = []
        restoreMatches(ofBatch: batchUuid, policy: policy, report: &report,
                       statements: &touchedStatements, months: &touchedMonths)
        // Installment rows about to go: their months need new reminders afterwards.
        for row in db.queryRows("""
            SELECT DISTINCT date FROM Transactions
             WHERE import_batch_uuid = ? AND installment_number IS NOT NULL;
            """, [batchUuid]) {
            if let date = row["date"] as? Int {
                touchedMonths.insert(Date(timeIntervalSince1970: TimeInterval(date)).monthAnchor)
            }
        }
        for row in db.queryRows("""
            SELECT DISTINCT statement_id FROM Transactions
             WHERE import_batch_uuid = ? AND statement_id IS NOT NULL;
            """, [batchUuid]) {
            if let id = row["statement_id"] as? Int { touchedStatements.insert(id) }
        }
        defer {
            touchedStatements.forEach(recalculateStatement)
            rebuildReminders(touchedMonths)
        }
        var doomed: [Int] = []
        enum Kind { case hard, soft, edited }
        var kinds: [Int: Kind] = [:]

        for state in states {
            if state.isDeleted {
                // Class C: a second rollback, or the user deleted it by hand. Nothing to do, and
                // this is one of the two reasons a double rollback is harmless.
                report.alreadyGone += 1
                continue
            }

            let untouched = state.updatedAt == stamped
                || (state.uuid.flatMap { restoreStamps[$0] }?.contains(state.updatedAt ?? -1) ?? false)
            if untouched {
                // Classes A and B. Which one it is — hard delete or tombstone — is decided by
                // `TransactionRepository.deleteRow` from `ck_record_id`, exactly as it is for a row
                // the user deletes by hand. Counted here only so the report can say what happened.
                if state.hasCKRecord { report.softDeleted += 1 } else { report.hardDeleted += 1 }
                kinds[state.id] = state.hasCKRecord ? .soft : .hard
                doomed.append(state.id)
            } else {
                // Class D. The user changed this row after importing it, and a later edit is newer
                // intent than the import that created it. Kept unless they say otherwise.
                switch policy {
                case .keepEdited:
                    report.editedKept += 1
                case .removeEdited:
                    report.editedRemoved += 1
                    kinds[state.id] = .edited
                    doomed.append(state.id)
                }
            }
        }

        if !doomed.isEmpty {
            // Reuses the ordinary delete path rather than reimplementing the soft/hard rule: it also
            // releases early-payment and cancellation links, cancels scheduled notifications,
            // recalculates affected statements, and invalidates the cache and posts once for the
            // whole set. Imported rows touch none of that machinery, but going through the front
            // door means a future change to deletion semantics reaches rollback for free.
            do {
                try deleteRows(doomed)
            } catch {
                // B13: the delete is row by row, so it can stop part way. Count what is still live.
                TransactionRepository.invalidateCache()
                let doomedSet = Set(doomed)
                let stillLive = db.fetchImportedRowStates(importBatchUuid: batchUuid)
                    .filter { doomedSet.contains($0.id) && !$0.isDeleted }
                for state in stillLive {
                    switch kinds[state.id] {
                    case .hard: report.hardDeleted -= 1
                    case .soft: report.softDeleted -= 1
                    case .edited: report.editedRemoved -= 1
                    case nil: break
                    }
                }
                logWarning("[Import] Rollback delete failed: \(error)")
                return (report, stillLive.count)
            }
        }

        return (report, 0)
    }

    /// Writes back the before-image of every row this batch matched (B6).
    private func restoreMatches(
        ofBatch batchUuid: String, policy: EditedRowPolicy, report: inout ImportRollbackReport,
        statements: inout Set<Int>, months: inout Set<Int>
    ) {
        let now = Int(Date().timeIntervalSince1970)
        // Bills this import marked paid: open again, unless the user reopened it already.
        for match in db.importMatches(batchUuid: batchUuid)
        where match.kind == .paidStatement && match.restoredAt == nil {
            if let id = Int(match.transactionUuid.replacingOccurrences(of: "statement:", with: "")) {
                let paid = (db.queryRows("SELECT is_paid FROM CreditCardStatements WHERE id = ?;", [id])
                    .first?["is_paid"] as? Int) == 1
                if paid { _ = StatementRepository(db: db).markAsUnpaid(statementId: id) }
                statements.insert(id)
            }
            db.markImportMatchRestored(id: match.id, at: now)
        }
        for match in db.importMatches(batchUuid: batchUuid)
        where match.kind == .matched && match.restoredAt == nil {
            guard let before = match.before, let row = db.importTouchedRow(uuid: match.transactionUuid),
                  !row.isDeleted else {
                db.markImportMatchRestored(id: match.id, at: now)
                continue
            }
            if row.updatedAt != match.matchedAt, policy == .keepEdited {
                // Edited after the match: the user's change is newer intent. Left as it is.
                report.editedKept += 1
                continue
            }
            let unchanged = row.amount == before.amount && row.date == before.date
                && row.budgetMonthDate == before.budgetMonthDate
                && row.statementId == before.statementId && row.creditCardId == before.creditCardId
            if !unchanged {
                db.updateImportMatchedRow(
                    id: row.id, amount: before.amount, date: before.date,
                    budgetMonthDate: before.budgetMonthDate, creditCardId: before.creditCardId,
                    statementId: before.statementId, stamp: now)
                TransactionRepository.invalidateCache()
            }
            db.markImportMatchRestored(id: match.id, at: unchanged ? (row.updatedAt ?? now) : now)
            for id in [row.statementId, before.statementId].compactMap({ $0 }) { statements.insert(id) }
            months.insert(Date(timeIntervalSince1970: TimeInterval(row.date)).monthAnchor)
            months.insert(Date(timeIntervalSince1970: TimeInterval(before.date)).monthAnchor)
        }
    }

    private func appendNote(to existing: String?, _ addition: String) -> String {
        guard let existing, !existing.isEmpty else { return addition }
        return existing + "\n" + addition
    }
}
