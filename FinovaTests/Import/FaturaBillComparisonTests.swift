//
//  FaturaBillComparisonTests.swift
//  FinovaTests
//
//  PDF import step 4 (plan §6.1, §6.2b): the card row, the paid-bill note and "In Finova, not on
//  the bank bill". All values are made up.
//

import XCTest
@testable import Finova

final class FaturaBillComparisonTests: XCTestCase {

    private func fatura() -> Data {
        SyntheticPDF.make(pages: [[
            PDFText(x: 40, y: 40, text: "BANCO TESTE - Fatura do cartão"),
            PDFText(x: 40, y: 56, text: "Cartão •••• 1111"),
            PDFText(x: 40, y: 72, text: "Vencimento: 10/10/2026"),
            PDFText(x: 40, y: 88, text: "Total desta fatura"), PDFText(x: 400, y: 88, text: "134,58"),
            PDFText(x: 40, y: 120, text: "15 SET"), PDFText(x: 110, y: 120, text: "LOJA TESTE"),
            PDFText(x: 400, y: 120, text: "21,47"),
            PDFText(x: 40, y: 136, text: "16 SET"), PDFText(x: 110, y: 136, text: "PADARIA TESTE"),
            PDFText(x: 400, y: 136, text: "13,13"),
            PDFText(x: 40, y: 152, text: "17 SET"), PDFText(x: 110, y: 152, text: "MOVEIS TESTE 3/10"),
            PDFText(x: 400, y: 152, text: "99,98"),
        ]])
    }

    private func card(id: Int, last4: String) -> CreditCard {
        CreditCard(
            id: id, name: "Cartão Teste", lastFourDigits: last4, cardBrand: .other, closingDay: 3,
            dueDay: 10, creditLimit: nil, cardColor: .blue, userId: "user-teste", isDeleted: false,
            isDefault: false, createdAt: Date(), updatedAt: Date(), sharedGroupId: nil, createdByUid: nil)
    }

    private func statement(id: Int = 70, total: Int, paid: Bool, paidAmount: Int? = nil) -> CreditCardStatement {
        CreditCardStatement(
            id: id, creditCardId: 8, closingDate: Date(), dueDate: Date(), totalAmount: total,
            isPaid: paid, paidDate: paid ? Date() : nil, paidAmount: paidAmount, isDatesOverridden: false,
            userId: "user-teste", createdAt: Date(), updatedAt: Date())
    }

    private func onStatement(
        id: Int, _ title: String, cents: Int, day: Int, n: Int? = nil, m: Int? = nil,
        billPayment: Bool = false, statementId: Int = 70
    ) -> Transaction {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 9; parts.day = day; parts.hour = 12
        let date = Calendar.current.date(from: parts)!
        return Transaction(data: UITransactionData(
            id: id, title: title, amount: cents, dateTimestamp: Int(date.timeIntervalSince1970),
            budgetMonthDate: date.monthAnchor, isRecurring: nil, hasInstallments: nil,
            parentTransactionId: n == nil ? nil : 500, installmentNumber: n, totalInstallments: m,
            originalAmount: nil, creditCardId: 8, statementId: statementId,
            isCreditCardStatement: billPayment, category: .miscellaneous, type: .expense))
    }

    private func plan(existing: [Transaction], cards: [CreditCard] = []) throws -> ImportPlan {
        var input = CSVImportEngine.Input(filename: "fatura.pdf", data: fatura(), alreadyImported: [], existing: existing)
        input.cards = cards
        return try PDFImportEngine.makePlan(input)
    }

    // MARK: - In Finova, not on the bank bill

    func testRowsTheBillDoesNotListAreShownAndCoveredOnesAreNot() throws {
        let ledger = [
            onStatement(id: 41, "Padaria Teste", cents: 1_313, day: 16),            // the PDF lists it
            onStatement(id: 42, "Moveis Teste", cents: 9_998, day: 17, n: 3, m: 10), // child 3/10
            onStatement(id: 43, "Farmacia Teste", cents: 4_712, day: 18),           // not on the bill
            onStatement(id: 44, "Pagamento de fatura", cents: 30_011, day: 5, billPayment: true),
        ]
        let plan = try plan(existing: ledger, cards: [card(id: 8, last4: "1111")])
        XCTAssertEqual(FaturaBillComparison.notOnBill(plan: plan, statementRows: ledger).compactMap(\.id), [43])
    }

