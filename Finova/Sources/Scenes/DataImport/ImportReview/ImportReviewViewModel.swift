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
        /// "Cartões" step: the expenses the user can put on the card picked at the top.
        case cardAssign
        /// "Cartões" step: bill payments the user can tie to a card, to mark its bill paid.
        case billPaymentAssign
        /// "Revisão final" step: one line per place the money goes.
        case summary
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
        case .cardAssign: return "import.review.section.cardAssign".localized
        case .billPaymentAssign: return "import.review.section.billPaymentAssign".localized
        case .summary: return "import.review.section.summary".localized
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
        case .billPaymentAssign: return "import.review.section.billPaymentAssign.footer".localized
        case .willBeAdded, .card, .bank, .cardAssign, .summary: return nil
        }
    }
}

extension ImportReviewSection.Kind {
    var isNotOnBill: Bool { if case .notOnBill = self { return true } else { return false } }
    var isCard: Bool { if case .card = self { return true } else { return false } }
    var isBank: Bool { if case .bank = self { return true } else { return false } }
    var isSummary: Bool { if case .summary = self { return true } else { return false } }
    var isCardStep: Bool {
        switch self {
        case .cardAssign, .billPaymentAssign: return true
        default: return false
        }
    }
}

/// The steps of the review, shown as a bar at the top. The bank step only for a PDF or a fatura.
enum ImportReviewStep: Equatable {
    case bank, transactions, cards, final

    var titleKey: String {
        switch self {
        case .bank: return "import.step.bank"
        case .transactions: return "import.step.transactions"
        case .cards: return "import.step.cards"
        case .final: return "import.step.final"
        }
    }
}

