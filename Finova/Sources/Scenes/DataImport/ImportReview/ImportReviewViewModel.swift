//
//  ImportReviewViewModel.swift
//  Finova
//
//  The diff the user signs off on, and the apply that follows it.
//

import Foundation

/// One visual grouping in the review list.
struct ImportReviewSection {
    enum Kind {
        /// PDF: the one-row bank picker at the top (detected, changeable).
        case bank
        /// Fatura: the one-row card picker at the top (plan §6.1).
        case card
        case willBeAdded
        /// Fatura with more than one card section: the rows to add of one section (plan §6.1b).
        case cardSection(StatementCardSection, check: ReconciliationResult.SectionCheck?)
        case needsDecision
        case statementPayments
        case duplicates
        case couldNotBeRead
        /// Fatura: rows already on the Finova statement that no PDF row covers (plan §6.2b).
        case notOnBill
    }

    let kind: Kind
    let rows: [ImportRow]
    /// `.notOnBill` only: the Finova rows, shown read-only.
    var ledgerRows: [Transaction] = []

    /// Rows the section lists, for its header count.
    var count: Int { kind.isNotOnBill ? ledgerRows.count : rows.count }

    /// A card section whose printed subtotal does not match its rows.
    var mismatchedCheck: ReconciliationResult.SectionCheck? {
        if case .cardSection(_, let check) = kind, let check, !check.matches { return check }
        return nil
    }

    var title: String {
        switch kind {
        case .bank: return "import.review.bank.section".localized
        case .card: return "import.review.card.section".localized
        case .cardSection(let section, _): return section.label
        case .notOnBill: return "import.review.section.notOnBill".localized
        case .willBeAdded: return "import.review.section.willAdd".localized
        case .needsDecision: return "import.review.section.needsDecision".localized
        case .statementPayments: return "import.review.section.statementPayments".localized
        case .duplicates: return "import.review.section.duplicates".localized
        case .couldNotBeRead: return "import.review.section.failed".localized
        }
    }

    var footer: String? {
        switch kind {
        case .needsDecision: return "import.review.section.needsDecision.footer".localized
        case .statementPayments: return "import.review.section.statementPayments.footer".localized
        case .duplicates: return "import.review.section.duplicates.footer".localized
        case .couldNotBeRead: return "import.review.section.failed.footer".localized
        case .notOnBill: return "import.review.section.notOnBill.footer".localized
        case .cardSection: return mismatchedCheck.map {
            String(format: "import.review.section.cardMismatch".localized,
                   $0.last4, $0.computedCents.currencyString, $0.printedCents.currencyString)
        }
        case .willBeAdded, .card, .bank: return nil
        }
    }
}

extension ImportReviewSection.Kind {
    var isNotOnBill: Bool { if case .notOnBill = self { return true } else { return false } }
    var isCard: Bool { if case .card = self { return true } else { return false } }
    var isBank: Bool { if case .bank = self { return true } else { return false } }
}

final class ImportReviewViewModel {

    // MARK: - Bindings

    var onPlanUpdated: (() -> Void)?
    var onApplyProgress: ((Int, Int) -> Void)?
    var onApplyFinished: ((ImportBatch) -> Void)?
    var onError: ((String) -> Void)?

    // MARK: - State

    private(set) var plan: ImportPlan
    private(set) var overrides = ImportOverrides()
    private(set) var isApplying = false
    /// B8: the last apply error. Kept so a reload of the list does not hide it; cleared on retry.
    private(set) var applyErrorMessage: String?

    let file: LoadedFile
    /// A previous import of this exact file, if there is one. The cheapest guard against the most
    /// common mistake.
    let priorImport: ImportBatch?

    private let applyService: ImportApplyService
    private let transactionRepo: TransactionRepository
    private let categorizer: TransactionCategorizing
    private var modelTask: Task<Void, Never>?

    // MARK: - Fatura card (plan §6.1, §6.2b)

    /// The user's live cards, for the card row.
    private(set) var cards: [CreditCard] = []
    /// Statement S as it is now, for the card chosen. Nil: no card, or S does not exist yet.
    private(set) var faturaStatement: CreditCardStatement?
    /// The rows already on S.
    private(set) var statementRows: [Transaction] = []
    private let cardsProvider: () -> [CreditCard]
    private let statementLookup: (CreditCard, Date) -> CreditCardStatement?
    private let alreadyImportedProvider: () -> Set<String>
    private let ledgerProvider: () -> [Transaction]

