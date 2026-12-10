//
//  ImportInstallmentLinkTests.swift
//  FinovaTests
//
//  B6 option A: a fatura line "Loja 3/10" becomes installment 3 of 10 of a real series.
//  Made-up values only (card 4321, R$ 100, "LOJA TESTE"). The repo is public.
//

import XCTest

@testable import Finova

final class ImportInstallmentLinkTests: XCTestCase {

    private var db: DBHelper!
    private var dbPath: URL!
    private var userUID: String!
    private var txRepo: TransactionRepository!
    private var batchRepo: ImportBatchRepository!
    private var stmtRepo: StatementRepository!
    private var applyService: ImportApplyService!
    private var reminderMonths: Set<Int> = []

    override func setUp() {
        super.setUp()
        TransactionRepository.invalidateCache()
        userUID = "test_b6_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = userUID
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaB6-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        txRepo = TransactionRepository(db: db)
        stmtRepo = StatementRepository(db: db)
        batchRepo = ImportBatchRepository(db: db, currentUserId: { [userUID] in userUID })
        reminderMonths = []
        applyService = ImportApplyService(
            db: db, transactionRepo: txRepo, batchRepo: batchRepo,
            currentUserId: { [userUID] in userUID }, isSyncInProgress: { false },
            recalculateStatement: { [stmtRepo] in stmtRepo!.recalculateTotal(statementId: $0) },
            rebuildReminders: { [weak self] in self?.reminderMonths.formUnion($0) })
    }

