//
//  FaturaBillComparison.swift
//  Finova
//
//  PDF import, step 4 (plan §6.2b): the fatura against the Finova statement it goes on. Pure: the
//  statement and its rows come in, the review screen's notes go out. Nothing here writes.
//
//  - "In Finova, not on the bank bill": rows already on statement S that no PDF row covers. Shown
//    read-only. Never deleted.
//  - The paid-bill note: S is marked paid. Import is allowed and never changes `isPaid`,
//    `paidDate` or `paidAmount`; the note says what the total becomes.
//

import Foundation

enum FaturaBillComparison {

    struct PaidNote: Equatable {
        /// What the user marked as paid.
        let paidCents: Int
        /// S's total after this import.
        let totalAfterCents: Int
        /// The part of the total the payment does not cover (0 when it covers all of it).
        var stillOpenCents: Int { max(0, totalAfterCents - paidCents) }
        /// The PDF total equals the paid amount, and S was lower before: the import makes the bill
        /// match what was paid.
        let matchesPaid: Bool
    }

    /// Ids of rows on S that a PDF row covers: a duplicate match, or the installment child a
    /// fatura "n/m" row will match at apply (same n and m, amount near, as `ImportInstallmentLinker`).
    static func coveredIds(plan: ImportPlan, statementRows: [Transaction]) -> Set<Int> {
        var covered = Set<Int>()
        for row in plan.rows {
            switch row.disposition {
            case .duplicateExact(let id), .duplicateLikely(let id, _): covered.insert(id)
            default: break
            }
            guard let parsed = row.parsed, let hint = parsed.title.installmentHint,
                  let child = child(on: statementRows, index: hint.index, total: hint.total,
                                    cents: abs(parsed.signedCents), excluding: covered) else { continue }
            covered.insert(child)
        }
        return covered
    }

    /// Rows on S that no PDF row covers, oldest first. Card bill payments and series parents are
    /// not purchases, so they are never listed.
    static func notOnBill(plan: ImportPlan, statementRows: [Transaction]) -> [Transaction] {
        let covered = coveredIds(plan: plan, statementRows: statementRows)
        return statementRows
            .filter { row in
                guard let id = row.id, !covered.contains(id) else { return false }
                return row.isCreditCardStatement != true && row.hasInstallments != true
            }
            .sorted { ($0.dateTimestamp, $0.id ?? 0) < ($1.dateTimestamp, $1.id ?? 0) }
    }

    /// The note for a statement marked paid. Nil when S is not paid.
    ///
    /// - Parameters:
    ///   - included: the rows the import will write.
    ///   - statementRows: the rows already on S. An included "n/m" row whose child is already on S
    ///     adds nothing: apply matches that child.
    ///   - pdfTotalCents: the fatura's printed amount due.
    static func paidNote(
        statement: CreditCardStatement, included: [ImportableRow], statementRows: [Transaction],
        pdfTotalCents: Int?
    ) -> PaidNote? {
        guard statement.isPaid else { return nil }
        let paid = statement.paidAmount ?? statement.totalAmount
        var used = Set<Int>()
        var added = 0
        for row in included {
            let cents = row.model.data.amount
            if let hint = row.installment,
               let child = child(on: statementRows, index: hint.index, total: hint.total, cents: cents, excluding: used) {
                used.insert(child)
                continue
            }
            added += row.model.data.type == TransactionType.income.key ? -cents : cents
        }
        let after = statement.totalAmount + added
        return PaidNote(
            paidCents: paid, totalAfterCents: after,
            matchesPaid: pdfTotalCents == paid && statement.totalAmount < paid)
    }

    private static func child(on rows: [Transaction], index: Int, total: Int, cents: Int, excluding: Set<Int>) -> Int? {
        let tolerance = max(
            ImportInstallmentLinker.amountToleranceCents,
            cents * ImportInstallmentLinker.amountTolerancePercent / 100)
        return rows.first { row in
            guard let id = row.id, !excluding.contains(id) else { return false }
            return row.installmentNumber == index && row.totalInstallments == total
                && abs(row.amount - cents) <= tolerance
        }?.id
    }
}