    func testAnInstallmentChildWithAnotherCountIsNotCovered() throws {
        let ledger = [onStatement(id: 42, "Moveis Teste", cents: 12_345, day: 17, n: 3, m: 12)]
        let plan = try plan(existing: ledger, cards: [card(id: 8, last4: "1111")])
        XCTAssertEqual(FaturaBillComparison.notOnBill(plan: plan, statementRows: ledger).compactMap(\.id), [42])
    }

    // MARK: - Paid bill

    func testANotPaidBillHasNoNote() throws {
        let plan = try plan(existing: [])
        XCTAssertNil(FaturaBillComparison.paidNote(
            statement: statement(total: 0, paid: false), included: plan.resolve(with: ImportOverrides()).rows,
            statementRows: [], pdfTotalCents: plan.document?.totalDueCents))
    }

    func testAPaidBillShowsTheNewTotalAndWhatStaysOpen() throws {
        let plan = try plan(existing: [])
        let note = try XCTUnwrap(FaturaBillComparison.paidNote(
            statement: statement(total: 5_000, paid: true, paidAmount: 5_000),
            included: plan.resolve(with: ImportOverrides()).rows, statementRows: [],
            pdfTotalCents: plan.document?.totalDueCents))
        XCTAssertEqual(note.paidCents, 5_000)
        XCTAssertEqual(note.totalAfterCents, 5_000 + 2_147 + 1_313 + 9_998)
        XCTAssertEqual(note.stillOpenCents, 2_147 + 1_313 + 9_998)
        XCTAssertFalse(note.matchesPaid)
    }

    func testPaidAmountEqualToThePDFTotalMatches() throws {
        let plan = try plan(existing: [])
        let note = try XCTUnwrap(FaturaBillComparison.paidNote(
            statement: statement(total: 0, paid: true, paidAmount: 13_458),
            included: plan.resolve(with: ImportOverrides()).rows, statementRows: [],
            pdfTotalCents: 13_458))
        XCTAssertTrue(note.matchesPaid)
        XCTAssertEqual(note.stillOpenCents, 0)
    }

    func testAChildAlreadyOnTheBillAddsNothing() throws {
        let ledger = [onStatement(id: 42, "Moveis Teste", cents: 9_998, day: 17, n: 3, m: 10)]
        let plan = try plan(existing: ledger, cards: [card(id: 8, last4: "1111")])
        let note = try XCTUnwrap(FaturaBillComparison.paidNote(
            statement: statement(total: 9_998, paid: true, paidAmount: 9_998),
            included: plan.resolve(with: ImportOverrides()).rows, statementRows: ledger,
            pdfTotalCents: nil))
        XCTAssertEqual(note.totalAfterCents, 9_998 + 2_147 + 1_313)
    }

    // MARK: - The card row re-plans

    func testPickingAnotherCardRechecksDuplicatesWithoutReadingThePDF() throws {
        let ledger = [onStatement(id: 41, "Padaria Teste", cents: 1_313, day: 16)]   // on card 8
        let cards = [card(id: 8, last4: "1111"), card(id: 9, last4: "2222")]
        let first = try plan(existing: ledger, cards: cards)
        XCTAssertEqual(first.rows[1].disposition, .duplicateExact(existingId: 41))

        let file = LoadedFile(displayName: "fatura.pdf", byteCount: 1, sha256: "sha-replan-\(UUID())", data: Data())
        let vm = ImportReviewViewModel(
            file: file, plan: first, cardsProvider: { cards }, statementLookup: { _, _ in nil },
            ledgerProvider: { ledger })
        XCTAssertEqual(vm.chosenCard?.id, 8)

        vm.chooseCard(.card(id: 9))
        XCTAssertEqual(vm.chosenCard?.id, 9)
        XCTAssertEqual(vm.plan.rows[1].disposition, .insert, "card 9 has no Padaria row")

        vm.chooseCard(.none)
        XCTAssertNil(vm.chosenCard)
        XCTAssertEqual(vm.cardNote, "import.review.card.noneNote".localized)
        XCTAssertEqual(vm.plan.faturaCard?.applyChoice, FaturaCardChoice.none)
    }

