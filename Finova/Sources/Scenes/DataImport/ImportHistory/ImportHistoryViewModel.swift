//
//  ImportHistoryViewModel.swift
//  Finova
//
//  Past imports, and undoing one.
//

import Foundation

final class ImportHistoryViewModel {

    var onBatchesUpdated: (() -> Void)?
    var onError: ((String) -> Void)?
    var onParsed: ((LoadedFile, ImportPlan) -> Void)?
    var onParsing: ((Bool) -> Void)?
    /// A locked PDF. `wrong` is true after a password that did not open it.
    var onPasswordNeeded: ((LoadedFile, _ wrong: Bool) -> Void)?

    private(set) var batches: [ImportBatch] = []

    private let batchRepo: ImportBatchRepository
    private let rollbackService: ImportRollbackService
    private let transactionRepo: TransactionRepository
    private let orphanSweep: () -> Void

    init(
        batchRepo: ImportBatchRepository = ImportBatchRepository(),
        rollbackService: ImportRollbackService = ImportRollbackService(),
        transactionRepo: TransactionRepository = TransactionRepository(),
        orphanSweep: (() -> Void)? = nil
    ) {
        self.orphanSweep = orphanSweep ?? { ImportOrphanSweep.runIfNeeded(transactionRepo: transactionRepo) }
        self.batchRepo = batchRepo
        self.rollbackService = rollbackService
        self.transactionRepo = transactionRepo
    }

    var isEmpty: Bool { batches.isEmpty }

    // MARK: - Several files

    private var queue = ImportFileQueue<LoadedFile>()

    var newestAddedDate: Date? { queue.newestAddedDate }
    var hasQueuedFiles: Bool { queue.hasMore }
    /// "2 of 3" for the file under review, nil for a single file.
    var queuePosition: (current: Int, total: Int)? { queue.position }

    func enqueue(_ files: [LoadedFile]) {
        queue.start(files)
        startNextFile()
    }

    /// Reads the next picked file. Does nothing when none is left.
    func startNextFile() {
        guard let file = queue.next() else { return }
        parse(file: file)
    }

    func noteAdded(newest: Date?) {
        queue.noteAdded(newest: newest)
    }

    func refresh() {
        // Settles anything a crash left mid-write. Deliberately here rather than at launch: this is
        // the first moment the user has asked about imports, and `DataRepairService` establishes that
        // nothing rewriting financial rows runs automatically at startup.
        let needingRollback = batchRepo.reconcileInterrupted()
        for batch in needingRollback {
            _ = rollbackService.rollback(batchUuid: batch.uuid)
        }
        // B18: finish any undo that was deferred while a sync ran, then remove untouched rows of
        // undone batches that came back. Both are no-ops when there is nothing to do.
        rollbackService.runDeferredRollbacks()
        orphanSweep()

        batches = batchRepo.history(limit: 100)
        onBatchesUpdated?()
    }

    /// The history detail's two numbers, in rows the user can see: what the import wrote and what
    /// of it is still in the ledger. The hidden parent of an installment series is in neither, as
    /// on Android. `rowsInserted` itself still counts it, and undo still removes it.
    func detailCounts(for batch: ImportBatch) -> (written: Int, live: Int) {
        let parents = batchRepo.hiddenParentCount(batchUuid: batch.uuid)
        return (max(0, batch.rowsInserted - parents), batchRepo.liveVisibleTransactionCount(batchUuid: batch.uuid))
    }

    /// What an undo removes, in the user's terms: the file's rows still in the ledger (the number
    /// the history row shows, less any the user deleted since) and the extra installments the
    /// import created for an "n/m" row. The hidden series parent is not counted. Undo itself is
    /// unchanged and still removes every live row of the batch.
    func undoCounts(for batch: ImportBatch) -> (rows: Int, extraInstallments: Int) {
        let visible = batchRepo.liveVisibleTransactionCount(batchUuid: batch.uuid)
        let rows = min(batch.rowsAddedFromFile, visible)
        return (rows, visible - rows)
    }

