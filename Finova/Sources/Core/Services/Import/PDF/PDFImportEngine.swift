//
//  PDFImportEngine.swift
//  Finova
//
//  PDF import, step 2: the glue. PDF → words → lines → header + rows → the SAME `ImportPlan` the
//  CSV path produces, so review, duplicate checks, apply and undo are reused untouched (plan §3).
//
//  Each row becomes a fixed five-cell row `[dd/MM/yyyy, description, amount, balance, raw]` read
//  by a fixed schema. Row identity is a CONTENT fingerprint (bank, account, day, amount, title, n),
//  not the file hash: a PDF downloaded again has other bytes, and two extratos can overlap.
//

import Foundation

enum PDFImportEngine {

    /// The fixed schema every PDF row is read with.
    static func schema(for kind: StatementKind) -> ResolvedSchema {
        ResolvedSchema(
            roles: [0: .date, 1: .description, 2: .amount, 3: .balance, 4: .ignored],
            hasHeaderRow: false,
            preambleRows: 0,
            dateFormat: DateFormatSpec(pattern: "dd/MM/yyyy"),
            numberFormat: .ptBR,
            signConvention: kind == .fatura ? .positiveIsExpense : .negativeIsExpense,
            columnCount: 5)
    }

    static let confidence = InferenceConfidence(
        header: .proof("pdf: fixed layout"),
        dateFormat: .proof("pdf: dates read by the statement parser"),
        numberFormat: .proof("pdf: pt-BR amounts"),
        amountShape: .proof("pdf: one signed amount"),
        signConvention: .proof("pdf: sign set by the statement parser"),
        columnRoles: .proof("pdf: fixed columns"))

    /// Throws `pdfPasswordRequired` / `pdfPasswordWrong` for a locked PDF. The password is used for
    /// the unlock only.
    static func makePlan(_ input: CSVImportEngine.Input, password: String? = nil) throws -> ImportPlan {
        let document = try PDFTextExtractor.extract(data: input.data, password: password)
        let lines = StatementLineBuilder.build(document)
        var info = StatementHeaderReader.read(
            lines, pageOne: document.pages.first.map(StatementLineBuilder.lines(on:)) ?? [])
        let parsed = StatementLineParser.parse(lines, info: info)
        info.unreadLines = parsed.unreadLines
        guard !parsed.rows.isEmpty else { throw ImportError.pdfNoTransactions }

        let source = ImportSource(
            filename: input.filename,
            byteCount: input.data.count,
            sha256: CSVImportEngine.sha256(of: input.data),
            encoding: "pdf-text",
            dialect: CSVDialect(delimiter: "\t"),
            wasLossy: false)
        return plan(PDFParse(
            statementRows: withInterestRow(parsed.rows, info: info), info: info,
            sections: parsed.sections, listedRowCount: parsed.rows.count, source: source), input: input)
    }

    /// Plans a PDF already read. A new card pick on the review screen calls this again with the
    /// same parse: duplicates are checked against the new card's rows.
    static func plan(_ parse: PDFParse, input: CSVImportEngine.Input) -> ImportPlan {
        let statementRows = parse.statementRows
        var info = parse.info
        // The bank picked on the review screen wins over the detected one. It is part of each
        // row's identity, so the fingerprints follow it.
        if let bank = input.bankChoice { info.bank = bank }
        let source = parse.source
        let parsed = (rows: statementRows.prefix(parse.listedRowCount), sections: parse.sections)

        let rows = tableRows(statementRows, kind: info.kind)
        let fingerprints = contentFingerprints(statementRows, info: info)

        let card = info.kind == .fatura ? resolveCard(input, info: info, sections: parsed.sections) : nil
        let planner = ImportPlanner(
            existing: card.map { Self.sameCard(input.existing, cardId: $0.cardId) } ?? input.existing,
            alreadyImported: input.alreadyImported)
        var schema = schema(for: info.kind)
        schema.bankPresetId = info.bank == StatementBank.unknownId ? nil : info.bank
        var plan = planner.plan(
            rows: rows, schema: schema, confidence: confidence, source: source,
            fingerprint: { fingerprints[$0.line - 1] })
        plan.document = info
        if info.kind == .fatura {
            plan.rows = plan.rows.map(Self.faturaRow)
            plan.faturaCard = card
            plan.cardSections = parsed.sections
            for (index, row) in statementRows.enumerated() {
                if let last4 = row.cardLast4 { plan.rowCardLast4[index + 1] = last4 }
            }
            plan.rows = Self.notRepeatsAcrossCards(plan.rows, cards: plan.rowCardLast4)
        }

        // Plan rows are the parsed rows, one for one, in order (row id = index + 1).
        let payments = Set(plan.rows.enumerated().compactMap { index, row in
            row.disposition == .statementPayment ? index : nil })
        let reconciliation = StatementReconciler.reconcile(
            statementRows, info: info, paymentRows: payments,
            headerRows: statementRows.count > parsed.rows.count ? [statementRows.count - 1] : [],
            sections: parsed.sections)
        plan.reconciliation = reconciliation
        plan.rows = markBalanceBreaks(plan.rows, breaks: reconciliation.balanceBreaks)
        plan.pdfParse = parse
        return plan
    }

