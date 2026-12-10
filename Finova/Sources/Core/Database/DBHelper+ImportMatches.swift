//
//  DBHelper+ImportMatches.swift
//  Finova
//
//  B6 (2.0): a fatura import can CHANGE rows it did not create. "Loja 4/10" in January matches the
//  4/10 that December's import (or the user) already planned, and may correct its amount or move it
//  to January's statement. Undo has to put those rows back, and must not delete a row another live
//  import still relies on. This table is the record of both.
//
//  Local-only, like `ImportBatches` / `ImportBatchRows`: never synced, never a CloudKit field.
//

import Foundation

/// One existing row an import touched.
struct ImportMatchRecord: Equatable {
    enum Kind: String {
        /// The import's row was an installment already in Finova. The row may have been corrected.
        case matched
        /// The import added a missing installment to a series it did not create. The record points at
        /// the series PARENT, so undoing the series' own import is blocked while this one is live.
        case joined
        /// A bill payment row marked a card's statement paid. `transactionUuid` is
        /// "statement:<id>". Undo reopens it.
        case paidStatement
    }

    let id: Int
    let batchUuid: String
    let transactionUuid: String
    let kind: Kind
    /// `matched` only: the fields before the import changed them.
    let before: ImportMatchBefore?
    /// The import batch that created the touched row (or series), nil for a hand-made one.
    let ownerBatchUuid: String?
    /// The row's `updated_at` right after the import wrote it. Unequal later = the user edited it.
    let matchedAt: Int
    let restoredAt: Int?
}

/// The fields a match may change, as they were before.
struct ImportMatchBefore: Codable, Equatable {
    let amount: Int
    let date: Int
    let budgetMonthDate: Int
    let creditCardId: Int?
    let statementId: Int?
}

/// The live state of one transaction, for matching and undo.
struct ImportTouchedRow: Equatable {
    let id: Int
    let uuid: String
    let amount: Int
    let date: Int
    let budgetMonthDate: Int
    let creditCardId: Int?
    let statementId: Int?
    let updatedAt: Int?
    let isDeleted: Bool
    let importBatchUuid: String?
}

extension DBHelper {

    /// Not gated on `user_version`: CREATE IF NOT EXISTS is cheap and keeps existing installs in step.
    func createImportMatchedRowsTable() {
        runStatement("""
            CREATE TABLE IF NOT EXISTS ImportMatchedRows (
                id               INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_uuid       TEXT    NOT NULL,
                transaction_uuid TEXT    NOT NULL,
                kind             TEXT    NOT NULL,
                before_json      TEXT,
                owner_batch_uuid TEXT,
                matched_at       INTEGER NOT NULL,
                restored_at      INTEGER
            );
            """, [])
        runStatement("CREATE INDEX IF NOT EXISTS idx_import_matched_batch ON ImportMatchedRows(batch_uuid);", [])
        runStatement("CREATE INDEX IF NOT EXISTS idx_import_matched_owner ON ImportMatchedRows(owner_batch_uuid);", [])
    }

    func recordImportMatch(
        batchUuid: String, transactionUuid: String, kind: ImportMatchRecord.Kind,
        before: ImportMatchBefore?, ownerBatchUuid: String?, matchedAt: Int
    ) {
        let json = before.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        runStatement("""
            INSERT INTO ImportMatchedRows
                (batch_uuid, transaction_uuid, kind, before_json, owner_batch_uuid, matched_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """, [batchUuid, transactionUuid, kind.rawValue, json, ownerBatchUuid, matchedAt])
    }

