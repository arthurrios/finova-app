//
//  DBHelper+DeadStatementLinks.swift
//  Finova
//
//  Card purchases whose statement link is dead: `statement_id` points at no live statement and
//  `statement_uuid` does not point at one either, so `resolveUuidForeignKeys` can never fix them.
//
//  How they were made: the old iCloud recovery pull (removed with 1.6.0's sync, d736c6d5) deleted the
//  statements and inserted them again under new local ids. It remapped a purchase only when the cloud
//  record carried `statementCKRecordName` or a matching `localId`; without either, the purchase kept
//  the old id. The sync-time cleanup that cleared such ids was made manual-only on 2026-07-31
//  (b4c3bd96) and the manual tool is never called, so nothing has fixed them since.
//
//  The cost: such a purchase is on no statement, so its amount is in no statement total and no
//  statement debit, and the projection counted it as still owed in every month ahead (Arthur's
//  phone, 2026-12-11: 19 purchases, R$ 4,916.28 off "If fully used").
//
//  The repair puts each one on the live statement of its card whose period holds it (see
//  `StatementPeriodMatcher`). Same answer on every device: it reads only dates and statements that
//  sync. It writes the uuid with the integer, so the move travels.
//
//  Safety:
//  - Only personal rows of this account (no group rows: another member may own them).
//  - Purchases that share a dead id were on one statement. When their dates disagree about which
//    statement that is now, a row the user placed by hand is left alone.
//  - Idempotent: a relinked row has a live statement, so the next run does not see it.
//  - A paid statement is never a target: adding to it would put its total above what was paid.
//    Such a purchase stays where it is.
//  - It moves money between months on purpose. Each purchase joins a statement debit, so the balance
//    from that statement's due date on drops by its amount (on Arthur's phone, R$ 4,916.28 from
//    February to May 2026). That is the fix Arthur chose (B), over leaving the bills wrong.
//  - Callers run it only on a hydrated device. It writes nothing unless a backup was written first.
//

import Foundation

extension DBHelper {

    struct DeadStatementLink: Equatable {
        let transactionId: Int
        let cardId: Int
        let deadStatementId: Int
        let date: Date
        let isInstallment: Bool
        let isOverridden: Bool
    }

    /// The rows the repair would move, and where. Reads only.
    func planDeadStatementLinks(userId: String) -> [(row: DeadStatementLink, statementId: Int)] {
        let rows = queryRows("""
            SELECT t.id AS id, t.credit_card_id AS card, t.statement_id AS dead,
                   COALESCE(t.unadjusted_date, t.date) AS day,
                   t.installment_number AS installment, t.is_statement_overridden AS overridden
              FROM Transactions t
             WHERE (t.is_deleted IS NULL OR t.is_deleted = 0)
               AND t.user_id IS ? AND t.shared_group_id IS NULL
               AND t.credit_card_id IS NOT NULL AND t.statement_id IS NOT NULL
               AND (t.is_credit_card_statement IS NULL OR t.is_credit_card_statement = 0)
               -- COALESCE: these columns may be NULL, and NOT (NULL AND …) drops the row.
               AND NOT (COALESCE(t.has_installments, 0) = 1 AND t.installment_number IS NULL)
               AND NOT (COALESCE(t.is_recurring, 0) = 1 AND t.parent_transaction_id IS NULL)
               AND NOT EXISTS (SELECT 1 FROM CreditCardStatements s
                                WHERE s.id = t.statement_id AND (s.is_deleted IS NULL OR s.is_deleted = 0))
               -- No uuid, or a uuid of a statement this device holds as deleted. A uuid to a statement
               -- not here yet is a link still arriving: `resolveUuidForeignKeys` sets it later, and
               -- overwriting it would send a wrong link to every device.
               AND (t.statement_uuid IS NULL
                    OR EXISTS (SELECT 1 FROM CreditCardStatements s
                                WHERE s.uuid = t.statement_uuid AND s.is_deleted = 1))
             ORDER BY t.id;
            """, [userId])
        let dead: [DeadStatementLink] = rows.compactMap { r in
            guard let id = r["id"] as? Int, let card = r["card"] as? Int, let stmt = r["dead"] as? Int,
                  let day = r["day"] as? Int else { return nil }
            return DeadStatementLink(
                transactionId: id, cardId: card, deadStatementId: stmt,
                date: Date(timeIntervalSince1970: TimeInterval(day)),
                isInstallment: r["installment"] != nil,
                isOverridden: (r["overridden"] as? Int ?? 0) == 1)
        }
        guard !dead.isEmpty else { return [] }

        var statementsByCard: [Int: [StatementPeriodMatcher.Statement]] = [:]
        for cardId in Set(dead.map(\.cardId)) {
            statementsByCard[cardId] = queryRows("""
                SELECT id, closing_date, due_date FROM CreditCardStatements
                 WHERE credit_card_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
                """, [cardId]).compactMap { s in
                guard let id = s["id"] as? Int, let closing = s["closing_date"] as? Int,
                      let due = s["due_date"] as? Int else { return nil }
                return StatementPeriodMatcher.Statement(
                    id: id, closingDate: Date(timeIntervalSince1970: TimeInterval(closing)),
                    dueDate: Date(timeIntervalSince1970: TimeInterval(due)))
            }
        }
        // Paid statements still mark periods (or a purchase in a paid period would slide onto the
        // next one), but are never a target.
        let paid = Set(queryRows("""
            SELECT id FROM CreditCardStatements WHERE is_paid = 1 AND (is_deleted IS NULL OR is_deleted = 0);
            """, []).compactMap { $0["id"] as? Int })
        return Self.planDeadStatementLinks(dead, statementsByCard: statementsByCard)
            .filter { !paid.contains($0.statementId) }
    }