    init(
        file: LoadedFile,
        plan: ImportPlan,
        applyService: ImportApplyService = ImportApplyService(),
        transactionRepo: TransactionRepository = TransactionRepository(),
        batchRepo: ImportBatchRepository = ImportBatchRepository(),
        categorizer: TransactionCategorizing = TransactionCategorizerFactory.make(),
        cardsProvider: (() -> [CreditCard])? = nil,
        statementLookup: ((CreditCard, Date) -> CreditCardStatement?)? = nil,
        ledgerProvider: (() -> [Transaction])? = nil
    ) {
        self.file = file
        self.plan = plan
        self.applyService = applyService
        self.transactionRepo = transactionRepo
        self.categorizer = categorizer
        self.priorImport = batchRepo.priorImports(ofFileHash: file.sha256).first
        self.alreadyImportedProvider = { batchRepo.importedRowFingerprints() }
        self.ledgerProvider = ledgerProvider ?? { transactionRepo.fetchAllTransactions() }
        self.cardsProvider = cardsProvider ?? {
            CreditCardRepository().fetchAllCards(userId: UIDUserDefaultsManager.shared.currentUserUID ?? "")
        }
        self.statementLookup = statementLookup ?? { card, due in
            ImportInstallmentLinker(
                db: .shared, batchRepo: batchRepo, userId: UIDUserDefaultsManager.shared.currentUserUID,
                transactionRepo: transactionRepo
            ).existingStatement(card: card, due: due)
        }
        if plan.document?.kind == .fatura { loadFaturaContext() }
    }

    var isFatura: Bool { plan.document?.kind == .fatura }

    /// The card the rows go on, when there is one.
    var chosenCard: CreditCard? {
        guard let id = plan.faturaCard?.cardId else { return nil }
        return cards.first { $0.id == id }
    }

    /// The card row's text: "Card name •••• 1234", or "Choose a card".
    var cardRowText: String {
        guard let card = chosenCard else {
            return plan.faturaCard?.choice == FaturaCardChoice.none
                ? "import.review.card.noneChosen".localized : "import.review.card.choose".localized
        }
        return String(format: "import.review.card.value".localized, card.name, card.lastFourDigits)
    }

    /// The note under the card row: no card, or the paid-bill note.
    var cardNote: String? {
        guard isFatura else { return nil }
        guard chosenCard != nil else { return "import.review.card.noneNote".localized }
        guard let statement = faturaStatement,
              let note = FaturaBillComparison.paidNote(
                statement: statement, included: plan.resolve(with: overrides).rows,
                statementRows: statementRows, pdfTotalCents: plan.document?.totalDueCents) else { return nil }
        var text = String(format: "import.review.card.paidNote".localized,
                          note.paidCents.currencyString, note.totalAfterCents.currencyString)
        if note.matchesPaid {
            text += " " + "import.review.card.paidMatches".localized
        } else if note.stillOpenCents > 0 {
            text += " " + String(format: "import.review.card.paidOpen".localized, note.stillOpenCents.currencyString)
        }
        return text
    }

    /// Reads the cards, statement S and its rows. No writes.
    private func loadFaturaContext() {
        cards = cardsProvider().filter { !$0.isDeleted && $0.id != nil }
        faturaStatement = nil
        statementRows = []
        guard let card = chosenCard,
              let due = plan.document?.dueDate ?? plan.document?.periodEnd else { return }
        faturaStatement = statementLookup(card, due)
        if let id = faturaStatement?.id {
            statementRows = ledgerProvider().filter { $0.statementId == id }
        }
    }

    /// The user picked on the card row: re-plan the same parse, so duplicates are checked against
    /// the new card's rows. The PDF is not read again.
    func chooseCard(_ choice: FaturaCardChoice) {
        guard let parse = plan.pdfParse else { return }
        var input = CSVImportEngine.Input(
            filename: file.displayName, data: Data(), alreadyImported: alreadyImportedProvider(),
            existing: ledgerProvider())
        input.cards = cardsProvider()
        input.cardChoice = choice
        input.bankChoice = bankChoice
        plan = PDFImportEngine.plan(parse, input: input)
        loadFaturaContext()
        onPlanUpdated?()
    }

    // MARK: - Bank

    /// The bank the user picked on the bank row. nil: the one found in the PDF.
    private(set) var bankChoice: String?

    /// A PDF shows the bank row.
    var showsBank: Bool { plan.pdfParse != nil }