    func importMatches(batchUuid: String) -> [ImportMatchRecord] {
        queryRows("""
            SELECT id, batch_uuid, transaction_uuid, kind, before_json, owner_batch_uuid,
                   matched_at, restored_at
              FROM ImportMatchedRows WHERE batch_uuid = ? ORDER BY id;
            """, [batchUuid]).compactMap { row in
            guard let id = row["id"] as? Int, let batch = row["batch_uuid"] as? String,
                  let tx = row["transaction_uuid"] as? String,
                  let kind = (row["kind"] as? String).flatMap(ImportMatchRecord.Kind.init(rawValue:)),
                  let matchedAt = row["matched_at"] as? Int else { return nil }
            let before = (row["before_json"] as? String)?.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode(ImportMatchBefore.self, from: $0) }
            return ImportMatchRecord(
                id: id, batchUuid: batch, transactionUuid: tx, kind: kind, before: before,
                ownerBatchUuid: row["owner_batch_uuid"] as? String, matchedAt: matchedAt,
                restoredAt: row["restored_at"] as? Int)
        }
    }

    func markImportMatchRestored(id: Int, at stamp: Int) {
        runStatement("UPDATE ImportMatchedRows SET restored_at = ? WHERE id = ?;", [stamp, id])
    }

    /// A live batch that touched rows `ownerBatchUuid` created, if any. Undoing the owner first would
    /// delete a row that batch relies on, so it must be undone first ("newest first").
    func blockingImportBatch(forOwner ownerBatchUuid: String) -> String? {
        queryRows("""
            SELECT m.batch_uuid AS b FROM ImportMatchedRows m
              JOIN ImportBatches b ON b.uuid = m.batch_uuid
             WHERE m.owner_batch_uuid = ? AND m.batch_uuid <> ?
               AND b.status IN ('applying', 'applied', 'cancelling', 'rollbackDeferred', 'rollingBack')
             ORDER BY m.id DESC LIMIT 1;
            """, [ownerBatchUuid, ownerBatchUuid]).first?["b"] as? String
    }

    /// For rows an undone import put back: the `updated_at` that restore wrote. A row still carrying
    /// it was changed only by imports and their undos, never by the user.
    func importRestoreStamps() -> [String: Set<Int>] {
        var out: [String: Set<Int>] = [:]
        for row in queryRows("""
            SELECT m.transaction_uuid AS t, m.restored_at AS r FROM ImportMatchedRows m
              JOIN ImportBatches b ON b.uuid = m.batch_uuid
             WHERE b.status = 'rolledBack' AND m.restored_at IS NOT NULL;
            """, []) {
            if let t = row["t"] as? String, let r = row["r"] as? Int { out[t, default: []].insert(r) }
        }
        return out
    }

    func importTouchedRow(id: Int) -> ImportTouchedRow? {
        importTouchedRows(where: "id = ?", [id]).first
    }

    func importTouchedRow(uuid: String) -> ImportTouchedRow? {
        importTouchedRows(where: "uuid = ?", [uuid]).first
    }

    private func importTouchedRows(where clause: String, _ bindings: [Any?]) -> [ImportTouchedRow] {
        queryRows("""
            SELECT id, uuid, amount, date, budget_month_date, credit_card_id, statement_id,
                   updated_at, is_deleted, import_batch_uuid
              FROM Transactions WHERE \(clause);
            """, bindings).compactMap { row in
            guard let id = row["id"] as? Int, let uuid = row["uuid"] as? String else { return nil }
            return ImportTouchedRow(
                id: id, uuid: uuid, amount: row["amount"] as? Int ?? 0, date: row["date"] as? Int ?? 0,
                budgetMonthDate: row["budget_month_date"] as? Int ?? 0,
                creditCardId: row["credit_card_id"] as? Int, statementId: row["statement_id"] as? Int,
                updatedAt: row["updated_at"] as? Int, isDeleted: (row["is_deleted"] as? Int ?? 0) == 1,
                importBatchUuid: row["import_batch_uuid"] as? String)
        }
    }

    /// Writes the fields a match changes, in ONE statement, with a caller-chosen stamp, so the stamp
    /// is exactly what `updated_at` reads afterwards. The uuid pointers move with the integers: they
    /// are what sync trusts (see `updateTransactionCreditCardFields`).
    @discardableResult
    func updateImportMatchedRow(
        id: Int, amount: Int, date: Int, budgetMonthDate: Int,
        creditCardId: Int?, statementId: Int?, stamp: Int
    ) -> Bool {
        runStatement("""
            UPDATE Transactions
               SET amount = ?1, date = ?2, budget_month_date = ?3,
                   credit_card_id = ?4,
                   credit_card_uuid = (SELECT uuid FROM CreditCards WHERE id = ?4),
                   statement_id = ?5,
                   statement_uuid = (SELECT uuid FROM CreditCardStatements WHERE id = ?5),
                   sync_status = 'pending', ck_modified_at = ?6, updated_at = ?6
             WHERE id = ?7;
            """, [amount, date, budgetMonthDate, creditCardId, statementId, stamp, id])
    }
}
