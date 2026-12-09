//
//  CSVImportEngine.swift
//  Finova
//
//  The whole read path, as one synchronous function.
//
//  Deliberately synchronous and free of side effects: bytes in, `ImportPlan` out. No database, no
//  UI, no queue of its own. The CALLER decides what thread to run it on, which is what keeps every
//  interesting decision in this feature testable with a string literal and an array.
//

import CryptoKit
import Foundation

enum CSVImportEngine {

    /// Bigger than any real bank export by two orders of magnitude. Past this, something else is
    /// going on and saying so beats spending a minute proving it.
    static let maxFileBytes = 10 * 1_048_576

    struct Input {
        let filename: String
        let data: Data
        /// Fingerprints already imported by this user, for the "already imported" tier.
        let alreadyImported: Set<String>
        /// The current ledger. Injected, not fetched — see `ImportPlanner`.
        let existing: [Transaction]
        /// Fatura only: the user's cards, to match the printed last 4 digits (plan §6.1).
        var cards: [CreditCard] = []
        /// Fatura only: the card the user picked on the review screen.
        var cardChoice: FaturaCardChoice = .automatic
        /// PDF only: the bank the user picked on the review screen (a `StatementBank` id). nil
        /// keeps the detected bank.
        var bankChoice: String? = nil
    }

    /// Reads a file and produces the reviewable plan, or the reason it could not.
    static func makePlan(_ input: Input) throws -> ImportPlan {
        guard !input.data.isEmpty else { throw ImportError.emptyFile }
        guard input.data.count <= maxFileBytes else {
            throw ImportError.fileTooLarge(bytes: input.data.count, limit: maxFileBytes)
        }

        // A workbook is unpacked into the same rows of strings the CSV path produces, so everything
        // downstream — inference, dedupe, the review diff, apply, rollback — is reused untouched.
        let rows: [CSVTokenizer.Row]
        let dialect: CSVDialect
        let decoded: EncodingSniffer.Result
        let cameFromWorkbook = SpreadsheetImporter.canRead(input.data)

        if cameFromWorkbook {
            do {
                rows = try SpreadsheetImporter.read(input.data)
            } catch let error as SpreadsheetError {
                throw Self.importError(for: error, format: FileFormatSniffer.detect(input.data))
            }
            guard !rows.isEmpty else { throw ImportError.emptyFile }
            // Nominal values: a workbook has no encoding or delimiter of its own, and the diagnostics
            // and `ImportSource` both want something truthful to report.
            dialect = CSVDialect(delimiter: "\t")
            decoded = EncodingSniffer.Result(text: "", encoding: .utf8, wasLossy: false)
        } else {
            // Checked before decoding: a PDF run through a text decoder yields line noise, and every
            // error after that point describes a symptom rather than the cause.
            let format = FileFormatSniffer.detect(input.data)
            // A PDF statement has its own reader. With no password, a locked PDF throws
            // `pdfPasswordRequired` and the screen asks for it.
            if format == .pdf { return try PDFImportEngine.makePlan(input) }
            if let name = format.displayName {
                throw ImportError.wrongFileFormat(detected: name)
            }

            guard let text = EncodingSniffer.decode(input.data) else { throw ImportError.notTextual }
            guard text.text.contains(where: { !$0.isWhitespace }) else { throw ImportError.emptyFile }
            decoded = text

            let detection = DelimiterSniffer.sniff(text.text)
            let body = detection.skipLeadingLines > 0
                ? text.text.split(separator: "\n", omittingEmptySubsequences: false)
                    .dropFirst(detection.skipLeadingLines).joined(separator: "\n")
                : text.text

            var workingDialect = detection.dialect
            var tokenized = try CSVTokenizer.tokenize(body, dialect: workingDialect)
            guard !tokenized.isEmpty else { throw ImportError.emptyFile }

            // The sniffer scores delimiters and picks a winner, but a wrong pick collapses the file
            // into one column and everything downstream fails. Cheap insurance: if the winner
            // produced no table, try the others outright before giving up on the file.
            if CSVTokenizer.modalFieldCount(tokenized).count < 2 {
                for candidate in CSVDialect.candidateDelimiters where candidate != workingDialect.delimiter {
                    let retryDialect = CSVDialect(delimiter: candidate)
                    guard let retryRows = try? CSVTokenizer.tokenize(body, dialect: retryDialect),
                          CSVTokenizer.modalFieldCount(retryRows).count >= 2 else { continue }
                    workingDialect = retryDialect
                    tokenized = retryRows
                    break
                }
            }
            dialect = workingDialect
            rows = tokenized
        }

        // `infer` only returns nil when the file has no tabular shape at all — fewer than two columns,
        // or no data rows. A file that IS a table but whose columns we could not identify comes back
        // with an unusable schema and zero confidence, and is deliberately NOT an error: it is a file
        // the user maps by hand. Throwing here dead-ended those imports in an alert with nothing to
        // act on.
        guard let inferred = SchemaInferencer.infer(rows: rows) else {
            throw ImportError.notTabular(
                details: diagnostics(decoded: decoded, dialect: dialect, rows: rows))
        }

        var schema = inferred.schema
        var confidence = inferred.confidence
        var dataRows = inferred.dataRows
        if cameFromWorkbook {
            let resolved = WorkbookNumberFormat.resolve(rows: dataRows, schema: schema)
            schema.numberFormat = resolved.format
            confidence.numberFormat = resolved.confidence
            dataRows = resolved.rows
        }
        let table = ImportTable(rows: rows, isWorkbook: cameFromWorkbook)

        let source = ImportSource(
            filename: input.filename,
            byteCount: input.data.count,
            sha256: sha256(of: input.data),
            encoding: decoded.text.isEmpty ? "workbook" : String(describing: decoded.encoding),
            dialect: dialect,
            wasLossy: decoded.wasLossy)

        let planner = ImportPlanner(
            existing: input.existing, alreadyImported: input.alreadyImported)

        var plan = planner.plan(
            rows: dataRows, schema: schema,
            confidence: confidence, source: source)
        plan.table = table
        return plan
    }