    // MARK: - Card (plan §6.1, §6.2b)

    /// The card a fatura goes on. A pick on the review screen wins. Else the printed last 4 digits
    /// are tried in order: the header's (the main card) first, then each section's.
    static func resolveCard(
        _ input: CSVImportEngine.Input, info: StatementDocumentInfo, sections: [StatementCardSection]
    ) -> FaturaCardResolution {
        switch input.cardChoice {
        case .card(let id):
            return FaturaCardResolution(cardId: id, matchedLast4: nil, choice: input.cardChoice)
        case .none:
            return FaturaCardResolution(cardId: nil, matchedLast4: nil, choice: .none)
        case .automatic:
            var printed: [String] = info.accountLast4.map { [$0] } ?? []
            for section in sections where !printed.contains(section.last4) { printed.append(section.last4) }
            for last4 in printed {
                if let card = matchCard(input.cards, last4: last4), let id = card.id {
                    return FaturaCardResolution(cardId: id, matchedLast4: last4, choice: .automatic)
                }
            }
            return FaturaCardResolution(cardId: nil, matchedLast4: nil, choice: .automatic)
        }
    }

    /// The user's live card with these last 4 digits. Several: the default one, else the lowest id.
    static func matchCard(_ cards: [CreditCard], last4: String?) -> CreditCard? {
        guard let last4, !last4.isEmpty else { return nil }
        let live = cards.filter { !$0.isDeleted && $0.lastFourDigits == last4 && $0.id != nil }
        return live.first(where: \.isDefault) ?? live.min(by: { ($0.id ?? .max) < ($1.id ?? .max) })
    }

    /// The ledger rows a fatura's rows can duplicate: the same card's only. No card: rows on no
    /// card. A purchase of the same amount on another card, or paid in cash, is another purchase.
    static func sameCard(_ existing: [Transaction], cardId: Int?) -> [Transaction] {
        existing.filter { $0.creditCardId == cardId }
    }

    /// The same amount on the same day on the main card and on an adicional is two purchases, not
    /// a repeat in the file (plan §6.1b).
    static func notRepeatsAcrossCards(_ rows: [ImportRow], cards: [Int: String]) -> [ImportRow] {
        rows.map { row in
            guard case .duplicateInFile(let first) = row.disposition, cards[first] != cards[row.id] else { return row }
            return ImportRow(
                id: row.id, rawCells: row.rawCells, fingerprint: row.fingerprint, parsed: row.parsed,
                disposition: .insert, categorySuggestion: row.categorySuggestion, warnings: row.warnings)
        }
    }

    /// Interest printed only in the extrato header ("Rendimento", Nubank) becomes one income row, dated
    /// the last day of the period, so it is imported (ticked by default) and the totals count it like
    /// any row (Arthur, 2026-12-09). The categorizer files it under investments. No row is added when
    /// the interest is zero, or when a row with the same title and amount is already in the list.
    static func withInterestRow(_ rows: [StatementRow], info: StatementDocumentInfo) -> [StatementRow] {
        guard info.kind == .extrato, let interest = info.interestCents, interest > 0,
              let date = info.periodEnd ?? rows.map(\.date).max() else { return rows }
        let alreadyListed = rows.contains {
            $0.signedCents == interest && StatementTokens.fold($0.description).contains("rendimento")
        }
        guard !alreadyListed else { return rows }
        let text = "Rendimento"
        return rows + [StatementRow(
            date: date, description: text, signedCents: interest, balanceCents: nil,
            raw: "\(text) +\(ptBR(interest))", page: rows.last?.page ?? 0)]
    }

    /// Adds `.balanceBreak` to the rows where the printed running balance breaks.
    static func markBalanceBreaks(_ rows: [ImportRow], breaks: [Int]) -> [ImportRow] {
        guard !breaks.isEmpty else { return rows }
        let marked = Set(breaks)
        return rows.enumerated().map { index, row in
            guard marked.contains(index), !row.warnings.contains(.balanceBreak) else { return row }
            return ImportRow(
                id: row.id, rawCells: row.rawCells, fingerprint: row.fingerprint, parsed: row.parsed,
                disposition: row.disposition, categorySuggestion: row.categorySuggestion,
                warnings: row.warnings + [.balanceBreak])
        }
    }

