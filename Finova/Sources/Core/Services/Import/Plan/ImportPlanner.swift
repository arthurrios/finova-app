//
//  ImportPlanner.swift
//  Finova
//
//  Rows plus a schema plus the existing ledger, in; the reviewable diff, out.
//
//  The ledger arrives as an injected `[Transaction]` SNAPSHOT rather than a repository. That is the
//  most consequential structural decision in the engine: it means the entire hard part of this
//  feature — parsing, inference, categorization, dedupe, planning — is a pure function, testable with
//  no database, no `UIDUserDefaultsManager`, and no `DBHelper(path:)` fixture.
//

import Foundation

struct ImportPlanner {

    private let duplicates: DuplicateIndex
    private let alreadyImported: Set<String>
    private let categorizer: DeterministicCategorizer

    init(
        existing: [Transaction],
        alreadyImported: Set<String> = [],
        rules: MerchantRuleSet = .shared
    ) {
        self.duplicates = DuplicateIndex(existing: existing)
        self.alreadyImported = alreadyImported
        self.categorizer = DeterministicCategorizer(existing: existing, rules: rules)
    }

    func plan(
        rows: [CSVTokenizer.Row],
        schema: ResolvedSchema,
        confidence: InferenceConfidence,
        source: ImportSource,
        fingerprint customFingerprint: ((CSVTokenizer.Row) -> String)? = nil
    ) -> ImportPlan {
        var planned: [ImportRow] = []
        /// Intra-file duplicates: the first row wins the slot, the rest are flagged — but all of them
        /// are still imported, because two identical rows in one statement are usually two real
        /// transactions.
        var seenInFile: [MatchKey: Int] = [:]
        /// How many ledger rows of each exact key earlier file rows already used up (B5).
        var usedLedgerMatches: [MatchKey: Int] = [:]

        let numberFormatUnproven = confidence.numberFormat.score < 0.9
        let signUnproven = confidence.signConvention.score < 0.6
        let dateUnproven = confidence.dateFormat.score < 0.6

        for row in rows {
            // PDF rows bring a content fingerprint (no file hash); CSV rows keep the file-based one.
            let fingerprint = customFingerprint?(row)
                ?? Self.fingerprint(fileHash: source.sha256, line: row.line, cells: row.cells)
            var warnings: [RowWarning] = []

            // B2: a row of another width than the table cannot be read column by column — an
            // unquoted `;` in a description shifts every cell after it. Shown, never imported.
            if let width = schema.columnCount, row.cells.count != width {
                planned.append(ImportRow(
                    id: row.line, rawCells: row.cells, fingerprint: fingerprint, parsed: nil,
                    disposition: .failed(.shortRow(expected: width, got: row.cells.count)),
                    categorySuggestion: nil, warnings: warnings))
                continue
            }

            // B4: "SALDO DO DIA", "SALDO ANTERIOR": a balance printed between the rows, not money
            // that moved.
            if Self.isBalanceLine(row: row, schema: schema) {
                planned.append(ImportRow(
                    id: row.line, rawCells: row.cells, fingerprint: fingerprint, parsed: nil,
                    disposition: .failed(.balanceLine), categorySuggestion: nil, warnings: warnings))
                continue
            }

            var bothDebitAndCredit = false
            guard let parsed = parse(
                row: row, schema: schema, warnings: &warnings, bothDebitAndCredit: &bothDebitAndCredit
            ) else {
                planned.append(ImportRow(
                    id: row.line, rawCells: row.cells, fingerprint: fingerprint, parsed: nil,
                    disposition: .failed(failureReason(row: row, schema: schema)),
                    categorySuggestion: nil, warnings: warnings))
                continue
            }

            if numberFormatUnproven { warnings.append(.ambiguousNumberFormat) }
            if parsed.title.installmentHint != nil { warnings.append(.installmentHintIgnored) }

            let type: TransactionType = parsed.signedCents > 0 ? .income : .expense
            let suggestion = categorizer.categorize(
                title: parsed.title, type: type, bankCategory: parsed.bankCategory)

            var disposition = bothDebitAndCredit && !alreadyImported.contains(fingerprint)
                ? .needsDecision(.debitAndCreditBothSet)
                : classify(
                    parsed: parsed, type: type, fingerprint: fingerprint, line: row.line,
                    seenInFile: &seenInFile, usedLedgerMatches: &usedLedgerMatches,
                    signUnproven: signUnproven, dateUnproven: dateUnproven)
            // A card bill payment leaving the account. The card purchases already count that money
            // (hand-entered, or from the fatura), so it is shown but left out by default.
            if type == .expense, suggestion.category == .creditCard {
                switch disposition {
                case .insert, .duplicateLikely, .duplicateInFile: disposition = .statementPayment
                default: break
                }
            }

            planned.append(ImportRow(
                id: row.line, rawCells: row.cells, fingerprint: fingerprint,
                parsed: disposition == .statementPayment ? Self.billPaymentTitled(parsed) : parsed,
                disposition: disposition, categorySuggestion: suggestion, warnings: warnings))
        }

        return ImportPlan(source: source, schema: schema, confidence: confidence, rows: planned)
    }