    /// The banks the picker lists, in order.
    var banks: [StatementBank] { StatementBank.all }

    var bankRowText: String {
        StatementBank.named(plan.document?.bank ?? StatementBank.unknownId)?.name
            ?? "import.review.bank.unknown".localized
    }

    /// Whether the bank row has no known bank yet (shown in the accent colour).
    var bankIsUnknown: Bool { StatementBank.named(plan.document?.bank ?? StatementBank.unknownId) == nil }

    var bankNote: String {
        if bankChoice != nil { return "import.review.bank.chosenNote".localized }
        return bankIsUnknown ? "import.review.bank.unknownNote".localized : "import.review.bank.detectedNote".localized
    }

    /// The user picked on the bank row: re-plan the same parse. The bank is part of each row's
    /// identity, so the duplicate checks follow it. The PDF is not read again.
    func chooseBank(_ id: String) {
        guard let parse = plan.pdfParse else { return }
        bankChoice = id == parse.info.bank ? nil : id
        var input = CSVImportEngine.Input(
            filename: file.displayName, data: Data(), alreadyImported: alreadyImportedProvider(),
            existing: ledgerProvider())
        input.cards = cardsProvider()
        input.cardChoice = plan.faturaCard?.choice ?? .automatic
        input.bankChoice = bankChoice
        plan = PDFImportEngine.plan(parse, input: input)
        if isFatura { loadFaturaContext() }
        onPlanUpdated?()
    }

    /// Back from "Create card": a new card may match the printed digits now.
    func refreshCards() {
        guard isFatura else { return }
        let before = cards.compactMap(\.id)
        let now = cardsProvider().filter { !$0.isDeleted }.compactMap(\.id)
        guard before != now else { return }
        if plan.faturaCard?.choice == .automatic { chooseCard(.automatic) } else { loadFaturaContext(); onPlanUpdated?() }
    }

    deinit { modelTask?.cancel() }

    // MARK: - Presentation

    var sections: [ImportReviewSection] {
        var result: [ImportReviewSection] = []
        if showsBank { result.append(.init(kind: .bank, rows: [])) }
        if isFatura { result.append(.init(kind: .card, rows: [])) }
        let included = plan.rows.filter { isIncluded($0) }
        if plan.cardSections.count > 1 {
            // One group per card section, in print order; rows outside any section first.
            let loose = included.filter { plan.rowCardLast4[$0.id] == nil }
            if !loose.isEmpty { result.append(.init(kind: .willBeAdded, rows: loose)) }
            for section in plan.cardSections {
                let rows = included.filter { plan.rowCardLast4[$0.id] == section.last4 }
                guard !rows.isEmpty else { continue }
                let check = plan.reconciliation?.sectionChecks.first { $0.last4 == section.last4 }
                result.append(.init(kind: .cardSection(section, check: check), rows: rows))
            }
        } else if !included.isEmpty {
            result.append(.init(kind: .willBeAdded, rows: included))
        }

        let undecided = plan.undecidedRows.filter { !isIncluded($0) }
        if !undecided.isEmpty { result.append(.init(kind: .needsDecision, rows: undecided)) }

        // Left out by default, but shown: the user may still include one.
        let payments = plan.rows.filter { $0.disposition == .statementPayment && !isIncluded($0) }
        if !payments.isEmpty { result.append(.init(kind: .statementPayments, rows: payments)) }

        let duplicates = plan.duplicateRows.filter { !isIncluded($0) }
        if !duplicates.isEmpty { result.append(.init(kind: .duplicates, rows: duplicates)) }

        if !plan.failedRows.isEmpty {
            result.append(.init(kind: .couldNotBeRead, rows: plan.failedRows))
        }
        let notOnBill = FaturaBillComparison.notOnBill(plan: plan, statementRows: statementRows)
        if isFatura, !notOnBill.isEmpty {
            result.append(.init(kind: .notOnBill, rows: [], ledgerRows: notOnBill))
        }
        return result
    }

    var summary: String {
        let resolved = plan.resolve(with: overrides)
        return String(
            format: "import.review.summary".localized,
            resolved.rows.count, resolved.skippedCount, resolved.failedCount)
    }

    /// Signed total of everything that will actually be written.
    var netTotal: Int {
        plan.resolve(with: overrides).rows.reduce(0) { sum, row in
            let amount = row.model.data.amount
            return sum + (row.model.data.type == TransactionType.income.key ? amount : -amount)
        }
    }

