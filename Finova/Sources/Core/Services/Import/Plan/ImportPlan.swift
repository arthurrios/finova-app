//
//  ImportPlan.swift
//  Finova
//
//  The complete proposed change set, computed without touching the database.
//

import Foundation

struct ImportSource: Equatable {
    let filename: String
    let byteCount: Int
    let sha256: String
    let encoding: String
    let dialect: CSVDialect
    /// The file needed repair to decode. Worth telling the user before rows land.
    let wasLossy: Bool
}

enum RowWarning: String, Equatable {
    /// The value carried more than two decimal places and was rounded. Money is never silently
    /// rounded — this surfaces it.
    case amountRounded
    /// The column's decimal separator could not be proven, only guessed.
    case ambiguousNumberFormat
    case dateFarFromOthers
    /// The description carried an `n/m` installment marker. Recorded and shown; not acted on.
    case installmentHintIgnored
    case titleWasEmpty
    /// PDF: the statement's printed running balance does not follow from the row before. A row
    /// near here is missing or misread.
    case balanceBreak
}

enum RowError: Equatable {
    case unparseableDate(String)
    case unparseableAmount(String)
    case zeroAmount
    case missingField(ColumnRole)
    case amountOutOfRange
    case shortRow(expected: Int, got: Int)
    /// A balance printed between rows ("SALDO DO DIA"), not a transaction (B4).
    case balanceLine
}

/// What needs deciding before a row can be imported.
enum RowDecision: Equatable {
    /// Nothing in the file proves which sign means money out.
    case ambiguousSign
    /// Both the debit and the credit column carry a value.
    case debitAndCreditBothSet
    /// Day and month are interchangeable for this file.
    case ambiguousDate
}

enum Disposition: Equatable {
    case insert
    case duplicateExact(existingId: Int)
    case duplicateLikely(existingId: Int, similarity: Double)
    /// Two identical rows within the same file. Both are kept — two coffees on the same day at the
    /// same price is an ordinary Tuesday, and collapsing them silently loses one.
    case duplicateInFile(firstRowId: Int)
    case alreadyImported
    /// A card bill payment ("Pagamento de fatura" in an extrato, "Pagamento recebido" in a fatura).
    /// Shown but left out by default: the card purchases already count that money, so importing the
    /// payment too would count it twice. The user can still include it.
    case statementPayment
    case needsDecision(RowDecision)
    case failed(RowError)