    // MARK: - Rows

    static func tableRows(_ rows: [StatementRow], kind: StatementKind) -> [CSVTokenizer.Row] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "dd/MM/yyyy"
        return rows.enumerated().map { index, row in
            // The schema's sign: an extrato reads negative as money out, a fatura positive.
            let cellCents = kind == .fatura ? -row.signedCents : row.signedCents
            return CSVTokenizer.Row(line: index + 1, cells: [
                formatter.string(from: row.date),
                row.description,
                ptBR(cellCents),
                row.balanceCents.map(ptBR) ?? "",
                row.raw,
            ])
        }
    }

    /// `-1.234,56`.
    static func ptBR(_ cents: Int) -> String {
        let magnitude = abs(cents)
        var units = String(magnitude / 100)
        var grouped = ""
        while units.count > 3 {
            grouped = "." + units.suffix(3) + grouped
            units = String(units.dropLast(3))
        }
        return (cents < 0 ? "-" : "") + units + grouped + "," + String(format: "%02d", magnitude % 100)
    }

    // MARK: - Identity

    /// v5 over `pdfimport|bank|last4|day|signed cents|normalized title|n`. `n` counts repeats of the
    /// same (day, amount, title) in this statement, so two R$ 8,00 coffees on one day stay two rows
    /// and still match themselves in a second download.
    static func contentFingerprints(_ rows: [StatementRow], info: StatementDocumentInfo) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"

        var seen: [String: Int] = [:]
        return rows.map { row in
            let title = StatementTokens.fold(TitleCleaner.clean(row.description).title)
            // Another card's section is another purchase: its last 4 joins the key (plan §6.1b).
            // The main card's rows keep the key they always had.
            let section = row.cardLast4.flatMap { $0 == info.accountLast4 ? nil : "|c\($0)" } ?? ""
            let key = "\(formatter.string(from: row.date))|\(row.signedCents)|\(title)\(section)"
            let n = (seen[key] ?? 0) + 1
            seen[key] = n
            return DeterministicIdentity.v5(
                "pdfimport|\(info.bank)|\(info.accountLast4 ?? "")|\(key)|\(n)")
        }
    }

    /// Fatura words that name the card bill being paid, folded.
    static let faturaPaymentWords = ["pagamento recebido", "pagamento de fatura", "pagamento fatura", "pagto fatura"]

    /// Nubank prints each bill payment as "Pagamento em 12 SET".
    static let faturaPaymentDated = try! NSRegularExpression(pattern: #"^pagamento em \d{1,2}( de)? [a-z]{3}"#)

    /// Whether a fatura credit's title names a payment of the card bill.
    static func isFaturaPayment(_ title: String) -> Bool {
        let folded = title.normalizedForSearch()
        if faturaPaymentWords.contains(where: folded.contains) { return true }
        return faturaPaymentDated.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) != nil
    }

    /// A fatura bill payment is filed as Credit Card, as an extrato's bill payment is. Only a weak
    /// guess (payment rail or fallback) is replaced: the user's own past category (history) and the
    /// bank's column stay, as in `DeterministicCategorizer`.
    static func faturaPaymentCategory(_ current: CategorySuggestion?) -> CategorySuggestion? {
        if let current, current.source != .rail, current.source != .fallback { return current }
        return CategorySuggestion(category: .creditCard, source: .rules, confidence: 0.9)
    }

    /// Fatura-only row rules:
    /// - money in that pays the bill ("Pagamento recebido") is shown but left out by default: it is
    ///   the payment of the previous bill, not a refund, and the user logged that payment already;
    /// - a charge with an n/m hint is acted on (stored as a real installment), so the "hint ignored"
    ///   warning does not apply to it.
    static func faturaRow(_ row: ImportRow) -> ImportRow {
        guard let parsed = row.parsed else { return row }
        var disposition = row.disposition
        var warnings = row.warnings
        var suggestion = row.categorySuggestion
        if parsed.signedCents > 0 {
            if isFaturaPayment(parsed.title.raw) {
                switch disposition {
                case .insert, .duplicateLikely, .duplicateInFile: disposition = .statementPayment
                default: break
                }
                suggestion = faturaPaymentCategory(suggestion)
            }
        } else if parsed.title.installmentHint != nil {
            warnings.removeAll { $0 == .installmentHintIgnored }
        }
        return ImportRow(
            id: row.id, rawCells: row.rawCells, fingerprint: row.fingerprint,
            parsed: disposition == .statementPayment ? ImportPlanner.billPaymentTitled(parsed) : parsed,
            disposition: disposition, categorySuggestion: suggestion, warnings: warnings)
    }
}
