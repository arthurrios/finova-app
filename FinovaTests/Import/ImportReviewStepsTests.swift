//
//  ImportReviewStepsTests.swift
//  FinovaTests
//
//  The review is four steps: file, transactions, cards, final review. A bank CSV has no file
//  step. The cards step puts rows on a card; the final step says where each row goes.
//

import XCTest
@testable import Finova

final class ImportReviewStepsTests: XCTestCase {

    private let csv = """
    Data;Descrição;Valor;Saldo
    15/11/2026;PAGAMENTO DE FATURA;-512,34;487,66
    16/11/2026;PADARIA TESTE;-12,34;475,32
    17/11/2026;MERCADO TESTE;-27,13;448,19
    18/11/2026;SALARIO TESTE;1.000,00;1.448,19
    """

    private func card(id: Int, name: String) -> CreditCard {
        CreditCard(
            id: id, name: name, lastFourDigits: "\(1000 + id)", cardBrand: .other, closingDay: 3,
            dueDay: 10, creditLimit: nil, cardColor: .blue, userId: "user-teste", isDeleted: false,
            isDefault: false, createdAt: Date(), updatedAt: Date(), sharedGroupId: nil, createdByUid: nil)
    }

    private func makeViewModel(cards: [CreditCard]) throws -> ImportReviewViewModel {
        let plan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "extrato.csv", data: Data(csv.utf8), alreadyImported: [], existing: []))
        let file = LoadedFile(displayName: "extrato.csv", byteCount: 1, sha256: "sha-steps-\(UUID())", data: Data())
        return ImportReviewViewModel(file: file, plan: plan, cardsProvider: { cards }, ledgerProvider: { [] })
    }

    func testABankCSVHasThreeStepsAndBackStopsAtTheFirst() throws {
        let vm = try makeViewModel(cards: [])
        XCTAssertEqual(vm.steps, [.transactions, .cards, .final])
        XCTAssertEqual(vm.stepNumber, 1)
        XCTAssertFalse(vm.goBack())
        vm.goNext(); vm.goNext()
        XCTAssertTrue(vm.isFinalStep)
        vm.goNext()
        XCTAssertEqual(vm.step, .final, "no step after the last")
    }

    func testTheCardsStepListsExpensesAndBillPaymentsButNotIncome() throws {
        let vm = try makeViewModel(cards: [card(id: 7, name: "Nubank")])
        vm.go(to: .cards)
        let expenses = try XCTUnwrap(vm.sections.first { if case .cardAssign = $0.kind { return true }; return false })
        XCTAssertEqual(expenses.rows.compactMap { $0.parsed?.signedCents }, [-1234, -2713])
        let payments = try XCTUnwrap(vm.sections.first { if case .billPaymentAssign = $0.kind { return true }; return false })
        XCTAssertEqual(payments.rows.count, 1)
    }

    func testTappingARowPutsItOnThePickedCardAndTappingAgainTakesItOff() throws {
        let vm = try makeViewModel(cards: [card(id: 7, name: "Nubank"), card(id: 9, name: "Inter")])
        XCTAssertEqual(vm.activeCardId, 7, "the first card is picked to start")
        vm.go(to: .cards)
        let padaria = try XCTUnwrap(vm.plan.rows.first { $0.parsed?.signedCents == -1234 })

        vm.setActiveCard(9)
        vm.toggleCard(for: padaria)
        XCTAssertEqual(vm.cardId(for: padaria), 9)
        XCTAssertEqual(vm.activeCardCount, 1)
        XCTAssertEqual(vm.plan.resolve(with: vm.overrides).rows.first { $0.fingerprint == padaria.fingerprint }?.cardId, 9)

        vm.toggleCard(for: padaria)
        XCTAssertNil(vm.cardId(for: padaria))
    }

    func testTheFinalStepGroupsRowsByWhereTheyGo() throws {
        let vm = try makeViewModel(cards: [card(id: 7, name: "Nubank")])
        let padaria = try XCTUnwrap(vm.plan.rows.first { $0.parsed?.signedCents == -1234 })
        let payment = try XCTUnwrap(vm.plan.rows.first { $0.disposition == .statementPayment })
        vm.go(to: .cards)
        vm.toggleCard(for: padaria)
        vm.toggleCard(for: payment)

        let lines = vm.summaryLines
        XCTAssertEqual(lines.first?.title, "import.summary.account".localized)
        XCTAssertEqual(lines.first?.amount, 100_000 - 2713, "salary in, market out")
        XCTAssertTrue(lines.contains { $0.step == .cards && $0.amount == -1234 })
        XCTAssertTrue(lines.contains { $0.title == String(format: "import.summary.billPaid".localized, "Nubank") })
        XCTAssertTrue(vm.canApply)
    }
}
