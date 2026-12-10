//
//  FaturaCardTests.swift
//  FinovaTests
//
//  PDF import step 4 (plan §6.1, §6.1b, §6.2b): card sections, the card the fatura goes on, and
//  duplicates checked against that card only. All values are made up.
//

import XCTest
@testable import Finova

final class FaturaCardTests: XCTestCase {

    // MARK: - Made-up faturas

    /// A main card, an adicional and a virtual card. The virtual card's subtotal is printed wrong
    /// on purpose when `wrongVirtual` is set.
    private func threeSectionFatura(wrongVirtual: Bool = false, subtotals: Bool = true) -> Data {
        var page: [PDFText] = [
            PDFText(x: 40, y: 40, text: "BANCO TESTE - Fatura do cartão"),
            PDFText(x: 40, y: 56, text: "Cartão •••• 1111"),
            PDFText(x: 40, y: 72, text: "Vencimento: 10/10/2026"),
            PDFText(x: 40, y: 100, text: "Cartão final 1111 - TITULAR TESTE"),
            PDFText(x: 40, y: 120, text: "15 SET"), PDFText(x: 110, y: 120, text: "LOJA TESTE"),
            PDFText(x: 400, y: 120, text: "21,47"),
            PDFText(x: 40, y: 136, text: "16 SET"), PDFText(x: 110, y: 136, text: "PADARIA TESTE"),
            PDFText(x: 400, y: 136, text: "13,13"),
            PDFText(x: 40, y: 170, text: "Cartão adicional final 2222 - FAMILIA TESTE"),
            PDFText(x: 40, y: 190, text: "15 SET"), PDFText(x: 110, y: 190, text: "LOJA TESTE"),
            PDFText(x: 400, y: 190, text: "21,47"),
            PDFText(x: 40, y: 230, text: "Cartão virtual final 3333"),
            PDFText(x: 40, y: 250, text: "17 SET"), PDFText(x: 110, y: 250, text: "STREAMING TESTE"),
            PDFText(x: 400, y: 250, text: "28,77"),
            PDFText(x: 40, y: 266, text: "18 SET"), PDFText(x: 110, y: 266, text: "ESTORNO STREAMING TESTE"),
            PDFText(x: 400, y: 266, text: "7,30"),
        ]
        if subtotals {
            page += [
                PDFText(x: 40, y: 152, text: "Total do cartão final 1111"), PDFText(x: 400, y: 152, text: "34,60"),
                PDFText(x: 40, y: 206, text: "Total do cartão final 2222"), PDFText(x: 400, y: 206, text: "21,47"),
                PDFText(x: 40, y: 282, text: "Total do cartão final 3333"),
                PDFText(x: 400, y: 282, text: wrongVirtual ? "31,47" : "21,47"),
            ]
        }
        return SyntheticPDF.make(pages: [page])
    }

    private func plan(
        _ data: Data, existing: [Transaction] = [], cards: [CreditCard] = [],
        choice: FaturaCardChoice = .automatic
    ) throws -> ImportPlan {
        var input = CSVImportEngine.Input(filename: "fatura.pdf", data: data, alreadyImported: [], existing: existing)
        input.cards = cards
        input.cardChoice = choice
        return try PDFImportEngine.makePlan(input)
    }

    private func card(id: Int, last4: String, isDefault: Bool = false, deleted: Bool = false) -> CreditCard {
        CreditCard(
            id: id, name: "Cartão Teste \(id)", lastFourDigits: last4, cardBrand: .other,
            closingDay: 3, dueDay: 10, creditLimit: nil, cardColor: .blue, userId: "user-teste",
            isDeleted: deleted, isDefault: isDefault, createdAt: Date(), updatedAt: Date(),
            sharedGroupId: nil, createdByUid: nil)
    }