    /// A card bill payment has one plain title ("Pagamento de fatura"), whatever the bank prints
    /// ("Pagamento em 12 SET", "PAG FATURA CARTAO"). The raw text stays for tracing.
    static func billPaymentTitled(_ parsed: ParsedRow) -> ParsedRow {
        let title = parsed.title
        return ParsedRow(
            date: parsed.date, signedCents: parsed.signedCents,
            title: CleanedTitle(
                title: "import.billPaymentTitle".localized, raw: title.raw, railHint: title.railHint,
                installmentHint: title.installmentHint, strippedDocId: title.strippedDocId),
            bankCategory: parsed.bankCategory)
    }

    // MARK: - Identity

    /// Stable across re-imports of the same file AND across re-inference of the same import.
    ///
    /// Computed over the RAW cells, so improving the title-cleaning rules later does not make every
    /// previously imported row look new.
    static func fingerprint(fileHash: String, line: Int, cells: [String]) -> String {
        DeterministicIdentity.v5("csvimport|\(fileHash)|\(line)|\(cells.joined(separator: "\u{1F}"))")
    }

    // MARK: - Balance lines

    /// Words that open a balance line rather than a transaction (accent- and case-folded).
    static let balanceLinePrefixes = ["saldo"]

    /// A row whose text (outside the money columns) starts with "Saldo".
    static func isBalanceLine(row: CSVTokenizer.Row, schema: ResolvedSchema) -> Bool {
        let moneyColumns = Set(schema.roles.filter {
            [.amount, .debit, .credit, .balance].contains($0.value)
        }.map(\.key))
        var texts: [String] = []
        if let description = schema.column(for: .description), let text = row.cells[safe: description] {
            texts.append(text)
        }
        if schema.dateColumnCarriesDescription, let dateIndex = schema.column(for: .date),
           let raw = row.cells[safe: dateIndex] {
            texts.append(DateFieldParser.parseLeadingDate(raw, spec: schema.dateFormat)?.remainder ?? raw)
        }
        if schema.column(for: .description) == nil, !schema.dateColumnCarriesDescription {
            texts += row.cells.enumerated()
                .filter { !moneyColumns.contains($0.offset) && $0.offset != schema.column(for: .date) }
                .map(\.element)
        }
        return texts.contains { text in
            let folded = text.normalizedForSearch()
            return balanceLinePrefixes.contains { folded == $0 || folded.hasPrefix($0 + " ") }
        }
    }

    // MARK: - Parsing one row

