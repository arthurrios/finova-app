//
//  ImportApplyService.swift
//  Finova
//
//  Turns a reviewed import into rows, as one reversible batch.
//
//  The ordering in `apply` is the crash-safety mechanism and is not incidental: the batch record is
//  committed on its own BEFORE any transaction is written, and moved out of `applying` only after
//  the last one. A batch found in `applying` at next launch was therefore interrupted, and
//  `ImportBatchRepository.reconcileInterrupted()` can settle it by recounting. If the batch record
//  were written in the same transaction as the rows, a crash would roll it back too and the rows it
//  created would be unattributable — imported data that can never be undone.
//

import Foundation

/// One row that survived review and is going to be written.
struct ImportableRow {
    let model: TransactionModel
    /// Stable v5 identity over (file hash, line, raw cells).
    let fingerprint: String
    /// 1-based line in the source file.
    let sourceLine: Int?
    /// Fatura charges only: "3/10" on the statement. The row is then stored as that installment of a
    /// series (matched, joined or created by `ImportInstallmentLinker`), never as a loose row.
    var installment: InstallmentHint? = nil
    /// The card the user put this row on. It goes on the statement its own date routes to (the
    /// card's closing day decides), the same as a purchase added by hand. Nil: the fatura's card,
    /// else no card.
    var cardId: Int? = nil
}

struct ImportApplyRequest {
    let sourceFilename: String
    let fileHash: String
    let fileByteCount: Int
    let bankPresetId: String?
    /// The resolved column mapping, as JSON, for the history detail screen.
    let columnMapping: String
    let rowsInFile: Int
    let rowsSkipped: Int
    let rowsFailed: Int
    let rows: [ImportableRow]
    /// Set for a card bill (fatura). Its rows go on the matching card, and its "n/m" rows become
    /// real installments. Nil for an extrato or a CSV.
    var fatura: ImportFaturaContext? = nil
    /// Bill payments tied to a card: each marks that card's bill paid. Undo reopens it.
    var billPayments: [ImportBillPayment] = []
}

/// What a fatura's header says, for the card link and the statement month.
struct ImportFaturaContext: Equatable {
    var accountLast4: String?
    var dueDate: Date?
    var periodEnd: Date?
    /// The card row on the review screen. `.automatic` matches `accountLast4`.
    var cardChoice: FaturaCardChoice = .automatic
}

enum ImportApplyError: Error {
    /// More rows than one batch is allowed to write. See `ImportApplyService.maxRowsPerBatch`.
    case tooManyRows(count: Int, limit: Int)
    case databaseUnavailable
}

final class ImportApplyService {

    /// The ceiling on one batch.
    ///
    /// Not a storage limit — SQLite would not notice. It is a sync limit: rows land as `pending`,
    /// `SyncEngine` pushes them 50 at a time, sequentially, with a 1.5 s pause between batches once
    /// there are more than five. A thousand rows is already ~20 batches; letting the number grow
    /// unbounded means an import that appears to finish instantly and then quietly occupies the sync
    /// engine for many minutes. Better to cap deliberately and let the user import a second file.
    static let maxRowsPerBatch = 1000

    /// Above this many rows, snapshot the database first.
    ///
    /// A bulk write from a user-supplied file is the largest single mutation the app performs on
    /// untrusted input, so the same courtesy `DataRepairService` extends before a repair applies
    /// here. Gated by size so that casual small imports don't churn the Backups directory.
    static let snapshotThreshold = 250

    private let db: DBHelper
    private let transactionRepo: TransactionRepository
    private let batchRepo: ImportBatchRepository
    private let currentUserId: () -> String?
    /// Injected rather than read from the singleton so the cancel path — which runs a rollback — is
    /// deterministic in tests and never reaches for a live `SyncEngine`.
    private let isSyncInProgress: () -> Bool
    /// Test seam: runs before each chunk is written, and may throw to simulate a failed write.
    private let beforeChunk: (Int) throws -> Void
    /// Recalculates one card statement's total. Injected: the default goes through
    /// `CreditCardService`, which reads `DBHelper.shared` and deletes a statement it finds empty.
    private let recalculateStatement: (Int) -> Void
    /// Rebuilds the installment reminders of these months (month anchors). Injected for tests.
    private let rebuildReminders: (Set<Int>) -> Void