    private func ledgerRow(id: Int, _ title: String, cents: Int, day: Int, cardId: Int?) -> Transaction {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 9; parts.day = day; parts.hour = 12
        let date = Calendar.current.date(from: parts)!
        return Transaction(data: UITransactionData(
            id: id, title: title, amount: cents, dateTimestamp: Int(date.timeIntervalSince1970),
            budgetMonthDate: date.monthAnchor, isRecurring: nil, hasInstallments: nil,
            parentTransactionId: nil, installmentNumber: nil, totalInstallments: nil,
            originalAmount: nil, creditCardId: cardId, category: .miscellaneous, type: .expense))
    }

    // MARK: - Sections (§6.1b)

    func testEveryRowKnowsItsCardSection() throws {
        let plan = try plan(threeSectionFatura())
        XCTAssertEqual(plan.cardSections.map(\.last4), ["1111", "2222", "3333"])
        XCTAssertEqual(plan.rows.count, 5)
        XCTAssertEqual(plan.rows.map { plan.rowCardLast4[$0.id] }, ["1111", "1111", "2222", "3333", "3333"])
        XCTAssertEqual(plan.cardSections[2].label, "Cartão virtual final 3333")
    }

    func testEachSectionSubtotalIsCheckedAlone() throws {
        let good = try plan(threeSectionFatura()).reconciliation!
        XCTAssertEqual(good.sectionChecks.map(\.last4), ["1111", "2222", "3333"])
        XCTAssertTrue(good.sectionChecks.allSatisfy(\.matches))

        let bad = try plan(threeSectionFatura(wrongVirtual: true)).reconciliation!
        XCTAssertEqual(bad.sectionChecks.filter { !$0.matches }.map(\.last4), ["3333"])
        XCTAssertEqual(bad.sectionChecks.last?.computedCents, 2_147)
        XCTAssertEqual(bad.sectionChecks.last?.printedCents, 3_147)
    }

    func testNoSubtotalsMeansNoSectionChecks() throws {
        let plan = try plan(threeSectionFatura(subtotals: false))
        XCTAssertEqual(plan.cardSections.count, 3)
        XCTAssertTrue(plan.reconciliation!.sectionChecks.isEmpty)
    }

    func testTheSamePurchaseOnTwoCardsIsTwoRows() throws {
        let plan = try plan(threeSectionFatura())
        // R$ 21,47 at LOJA TESTE on the 15th, on the main card and on the adicional.
        XCTAssertNotEqual(plan.rows[0].fingerprint, plan.rows[2].fingerprint)
        XCTAssertEqual(plan.rows[2].disposition, .insert)
    }

    // MARK: - Which card (§6.1)

    func testThePrintedMainCardWins() throws {
        let plan = try plan(threeSectionFatura(), cards: [card(id: 7, last4: "2222"), card(id: 8, last4: "1111")])
        XCTAssertEqual(plan.faturaCard?.cardId, 8)
        XCTAssertEqual(plan.faturaCard?.matchedLast4, "1111")
    }

    func testAnySectionCanPickTheCard() throws {
        let plan = try plan(threeSectionFatura(), cards: [card(id: 7, last4: "3333")])
        XCTAssertEqual(plan.faturaCard?.cardId, 7)
        XCTAssertEqual(plan.faturaCard?.matchedLast4, "3333")
    }

    func testNoMatchingCardMeansNoCard() throws {
        let plan = try plan(
            threeSectionFatura(), cards: [card(id: 7, last4: "9999"), card(id: 8, last4: "1111", deleted: true)])
        XCTAssertNotNil(plan.faturaCard)
        XCTAssertNil(plan.faturaCard?.cardId)
    }

    func testTheUsersPickWins() throws {
        let cards = [card(id: 8, last4: "1111")]
        XCTAssertEqual(try plan(threeSectionFatura(), cards: cards, choice: .card(id: 9)).faturaCard?.cardId, 9)
        XCTAssertNil(try plan(threeSectionFatura(), cards: cards, choice: .none).faturaCard?.cardId)
    }