    /// The pure decision, for tests: each dead row and the live statement it goes to.
    static func planDeadStatementLinks(
        _ dead: [DeadStatementLink], statementsByCard: [Int: [StatementPeriodMatcher.Statement]],
        calendar: Calendar = .current
    ) -> [(row: DeadStatementLink, statementId: Int)] {
        var plan: [(row: DeadStatementLink, statementId: Int)] = []
        let groups = Dictionary(grouping: dead) { "\($0.cardId)|\($0.deadStatementId)" }
        for key in groups.keys.sorted() {
            let rows = groups[key] ?? []
            let statements = statementsByCard[rows[0].cardId] ?? []
            let targets = rows.map {
                StatementPeriodMatcher.statement(
                    for: $0.date, isInstallment: $0.isInstallment, in: statements, calendar: calendar)?.id
            }
            let agreed = Set(targets.compactMap { $0 })
            let allAgree = agreed.count == 1 && !targets.contains(nil)
            for (row, target) in zip(rows, targets) {
                guard let target = target else { continue }
                // A row moved by hand to a statement its dates disagree about: its intent is lost
                // with the dead statement, so it is not guessed.
                if row.isOverridden && !allAgree { continue }
                plan.append((row, target))
            }
        }
        return plan.sorted { $0.row.transactionId < $1.row.transactionId }
    }

    /// Moves each dead-linked purchase of `userId` onto its live statement. Returns how many moved.
    ///
    /// Run only when the device holds its whole ledger (`LegacySyncState.canRunHydratedOnlyPasses`,
    /// or the new sync's first full pull): with statements still arriving, a purchase could be put
    /// on the wrong one and the move would be sent to every device.
    @discardableResult
    func relinkDeadStatementLinks(userId: String) -> Int {
        let plan = planDeadStatementLinks(userId: userId)
        guard !plan.isEmpty else { return 0 }
        guard snapshotDatabase(tag: "pre-statement-relink") != nil else {
            logError("[StmtRelink] No backup could be written; \(plan.count) purchase(s) left as they are")
            return 0
        }

        var moved = 0
        var touched = Set<Int>()
        for (row, statementId) in plan {
            do {
                // Writes `statement_uuid` with the integer and marks the row pending, so the sync
                // triggers send the move.
                try updateTransactionCreditCardFields(
                    transactionId: row.transactionId, creditCardId: row.cardId,
                    statementId: statementId, isCreditCardStatement: false)
                moved += 1
                touched.insert(statementId)
                logWarning("[StmtRelink] tx \(row.transactionId): dead statement \(row.deadStatementId) → \(statementId)")
            } catch {
                logError("[StmtRelink] tx \(row.transactionId) failed: \(error)")
            }
        }
        let statements = StatementRepository(db: self)
        for statementId in touched { statements.recalculateTotal(statementId: statementId) }
        TransactionRepository.invalidateCache()
        logWarning("[StmtRelink] Moved \(moved) purchase(s) with a dead statement link onto \(touched.count) statement(s)")
        return moved
    }
}