/// One line of the final review: where a group of rows goes, and the step to fix it.
struct ImportSummaryLine: Equatable {
    let title: String
    let detail: String
    /// Signed cents, or nil for a line with no total.
    let amount: Int?
    let step: ImportReviewStep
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
        if plan.document?.kind == .fatura { loadFaturaContext() } else { cards = Self.live(self.cardsProvider()) }
        step = steps.first ?? .transactions
        activeCardId = chosenCard?.id ?? cards.first?.id
    }

    private static func live(_ cards: [CreditCard]) -> [CreditCard] { cards.filter { !$0.isDeleted && $0.id != nil } }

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
        cards = Self.live(cardsProvider())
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
        let before = cards.compactMap(\.id)
        let now = Self.live(cardsProvider()).compactMap(\.id)
        guard before != now else { return }
        // A card made from the "Cartões" step is the one the user wants to fill next.
        if let added = now.first(where: { !before.contains($0) }) { activeCardId = added }
        guard isFatura else { cards = Self.live(cardsProvider()); onPlanUpdated?(); return }
        if plan.faturaCard?.choice == .automatic { chooseCard(.automatic) } else { loadFaturaContext(); onPlanUpdated?() }
    }

    // MARK: - Steps

    /// The bank step only when there is something to pick: a PDF's bank, or a fatura's card.
    var steps: [ImportReviewStep] {
        (showsBank || isFatura ? [.bank] : []) + [.transactions, .cards, .final]
    }

    private(set) var step: ImportReviewStep = .transactions

    var stepNumber: Int { (steps.firstIndex(of: step) ?? 0) + 1 }
    var isFirstStep: Bool { step == steps.first }
    var isFinalStep: Bool { step == .final }

    func goNext() {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        step = steps[index + 1]
        onPlanUpdated?()
    }

    /// False on the first step: there is nothing to go back to.
    @discardableResult
    func goBack() -> Bool {
        guard let index = steps.firstIndex(of: step), index > 0 else { return false }
        step = steps[index - 1]
        onPlanUpdated?()
        return true
    }

    func go(to target: ImportReviewStep) {
        guard steps.contains(target) else { return }
        step = target
        onPlanUpdated?()
    }

    // MARK: - Cards step

    /// The card the rows the user taps go on. Picked from the chips at the top of the step.
    private(set) var activeCardId: Int?

    func setActiveCard(_ id: Int) {
        activeCardId = id
        onPlanUpdated?()
    }

    func card(id: Int?) -> CreditCard? { id.flatMap { id in cards.first { $0.id == id } } }

    /// The card a row goes on: the user's pick, else a fatura's own card, else none (the account).
    /// A bill payment has a card only when the user tied one.
    func cardId(for row: ImportRow) -> Int? {
        if let id = overrides.override(for: row.fingerprint)?.cardId { return id }
        guard row.disposition != .statementPayment else { return nil }
        return isFatura ? chosenCard?.id : nil
    }

    /// Puts the row on the active card, or back off it.
    func toggleCard(for row: ImportRow) {
        guard let active = activeCardId else { return }
        var next: Int? = cardId(for: row) == active ? nil : active
        // A fatura's rows already sit on its card's bill. Keep them there, not on a bill picked
        // by purchase date.
        if isFatura, row.disposition != .statementPayment, next == chosenCard?.id { next = nil }
        overrides.update(row.fingerprint) { $0.cardId = next }
        onPlanUpdated?()
    }

    /// Expenses that will be added: the ones a card can take. Income never goes on a card.
    private var cardableRows: [ImportRow] {
        plan.rows.filter { row in
            guard isIncluded(row), row.disposition != .statementPayment, let parsed = row.parsed else { return false }
            let typeKey = overrides.override(for: row.fingerprint)?.typeKey
            return typeKey.map { $0 == TransactionType.expense.key } ?? (parsed.signedCents <= 0)
        }
    }

    /// Rows on the active card, for the "Continue · 2 on Nubank" button.
    var activeCardCount: Int { cardableRows.filter { cardId(for: $0) == activeCardId && activeCardId != nil }.count }

    // MARK: - Final step

    var summaryLines: [ImportSummaryLine] {
        let resolved = plan.resolve(with: overrides)
        var lines: [ImportSummaryLine] = []
        func signed(_ row: ImportableRow) -> Int {
            row.model.data.type == TransactionType.income.key ? row.model.data.amount : -row.model.data.amount
        }
        let fileCard = isFatura ? chosenCard?.id : nil
        let account = resolved.rows.filter { ($0.cardId ?? fileCard) == nil }
        if !account.isEmpty {
            lines.append(.init(
                title: "import.summary.account".localized,
                detail: String(format: "import.summary.rows".localized, account.count),
                amount: account.reduce(0) { $0 + signed($1) }, step: .transactions))
        }
        let byCard = Dictionary(grouping: resolved.rows.filter { ($0.cardId ?? fileCard) != nil }) { $0.cardId ?? fileCard! }
        for (id, rows) in byCard.sorted(by: { $0.key < $1.key }) {
            let name = card(id: id).map { String(format: "import.review.card.value".localized, $0.name, $0.lastFourDigits) } ?? "—"
            let others = rows.compactMap(\.installment).reduce(0) { $0 + $1.total - 1 }
            var detail = String(format: "import.summary.rows".localized, rows.count)
            if others > 0 { detail += " · " + String(format: "import.summary.installments".localized, others) }
            lines.append(.init(title: name, detail: detail, amount: rows.reduce(0) { $0 + signed($1) }, step: .cards))
        }
        for payment in resolved.billPayments {
            let name = card(id: payment.cardId)?.name ?? "—"
            lines.append(.init(
                title: String(format: "import.summary.billPaid".localized, name),
                detail: "import.summary.billPaid.detail".localized, amount: nil, step: .cards))
        }
        if resolved.skippedCount > 0 {
            lines.append(.init(
                title: "import.summary.leftOut".localized,
                detail: String(format: "import.summary.rows".localized, resolved.skippedCount),
                amount: nil, step: .transactions))
        }
        if resolved.failedCount > 0 {
            lines.append(.init(
                title: "import.summary.failed".localized,
                detail: String(format: "import.summary.rows".localized, resolved.failedCount),
                amount: nil, step: .transactions))
        }
        return lines
    }

    deinit { modelTask?.cancel() }

    // MARK: - Presentation

    var sections: [ImportReviewSection] {
        switch step {
        case .bank:
            var result: [ImportReviewSection] = []
            if showsBank { result.append(.init(kind: .bank, rows: [])) }
            if isFatura { result.append(.init(kind: .card, rows: [])) }
            return result
        case .transactions:
            return transactionSections
        case .cards:
            var result: [ImportReviewSection] = []
            let rows = cardableRows
            if !rows.isEmpty { result.append(.init(kind: .cardAssign, rows: rows)) }
            let payments = plan.rows.filter { $0.disposition == .statementPayment && !isIncluded($0) }
            if !payments.isEmpty { result.append(.init(kind: .billPaymentAssign, rows: payments)) }
            return result
        case .final:
            return [.init(kind: .summary, rows: [])]
        }
    }

    private var transactionSections: [ImportReviewSection] {
        var result: [ImportReviewSection] = []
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

    var canApply: Bool {
        let resolved = plan.resolve(with: overrides)
        return !isApplying && !(resolved.rows.isEmpty && resolved.billPayments.isEmpty)
    }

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
        guard isFatura || overrides.override(for: row.fingerprint)?.cardId != nil,
              isIncluded(row), let parsed = row.parsed, let hint = parsed.title.installmentHint else { return nil }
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

    /// The direction the user picked for this row (the sign question or "invert all"), if any.
    func chosenType(for row: ImportRow) -> TransactionType? {
        guard let key = overrides.override(for: row.fingerprint)?.typeKey else { return nil }
        return TransactionType.allCases.first { $0.key == key }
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
        request.billPayments = resolved.billPayments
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
                    // Counts toward the free monthly PDF imports. Undo never gives it back.
                    Entitlements.shared.recordPDFImport()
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