    /// Whether this row goes in unless the user says otherwise.
    var isIncludedByDefault: Bool {
        switch self {
        case .insert, .duplicateInFile:
            return true
        // Included by default, with a warning badge. The asymmetry against `.duplicateExact` is
        // deliberate: a false skip silently loses a real transaction, which is strictly worse than a
        // visible duplicate the user removes in two taps.
        case .duplicateLikely:
            return true
        case .duplicateExact, .alreadyImported, .statementPayment, .needsDecision, .failed:
            return false
        }
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct ParsedRow: Equatable {
    /// Anchored at local noon. See `DateFieldParser`.
    let date: Date
    let signedCents: Int
    let title: CleanedTitle
    let bankCategory: String?
}

struct ImportRow: Identifiable, Equatable {
    /// The source line number, which is stable across re-inference and is what the UI shows.
    let id: Int
    let rawCells: [String]
    /// v5 over (file hash, line, raw cells). Invariant under re-inference, because it is computed
    /// from the bytes rather than from any interpretation of them — which is what lets user
    /// overrides survive a change of date format.
    let fingerprint: String
    let parsed: ParsedRow?
    let disposition: Disposition
    let categorySuggestion: CategorySuggestion?
    let warnings: [RowWarning]
}

/// Every row of the file as first read: preamble, header and data, in file order.
struct ImportTable: Equatable {
    let rows: [CSVTokenizer.Row]
    /// Number cells in these rows carry a POSIX dot and must be re-rendered in the schema's format.
    let isWorkbook: Bool
}

struct ImportPlan {
    let source: ImportSource
    let schema: ResolvedSchema
    let confidence: InferenceConfidence
    /// EVERY row in file order, including the ones that failed. A row that vanishes from the review
    /// is a row the user cannot reason about.
    var rows: [ImportRow]
    /// The rows as the engine first read them, kept so a re-plan never re-reads the bytes (B7).
    var table: ImportTable? = nil
    /// PDF only: what the statement says about itself (kind, bank, period, printed totals).
    var document: StatementDocumentInfo? = nil
    /// PDF only: how the rows compare with the totals the statement prints.
    var reconciliation: ReconciliationResult? = nil
    /// Fatura only: the card sections (main, adicional, virtual), in print order (plan §6.1b).
    var cardSections: [StatementCardSection] = []
    /// Fatura only: row id → the last 4 digits of the card section the row is in.
    var rowCardLast4: [Int: String] = [:]
    /// Fatura only: the Finova card these rows go on, and how it was chosen. Duplicates were
    /// checked against that card's rows only (plan §6.2b).
    var faturaCard: FaturaCardResolution? = nil
    /// PDF only: what was read from the file, so a new card pick re-plans without reading (or
    /// unlocking) the PDF again.
    var pdfParse: PDFParse? = nil

    var insertableRows: [ImportRow] { rows.filter { $0.disposition.isIncludedByDefault } }
    var failedRows: [ImportRow] { rows.filter { $0.disposition.isFailure } }
    var duplicateRows: [ImportRow] {
        rows.filter {
            switch $0.disposition {
            case .duplicateExact, .duplicateLikely, .alreadyImported: return true
            default: return false
            }
        }
    }
    var undecidedRows: [ImportRow] {
        rows.filter { if case .needsDecision = $0.disposition { return true } else { return false } }
    }
}

/// One row's worth of user intent, layered over whatever the planner decided.
struct RowOverride: Codable, Equatable {
    var isIncluded: Bool?
    var categoryKey: String?
    var title: String?
    var typeKey: String?
    var date: Date?
    /// The card the user put this row on, in the "Cartões" step. Nil: the file's own card (a
    /// fatura), else the account.
    var cardId: Int?

    var isEmpty: Bool {
        isIncluded == nil && categoryKey == nil && title == nil && typeKey == nil && date == nil && cardId == nil
    }
}

/// All of the user's edits on the review screen.
///
/// Keyed by FINGERPRINT, never by array index — that is what makes back-navigation lossless. Going
/// back to change the date format recomputes the whole plan: indices shift, dispositions change, and
/// rows can appear or vanish. The fingerprint is over the raw bytes of the row, so it survives all of
/// it.
struct ImportOverrides: Codable, Equatable {
    private(set) var byFingerprint: [String: RowOverride] = [:]
    var includeExactDuplicates = false
    var includeLikelyDuplicates = true

    mutating func set(_ override: RowOverride, for fingerprint: String) {
        if override.isEmpty {
            byFingerprint.removeValue(forKey: fingerprint)
        } else {
            byFingerprint[fingerprint] = override
        }
    }

    mutating func update(_ fingerprint: String, _ mutate: (inout RowOverride) -> Void) {
        var existing = byFingerprint[fingerprint] ?? RowOverride()
        mutate(&existing)
        set(existing, for: fingerprint)
    }

    func override(for fingerprint: String) -> RowOverride? { byFingerprint[fingerprint] }

    // Note: overrides for fingerprints absent from the current plan are RETAINED, never pruned, so
    // bouncing between the mapping and review screens is lossless.
}

/// Everything apply needs, and nothing it doesn't.
struct ResolvedImport {
    let rows: [ImportableRow]
    let skippedCount: Int
    let failedCount: Int
    /// Card bill payments the user tied to a card: they mark that card's bill paid, and are not
    /// written as expenses (the purchases are already on the card; counting both would double it).
    var billPayments: [ImportBillPayment] = []
}

/// One "Pagamento de fatura" row the user tied to a card in the "Cartões" step.
struct ImportBillPayment: Equatable {
    let cardId: Int
    let date: Date
    /// Positive: what was paid.
    let cents: Int
    let fingerprint: String
    let sourceLine: Int?
}

extension ImportPlan {

    /// Applies the user's overrides and produces the final row set.
    ///
    /// PURE: no database, no file system, no global state. That is what makes the whole engine
    /// testable without a `DBHelper` fixture, and it is why the ledger arrives as an injected
    /// snapshot rather than a repository.
    func resolve(with overrides: ImportOverrides) -> ResolvedImport {
        var importable: [ImportableRow] = []
        var payments: [ImportBillPayment] = []
        var skipped = 0
        var failed = 0

        for row in rows {
            guard let parsed = row.parsed else {
                failed += 1
                continue
            }

            let override = overrides.override(for: row.fingerprint)
            // A bill payment tied to a card pays that card's bill. It is never an expense row.
            if row.disposition == .statementPayment, let cardId = override?.cardId {
                payments.append(ImportBillPayment(
                    cardId: cardId, date: override?.date ?? parsed.date, cents: abs(parsed.signedCents),
                    fingerprint: row.fingerprint, sourceLine: row.id))
                continue
            }
            if let included = includeDecision(row: row, override: override, overrides: overrides) {
                guard included else { skipped += 1; continue }
            } else {
                skipped += 1
                continue
            }

            let type = resolveType(parsed: parsed, override: override)
            let category = resolveCategory(row: row, override: override)
            // B6 (Arthur, 2026-12-09): a fatura charge with "3/10" is saved as "Loja" AND as
            // installment 3 of 10 of a real series. Everything else keeps the marker in its title.
            // A row the user put on a card in the "Cartões" step counts as a card charge too.
            let cardId = override?.cardId
            let installment = (document?.kind == .fatura || cardId != nil) && type == .expense
                ? parsed.title.installmentHint : nil
            let title = override?.title
                ?? (installment != nil ? parsed.title.title : parsed.title.ledgerTitle)
            let date = override?.date ?? parsed.date

            importable.append(ImportableRow(
                model: RowNormalizer.model(
                    title: title, category: category, type: type,
                    date: date, cents: parsed.signedCents),
                fingerprint: row.fingerprint,
                sourceLine: row.id,
                installment: installment,
                cardId: cardId))
        }

        return ResolvedImport(rows: importable, skippedCount: skipped, failedCount: failed, billPayments: payments)
    }

    /// nil means "cannot be imported at all", as distinct from "excluded".
    private func includeDecision(
        row: ImportRow, override: RowOverride?, overrides: ImportOverrides
    ) -> Bool? {
        // An explicit per-row choice always wins, including forcing a known duplicate in.
        if let explicit = override?.isIncluded { return explicit }

        switch row.disposition {
        case .insert, .duplicateInFile:
            return true
        case .duplicateLikely:
            return overrides.includeLikelyDuplicates
        case .duplicateExact:
            return overrides.includeExactDuplicates
        case .alreadyImported, .statementPayment:
            return false
        case .needsDecision:
            // Resolvable by overriding the type; otherwise it stays out.
            return override?.typeKey != nil
        case .failed:
            return nil
        }
    }

    private func resolveType(parsed: ParsedRow, override: RowOverride?) -> TransactionType {
        if let key = override?.typeKey,
           let type = TransactionType.allCases.first(where: { $0.key == key }) {
            return type
        }
        return parsed.signedCents > 0 ? .income : .expense
    }

    private func resolveCategory(row: ImportRow, override: RowOverride?) -> TransactionCategory {
        if let key = override?.categoryKey,
           let category = TransactionCategory.lookup(key) {
            return category
        }
        return row.categorySuggestion?.category ?? .miscellaneous
    }
}

/// What the user picked on the card row of a fatura review (plan §6.1).
enum FaturaCardChoice: Equatable {
    /// Match the printed last 4 digits against the user's cards.
    case automatic
    case card(id: Int)
    /// Import as plain expenses, on no card.
    case none
}

/// The card a fatura's rows go on.
struct FaturaCardResolution: Equatable {
    /// Nil: no card (plain expenses).
    let cardId: Int?
    /// The printed last 4 digits that picked the card, when it was matched automatically.
    let matchedLast4: String?
    let choice: FaturaCardChoice

    /// What apply gets. "No card" only when the user picked it: an automatic match that found
    /// nothing stays automatic, so a card created after the file was read is still found at apply
    /// (B6 behaviour, plan §6.1 "Create card, then come back").
    var applyChoice: FaturaCardChoice {
        switch choice {
        case .automatic: return cardId.map { .card(id: $0) } ?? .automatic
        default: return choice
        }
    }
}

/// A PDF as read, before planning: the rows, the header and the card sections.
struct PDFParse: Equatable {
    let statementRows: [StatementRow]
    let info: StatementDocumentInfo
    let sections: [StatementCardSection]
    /// Rows the list printed; more statement rows means a header row (interest) was added.
    let listedRowCount: Int
    let source: ImportSource
}