    func testNoMatchAtReadTimeStaysAutomaticForApply() throws {
        // The user reads the file before creating the card: apply must still look for it.
        XCTAssertEqual(try plan(threeSectionFatura()).faturaCard?.applyChoice, .automatic)
        XCTAssertEqual(try plan(threeSectionFatura(), cards: [card(id: 8, last4: "1111")]).faturaCard?.applyChoice, .card(id: 8))
        XCTAssertEqual(try plan(threeSectionFatura(), cards: [card(id: 8, last4: "1111")], choice: .none).faturaCard?.applyChoice, FaturaCardChoice.none)
    }

    func testSeveralCardsWithTheSameDigitsPickTheDefault() {
        let cards = [card(id: 3, last4: "1111"), card(id: 5, last4: "1111", isDefault: true)]
        XCTAssertEqual(PDFImportEngine.matchCard(cards, last4: "1111")?.id, 5)
        XCTAssertEqual(PDFImportEngine.matchCard([card(id: 6, last4: "1111"), card(id: 4, last4: "1111")], last4: "1111")?.id, 4)
    }

    // MARK: - Duplicates on the same card only (§6.2b)

    func testAHandEnteredRowOnTheSameCardIsADuplicate() throws {
        let existing = [ledgerRow(id: 41, "Padaria Teste", cents: 1_313, day: 16, cardId: 8)]
        let plan = try plan(threeSectionFatura(), existing: existing, cards: [card(id: 8, last4: "1111")])
        XCTAssertEqual(plan.rows[1].disposition, .duplicateExact(existingId: 41))
    }

    func testTheSameAmountOnAnotherCardIsNotADuplicate() throws {
        let existing = [ledgerRow(id: 41, "Padaria Teste", cents: 1_313, day: 16, cardId: 99)]
        let plan = try plan(threeSectionFatura(), existing: existing, cards: [card(id: 8, last4: "1111")])
        XCTAssertEqual(plan.rows[1].disposition, .insert)
    }

    func testAHandEnteredRowTwoDaysOffWithAnotherTitleIsALikelyDuplicate() throws {
        let existing = [ledgerRow(id: 42, "Padaria Teste Centro", cents: 1_313, day: 14, cardId: 8)]
        let plan = try plan(threeSectionFatura(), existing: existing, cards: [card(id: 8, last4: "1111")])
        guard case .duplicateLikely(let id, _) = plan.rows[1].disposition else {
            return XCTFail("expected a likely duplicate, got \(plan.rows[1].disposition)")
        }
        XCTAssertEqual(id, 42)
    }

    func testWithNoCardOnlyRowsOnNoCardCount() throws {
        let onCard = [ledgerRow(id: 41, "Padaria Teste", cents: 1_313, day: 16, cardId: 8)]
        XCTAssertEqual(try plan(threeSectionFatura(), existing: onCard).rows[1].disposition, .insert)
        let loose = [ledgerRow(id: 43, "Padaria Teste", cents: 1_313, day: 16, cardId: nil)]
        XCTAssertEqual(try plan(threeSectionFatura(), existing: loose).rows[1].disposition, .duplicateExact(existingId: 43))
    }

    func testAnExtratoStillChecksEveryRow() throws {
        let extrato = SyntheticPDF.make(pages: [[
            PDFText(x: 40, y: 40, text: "BANCO TESTE extrato"),
            PDFText(x: 40, y: 56, text: "Conta: 1234-5"),
            PDFText(x: 40, y: 120, text: "16/09/2026"), PDFText(x: 110, y: 120, text: "PADARIA TESTE"),
            PDFText(x: 400, y: 120, text: "-13,13"),
        ]])
        let existing = [ledgerRow(id: 41, "Padaria Teste", cents: 1_313, day: 16, cardId: 8)]
        let plan = try plan(extrato, existing: existing)
        XCTAssertNil(plan.faturaCard)
        XCTAssertEqual(plan.rows[0].disposition, .duplicateExact(existingId: 41))
    }
}