    /// The undo confirmation text.
    func undoConfirmMessage(for batch: ImportBatch) -> String {
        let counts = undoCounts(for: batch)
        var sentences = [String(format: "import.history.undo.confirm.message".localized,
                                counts.rows, batch.sourceFilename)]
        if counts.extraInstallments > 0 {
            sentences.append(String(format: "import.history.undo.confirm.installments".localized,
                                    counts.extraInstallments))
        }
        sentences.append("import.history.undo.confirm.keptEdited".localized)
        return sentences.joined(separator: " ")
    }

    // MARK: - Reading a file

    /// Parses a picked file off the main thread and hands back the plan.
    /// `password` is for a locked PDF. It lives only in this call: never stored or logged.
    func parse(file: LoadedFile, password: String? = nil) {
        onParsing?(true)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let existing = self.transactionRepo.fetchAllTransactions()
            let alreadyImported = self.batchRepo.importedRowFingerprints()

            do {
                var input = CSVImportEngine.Input(
                    filename: file.displayName, data: file.data,
                    alreadyImported: alreadyImported, existing: existing)
                // A fatura matches its printed last 4 digits against these (plan §6.1).
                input.cards = CreditCardRepository().fetchAllCards(
                    userId: UIDUserDefaultsManager.shared.currentUserUID ?? "")
                let plan = password == nil
                    ? try CSVImportEngine.makePlan(input)
                    : try PDFImportEngine.makePlan(input, password: password)
                DispatchQueue.main.async {
                    self.onParsing?(false)
                    self.onParsed?(file, plan)
                }
            } catch ImportError.pdfPasswordRequired {
                DispatchQueue.main.async {
                    self.onParsing?(false)
                    self.onPasswordNeeded?(file, false)
                }
            } catch ImportError.pdfPasswordWrong {
                DispatchQueue.main.async {
                    self.onParsing?(false)
                    self.onPasswordNeeded?(file, true)
                }
            } catch {
                DispatchQueue.main.async {
                    self.onParsing?(false)
                    let message = (error as? ImportError)?.userMessage
                        ?? "import.error.cannotRead".localized
                    self.onError?(message)
                }
            }
        }
    }

    // MARK: - Rollback

    func rollback(_ batch: ImportBatch, policy: EditedRowPolicy = .keepEdited) {
        let outcome = rollbackService.rollback(batchUuid: batch.uuid, policy: policy)
        switch outcome {
        case .completed(let report):
            if report.editedKept > 0 {
                onError?(String(format: "import.history.undo.keptEdited".localized, report.editedKept))
            }
        case .deferred:
            onError?("import.history.undo.deferred".localized)
        case .alreadyRolledBack:
            break
        case .notFound:
            onError?("import.history.undo.notFound".localized)
        case .incomplete(_, let remaining):
            onError?(String(format: "import.history.undo.incomplete".localized, remaining))
        case .blocked(let filename):
            onError?(String(format: "import.history.undo.blocked".localized, filename))
        }
        refresh()
    }

    // MARK: - Presentation

    func summary(for batch: ImportBatch) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        switch batch.status {
        case .rolledBack:
            let when = batch.rolledBackAt.map(formatter.string(from:)) ?? ""
            return String(format: "import.history.status.rolledBack".localized, when)
        case .applied:
            return String(format: "import.history.status.applied".localized,
                          batch.rowsAddedFromFile, abs(batch.amountTotal).currencyString)
        case .rollbackDeferred:
            return "import.history.status.undoPending".localized
        case .applying, .rollingBack, .cancelling, .preparing:
            return "import.history.status.interrupted".localized
        case .cancelled:
            return "import.history.status.cancelled".localized
        case .failed:
            return "import.history.status.failed".localized
        }
    }

    func dateRange(for batch: ImportBatch) -> String? {
        guard let min = batch.dateMin, let max = batch.dateMax else { return nil }
        let formatter = DateFormatter.displayDate
        return "\(formatter.string(from: min)) – \(formatter.string(from: max))"
    }
}