    override func tearDown() {
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private let calendar = Calendar.current

    private func date(_ day: Int, _ month: Int, _ year: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func monthOf(_ timestamp: Int) -> (Int, Int) {
        let c = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
        return (c.year!, c.month!)
    }

    /// A made-up card: closes on the 3rd, due on the 10th of the same month.
    @discardableResult
    private func makeCard(last4: String = "4321") -> CreditCard {
        var card = CreditCard(
            id: nil, name: "Cartão Teste", lastFourDigits: last4, cardBrand: .other,
            closingDay: 3, dueDay: 10, creditLimit: nil, cardColor: .blue, userId: userUID,
            isDeleted: false, isDefault: true, createdAt: Date(), updatedAt: Date(),
            sharedGroupId: nil, createdByUid: nil)
        card.id = CreditCardRepository(db: db).insertCard(card)
        XCTAssertNotNil(card.id)
        return card
    }

    private func row(
        _ title: String, cents: Int, on day: Date, hint: (Int, Int)? = nil, line: Int, file: String
    ) -> ImportableRow {
        ImportableRow(
            model: RowNormalizer.model(
                title: title, category: .miscellaneous, type: cents > 0 ? .income : .expense,
                date: day, cents: cents),
            fingerprint: "fp-\(file)-\(line)", sourceLine: line,
            installment: hint.map { InstallmentHint(index: $0.0, total: $0.1) })
    }

    @discardableResult
    private func applyFatura(
        _ rows: [ImportableRow], due: Date, last4: String? = "4321", file: String,
        choice: FaturaCardChoice = .automatic,
        progress: (Int, Int) -> Void = { _, _ in }
    ) throws -> ImportBatch {
        var request = ImportApplyRequest(
            sourceFilename: file, fileHash: "sha-\(file)", fileByteCount: 100, bankPresetId: nil,
            columnMapping: "{}", rowsInFile: rows.count, rowsSkipped: 0, rowsFailed: 0, rows: rows)
        request.fatura = ImportFaturaContext(accountLast4: last4, dueDate: due, periodEnd: nil, cardChoice: choice)
        return try applyService.apply(request, progress: progress)
    }

    private struct Row {
        let id: Int, title: String, amount: Int, date: Int, parent: Int?, number: Int?
        let total: Int?, original: Int?, card: Int?, statement: Int?, hasInstallments: Bool
    }

    /// Every live row of the 10-installment purchase, parent included.
    private func seriesRows() -> [Row] {
        db.queryRows("""
            SELECT id, title, amount, date, parent_transaction_id, installment_number,
                   total_installments, original_amount, credit_card_id, statement_id, has_installments
              FROM Transactions
             WHERE (is_deleted IS NULL OR is_deleted = 0) AND total_installments = 10
             ORDER BY installment_number;
            """, []).map {
            Row(id: $0["id"] as! Int, title: $0["title"] as? String ?? "", amount: $0["amount"] as? Int ?? 0,
                date: $0["date"] as? Int ?? 0, parent: $0["parent_transaction_id"] as? Int,
                number: $0["installment_number"] as? Int, total: $0["total_installments"] as? Int,
                original: $0["original_amount"] as? Int, card: $0["credit_card_id"] as? Int,
                statement: $0["statement_id"] as? Int, hasInstallments: ($0["has_installments"] as? Int) == 1)
        }
    }

    private func children() -> [Row] { seriesRows().filter { $0.number != nil } }
    private func parents() -> [Row] { seriesRows().filter { $0.hasInstallments && $0.parent == nil } }

    private func statement(_ id: Int?, cardId: Int) -> CreditCardStatement? {
        stmtRepo.fetchStatements(forCardId: cardId).first { $0.id == id }
    }

    /// The December fatura: "LOJA TESTE 3/10", R$ 100, plus a one-off purchase.
    @discardableResult
    private func applyDecember() throws -> ImportBatch {
        try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(20, 9, 2026), hint: (3, 10), line: 2, file: "dez.pdf"),
            row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 3, file: "dez.pdf"),
        ], due: date(10, 12, 2026), file: "dez.pdf")
    }

    // MARK: - 1. Title and hint

    func testTheMarkerAndAParcelaWordLeaveTheTitle() {
        for raw in ["Loja 3/10", "Loja - Parcela 3/10", "LOJA PARC 03/10"] {
            let cleaned = TitleCleaner.clean(raw)
            XCTAssertEqual(cleaned.title.normalizedForSearch(), "loja", raw)
            XCTAssertEqual(cleaned.installmentHint, InstallmentHint(index: 3, total: 10), raw)
        }
    }

    func testOnlyAFaturaTurnsTheHintIntoAnInstallment() throws {
        let csv = """
        Data;Descrição;Valor;Saldo
        15/11/2026;LOJA TESTE 3/10;-123,45;876,55
        16/11/2026;PADARIA TESTE;-12,34;864,21
        17/11/2026;MERCADO TESTE;-27,13;837,08
        """
        var plan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "extrato.csv", data: Data(csv.utf8), alreadyImported: [], existing: []))

        let extrato = plan.resolve(with: ImportOverrides()).rows.first { $0.model.data.amount == 12345 }
        XCTAssertEqual(extrato?.model.data.title, "Loja Teste 3/10", "an extrato keeps the marker")
        XCTAssertNil(extrato?.installment, "an extrato row with no card makes no installments")

        // The same extrato row put on a card in the "Cartões" step is a card charge: 3 of 10.
        let loja = try XCTUnwrap(plan.rows.first { $0.parsed?.signedCents == -12345 })
        var onCard = ImportOverrides()
        onCard.update(loja.fingerprint) { $0.cardId = 7 }
        let carded = plan.resolve(with: onCard).rows.first { $0.model.data.amount == 12345 }
        XCTAssertEqual(carded?.installment, InstallmentHint(index: 3, total: 10))
        XCTAssertEqual(carded?.cardId, 7)
        XCTAssertEqual(carded?.model.data.title, "Loja Teste")

        var info = StatementDocumentInfo()
        info.kind = .fatura
        plan.document = info
        let fatura = plan.resolve(with: ImportOverrides()).rows.first { $0.model.data.amount == 12345 }
        XCTAssertEqual(fatura?.model.data.title, "Loja Teste")
        XCTAssertEqual(fatura?.installment, InstallmentHint(index: 3, total: 10))
    }

    // MARK: - 2. First fatura creates 1…10 (Arthur, 2026-12-09: past ones too)

    func testTheFirstFaturaCreatesAllTenInstallments() throws {
        let card = makeCard()
        let batch = try applyDecember()

        let all = children()
        XCTAssertEqual(all.compactMap(\.number), Array(1...10), "past installments 1 and 2 too")
        // Children 1 and 2 are on the October and November statements, one cycle apart.
        let s1 = try XCTUnwrap(statement(all[0].statement, cardId: card.id!))
        let s2 = try XCTUnwrap(statement(all[1].statement, cardId: card.id!))
        XCTAssertEqual(calendar.component(.month, from: s1.dueDate), 10)
        XCTAssertEqual(calendar.component(.month, from: s2.dueDate), 11)
        XCTAssertEqual(statement(s1.id, cardId: card.id!)?.totalAmount, 10000, "an old bill's total changes")
        let kids = Array(all.dropFirst(2))
        XCTAssertEqual(parents().count, 1)
        let parent = try XCTUnwrap(parents().first)
        XCTAssertEqual(parent.amount, 0)
        XCTAssertEqual(parent.original, 100000)
        XCTAssertEqual(parent.title, "LOJA TESTE - Installment Parent")
        XCTAssertTrue(kids.allSatisfy { $0.amount == 10000 && $0.original == 100000 && $0.parent == parent.id })
        XCTAssertTrue(kids.allSatisfy { $0.title == "LOJA TESTE" && $0.card == card.id })

        // Child 3 is on the December statement, child 4 on January's: one cycle apart.
        let s3 = try XCTUnwrap(statement(kids[0].statement, cardId: card.id!))
        let s4 = try XCTUnwrap(statement(kids[1].statement, cardId: card.id!))
        XCTAssertEqual(calendar.component(.month, from: s3.dueDate), 12)
        XCTAssertEqual(calendar.component(.month, from: s4.dueDate), 1)
        XCTAssertEqual(kids[0].date, Int(s3.dueDate.timeIntervalSince1970), "an installment sits on its due date")

        // The one-off purchase is on the card and statement S, with its own date.
        let padaria = try XCTUnwrap(db.queryRows(
            "SELECT credit_card_id, statement_id, date FROM Transactions WHERE title = 'PADARIA TESTE';", []).first)
        XCTAssertEqual(padaria["credit_card_id"] as? Int, card.id)
        XCTAssertEqual(padaria["statement_id"] as? Int, s3.id)
        XCTAssertEqual(padaria["date"] as? Int, Int(date(25, 11, 2026).timeIntervalSince1970))
        XCTAssertTrue(db.isStatementOverridden(transactionId: try XCTUnwrap(db.queryRows(
            "SELECT id FROM Transactions WHERE title = 'PADARIA TESTE';", []).first?["id"] as? Int)),
            "a repair pass must not re-route a fatura row by its purchase date")
        XCTAssertFalse(seriesRows().contains { db.isStatementOverridden(transactionId: $0.id) },
                       "installments follow the statement chain, so they are not marked")

        // S's total counts child 3 and the purchase.
        XCTAssertEqual(statement(s3.id, cardId: card.id!)?.totalAmount, 10000 + 1234)
        XCTAssertEqual(batch.rowsInserted, 1 + 1 + 10, "one-off + parent + ten children")
        XCTAssertTrue(reminderMonths.contains(s3.dueDate.monthAnchor), "reminders rebuilt for the touched months")
    }

    /// "Adicionando n de N": N is every row being added, the installment row included, and the
    /// last report is N of N. The history detail counts rows the user sees: no hidden parent.
    func testProgressAndHistoryCountsLeaveTheHiddenParentOut() throws {
        makeCard()
        var reports: [(Int, Int)] = []
        let batch = try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(20, 9, 2026), hint: (3, 10), line: 2, file: "dez.pdf"),
            row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 3, file: "dez.pdf"),
            row("POSTO TESTE", cents: -5000, on: date(26, 11, 2026), line: 4, file: "dez.pdf"),
        ], due: date(10, 12, 2026), file: "dez.pdf", progress: { reports.append(($0, $1)) })

        XCTAssertFalse(reports.isEmpty)
        XCTAssertTrue(reports.allSatisfy { $0.1 == 3 }, "\(reports)")
        XCTAssertEqual(reports.last?.0, 3)

        XCTAssertEqual(batch.rowsInserted, 2 + 1 + 10, "two one-offs + parent + ten children")
        XCTAssertEqual(batchRepo.hiddenParentCount(batchUuid: batch.uuid), 1)
        XCTAssertEqual(batchRepo.liveVisibleTransactionCount(batchUuid: batch.uuid), 12)
        XCTAssertEqual(batchRepo.liveTransactionCount(batchUuid: batch.uuid), 13, "undo still removes the parent")

        let history = ImportHistoryViewModel(
            batchRepo: batchRepo,
            rollbackService: ImportRollbackService(
                db: db, transactionRepo: txRepo, batchRepo: batchRepo, isSyncInProgress: { false },
                recalculateStatement: { _ in }, rebuildReminders: { _ in }),
            transactionRepo: txRepo, orphanSweep: {})
        let counts = history.detailCounts(for: batch)
        XCTAssertEqual(counts.written, 12)
        XCTAssertEqual(counts.live, 12)
    }

    // MARK: - 3. Next fatura matches 4/10

    func testTheNextFaturaMatchesTheFutureRowWithNoDuplicate() throws {
        let card = makeCard()
        try applyDecember()
        let before = children()
        let four = try XCTUnwrap(before.first { $0.number == 4 })

        let jan = try applyFatura([
            row("LOJA TESTE", cents: -10050, on: date(20, 9, 2026), hint: (4, 10), line: 2, file: "jan.pdf"),
        ], due: date(10, 1, 2027), file: "jan.pdf")

        XCTAssertEqual(children().count, before.count, "no second row")
        XCTAssertEqual(parents().count, 1, "no second series")
        XCTAssertEqual(jan.rowsInserted, 0)
        let matched = try XCTUnwrap(children().first { $0.number == 4 })
        XCTAssertEqual(matched.id, four.id)
        XCTAssertEqual(matched.amount, 10050, "the fatura's amount wins")
        XCTAssertEqual(statement(matched.statement, cardId: card.id!).map { calendar.component(.month, from: $0.dueDate) }, 1)
        XCTAssertEqual(db.importMatches(batchUuid: jan.uuid).map(\.kind), [.matched])

        // The same January file again is "already imported", not a second match.
        XCTAssertTrue(db.importedRowFingerprints(userId: userUID).contains("fp-jan.pdf-2"))
    }

    // MARK: - 3b. The count the user sees

    /// The done message, the history and the "already imported" warning show the file's rows that
    /// were added. A new series writes a parent and future months; a matched row writes nothing.
    func testTheShownCountIsTheFileRowsAddedNotTheDatabaseRows() throws {
        makeCard()
        let dec = try applyDecember()
        XCTAssertEqual(dec.rowsAdded, 2, "one-off + one new series")
        XCTAssertEqual(dec.rowsAddedFromFile, 2)

        // January: 4/10 matches December's row, a new 1/3 series, and a one-off.
        let jan = try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(20, 9, 2026), hint: (4, 10), line: 2, file: "jan.pdf"),
            row("OUTRA LOJA", cents: -3000, on: date(2, 12, 2026), hint: (1, 3), line: 3, file: "jan.pdf"),
            row("MERCADO TESTE", cents: -4500, on: date(5, 12, 2026), line: 4, file: "jan.pdf"),
        ], due: date(10, 1, 2027), file: "jan.pdf")

        XCTAssertEqual(jan.rowsSelected, 3)
        XCTAssertEqual(jan.rowsInserted, 1 + 1 + 3, "one-off + parent + children 1…3; the match writes none")
        XCTAssertEqual(jan.rowsAdded, 2, "the matched row adds nothing")
        XCTAssertEqual(jan.rowsAddedFromFile, 2, "not min(3, 5) = 3")

        // The number survives a reload from the database.
        let stored = try XCTUnwrap(db.fetchImportBatch(uuid: jan.uuid))
        XCTAssertEqual(stored.rowsAdded, 2)
        XCTAssertEqual(stored.rowsAddedFromFile, 2)
    }

    /// A batch written before `rows_added` existed stores 0 there and falls back to the estimate.
    func testABatchWithNoStoredCountFallsBack() {
        var old = ImportBatch(userId: userUID, sourceFilename: "old.pdf", fileHash: "h",
                              rowsSelected: 35, rowsInserted: 37)
        XCTAssertEqual(old.rowsAddedFromFile, 35)
        old.rowsInserted = 0
        XCTAssertEqual(old.rowsAddedFromFile, 0, "all matched: nothing added")
    }

    // MARK: - 4. A hand-made series is reused

    func testAHandMadeSeriesIsMatched() throws {
        let card = makeCard()
        let service = CreditCardService(
            cardRepo: CreditCardRepository(db: db), stmtRepo: stmtRepo, transactionRepo: txRepo)

        // As the add screen makes it: a hidden parent and children 1…10 on consecutive statements.
        let parentId = try txRepo.insertTransactionAndGetId(TransactionModel(
            title: "Loja Teste - Installment Parent", category: "miscellaneous", amount: 0, type: "expense",
            dateTimestamp: Int(date(5, 10, 2026).timeIntervalSince1970),
            budgetMonthDate: date(5, 10, 2026).monthAnchor,
            hasInstallments: true, originalAmount: 100000, totalInstallments: 10, creditCardId: card.id))
        var previous: CreditCardStatement?
        var childIds: [Int: Int] = [:]
        for k in 1...10 {
            let st = try XCTUnwrap(previous.map { service.nextStatement(after: $0, for: card, userId: userUID) }
                ?? service.getOrCreateStatement(for: card, transactionDate: date(5, 10, 2026), userId: userUID))
            let id = try txRepo.insertTransactionAndGetId(TransactionModel(
                title: "Loja Teste", category: "miscellaneous", amount: 10000, type: "expense",
                dateTimestamp: Int(st.dueDate.timeIntervalSince1970), budgetMonthDate: st.dueDate.monthAnchor,
                parentTransactionId: parentId, originalAmount: 100000, installmentNumber: k,
                totalInstallments: 10, creditCardId: card.id, statementId: st.id, isCreditCardStatement: false))
            childIds[k] = id
            previous = st
        }
        // Child 1 is due in November, so child 3 is due in January.
        let jan = try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(5, 10, 2026), hint: (3, 10), line: 2, file: "jan.pdf"),
        ], due: date(10, 1, 2027), file: "jan.pdf")

        XCTAssertEqual(children().count, 10, "nothing added")
        XCTAssertEqual(parents().count, 1)
        XCTAssertEqual(jan.rowsInserted, 0)
        let match = try XCTUnwrap(db.importMatches(batchUuid: jan.uuid).first)
        XCTAssertEqual(match.kind, .matched)
        XCTAssertNil(match.ownerBatchUuid, "a hand-made row has no owning import")
        XCTAssertEqual(db.importTouchedRow(uuid: match.transactionUuid)?.id, childIds[3])
    }

    // MARK: - 4b. A bank-file row put on a card

    /// An extrato row the user put on a card: no fatura context. It goes on the statement its own
    /// date routes to (closes on the 3rd, so 25 Nov closes 3 Dec, due 10 Dec).
    private func applyBank(_ rows: [ImportableRow], file: String) throws -> ImportBatch {
        try applyService.apply(ImportApplyRequest(
            sourceFilename: file, fileHash: "sha-\(file)", fileByteCount: 100, bankPresetId: nil,
            columnMapping: "{}", rowsInFile: rows.count, rowsSkipped: 0, rowsFailed: 0, rows: rows))
    }

    func testABankRowPutOnACardGoesOnTheStatementItsDateRoutesTo() throws {
        let card = makeCard()
        var padaria = row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 2, file: "extrato.pdf")
        padaria.cardId = card.id
        let mercado = row("MERCADO TESTE", cents: -2713, on: date(26, 11, 2026), line: 3, file: "extrato.pdf")
        try applyBank([padaria, mercado], file: "extrato.pdf")

        let rows = db.queryRows("SELECT id, title, credit_card_id, statement_id FROM Transactions;", [])
        let p = try XCTUnwrap(rows.first { $0["title"] as? String == "PADARIA TESTE" })
        let m = try XCTUnwrap(rows.first { $0["title"] as? String == "MERCADO TESTE" })
        XCTAssertEqual(p["credit_card_id"] as? Int, card.id)
        let s = try XCTUnwrap(statement(p["statement_id"] as? Int, cardId: card.id!))
        XCTAssertEqual(calendar.component(.month, from: s.dueDate), 12)
        XCTAssertEqual(statement(s.id, cardId: card.id!)?.totalAmount, 1234, "the statement total counts it")
        XCTAssertFalse(db.isStatementOverridden(transactionId: try XCTUnwrap(p["id"] as? Int)),
                       "placed by its own date, like a purchase added by hand")
        XCTAssertNil(m["credit_card_id"], "a row left on the account has no card")
    }

    func testABankInstallmentPutOnACardCreatesTheWholeSeries() throws {
        let card = makeCard()
        var loja = row("LOJA TESTE", cents: -10000, on: date(25, 11, 2026), hint: (3, 10), line: 2, file: "extrato.pdf")
        loja.cardId = card.id
        try applyBank([loja], file: "extrato.pdf")

        let kids = children()
        XCTAssertEqual(kids.compactMap(\.number), Array(1...10))
        XCTAssertTrue(kids.allSatisfy { $0.card == card.id && $0.statement != nil })
        let months = try kids.map { try XCTUnwrap(statement($0.statement, cardId: card.id!)).dueDate }
            .map { calendar.component(.month, from: $0) }
        XCTAssertEqual(months, [10, 11, 12, 1, 2, 3, 4, 5, 6, 7], "3/10 on the December bill, one per month")
    }

    // MARK: - 4c. A bill payment tied to a card pays the bill

    func testABillPaymentTiedToACardMarksTheNearestBillPaidAndUndoReopensIt() throws {
        let card = makeCard()
        var padaria = row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 2, file: "extrato.pdf")
        padaria.cardId = card.id
        try applyBank([padaria], file: "extrato.pdf")
        let bill = try XCTUnwrap(stmtRepo.fetchStatements(forCardId: card.id!).first)
        XCTAssertFalse(bill.isPaid)

        // Paid on 8 Dec, two days before the 10 Dec due date.
        var request = ImportApplyRequest(
            sourceFilename: "pagto.pdf", fileHash: "sha-pagto", fileByteCount: 100, bankPresetId: nil,
            columnMapping: "{}", rowsInFile: 1, rowsSkipped: 0, rowsFailed: 0, rows: [])
        request.billPayments = [ImportBillPayment(
            cardId: card.id!, date: date(8, 12, 2026), cents: 1234, fingerprint: "fp-pagto-2", sourceLine: 2)]
        let batch = try applyService.apply(request)

        XCTAssertEqual(stmtRepo.fetchStatements(forCardId: card.id!).first { $0.id == bill.id }?.isPaid, true)
        XCTAssertEqual(db.queryRows("SELECT COUNT(*) AS c FROM Transactions WHERE title LIKE '%agamento%';", [])
            .first?["c"] as? Int, 0, "a bill payment is never written as an expense")
        XCTAssertTrue(db.importedRowFingerprints(userId: userUID).contains("fp-pagto-2"))

        let undo = ImportRollbackService(
            db: db, transactionRepo: txRepo, batchRepo: batchRepo, isSyncInProgress: { false },
            recalculateStatement: { [stmtRepo] in stmtRepo!.recalculateTotal(statementId: $0) },
            rebuildReminders: { _ in })
        guard case .completed = undo.rollback(batchUuid: batch.uuid) else { return XCTFail("expected .completed") }
        XCTAssertEqual(stmtRepo.fetchStatements(forCardId: card.id!).first { $0.id == bill.id }?.isPaid, false)
    }

    func testABillPaymentFarFromAnyDueDatePaysNothing() {
        let due = date(10, 12, 2026)
        let s = CreditCardStatement(
            id: 1, creditCardId: 8, closingDate: due, dueDate: due, totalAmount: 0,
            isPaid: false, paidDate: nil, paidAmount: nil, isDatesOverridden: false,
            userId: "user-teste", createdAt: Date(), updatedAt: Date())
        XCTAssertEqual(ImportApplyService.billPaid(on: date(8, 12, 2026), among: [s])?.id, 1)
        XCTAssertNil(ImportApplyService.billPaid(on: date(20, 2, 2027), among: [s]))
    }

    func testAResolvedBillPaymentTiedToACardIsNotARow() throws {
        let csv = """
        Data;Descrição;Valor;Saldo
        15/11/2026;PAGAMENTO DE FATURA;-512,34;487,66
        16/11/2026;PADARIA TESTE;-12,34;475,32
        17/11/2026;MERCADO TESTE;-27,13;448,19
        """
        let plan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "extrato.csv", data: Data(csv.utf8), alreadyImported: [], existing: []))
        let payment = try XCTUnwrap(plan.rows.first { $0.disposition == .statementPayment })
        var overrides = ImportOverrides()
        overrides.update(payment.fingerprint) { $0.cardId = 7 }
        let resolved = plan.resolve(with: overrides)
        XCTAssertEqual(resolved.billPayments.map(\.cardId), [7])
        XCTAssertEqual(resolved.billPayments.first?.cents, 51234)
        XCTAssertFalse(resolved.rows.contains { $0.fingerprint == payment.fingerprint })
    }

    // MARK: - 5. An older fatura matches the past row December made

    func testAnOlderFaturaMatchesThePastInstallment() throws {
        makeCard()
        let dec = try applyDecember()
        let two = try XCTUnwrap(children().first { $0.number == 2 })

        let nov = try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(20, 9, 2026), hint: (2, 10), line: 2, file: "nov.pdf"),
        ], due: date(10, 11, 2026), file: "nov.pdf")

        XCTAssertEqual(parents().count, 1, "no second series")
        XCTAssertEqual(children().compactMap(\.number), Array(1...10), "no duplicate of 2/10")
        XCTAssertEqual(children().first { $0.number == 2 }?.id, two.id)
        XCTAssertEqual(nov.rowsInserted, 0)
        let matched = try XCTUnwrap(db.importMatches(batchUuid: nov.uuid).first)
        XCTAssertEqual(matched.kind, .matched)
        XCTAssertEqual(matched.ownerBatchUuid, dec.uuid)
    }

    // MARK: - 6. Undo

    func testUndoRestoresMatchesAndBlocksTheOlderImport() throws {
        let card = makeCard()
        let dec = try applyDecember()
        let four = try XCTUnwrap(children().first { $0.number == 4 })
        let jan = try applyFatura([
            row("LOJA TESTE", cents: -10050, on: date(20, 9, 2026), hint: (4, 10), line: 2, file: "jan.pdf"),
        ], due: date(10, 1, 2027), file: "jan.pdf")
        let undo = ImportRollbackService(
            db: db, transactionRepo: txRepo, batchRepo: batchRepo, isSyncInProgress: { false },
            recalculateStatement: { [stmtRepo] in stmtRepo!.recalculateTotal(statementId: $0) },
            rebuildReminders: { _ in })

        // December first: January relies on its rows. Blocked, nothing changes.
        guard case .blocked(let name) = undo.rollback(batchUuid: dec.uuid) else {
            return XCTFail("expected .blocked")
        }
        XCTAssertEqual(name, "jan.pdf")
        XCTAssertEqual(children().count, 10)
        XCTAssertEqual(batchRepo.fetch(uuid: dec.uuid)?.status, .applied)

        // January: child 4 goes back to what December planned.
        guard case .completed = undo.rollback(batchUuid: jan.uuid) else { return XCTFail("expected .completed") }
        let restored = try XCTUnwrap(children().first { $0.number == 4 })
        XCTAssertEqual(restored.amount, 10000)
        XCTAssertEqual(restored.statement, four.statement)
        XCTAssertEqual(restored.date, four.date)

        // Then December: the restored row still counts as untouched, so everything goes.
        guard case .completed(let report) = undo.rollback(batchUuid: dec.uuid) else {
            return XCTFail("expected .completed")
        }
        XCTAssertEqual(report.editedKept, 0)
        XCTAssertTrue(seriesRows().isEmpty)
        XCTAssertTrue(stmtRepo.fetchStatements(forCardId: card.id!).allSatisfy { $0.totalAmount == 0 },
                      "statement totals are back to zero")
    }

    // MARK: - 7. No card

    func testWithNoCardTheInstallmentsFollowTheDueMonth() throws {
        try applyFatura([
            row("LOJA TESTE", cents: -10000, on: date(20, 9, 2026), hint: (3, 10), line: 2, file: "dez.pdf"),
            row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 3, file: "dez.pdf"),
        ], due: date(10, 12, 2026), last4: "9999", file: "dez.pdf")

        let padaria = try XCTUnwrap(db.queryRows(
            "SELECT id, credit_card_id FROM Transactions WHERE title = 'PADARIA TESTE';", []).first)
        XCTAssertNil(padaria["credit_card_id"])
        XCTAssertFalse(db.isStatementOverridden(transactionId: try XCTUnwrap(padaria["id"] as? Int)),
                       "a row with no card is not marked")

        let kids = children()
        XCTAssertEqual(kids.compactMap(\.number), Array(1...10))
        XCTAssertTrue(kids.allSatisfy { $0.card == nil && $0.statement == nil })
        XCTAssertEqual(kids.map { monthOf($0.date).1 }, [10, 11, 12, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(kids.map { calendar.component(.day, from: Date(timeIntervalSince1970: TimeInterval($0.date))) },
                       Array(repeating: 10, count: 10))
    }

    /// Step 4: the file was read before the card existed. The review had no match, so apply gets
    /// "automatic", and the card created since is found.
    func testACardCreatedAfterReadingIsLinkedAtApply() throws {
        let readTime = FaturaCardResolution(cardId: nil, matchedLast4: nil, choice: .automatic)
        let card = makeCard()
        try applyFatura([row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 2, file: "late.pdf")],
                        due: date(10, 12, 2026), file: "late.pdf", choice: readTime.applyChoice)
        let padaria = try XCTUnwrap(db.queryRows(
            "SELECT credit_card_id FROM Transactions WHERE title = 'PADARIA TESTE';", []).first)
        XCTAssertEqual(padaria["credit_card_id"] as? Int, card.id)
    }

    /// Step 4: "No card" picked on the review screen wins over a matching card.
    func testNoCardPickedIsNotLinked() throws {
        makeCard()
        try applyFatura([row("PADARIA TESTE", cents: -1234, on: date(25, 11, 2026), line: 2, file: "none.pdf")],
                        due: date(10, 12, 2026), file: "none.pdf", choice: .none)
        let padaria = try XCTUnwrap(db.queryRows(
            "SELECT credit_card_id FROM Transactions WHERE title = 'PADARIA TESTE';", []).first)
        XCTAssertNil(padaria["credit_card_id"])
    }

    // MARK: - 8. Card bill payment lines

    func testACardBillPaymentIsShownButLeftOut() throws {
        let csv = """
        Data;Descrição;Valor;Saldo
        15/11/2026;PAGAMENTO DE FATURA;-512,34;487,66
        16/11/2026;PADARIA TESTE;-12,34;475,32
        17/11/2026;MERCADO TESTE;-27,13;448,19
        """
        let plan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "extrato.csv", data: Data(csv.utf8), alreadyImported: [], existing: []))
        let payment = try XCTUnwrap(plan.rows.first { $0.parsed?.signedCents == -51234 })
        XCTAssertEqual(payment.disposition, .statementPayment)
        XCTAssertFalse(payment.disposition.isIncludedByDefault)
        XCTAssertFalse(plan.resolve(with: ImportOverrides()).rows.contains { $0.model.data.amount == 51234 },
                       "the payment is not imported as a new expense")

        // In a fatura, money in that pays the bill.
        let faturaCSV = """
        Data;Descrição;Valor;Saldo
        15/11/2026;Pagamento recebido;512,34;612,34
        16/11/2026;LOJA TESTE;-12,35;599,99
        17/11/2026;MERCADO TESTE;-27,13;572,86
        """
        let faturaPlan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "fatura.csv", data: Data(faturaCSV.utf8), alreadyImported: [], existing: []))
        let received = try XCTUnwrap(faturaPlan.rows.first { $0.parsed?.signedCents == 51234 })
        XCTAssertEqual(PDFImportEngine.faturaRow(received).disposition, .statementPayment)
        let purchase = try XCTUnwrap(faturaPlan.rows.first { $0.parsed?.signedCents == -1235 })
        XCTAssertEqual(PDFImportEngine.faturaRow(purchase).disposition, purchase.disposition)
    }

    // MARK: - Match rule pieces

    func testTheMatchRulePieces() {
        XCTAssertTrue(ImportInstallmentLinker.nearAmount(10000, 10100), "R$ 1,00 is always near")
        XCTAssertTrue(ImportInstallmentLinker.nearAmount(100000, 104900), "5 % of A")
        XCTAssertFalse(ImportInstallmentLinker.nearAmount(100000, 106000))
        XCTAssertTrue(ImportInstallmentLinker.sameTitle("Loja Teste - Installment Parent", "LOJA TESTE"))
        XCTAssertTrue(ImportInstallmentLinker.sameTitle("Lojá Teste 3/10", "loja teste"))
        XCTAssertFalse(ImportInstallmentLinker.sameTitle("Mercado Teste", "Loja Teste"))
    }
}