    init(
        db: DBHelper = .shared,
        transactionRepo: TransactionRepository? = nil,
        batchRepo: ImportBatchRepository? = nil,
        currentUserId: @escaping () -> String? = { UIDUserDefaultsManager.shared.currentUserUID },
        isSyncInProgress: @escaping () -> Bool = { false },
        beforeChunk: @escaping (Int) throws -> Void = { _ in },
        recalculateStatement: ((Int) -> Void)? = nil,
        rebuildReminders: ((Set<Int>) -> Void)? = nil
    ) {
        self.beforeChunk = beforeChunk
        self.recalculateStatement = recalculateStatement
            ?? { CreditCardService().recalculateStatementTotal(statementId: $0) }
        self.rebuildReminders = rebuildReminders
            ?? { ImportInstallmentReminders.rebuild(months: $0, db: db) }
        self.db = db
        self.transactionRepo = transactionRepo ?? TransactionRepository(db: db)
        self.batchRepo = batchRepo ?? ImportBatchRepository(db: db, currentUserId: currentUserId)
        self.currentUserId = currentUserId
        self.isSyncInProgress = isSyncInProgress
    }

    /// Writes the batch and returns its final record.
    ///
    /// `progress` is called once per committed chunk — roughly ten times for a thousand rows, which
    /// is the right granularity for a progress bar and the wrong granularity for a spinner. It is
    /// called on whatever queue `apply` was called on; marshalling to main is the caller's job.
    @discardableResult
    func apply(
        _ request: ImportApplyRequest,
        isCancelled: () -> Bool = { false },
        progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) throws -> ImportBatch {
        // Every row written counts, a fatura's future installments and series parents included.
        let writes = ImportInstallmentLinker.maxWrites(for: request.rows)
        guard writes <= Self.maxRowsPerBatch else {
            throw ImportApplyError.tooManyRows(count: writes, limit: Self.maxRowsPerBatch)
        }

        // Step 1: the batch record, committed alone, before anything else exists.
        var batch = ImportBatch(
            userId: currentUserId(),
            sourceFilename: request.sourceFilename,
            fileHash: request.fileHash,
            fileByteCount: request.fileByteCount,
            bankPresetId: request.bankPresetId,
            columnMapping: request.columnMapping,
            rowsInFile: request.rowsInFile,
            rowsSelected: request.rows.count,
            rowsSkipped: request.rowsSkipped,
            rowsFailed: request.rowsFailed,
            amountTotal: Self.signedTotal(of: request.rows),
            dateMin: Self.earliestDate(in: request.rows),
            dateMax: Self.latestDate(in: request.rows),
            status: .preparing
        )
        batch = try batchRepo.create(batch)

        if request.rows.count >= Self.snapshotThreshold {
            db.snapshotDatabase(tag: "pre-import")
        }

        // Step 2: mark it in flight. This is the marker a crash leaves behind.
        let appliedAt = Date()
        batch.appliedAt = appliedAt
        batch.status = .applying
        try batchRepo.update(batch)

        // Fatura only: the card, its statement S, and which rows are installments.
        let linker = ImportInstallmentLinker(
            db: db, batchRepo: batchRepo, userId: currentUserId(), transactionRepo: transactionRepo)
        let cardLink = request.fatura.flatMap { linker.link(context: $0, rows: request.rows) }
        // A row the user put on a card: the statement its own date routes to. Made when missing.
        var rowLinks: [String: ImportInstallmentLinker.CardLink] = [:]
        for row in request.rows {
            guard let id = row.cardId,
                  let link = linker.link(cardId: id, purchaseDate: Date(
                    timeIntervalSince1970: TimeInterval(row.model.data.dateTimestamp))) else { continue }
            rowLinks[row.fingerprint] = link
        }
        let plainRows = request.rows
            .filter { $0.installment == nil }
            .map { ImportableRow(
                model: ImportInstallmentLinker.onCard($0.model, link: rowLinks[$0.fingerprint] ?? cardLink),
                fingerprint: $0.fingerprint, sourceLine: $0.sourceLine) }
        let installmentRows = request.rows.filter { $0.installment != nil }

        // Step 3: the rows.
        let outcome: TransactionRepository.ImportInsertOutcome
        do {
            outcome = try transactionRepo.insertImportedBatch(
                plainRows.map(\.model),
                batchUuid: batch.uuid,
                appliedAt: appliedAt,
                isCancelled: isCancelled,
                beforeChunk: beforeChunk,
                // Out of every row being added: the installment rows are written after these.
                progress: { done, _ in progress(done, request.rows.count) }
            )
        } catch {
            try failApply(batch: &batch, request: request, error: error)
        }

        // Durable membership, recorded only once the rows have committed. This outlives a hard
        // delete of the transactions, which is what makes a resurrected row recognisable later.
        recordMembership(of: outcome.inserted, batchUuid: batch.uuid, rows: plainRows)
        // The fatura says which statement these rows are on. Marked as placed by hand, so a card
        // repair pass (`reassignMisplacedTransactions`) never re-routes them by purchase date.
        // Leaves `updated_at` alone, so undo still sees them as untouched.
        // A row the user put on a card follows its own date, like a hand-made purchase: not marked.
        if cardLink != nil {
            for (row, source) in zip(outcome.inserted, plainRows) where rowLinks[source.fingerprint] == nil {
                db.setStatementOverridden(transactionId: row.localId, overridden: true)
            }
        }

        // Step 3b: the installments (match, join or create). Each write is recorded as it happens.
        var linked = ImportInstallmentLinker.Outcome()
        if !outcome.cancelled, !installmentRows.isEmpty {
            do {
                // The fatura's rows together; each row the user put on a card with its own link.
                let fileRows = installmentRows.filter { rowLinks[$0.fingerprint] == nil }
                linked = try linker.linkInstallments(
                    fileRows, link: cardLink,
                    faturaDue: request.fatura.flatMap { ImportInstallmentLinker.dueDate(of: $0, rows: request.rows) },
                    batchUuid: batch.uuid, stampedAt: Int(appliedAt.timeIntervalSince1970))
                for row in installmentRows {
                    guard let link = rowLinks[row.fingerprint] else { continue }
                    linked.merge(try linker.linkInstallments(
                        [row], link: link, faturaDue: nil,
                        batchUuid: batch.uuid, stampedAt: Int(appliedAt.timeIntervalSince1970)))
                }
            } catch {
                try failApply(batch: &batch, request: request, error: error)
            }
        }
        if !outcome.cancelled, !installmentRows.isEmpty { progress(request.rows.count, request.rows.count) }
        if !outcome.cancelled { markBillsPaid(request.billPayments, batchUuid: batch.uuid, stampedAt: Int(appliedAt.timeIntervalSince1970)) }
        if let id = cardLink?.statement.id { linked.touchedStatements.insert(id) }
        for link in rowLinks.values { if let id = link.statement.id { linked.touchedStatements.insert(id) } }
        linked.touchedStatements.forEach(recalculateStatement)
        rebuildReminders(linked.touchedMonths)
        if !linked.inserted.isEmpty || linked.matched > 0 {
            TransactionRepository.invalidateCache()
            NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
        }

        // Step 4: settle.
        batch.rowsInserted = outcome.inserted.count + linked.inserted.count
        // The file's rows that were added, as the review screen counts them. A created series
        // writes a parent and future months too, and a matched row writes nothing.
        batch.rowsAdded = outcome.inserted.count + linked.created + linked.joined
        batch.finishedAt = Date()
        batch.status = outcome.cancelled ? .cancelling : .applied
        try batchRepo.update(batch)

        // A cancel is just an immediate undo — one code path, one set of edge cases, one test
        // surface. Everything already committed goes back out the way any rollback would.
        if outcome.cancelled {
            _ = rollbackService().rollback(batchUuid: batch.uuid, policy: .removeEdited)
            batch = batchRepo.fetch(uuid: batch.uuid) ?? batch
            batch.status = .cancelled
            try? batchRepo.update(batch)
        }

        NotificationCenter.default.post(name: .importBatchesDidChange, object: nil)
        return batch
    }