    private func parse(
        row: CSVTokenizer.Row, schema: ResolvedSchema, warnings: inout [RowWarning],
        bothDebitAndCredit: inout Bool
    ) -> ParsedRow? {
        guard let dateIndex = schema.column(for: .date),
              let rawDate = row.cells[safe: dateIndex] else { return nil }

        // A fused column carries the date and the description in one field; consuming the leading
        // date leaves the description behind as the remainder. Read under the file's format (B12).
        let date: Date
        var fusedRemainder: String?
        if schema.dateColumnCarriesDescription {
            guard let leading = DateFieldParser.parseLeadingDate(rawDate, spec: schema.dateFormat)
            else { return nil }
            date = leading.date
            fusedRemainder = leading.remainder
        } else {
            guard let parsed = DateFieldParser.parse(rawDate, spec: schema.dateFormat) else { return nil }
            date = parsed
        }

        guard let cents = signedCents(
                row: row, schema: schema, warnings: &warnings, bothSet: &bothDebitAndCredit),
              cents != 0 else { return nil }

        // A dedicated description column still wins if the file has one; the remainder is the
        // fallback, which is the only source in the fused shape.
        let rawTitle = schema.column(for: .description)
            .flatMap { row.cells[safe: $0] }
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? fusedRemainder
            ?? ""
        let cleaned = TitleCleaner.clean(rawTitle)
        if cleaned.title.isEmpty { warnings.append(.titleWasEmpty) }

        let bankCategory = schema.column(for: .category).flatMap { row.cells[safe: $0] }

        return ParsedRow(date: date, signedCents: cents, title: cleaned,
                         bankCategory: bankCategory?.isEmpty == false ? bankCategory : nil)
    }

    private func signedCents(
        row: CSVTokenizer.Row, schema: ResolvedSchema, warnings: inout [RowWarning],
        bothSet: inout Bool
    ) -> Int? {
        switch schema.signConvention {
        case .separateDebitCredit:
            let debit = schema.column(for: .debit).flatMap { row.cells[safe: $0] }
                .flatMap { try? AmountParser.parse($0, format: schema.numberFormat) }
            let credit = schema.column(for: .credit).flatMap { row.cells[safe: $0] }
                .flatMap { try? AmountParser.parse($0, format: schema.numberFormat) }

            // B20: both filled. Debit used to win and the credit was dropped without a word. The
            // net movement is kept and the row waits for the user's decision.
            if let debit, let credit, debit.cents != 0, credit.cents != 0 {
                bothSet = true
                if debit.wasRounded || credit.wasRounded { warnings.append(.amountRounded) }
                return abs(credit.cents) - abs(debit.cents)
            }

            if let debit, debit.cents != 0 {
                if debit.wasRounded { warnings.append(.amountRounded) }
                return -abs(debit.cents)
            }
            if let credit, credit.cents != 0 {
                if credit.wasRounded { warnings.append(.amountRounded) }
                return abs(credit.cents)
            }
            return nil

        case .indicatorColumn:
            guard let amountIndex = schema.column(for: .amount),
                  let raw = row.cells[safe: amountIndex],
                  let parsed = try? AmountParser.parse(raw, format: schema.numberFormat) else { return nil }
            if parsed.wasRounded { warnings.append(.amountRounded) }

            let flag = schema.column(for: .directionFlag)
                .flatMap { row.cells[safe: $0] }
            return Self.isDebitFlag(flag) ? -abs(parsed.cents) : abs(parsed.cents)

        case .negativeIsExpense:
            guard let parsed = amountValue(row: row, schema: schema) else { return nil }
            if parsed.wasRounded { warnings.append(.amountRounded) }
            return parsed.cents

        case .positiveIsExpense:
            guard let parsed = amountValue(row: row, schema: schema) else { return nil }
            if parsed.wasRounded { warnings.append(.amountRounded) }
            return -parsed.cents
        }
    }

    /// "D", "-", "DEBITO", "DÉBITO", "Débito", "DEB" (B10: accents folded; "DÉBITO" never equalled
    /// "DEBITO", so those rows counted as income).
    static func isDebitFlag(_ raw: String?) -> Bool {
        guard let folded = raw?.normalizedForSearch().trimmingCharacters(in: .whitespaces),
              !folded.isEmpty else { return false }
        return ["d", "-", "debito", "deb", "debit", "dr", "saida"].contains(folded)
    }

    private func amountValue(row: CSVTokenizer.Row, schema: ResolvedSchema) -> AmountParser.Parsed? {
        guard let index = schema.column(for: .amount), let raw = row.cells[safe: index] else { return nil }
        return try? AmountParser.parse(raw, format: schema.numberFormat)
    }