    /// The parts of a schema the mapping screen can show the user.
    enum SchemaAspect: CaseIterable {
        case dateFormat, numberFormat, signConvention, columnRoles
    }

    /// Re-plans under a schema the user corrected on the mapping screen.
    ///
    /// A full recompute rather than a patch: changing the date format can change which rows parse at
    /// all, which are duplicates, and which fail. Overrides survive because they are keyed by a
    /// fingerprint over the raw bytes, not by position.
    ///
    /// B7: this re-uses the rows `makePlan` already read (`plan.table`). It never re-reads the
    /// bytes. Re-reading them as CSV text decoded workbooks as Latin-1 garbage, lost the delimiter
    /// retry (every row one cell), and shifted line numbers — and so fingerprints — on `sep=;`
    /// files.
    ///
    /// B11: only the aspects the user was SHOWN (`confirmed`) become proof. An aspect the screen did
    /// not show keeps its inferred score, so its warning and its review-screen decision stay.
    static func replan(
        _ previous: ImportPlan, schema: ResolvedSchema,
        confirmed: Set<SchemaAspect> = Set(SchemaAspect.allCases),
        alreadyImported: Set<String>, existing: [Transaction]
    ) throws -> ImportPlan {
        guard let table = previous.table else {
            throw ImportError.notTabular(details: "no rows to re-plan")
        }

        var rows = Array(table.rows.dropFirst(schema.preambleRows)).filter { row in
            !row.cells.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        if schema.hasHeaderRow, !rows.isEmpty { rows.removeFirst() }
        if table.isWorkbook {
            rows = WorkbookNumberFormat.render(
                rows: rows, columns: WorkbookNumberFormat.moneyColumns(schema), format: schema.numberFormat)
        }

        var confidence = previous.confidence
        let byUser = SubConfidence.proof("confirmed by the user")
        if confirmed.contains(.dateFormat) { confidence.dateFormat = byUser }
        if confirmed.contains(.signConvention) { confidence.signConvention = byUser }
        if confirmed.contains(.numberFormat) { confidence.numberFormat = byUser }
        if confirmed.contains(.columnRoles) { confidence.columnRoles = byUser }

        let planner = ImportPlanner(existing: existing, alreadyImported: alreadyImported)
        var plan = planner.plan(
            rows: rows, schema: schema, confidence: confidence, source: previous.source)
        plan.table = table
        return plan
    }

    /// Re-plans a file from its bytes. Reads the file ONCE through `makePlan` (B7), then re-plans
    /// from the rows it read.
    static func replan(_ input: Input, schema: ResolvedSchema) throws -> ImportPlan {
        try replan(makePlan(input), schema: schema,
                   alreadyImported: input.alreadyImported, existing: input.existing)
    }

    /// Maps a workbook failure onto the user-facing error, keeping the cause visible.
    private static func importError(
        for error: SpreadsheetError, format: DetectedFileFormat
    ) -> ImportError {
        switch error {
        case .unsupportedFormat(let reason) where reason == "encrypted":
            return .wrongFileFormat(detected: "import.format.encrypted".localized)
        case .notAWorkbook, .noSheets, .unsupportedFormat:
            return .wrongFileFormat(detected: format.displayName ?? "import.format.binary".localized)
        case .emptyWorkbook:
            return .emptyFile
        case .corrupt(let detail):
            // The user's answer is the same either way — "this is an .xls we could not read, export
            // a CSV instead" — so name the format rather than surface an internal parse detail.
            logWarning("[Import] Workbook could not be read: \(detail)")
            if let name = format.displayName { return .wrongFileFormat(detected: name) }
            return .notTabular(details: detail)
        }
    }

    /// What the engine observed, for a file it could not resolve into a table.
    ///
    /// Deliberately concrete and user-visible. "No date and amount columns" sends someone hunting for
    /// a problem in their columns when the actual answer is usually "this is a spreadsheet, not a
    /// CSV" or "the separator is something we do not try" — and neither is guessable from a generic
    /// message. Truncated hard so a binary file pasted into an alert stays readable.
    private static func diagnostics(
        decoded: EncodingSniffer.Result, dialect: CSVDialect, rows: [CSVTokenizer.Row]
    ) -> String {
        let firstLine = decoded.text
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .prefix(80) ?? ""
        // Control characters in the preview are the tell-tale of a binary file renamed to .csv.
        let readable = String(firstLine).map { $0.isLetter || $0.isNumber || $0.isPunctuation
            || $0.isWhitespace || $0.isSymbol ? $0 : "·" }

        return """
            \(describe(decoded.encoding)) · \("\(dialect.displayName)") · \
            \(CSVTokenizer.modalFieldCount(rows).count) col · \(rows.count) rows
            “\(String(readable))”
            """
    }

    private static func describe(_ encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8: return "UTF-8"
        case .windowsCP1252: return "Windows-1252"
        case .isoLatin1: return "ISO-8859-1"
        case .utf16LittleEndian, .utf16BigEndian, .utf16: return "UTF-16"
        default: return "\(encoding.rawValue)"
        }
    }

    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The number format of a workbook's money columns (B1).
///
/// A NUMBER cell is rendered by the readers with a POSIX dot and no grouping (`-50.5`), so for those
/// the format is known: en-US. It cannot be inferred either: `-50.5` has a one-digit fraction, and
/// the locale fallback under pt-BR reads that dot as a THOUSANDS separator.
///
/// A TEXT cell (a shared string in XLSX, LABEL/LABELSST in XLS) keeps the bank's own `-120,50`.
/// Forcing en-US on it read the comma as grouping: -120,50 became -12,050.00.
///
/// So: all number cells → en-US. Any text cells → infer the format from the TEXT, as the CSV path
/// does, and re-render the number cells in that format so the whole column reads one way.
enum WorkbookNumberFormat {

