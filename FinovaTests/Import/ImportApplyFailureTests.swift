//
//  ImportApplyFailureTests.swift
//  FinovaTests
//
//  Step 0 of the PDF import plan, bug B8: a failed apply must not leave half a batch behind,
//  must not hide its error, and a retry must not write the same rows twice.
//

import XCTest

@testable import Finova

final class ImportApplyFailureTests: XCTestCase {

    private struct InjectedFailure: Error {}

    private var db: DBHelper!
    private var dbPath: URL!
    private var userUID: String!
    private var txRepo: TransactionRepository!
    private var batchRepo: ImportBatchRepository!

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        userUID = "test_import_fail_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = userUID
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaImportFail-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        txRepo = TransactionRepository(db: db)
        batchRepo = ImportBatchRepository(db: db, currentUserId: { [userUID] in userUID })
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private func service(failOnChunk: Int? = nil, syncing: Bool = false) -> ImportApplyService {
        ImportApplyService(
            db: db, transactionRepo: txRepo, batchRepo: batchRepo,
            currentUserId: { [userUID] in userUID }, isSyncInProgress: { syncing },
            beforeChunk: { index in if index == failOnChunk { throw InjectedFailure() } })
    }

    private func request(_ count: Int) -> ImportApplyRequest {
        let rows = (0..<count).map { i in
            ImportableRow(
                model: TransactionTestFixtures.makeTransactionModel(title: "Row \(i)", amount: 1000 + i),
                fingerprint: "fp-fail-\(i)", sourceLine: i + 2)
        }
        return ImportApplyRequest(
            sourceFilename: "extrato.csv", fileHash: "sha-fail", fileByteCount: 99,
            bankPresetId: nil, columnMapping: "{}", rowsInFile: count + 1,
            rowsSkipped: 0, rowsFailed: 0, rows: rows)
    }

    private var liveImportedRows: Int {
        db.fetchSingleInt("""
            SELECT COUNT(*) FROM Transactions
             WHERE import_batch_uuid IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
            """) ?? -1
    }

    // MARK: - Tests

    func testB8FailedChunkTwoRemovesChunkOneAndMarksTheBatchFailed() throws {
        XCTAssertThrowsError(try service(failOnChunk: 1).apply(request(450))) { error in
            XCTAssertTrue(error is InjectedFailure, "the real error is rethrown, not the wrapper")
        }
        XCTAssertEqual(liveImportedRows, 0, "the 200 rows of chunk 1 must be taken back out")

        let batch = try XCTUnwrap(batchRepo.history(limit: 10).first)
        XCTAssertEqual(batch.status, .failed)
        XCTAssertEqual(batch.rowsInserted, 200)
        XCTAssertEqual(batch.rowsRemoved, 200)
        XCTAssertTrue(db.importedRowFingerprints(userId: userUID).isEmpty,
                      "removed rows do not count as already imported")
    }

    func testB8RetryAfterAFailureWritesEveryRowOnce() throws {
        XCTAssertThrowsError(try service(failOnChunk: 2).apply(request(450)))
        let batch = try service().apply(request(450))
        XCTAssertEqual(batch.status, .applied)
        XCTAssertEqual(liveImportedRows, 450, "no doubles after the retry")
    }

    func testB8DeferredCleanupStillCountsTheRowsAsImported() throws {
        // A sync is in flight, so the clean-up is deferred and the 200 rows stay live for now.
        XCTAssertThrowsError(try service(failOnChunk: 1, syncing: true).apply(request(450)))
        XCTAssertEqual(liveImportedRows, 200)

        let fingerprints = db.importedRowFingerprints(userId: userUID)
        XCTAssertEqual(fingerprints.count, 200,
                       "live rows of a failed batch count as imported, so a retry skips them")
        XCTAssertTrue(fingerprints.contains("fp-fail-0"))
        XCTAssertFalse(fingerprints.contains("fp-fail-200"))

        // Once the sync settles, the deferred clean-up removes them.
        let rollback = ImportRollbackService(
            db: db, transactionRepo: txRepo, batchRepo: batchRepo, isSyncInProgress: { false })
        XCTAssertEqual(rollback.runDeferredRollbacks(), 1)
        XCTAssertEqual(liveImportedRows, 0)
        XCTAssertTrue(db.importedRowFingerprints(userId: userUID).isEmpty)
    }

    func testB8TooManyRowsGivesAMessageWithTheNumbers() {
        let limit = ImportApplyService.maxRowsPerBatch
        XCTAssertThrowsError(try service().apply(request(limit + 1))) { error in
            let message = ImportReviewViewModel.message(forApplyError: error)
            XCTAssertTrue(message.contains("\(limit + 1)"), message)
            XCTAssertTrue(message.contains("\(limit)"), message)
        }
        XCTAssertEqual(liveImportedRows, 0)
    }
}
