//
//  ImportMappingViewModel.swift
//  Finova
//
//  Shown only when inference could not settle something structural. Everything here is a correction
//  to a guess the engine already made, never a blank form — the user should be confirming, not
//  configuring.
//

import Foundation

final class ImportMappingViewModel {

    enum Field: CaseIterable {
        case headerRow
        case dateFormat
        case numberFormat
        case signConvention
        case dateColumn
        case descriptionColumn
        case amountColumn
        case debitColumn
        case creditColumn
        case directionFlagColumn

        var title: String {
            switch self {
            case .headerRow: return "import.mapping.field.headerRow".localized
            case .dateFormat: return "import.mapping.field.dateFormat".localized
            case .numberFormat: return "import.mapping.field.numberFormat".localized
            case .signConvention: return "import.mapping.field.sign".localized
            case .dateColumn: return "import.mapping.field.dateColumn".localized
            case .descriptionColumn: return "import.mapping.field.descriptionColumn".localized
            case .amountColumn: return "import.mapping.field.amountColumn".localized
            case .debitColumn: return "import.mapping.field.debitColumn".localized
            case .creditColumn: return "import.mapping.field.creditColumn".localized
            case .directionFlagColumn: return "import.mapping.field.flagColumn".localized
            }
        }

        /// The schema role a column field assigns.
        var role: ColumnRole? {
            switch self {
            case .dateColumn: return .date
            case .descriptionColumn: return .description
            case .amountColumn: return .amount
            case .debitColumn: return .debit
            case .creditColumn: return .credit
            case .directionFlagColumn: return .directionFlag
            default: return nil
            }
        }
    }

    /// The fields shown, in order. Only the column pickers the chosen sign convention reads are
    /// listed (B10), so the screen never asks for a column that changes nothing.
    var fields: [Field] {
        var result: [Field] = [.headerRow, .dateFormat, .numberFormat, .signConvention,
                               .dateColumn, .descriptionColumn]
        switch schema.signConvention {
        case .separateDebitCredit: result += [.debitColumn, .creditColumn]
        case .indicatorColumn: result += [.amountColumn, .directionFlagColumn]
        case .negativeIsExpense, .positiveIsExpense: result += [.amountColumn]
        }
        return result
    }

    var onSchemaUpdated: (() -> Void)?
    var onError: ((String) -> Void)?
    var onReplanned: ((ImportPlan) -> Void)?

    private(set) var schema: ResolvedSchema
    let file: LoadedFile
    private let originalPlan: ImportPlan
    private let transactionRepo: TransactionRepository
    private let batchRepo: ImportBatchRepository

    init(
        file: LoadedFile,
        plan: ImportPlan,
        transactionRepo: TransactionRepository = TransactionRepository(),
        batchRepo: ImportBatchRepository = ImportBatchRepository()
    ) {
        self.file = file
        self.originalPlan = plan
        self.schema = plan.schema
        self.transactionRepo = transactionRepo
        self.batchRepo = batchRepo
    }

    /// The aspects inference was least sure about, so the UI can draw attention to them.
    var weakFields: Set<Field> {
        var result: Set<Field> = []
        if originalPlan.confidence.dateFormat.score < 0.6 { result.insert(.dateFormat) }
        if originalPlan.confidence.numberFormat.score < 0.6 { result.insert(.numberFormat) }
        if originalPlan.confidence.signConvention.score < 0.6 {
            result.formUnion([.signConvention, .debitColumn, .creditColumn])
        }
        if originalPlan.confidence.columnRoles.score < 0.6 {
            result.formUnion([.dateColumn, .descriptionColumn, .amountColumn])
        }
        if originalPlan.confidence.header.score < 0.6 { result.insert(.headerRow) }
        return result
    }

    var columnCount: Int {
        schema.columnCount ?? originalPlan.rows.first?.rawCells.count ?? schema.roles.count
    }