    struct Result {
        let format: NumberFormatSpec
        let confidence: SubConfidence
        let rows: [CSVTokenizer.Row]
    }

    static let moneyRoles: Set<ColumnRole> = [.amount, .debit, .credit, .balance]

    static func moneyColumns(_ schema: ResolvedSchema) -> [Int] {
        schema.roles.filter { moneyRoles.contains($0.value) }.map(\.key)
    }

    static func resolve(rows: [CSVTokenizer.Row], schema: ResolvedSchema) -> Result {
        let columns = moneyColumns(schema)
        var textValues: [String] = []
        for row in rows {
            for column in columns where !row.numericCells.contains(column) {
                guard let value = row.cells[safe: column],
                      !value.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                textValues.append(value)
            }
        }

        guard !textValues.isEmpty else {
            return Result(format: .enUS,
                          confidence: .proof("the workbook stores these amounts as numbers"),
                          rows: rows)
        }

        let (format, proven) = AmountParser.detectFormat(in: textValues)
        let rewritten = render(rows: rows, columns: columns, format: format)
        return Result(
            format: format,
            confidence: proven
                ? .proof("a value carries both separators, so the order is fixed")
                : .weak("no value carries both separators — the decimal mark is inferred"),
            rows: rewritten)
    }

    /// Re-renders the NUMBER cells of `columns` in `format`, so they read the same way as the text
    /// cells beside them. Number cells are rendered by the readers with a POSIX dot.
    static func render(
        rows: [CSVTokenizer.Row], columns: [Int], format: NumberFormatSpec
    ) -> [CSVTokenizer.Row] {
        rows.map { row -> CSVTokenizer.Row in
            let numeric = row.numericCells.intersection(columns)
            guard !numeric.isEmpty else { return row }
            var cells = row.cells
            for column in numeric {
                guard let value = cells[safe: column],
                      let parsed = try? AmountParser.parse(value, format: .enUS) else { continue }
                cells[column] = render(cents: parsed.cents, format: format)
            }
            var copy = CSVTokenizer.Row(line: row.line, cells: cells)
            copy.numericCells = row.numericCells.subtracting(numeric)
            return copy
        }
    }

    /// Cents as `-1234,56` (or `-1234.56`): the decimal mark of `format`, no grouping.
    static func render(cents: Int, format: NumberFormatSpec) -> String {
        let sign = cents < 0 ? "-" : ""
        let magnitude = abs(cents)
        return "\(sign)\(magnitude / 100)\(format.decimalSeparator)\(String(format: "%02d", magnitude % 100))"
    }
}
