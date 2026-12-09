//
//  StatementReconciler.swift
//  Finova
//
//  PDF import, step 3 (plan §5): compares what we read with what the bank printed. It never fixes a
//  difference: it reports it, and marks the rows where a running balance breaks.
//
//  Every parsed row counts, whatever its disposition. A card bill payment in an extrato is left out
//  of the import, but it is real money out of the account, so the extrato's totals include it. The
//  "Pagamento recebido" credit on a fatura is part of the fatura's own formula.
//

import Foundation

struct ReconciliationResult: Equatable {

    enum Status: Equatable {
        /// Every printed figure we found agrees with the rows, to the cent.
        case match
        /// At least one printed figure disagrees. `computedCents`/`printedCents` are its numbers.
        case mismatch
        /// The statement prints nothing we can check against.
        case noTotal
    }

    enum CheckKind: String, Equatable {
        /// Extrato: opening balance + rows = closing balance.
        case closingBalance
        case totalOut
        case totalIn
        /// Fatura: previous bill + charges − credits = amount due.
        case totalDue
    }

    struct Check: Equatable {
        let kind: CheckKind
        let computedCents: Int
        let printedCents: Int
        var matches: Bool { computedCents == printedCents }
    }

    let status: Status
    /// The checks that ran, primary first.
    let checks: [Check]
    /// The check the review screen shows: the first that failed, else the primary one.
    var shown: Check? { checks.first { !$0.matches } ?? checks.first }
    /// Indexes (0-based, in parsed-row order) of rows where the printed running balance breaks.
    let balanceBreaks: [Int]
    /// Fatura: one check per card section that prints its own subtotal (plan §6.1b). A section that
    /// does not match marks that section only; `status` is the whole bill's.
    var sectionChecks: [SectionCheck] = []

    struct SectionCheck: Equatable {
        let last4: String
        let computedCents: Int
        let printedCents: Int
        var matches: Bool { computedCents == printedCents }
    }

    var differenceCents: Int { shown.map { $0.computedCents - $0.printedCents } ?? 0 }
}

enum StatementReconciler {

    /// - Parameters:
    ///   - paymentRows: indexes of the rows that pay a card bill (fatura "Pagamento recebido"). Used
    ///     only by the fatura formula that has no previous balance printed.
    ///   - headerRows: indexes of rows made from the header, not the movement list (the interest
    ///     row). They count in the balance, but not in the printed "Total de entradas / saídas",
    ///     which lists movements only.
    static func reconcile(
        _ rows: [StatementRow], info: StatementDocumentInfo, paymentRows: Set<Int> = [],
        headerRows: Set<Int> = [], sections: [StatementCardSection] = []
    ) -> ReconciliationResult {
        let moneyIn = rows.filter { $0.signedCents > 0 }.reduce(0) { $0 + $1.signedCents }
        let moneyOut = -rows.filter { $0.signedCents < 0 }.reduce(0) { $0 + $1.signedCents }

        var checks: [ReconciliationResult.Check] = []

        switch info.kind {
        case .extrato:
            if let open = info.openingBalanceCents, let close = info.closingBalanceCents {
                checks.append(.init(kind: .closingBalance, computedCents: open + moneyIn - moneyOut, printedCents: close))
            }
            let listed = rows.indices.filter { !headerRows.contains($0) }.map { rows[$0] }
            if let out = info.totalOutCents {
                let listedOut = -listed.filter { $0.signedCents < 0 }.reduce(0) { $0 + $1.signedCents }
                checks.append(.init(kind: .totalOut, computedCents: listedOut, printedCents: out))
            }
            if let inTotal = info.totalInCents {
                let listedIn = listed.filter { $0.signedCents > 0 }.reduce(0) { $0 + $1.signedCents }
                checks.append(.init(kind: .totalIn, computedCents: listedIn, printedCents: inTotal))
            }

        case .fatura:
            if let due = info.totalDueCents {
                if let previous = info.previousDueCents {
                    checks.append(.init(kind: .totalDue, computedCents: previous + moneyOut - moneyIn, printedCents: due))
                } else {
                    // No previous bill printed: the payment of that bill is not part of this total.
                    let payments = paymentRows.reduce(0) { sum, index in
                        index < rows.count && rows[index].signedCents > 0 ? sum + rows[index].signedCents : sum
                    }
                    checks.append(.init(kind: .totalDue, computedCents: moneyOut - (moneyIn - payments), printedCents: due))
                }
            }
        }

        let status: ReconciliationResult.Status =
            checks.isEmpty ? .noTotal : (checks.allSatisfy(\.matches) ? .match : .mismatch)
        return ReconciliationResult(
            status: status, checks: checks, balanceBreaks: balanceBreaks(rows, opening: info.openingBalanceCents),
            sectionChecks: sectionChecks(rows, sections: sections, paymentRows: paymentRows))
    }

    /// Each printed section subtotal against the section's own rows: charges minus credits. A bill
    /// payment is not part of any card's spending, so it is left out.
    static func sectionChecks(
        _ rows: [StatementRow], sections: [StatementCardSection], paymentRows: Set<Int>
    ) -> [ReconciliationResult.SectionCheck] {
        sections.compactMap { section in
            guard let printed = section.subtotalCents else { return nil }
            let spent = rows.indices
                .filter { rows[$0].cardLast4 == section.last4 && !paymentRows.contains($0) }
                .reduce(0) { $0 - rows[$1].signedCents }
            return .init(last4: section.last4, computedCents: spent, printedCents: printed)
        }
    }

    // MARK: - Running balance

    /// Rows whose printed balance does not follow from the balance before it. Banks list rows
    /// oldest first or newest first, so both orders are tried and the one that breaks least wins.
    /// If both break on most checked rows, the layout is not understood and nothing is marked.
    static func balanceBreaks(_ rows: [StatementRow], opening: Int?) -> [Int] {
        guard rows.contains(where: { $0.balanceCents != nil }) else { return [] }
        let forward = breaks(rows.indices.map { $0 }, rows: rows, start: opening)
        let backward = breaks(rows.indices.reversed().map { $0 }, rows: rows, start: nil)
        let checked = rows.filter { $0.balanceCents != nil }.count
        let best = forward.count <= backward.count ? forward : backward
        guard best.count * 2 <= checked else { return [] }
        return best.sorted()
    }

    /// Walks the rows in `order`. Each row moves the running balance by its amount; a row that
    /// prints a balance must land on it. After a break the printed balance is taken as the new
    /// start, so one misread row marks one row, not every row after it.
    private static func breaks(_ order: [Int], rows: [StatementRow], start: Int?) -> [Int] {
        var running = start
        var found: [Int] = []
        for index in order {
            let row = rows[index]
            running = running.map { $0 + row.signedCents }
            guard let printed = row.balanceCents else { continue }
            if let value = running, value != printed { found.append(index) }
            running = printed
        }
        return found
    }
}