    /// A few real values from a column, so the user can tell which one they are looking at.
    func sampleValues(forColumn index: Int, limit: Int = 3) -> String {
        originalPlan.rows
            .prefix(limit)
            .compactMap { $0.rawCells[safe: index] }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    func value(for field: Field) -> String {
        switch field {
        case .headerRow:
            return schema.hasHeaderRow ? "import.mapping.headerRow.yes".localized
                : "import.mapping.headerRow.no".localized
        case .dateFormat:
            return schema.dateFormat.pattern
        case .numberFormat:
            return Self.describe(schema.numberFormat)
        case .signConvention:
            return Self.describe(schema.signConvention)
        case .dateColumn, .descriptionColumn, .amountColumn, .debitColumn, .creditColumn,
             .directionFlagColumn:
            return columnLabel(field.role.flatMap { schema.column(for: $0) })
        }
    }

    static func describe(_ format: NumberFormatSpec) -> String {
        format.decimalSeparator == "," ? "1.234,56" : "1,234.56"
    }

    /// The number formats on offer, each with a live preview of up to 3 amounts from this file read
    /// that way (B11) — so the user SEES what the choice does before it is marked as theirs.
    var numberFormatOptions: [(label: String, format: NumberFormatSpec)] {
        [NumberFormatSpec.ptBR, .enUS].map { format in
            let preview = amountSamples(limit: 3).map { raw -> String in
                guard let parsed = try? AmountParser.parse(raw, format: format) else { return "\(raw) → ?" }
                return "\(raw) → \(Self.previewString(cents: parsed.cents))"
            }.joined(separator: " · ")
            let name = Self.describe(format)
            return (preview.isEmpty ? name : "\(name) — \(preview)", format)
        }
    }

    private static func previewString(cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: Double(cents) / 100)) ?? "\(cents)"
    }

    /// Raw amount texts from the money columns, for the preview.
    func amountSamples(limit: Int) -> [String] {
        let columns = [ColumnRole.amount, .debit, .credit].compactMap { schema.column(for: $0) }
        var samples: [String] = []
        for row in originalPlan.rows {
            for column in columns {
                guard let value = row.rawCells[safe: column],
                      !value.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                samples.append(value)
                if samples.count == limit { return samples }
            }
        }
        return samples
    }

    private func columnLabel(_ index: Int?) -> String {
        guard let index else { return "import.mapping.column.none".localized }
        let sample = sampleValues(forColumn: index, limit: 1)
        return sample.isEmpty
            ? String(format: "import.mapping.column.number".localized, index + 1)
            : "\(index + 1): \(sample)"
    }

    static func describe(_ convention: SignConvention) -> String {
        switch convention {
        case .negativeIsExpense: return "import.mapping.sign.negativeIsExpense".localized
        case .positiveIsExpense: return "import.mapping.sign.positiveIsExpense".localized
        case .separateDebitCredit: return "import.mapping.sign.separateColumns".localized
        case .indicatorColumn: return "import.mapping.sign.indicatorColumn".localized
        }
    }

    // MARK: - Editing

    func setDateFormat(_ spec: DateFormatSpec) {
        schema.dateFormat = spec
        onSchemaUpdated?()
    }

    func setNumberFormat(_ format: NumberFormatSpec) {
        schema.numberFormat = format
        onSchemaUpdated?()
    }

    func setHasHeaderRow(_ hasHeader: Bool) {
        schema.hasHeaderRow = hasHeader
        onSchemaUpdated?()
    }

    func setSignConvention(_ convention: SignConvention) {
        schema.signConvention = convention
        // Keep the roles in step with the convention (B10): a single-amount convention reads no
        // debit/credit columns, and the reverse.
        switch convention {
        case .separateDebitCredit:
            if let amount = schema.column(for: .amount), schema.column(for: .debit) == nil {
                schema.roles[amount] = .debit
            }
            clear(.directionFlag)
        case .indicatorColumn, .negativeIsExpense, .positiveIsExpense:
            if schema.column(for: .amount) == nil,
               let fallback = schema.column(for: .debit) ?? schema.column(for: .credit) {
                schema.roles[fallback] = .amount
            }
            clear(.debit)
            clear(.credit)
            if convention != .indicatorColumn { clear(.directionFlag) }
        }
        onSchemaUpdated?()
    }

    func setColumn(_ index: Int, to role: ColumnRole) {
        // A role is single-occupancy: assigning it here has to clear it wherever it was.
        for (existing, assigned) in schema.roles where assigned == role && existing != index {
            schema.roles[existing] = .ignored
        }
        // B10: one amount column and a debit/credit pair are two different shapes. Choosing one
        // clears the other, so an old role cannot keep steering the parse.
        switch role {
        case .amount: clear(.debit); clear(.credit)
        case .debit, .credit: clear(.amount)
        default: break
        }
        schema.roles[index] = role
        onSchemaUpdated?()
    }

    private func clear(_ role: ColumnRole) {
        for (index, assigned) in schema.roles where assigned == role { schema.roles[index] = .ignored }
    }

    var availableDateFormats: [DateFormatSpec] { DateFormatSpec.candidates }

    /// Only the conventions this file's columns can support (B10). "Indicator column" on a file
    /// with no D/C column made every row income; "separate debit/credit" on a single-amount file
    /// failed every row.
    var availableSignConventions: [SignConvention] {
        var result: [SignConvention] = [.negativeIsExpense, .positiveIsExpense]
        if numericColumnCount >= 2 { result.append(.separateDebitCredit) }
        if hasFlagLikeColumn { result.append(.indicatorColumn) }
        return result
    }

    private var numericColumnCount: Int {
        (0..<columnCount).filter { column in
            let values = originalPlan.rows.compactMap { $0.rawCells[safe: column] }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !values.isEmpty else { return false }
            let numeric = values.filter { (try? AmountParser.parse($0, format: schema.numberFormat)) != nil }
            return Double(numeric.count) / Double(values.count) >= 0.8
        }.count
    }

    private var hasFlagLikeColumn: Bool {
        (0..<columnCount).contains { column in
            let values = Set(originalPlan.rows.compactMap { $0.rawCells[safe: column] }
                .map { $0.normalizedForSearch().trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty })
            return !values.isEmpty && values.count <= 3
                && values.allSatisfy { ["d", "c", "+", "-", "debito", "credito"].contains($0) }
        }
    }

    /// Whether the chosen columns can be read under the chosen convention.
    var isComplete: Bool {
        guard schema.column(for: .date) != nil else { return false }
        switch schema.signConvention {
        case .separateDebitCredit:
            return schema.column(for: .debit) != nil && schema.column(for: .credit) != nil
        case .indicatorColumn:
            return schema.column(for: .amount) != nil && schema.column(for: .directionFlag) != nil
        case .negativeIsExpense, .positiveIsExpense:
            return schema.column(for: .amount) != nil
        }
    }

    // MARK: - Confirm

    /// What this screen showed the user, and so what their confirm settles (B11). Every aspect is
    /// on screen now, the number format included, with its preview.
    var confirmedAspects: Set<CSVImportEngine.SchemaAspect> {
        var result: Set<CSVImportEngine.SchemaAspect> = [.columnRoles]
        if fields.contains(.dateFormat) { result.insert(.dateFormat) }
        if fields.contains(.numberFormat) { result.insert(.numberFormat) }
        if fields.contains(.signConvention) { result.insert(.signConvention) }
        return result
    }

    func confirm() {
        guard schema.isUsable, isComplete else {
            onError?("import.mapping.error.incomplete".localized)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let existing = self.transactionRepo.fetchAllTransactions()
            let alreadyImported = self.batchRepo.importedRowFingerprints()

            do {
                // B7: from the rows already read, never from the bytes again.
                let plan = try CSVImportEngine.replan(
                    self.originalPlan, schema: self.schema, confirmed: self.confirmedAspects,
                    alreadyImported: alreadyImported, existing: existing)
                DispatchQueue.main.async { self.onReplanned?(plan) }
            } catch {
                DispatchQueue.main.async {
                    self.onError?((error as? ImportError)?.userMessage
                        ?? "import.error.cannotRead".localized)
                }
            }
        }
    }
}