    func testTheBankAndCardRowsLeadAndNotOnBillCloses() throws {
        let ledger = [onStatement(id: 43, "Farmacia Teste", cents: 4_712, day: 18)]
        let cards = [card(id: 8, last4: "1111")]
        let file = LoadedFile(displayName: "fatura.pdf", byteCount: 1, sha256: "sha-sections-\(UUID())", data: Data())
        let vm = ImportReviewViewModel(
            file: file, plan: try plan(existing: ledger, cards: cards), cardsProvider: { cards },
            statementLookup: { _, _ in self.statement(total: 4_712, paid: false) }, ledgerProvider: { ledger })
        // Step 1 holds the bank and card rows; step 2 the rows, with "not on the bill" last.
        let kinds = vm.sections.map(\.kind)
        XCTAssertEqual(vm.step, .bank)
        XCTAssertTrue(kinds.first?.isBank == true)
        XCTAssertTrue(kinds.dropFirst().first?.isCard == true)
        vm.goNext()
        XCTAssertEqual(vm.step, .transactions)
        XCTAssertTrue(vm.sections.last?.kind.isNotOnBill == true)
        XCTAssertEqual(vm.sections.last?.ledgerRows.compactMap(\.id), [43])
    }

    // MARK: - Cards step on a fatura

    /// A fatura row is on its own card's bill already. Tapping it with that card picked must not
    /// move it to a bill picked by purchase date. Another card still takes it, and back again
    /// returns it to the file's bill. (A bill payment tied to a card: ImportReviewStepsTests.)
    func testAFaturaRowStaysOnItsOwnBillWhenTappedWithItsOwnCard() throws {
        let cards = [card(id: 8, last4: "1111"), card(id: 9, last4: "2222")]
        let file = LoadedFile(displayName: "fatura.pdf", byteCount: 1, sha256: "sha-toggle-\(UUID())", data: Data())
        let vm = ImportReviewViewModel(
            file: file, plan: try plan(existing: [], cards: cards), cardsProvider: { cards },
            statementLookup: { _, _ in nil }, ledgerProvider: { [] })
        XCTAssertEqual(vm.chosenCard?.id, 8)
        XCTAssertEqual(vm.activeCardId, 8)
        let loja = try XCTUnwrap(vm.plan.rows.first { vm.title(for: $0).lowercased().hasPrefix("loja") })
        XCTAssertEqual(vm.cardId(for: loja), 8, "on the file's card to start")

        vm.toggleCard(for: loja)
        XCTAssertNil(vm.overrides.override(for: loja.fingerprint)?.cardId, "never a per-row card for its own card")
        XCTAssertEqual(vm.cardId(for: loja), 8)

        vm.setActiveCard(9)
        vm.toggleCard(for: loja)
        XCTAssertEqual(vm.cardId(for: loja), 9)
        vm.setActiveCard(8)
        vm.toggleCard(for: loja)
        XCTAssertNil(vm.overrides.override(for: loja.fingerprint)?.cardId)
        XCTAssertEqual(vm.cardId(for: loja), 8)
    }

    // MARK: - Installments on the review screen

    /// A fatura "3/10" row says that installments 4 to 10 go on the coming months too.
    func testAnInstallmentRowSaysTheFutureOnesAreAddedToo() throws {
        let cards = [card(id: 8, last4: "1111")]
        let file = LoadedFile(displayName: "fatura.pdf", byteCount: 1, sha256: "sha-inst-\(UUID())", data: Data())
        let vm = ImportReviewViewModel(
            file: file, plan: try plan(existing: [], cards: cards), cardsProvider: { cards },
            statementLookup: { _, _ in nil }, ledgerProvider: { [] })
        let moveis = try XCTUnwrap(vm.plan.rows.first { vm.title(for: $0).lowercased().hasPrefix("moveis") })
        let padaria = try XCTUnwrap(vm.plan.rows.first { vm.title(for: $0).lowercased().hasPrefix("padaria") })
        XCTAssertEqual(vm.installment(for: moveis), InstallmentHint(index: 3, total: 10))
        XCTAssertNil(vm.installment(for: padaria), "a one-off purchase has no note")
        vm.toggleInclusion(of: moveis)
        XCTAssertNil(vm.installment(for: moveis), "a skipped row writes nothing, so it has no note")
        vm.toggleInclusion(of: moveis)
        XCTAssertEqual(vm.installment(for: moveis), InstallmentHint(index: 3, total: 10))

        XCTAssertEqual(ImportRowCell.installmentText(InstallmentHint(index: 3, total: 10)),
                       String(format: "import.review.installment.series".localized, 3, 10))
    }
}