    /// PDF only: how the rows compare with the statement's printed totals (plan §5).
    var reconciliation: (text: String, tone: ImportReconciliationTone)? {
        guard let result = plan.reconciliation else { return nil }
        switch result.status {
        case .noTotal:
            return ("import.review.reconcile.noTotal".localized, .neutral)
        case .match:
            guard let check = result.shown else { return nil }
            return (String(format: "import.review.reconcile.match".localized,
                           Self.checkName(check.kind), check.printedCents.currencyString), .match)
        case .mismatch:
            guard let check = result.shown else { return nil }
            let key = result.balanceBreaks.isEmpty
                ? "import.review.reconcile.mismatchNoMarks" : "import.review.reconcile.mismatch"
            return (String(format: key.localized, Self.checkName(check.kind), check.computedCents.currencyString,
                           check.printedCents.currencyString, abs(result.differenceCents).currencyString),
                    .mismatch)
        }
    }

    /// The printed figure a check compares with, named for the banner ("closing balance").
    static func checkName(_ kind: ReconciliationResult.CheckKind) -> String {
        ("import.review.reconcile.check." + kind.rawValue).localized
    }

    var canApply: Bool { !isApplying && !plan.resolve(with: overrides).rows.isEmpty }

    var warningMessage: String? {
        if let applyErrorMessage { return applyErrorMessage }
        if plan.source.wasLossy { return "import.review.warning.damagedFile".localized }
        if let priorImport {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            return String(format: "import.review.warning.alreadyImported".localized,
                          formatter.string(from: priorImport.createdAt), priorImport.rowsAddedFromFile)
        }
        if let newest = newestIncludedDate, !Self.dashboardShows(newest) {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
            return String(format: "import.review.warning.tooOld".localized, formatter.string(from: newest))
        }
        return nil
    }

    /// The date of the newest row that will be added. After the import, the dashboard opens on
    /// this row's month, so the user sees what was added.
    var newestIncludedDate: Date? {
        plan.rows.filter(isIncluded).compactMap { $0.parsed?.date }.max()
    }

    /// Whether the dashboard carousel has a card for this date's month. Rows outside it are saved
    /// but no screen shows them, so the review warns before they are added.
    static func dashboardShows(_ date: Date, now: Date = Date()) -> Bool {
        let month = date.monthAnchor
        return month >= now.monthAnchor(offsetByMonths: SeriesMonths.carouselRange.lowerBound)
            && month <= now.monthAnchor(offsetByMonths: SeriesMonths.carouselRange.upperBound)
    }

    func isIncluded(_ row: ImportRow) -> Bool {
        if let explicit = overrides.override(for: row.fingerprint)?.isIncluded { return explicit }
        switch row.disposition {
        case .duplicateLikely: return overrides.includeLikelyDuplicates
        case .duplicateExact: return overrides.includeExactDuplicates
        case .needsDecision: return overrides.override(for: row.fingerprint)?.typeKey != nil
        default: return row.disposition.isIncludedByDefault
        }
    }

    func category(for row: ImportRow) -> TransactionCategory {
        if let key = overrides.override(for: row.fingerprint)?.categoryKey,
           let category = TransactionCategory.lookup(key) {
            return category
        }
        return row.categorySuggestion?.category ?? .miscellaneous
    }

    /// The "n/m" a fatura charge carries: it is saved as installment n of a real series, and
    /// installments n+1…m go on the coming months. Same rule as `ImportPlan.resolve`.
    /// Only for a row that will be added: a skipped or duplicate row writes nothing.
    func installment(for row: ImportRow) -> InstallmentHint? {
        guard isFatura, isIncluded(row), let parsed = row.parsed, let hint = parsed.title.installmentHint else { return nil }
        let typeKey = overrides.override(for: row.fingerprint)?.typeKey
        let isExpense = typeKey.map { $0 == TransactionType.expense.key } ?? (parsed.signedCents <= 0)
        return isExpense ? hint : nil
    }

    func title(for row: ImportRow) -> String {
        overrides.override(for: row.fingerprint)?.title
            ?? row.parsed?.title.title
            ?? row.rawCells.first
            ?? ""
    }

    // MARK: - Editing

    func toggleInclusion(of row: ImportRow) {
        let current = isIncluded(row)
        overrides.update(row.fingerprint) { $0.isIncluded = !current }
        onPlanUpdated?()
    }