    private func rollbackService() -> ImportRollbackService {
        ImportRollbackService(
            db: db, transactionRepo: transactionRepo, batchRepo: batchRepo,
            isSyncInProgress: isSyncInProgress,
            recalculateStatement: recalculateStatement, rebuildReminders: rebuildReminders)
    }

    // MARK: - Failure

    /// B8: a chunk failed after earlier chunks committed. Record what was written, take it back
    /// out, mark the batch failed, and rethrow the real error. If the clean-up is deferred (a sync
    /// is in flight), the rows still count as imported until `runDeferredRollbacks` removes them,
    /// so a retry cannot write them twice.
    private func failApply(batch: inout ImportBatch, request: ImportApplyRequest, error: Error) throws -> Never {
        let partial = (error as? TransactionRepository.PartialImportInsertError)?.inserted ?? []
        let underlying = (error as? TransactionRepository.PartialImportInsertError)?.underlying ?? error

        // Rows from the linker are already recorded; the plain rows come first in the request order.
        recordMembership(of: partial, batchUuid: batch.uuid, rows: request.rows.filter { $0.installment == nil })
        batch.rowsInserted = db.liveTransactionCount(importBatchUuid: batch.uuid)
        batch.finishedAt = Date()
        batch.status = .failed
        batch.notes = "Apply failed: \(underlying)"
        try? batchRepo.update(batch)

        if batch.rowsInserted > 0 || !db.importMatches(batchUuid: batch.uuid).isEmpty {
            let cleanup = rollbackService().rollback(batchUuid: batch.uuid, policy: .removeEdited)
            if case .completed = cleanup, var settled = batchRepo.fetch(uuid: batch.uuid) {
                // The rows are gone; the batch is still a failure, not a user undo.
                settled.status = .failed
                try? batchRepo.update(settled)
            }
        }
        NotificationCenter.default.post(name: .importBatchesDidChange, object: nil)
        throw underlying
    }