    private func failureReason(row: CSVTokenizer.Row, schema: ResolvedSchema) -> RowError {
        guard let dateIndex = schema.column(for: .date), let rawDate = row.cells[safe: dateIndex] else {
            return .missingField(.date)
        }
        // B12: a fused row is checked the way it is parsed — by its leading date — so a row whose
        // AMOUNT failed is no longer reported as an unparseable date.
        let dateParses = schema.dateColumnCarriesDescription
            ? DateFieldParser.parseLeadingDate(rawDate, spec: schema.dateFormat) != nil
            : DateFieldParser.parse(rawDate, spec: schema.dateFormat) != nil
        if !dateParses {
            return .unparseableDate(rawDate)
        }
        if schema.signConvention == .separateDebitCredit {
            let cells = [schema.column(for: .debit), schema.column(for: .credit)]
                .compactMap { $0.flatMap { row.cells[safe: $0] } }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let first = cells.first else { return .missingField(.amount) }
            for raw in cells where (try? AmountParser.parse(raw, format: schema.numberFormat)) == nil {
                return .unparseableAmount(raw)
            }
            return cells.allSatisfy { (try? AmountParser.parse($0, format: schema.numberFormat))?.cents == 0 }
                ? .zeroAmount : .unparseableAmount(first)
        }
        if let index = schema.column(for: .amount), let raw = row.cells[safe: index] {
            do {
                let parsed = try AmountParser.parse(raw, format: schema.numberFormat)
                return parsed.cents == 0 ? .zeroAmount : .unparseableAmount(raw)
            } catch AmountParser.Failure.outOfRange {
                return .amountOutOfRange
            } catch {
                return .unparseableAmount(raw)
            }
        }
        return .missingField(.amount)
    }

    // MARK: - Classification

    private func classify(
        parsed: ParsedRow,
        type: TransactionType,
        fingerprint: String,
        line: Int,
        seenInFile: inout [MatchKey: Int],
        usedLedgerMatches: inout [MatchKey: Int],
        signUnproven: Bool,
        dateUnproven: Bool
    ) -> Disposition {
        // Tier 0: this exact row has been imported before.
        if alreadyImported.contains(fingerprint) { return .alreadyImported }

        // Unresolved file-level questions outrank duplicate detection: there is no point telling the
        // user a row looks like a duplicate when its sign might be inverted.
        if dateUnproven { return .needsDecision(.ambiguousDate) }
        if signUnproven { return .needsDecision(.ambiguousSign) }

        let day = DuplicateIndex.dayStart(of: parsed.date)
        let key = MatchKey(
            dayStart: day, signedCents: parsed.signedCents,
            normalizedTitle: Self.exactMatchTitle(parsed.title))

        // Tier 1: an exact match in the ledger, COUNT-AWARE (B5). Each file row uses up one
        // matching ledger row. The ledger holds two identical R$ 8,00 coffees and the new export
        // holds both: both are duplicates. Checking file twins first marked the second one "twin in
        // file" and imported it again — three coffees.
        let ledgerIds = duplicates.exactMatches(key)
        let used = usedLedgerMatches[key, default: 0]
        if used < ledgerIds.count {
            usedLedgerMatches[key] = used + 1
            if seenInFile[key] == nil { seenInFile[key] = line }
            return .duplicateExact(existingId: ledgerIds[used])
        }

        // Tier 3: a twin earlier in this same file, beyond what the ledger already holds.
        if let firstLine = seenInFile[key] { return .duplicateInFile(firstRowId: firstLine) }
        seenInFile[key] = line

        // Tier 2: same amount, within a few days, similar title.
        if let fuzzy = duplicates.fuzzyMatch(
            dayStart: day, signedCents: parsed.signedCents, title: parsed.title.title) {
            return .duplicateLikely(existingId: fuzzy.id, similarity: fuzzy.similarity)
        }

        return .insert
    }

    /// The title part of the exact-match key: the cleaned title, plus the `n/m` installment hint
    /// when the description carried one (B6). Card files date every installment on the purchase
    /// day, so "MAGALU 2/10" cleans to the same title, day and amount as last month's "MAGALU 1/10"
    /// and was excluded as an exact duplicate. With the hint in the key the two differ; such a row
    /// can still match the ledger through the fuzzy tier, which only flags it.
    static func exactMatchTitle(_ title: CleanedTitle) -> String {
        let normalized = title.title.normalizedForSearch()
        guard let hint = title.installmentHint else { return normalized }
        return "\(normalized)#\(hint.index)/\(hint.total)"
    }
}