    func setCategory(_ category: TransactionCategory, for row: ImportRow) {
        overrides.update(row.fingerprint) { $0.categoryKey = category.key }
        onPlanUpdated?()
    }

    func setTitle(_ title: String, for row: ImportRow) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        overrides.update(row.fingerprint) { $0.title = trimmed.isEmpty ? nil : trimmed }
        onPlanUpdated?()
    }

    /// Resolves an ambiguous-sign row by stating its direction.
    func setType(_ type: TransactionType, for row: ImportRow) {
        overrides.update(row.fingerprint) {
            $0.typeKey = type.key
            $0.isIncluded = true
        }
        onPlanUpdated?()
    }

    /// Applies one direction to every row still waiting on the sign question.
    func resolveAllSigns(asWritten: Bool) {
        for row in plan.undecidedRows {
            guard let parsed = row.parsed else { continue }
            let asRead: TransactionType = parsed.signedCents > 0 ? .income : .expense
            let chosen: TransactionType = asWritten
                ? asRead
                : (asRead == .income ? .expense : .income)
            overrides.update(row.fingerprint) {
                $0.typeKey = chosen.key
                $0.isIncluded = true
            }
        }
        onPlanUpdated?()
    }

    func setIncludeDuplicates(exact: Bool? = nil, likely: Bool? = nil) {
        if let exact { overrides.includeExactDuplicates = exact }
        if let likely { overrides.includeLikelyDuplicates = likely }
        onPlanUpdated?()
    }

    // MARK: - On-device refinement

    /// Asks the on-device model to improve the categories the deterministic engine admitted it was
    /// guessing at.
    ///
    /// Started only AFTER the diff is on screen, and it patches in one atomic update. Nothing waits
    /// on it, and tapping Apply cancels it — apply reads the plan, never the model.
    func refineCategoriesInBackground(existing: [Transaction]) {
        guard categorizer.isAvailable else { return }
        let requests = ModelCategoryRefinement.requests(from: plan)
        guard requests.count >= 3 else { return }

        let examples = ModelCategoryRefinement.examples(from: existing)
        modelTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.categorizer.categorize(requests, examples: examples)
            guard case .categorized(let categories) = outcome, !categories.isEmpty else { return }
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self.plan = ModelCategoryRefinement.apply(
                    categories, to: self.plan, overrides: self.overrides)
                self.onPlanUpdated?()
            }
        }
    }

    // MARK: - Apply

    func apply() {
        guard canApply else { return }
        modelTask?.cancel()
        isApplying = true
        applyErrorMessage = nil
        onPlanUpdated?()

        let resolved = plan.resolve(with: overrides)
        var request = ImportApplyRequest(
            sourceFilename: file.displayName,
            fileHash: file.sha256,
            fileByteCount: file.byteCount,
            bankPresetId: plan.schema.bankPresetId,
            columnMapping: plan.schema.asJSON(),
            rowsInFile: plan.rows.count,
            rowsSkipped: resolved.skippedCount,
            rowsFailed: resolved.failedCount,
            rows: resolved.rows)
        if let document = plan.document, document.kind == .fatura {
            request.fatura = ImportFaturaContext(
                accountLast4: document.accountLast4, dueDate: document.dueDate,
                periodEnd: document.periodEnd,
                cardChoice: plan.faturaCard?.applyChoice ?? .automatic)
        }

        // Off the main thread: a thousand rows is ten committed chunks and a CloudKit wake-up.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let batch = try self.applyService.apply(request) { done, total in
                    DispatchQueue.main.async { self.onApplyProgress?(done, total) }
                }
                DispatchQueue.main.async {
                    self.isApplying = false
                    self.onApplyFinished?(batch)
                }
            } catch {
                DispatchQueue.main.async {
                    self.isApplying = false
                    let message = Self.message(forApplyError: error)
                    self.applyErrorMessage = message
                    self.onError?(message)
                    self.onPlanUpdated?()
                }
            }
        }
    }

    static func message(forApplyError error: Error) -> String {
        (error as? ImportError)?.userMessage
            ?? (error as? ImportApplyError).map(message(for:))
            ?? "import.error.applyFailed".localized
    }

    private static func message(for error: ImportApplyError) -> String {
        switch error {
        case .tooManyRows(let count, let limit):
            return String(format: "import.error.batchTooLarge".localized, count, limit)
        case .databaseUnavailable:
            return "import.error.applyFailed".localized
        }
    }
}