    /// The bill a payment on `date` settles: the card's statement whose due date is nearest, within
    /// 25 days either side (people pay early, or a few days late). Nil when none is that close.
    static func billPaid(on date: Date, among statements: [CreditCardStatement]) -> CreditCardStatement? {
        let window: TimeInterval = 25 * 86_400
        return statements
            .filter { abs($0.dueDate.timeIntervalSince(date)) <= window }
            .min { abs($0.dueDate.timeIntervalSince(date)) < abs($1.dueDate.timeIntervalSince(date)) }
    }

    /// Marks each tied bill paid, once. A bill already paid is left alone and not recorded, so undo
    /// never reopens a bill the user settled themselves.
    private func markBillsPaid(_ payments: [ImportBillPayment], batchUuid: String, stampedAt: Int) {
        guard !payments.isEmpty else { return }
        let statements = StatementRepository(db: db)
        for payment in payments {
            guard let bill = Self.billPaid(on: payment.date, among: statements.fetchStatements(forCardId: payment.cardId)),
                  let id = bill.id, !bill.isPaid,
                  statements.markAsPaid(statementId: id, paidAmount: payment.cents, paidDate: payment.date) else { continue }
            db.recordImportMatch(
                batchUuid: batchUuid, transactionUuid: "statement:\(id)", kind: .paidStatement,
                before: nil, ownerBatchUuid: nil, matchedAt: stampedAt)
            // The file's line is now "imported": a second import of it is a duplicate.
            try? batchRepo.recordRows([ImportBatchRow(
                batchUuid: batchUuid, transactionUuid: "paid:\(id)",
                sourceLine: payment.sourceLine, rowFingerprint: payment.fingerprint)])
        }
    }

    private func recordMembership(
        of inserted: [(localId: Int, uuid: String)], batchUuid: String, rows: [ImportableRow]
    ) {
        guard !inserted.isEmpty else { return }
        let membership = zip(inserted, rows).map { inserted, row in
            ImportBatchRow(
                batchUuid: batchUuid,
                transactionUuid: inserted.uuid,
                sourceLine: row.sourceLine,
                rowFingerprint: row.fingerprint
            )
        }
        try? batchRepo.recordRows(membership)
    }

    // MARK: - Summary helpers

    /// Signed total in cents. The stored `amount` is always a positive magnitude and direction lives
    /// in `type`, so the sign has to be reapplied here — the same thing every reader in
    /// `TransactionLedgerService` does.
    private static func signedTotal(of rows: [ImportableRow]) -> Int {
        rows.reduce(0) { sum, row in
            let amount = row.model.data.amount
            return sum + (row.model.data.type == TransactionType.income.key ? amount : -amount)
        }
    }

    private static func earliestDate(in rows: [ImportableRow]) -> Date? {
        rows.map(\.model.data.dateTimestamp).min().map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    private static func latestDate(in rows: [ImportableRow]) -> Date? {
        rows.map(\.model.data.dateTimestamp).max().map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}
