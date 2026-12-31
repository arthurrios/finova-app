//
//  StatementReconcilerTests.swift
//  FinovaTests
//
//  PDF import, step 3: the reconciler, the balance-break badge, and the review banner. Every value
//  here is made up.
//

import XCTest

@testable import Finova

final class StatementReconcilerTests: XCTestCase {

    private func day(_ d: Int) -> Date { StatementHeaderReader.makeDate(day: d, month: 7, year: 2026)! }

    private func row(_ d: Int, _ cents: Int, balance: Int? = nil, _ text: String = "LOJA TESTE") -> StatementRow {
        StatementRow(date: day(d), description: text, signedCents: cents, balanceCents: balance, raw: text, page: 0)
    }

    private func extrato(open: Int? = nil, close: Int? = nil, inTotal: Int? = nil, out: Int? = nil,
                         interest: Int? = nil) -> StatementDocumentInfo {
        var info = StatementDocumentInfo()
        info.kind = .extrato
        info.openingBalanceCents = open
        info.closingBalanceCents = close
        info.totalInCents = inTotal
        info.totalOutCents = out
        info.interestCents = interest
        return info
    }

    // MARK: - Extrato

    func testExtratoMatchesWhenEveryPrintedFigureAgrees() {
        let rows = [row(3, 50_000), row(4, -12_345), row(5, -2_713)]
        let result = StatementReconciler.reconcile(
            rows, info: extrato(open: 100_000, close: 134_942, inTotal: 50_000, out: 15_058))
        XCTAssertEqual(result.status, .match)
        XCTAssertEqual(result.checks.map(\.kind), [.closingBalance, .totalOut, .totalIn])
        XCTAssertEqual(result.shown?.printedCents, 134_942)
        XCTAssertEqual(result.differenceCents, 0)
    }

    func testHeaderInterestBecomesOneIncomeRow() {
        let rows = [row(3, 50_000), row(4, -12_345)]
        var info = extrato(open: 100_000, close: 137_656, inTotal: 50_000, out: 12_345, interest: 1)
        info.periodEnd = day(31)

        // Without the interest row, the balance is 1 cent short.
        let without = StatementReconciler.reconcile(rows, info: info)
        XCTAssertEqual(without.status, .mismatch)
        XCTAssertEqual(without.shown?.kind, .closingBalance)
        XCTAssertEqual(without.differenceCents, -1)

        let withRow = PDFImportEngine.withInterestRow(rows, info: info)
        XCTAssertEqual(withRow.count, 3)
        XCTAssertEqual(withRow.last?.signedCents, 1)
        XCTAssertEqual(withRow.last?.date, day(31))
        XCTAssertEqual(withRow.last?.description, "Rendimento")
        // The balance counts it; "Total de entradas" lists movements only, so it leaves it out.
        XCTAssertEqual(StatementReconciler.reconcile(withRow, info: info, headerRows: [2]).status, .match)
        XCTAssertEqual(StatementReconciler.reconcile(withRow, info: info).shown?.kind, .totalIn)
    }

    func testInterestIsNotAddedTwiceOrWhenZero() {
        var info = extrato(interest: 1)
        info.periodEnd = day(31)
        let listed = [row(3, 50_000), row(4, 1, "RENDIMENTO")]
        XCTAssertEqual(PDFImportEngine.withInterestRow(listed, info: info).count, 2)

        info.interestCents = 0
        XCTAssertEqual(PDFImportEngine.withInterestRow([row(3, 50_000)], info: info).count, 1)

        var fatura = StatementDocumentInfo()
        fatura.kind = .fatura
        fatura.interestCents = 1
        XCTAssertEqual(PDFImportEngine.withInterestRow([row(3, -500)], info: fatura).count, 1)
    }

    func testABillPaymentRowStillCountsInTheExtratoTotals() {
        // The payment is left out of the import, but it left the account.
        let rows = [row(3, 50_000), row(10, -27_100, "PAGAMENTO DE FATURA"), row(12, -1_234)]
        let result = StatementReconciler.reconcile(
            rows, info: extrato(open: 10_000, close: 31_666, inTotal: 50_000, out: 28_334))
        XCTAssertEqual(result.status, .match)
    }

    func testTheFirstFailingCheckIsShown() {
        let rows = [row(3, 50_000), row(4, -12_345)]
        let result = StatementReconciler.reconcile(
            rows, info: extrato(open: 100_000, close: 137_655, inTotal: 50_000, out: 12_000))
        XCTAssertEqual(result.status, .mismatch)
        XCTAssertEqual(result.shown?.kind, .totalOut)
        XCTAssertEqual(result.shown?.computedCents, 12_345)
        XCTAssertEqual(result.differenceCents, 345)
    }

    func testNoPrintedTotalIsNoTotal() {
        let result = StatementReconciler.reconcile([row(3, -1_234)], info: extrato())
        XCTAssertEqual(result.status, .noTotal)
        XCTAssertNil(result.shown)
    }

    // MARK: - Fatura

    func testFaturaWithPreviousBillCountsThePaymentReceived() {
        var info = StatementDocumentInfo()
        info.kind = .fatura
        info.previousDueCents = 41_000
        info.totalDueCents = 15_058
        let rows = [row(2, 41_000, "PAGAMENTO RECEBIDO"), row(5, -12_345), row(8, -2_713)]
        XCTAssertEqual(StatementReconciler.reconcile(rows, info: info, paymentRows: [0]).status, .match)
    }

    func testFaturaWithoutPreviousBillLeavesThePaymentOut() {
        var info = StatementDocumentInfo()
        info.kind = .fatura
        info.totalDueCents = 14_558
        let rows = [row(2, 41_000, "PAGAMENTO RECEBIDO"), row(5, -12_345), row(8, -2_713),
                    row(9, 500, "ESTORNO LOJA")]
        XCTAssertEqual(StatementReconciler.reconcile(rows, info: info, paymentRows: [0]).status, .match)
        XCTAssertEqual(StatementReconciler.reconcile(rows, info: info).status, .mismatch,
                       "without knowing the payment row, the formula cannot leave it out")
    }

    func testDatedFaturaPaymentsAreBillPayments() {
        XCTAssertTrue(PDFImportEngine.isFaturaPayment("Pagamento em 12 SET"))
        XCTAssertTrue(PDFImportEngine.isFaturaPayment("Pagamento em 3 de out"))
        XCTAssertTrue(PDFImportEngine.isFaturaPayment("PAGAMENTO RECEBIDO"))
        XCTAssertFalse(PDFImportEngine.isFaturaPayment("PAGAMENTO EM LOJA TESTE"))
        XCTAssertFalse(PDFImportEngine.isFaturaPayment("ESTORNO LOJA TESTE"))
    }

    func testAFaturaBillPaymentIsFiledAsCreditCard() throws {
        let fatura = SyntheticPDF.make(pages: [[
            PDFText(x: 40, y: 40, text: "BANCO TESTE - Fatura do cartão"),
            PDFText(x: 40, y: 60, text: "Vencimento: 10/10/2026"),
            PDFText(x: 40, y: 120, text: "12 SET"), PDFText(x: 110, y: 120, text: "Pagamento em 12 SET"),
            PDFText(x: 400, y: 120, text: "-321,09"),
            PDFText(x: 40, y: 136, text: "15 SET"), PDFText(x: 110, y: 136, text: "LOJA TESTE"),
            PDFText(x: 400, y: 136, text: "123,45"),
        ]])
        let plan = try PDFImportEngine.makePlan(CSVImportEngine.Input(
            filename: "fatura.pdf", data: fatura, alreadyImported: [], existing: []))
        XCTAssertEqual(plan.rows[0].disposition, .statementPayment)
        XCTAssertEqual(plan.rows[0].categorySuggestion?.category, .creditCard)
        XCTAssertEqual(plan.rows[0].parsed?.title.title, "import.billPaymentTitle".localized)
        XCTAssertEqual(plan.rows[1].parsed?.title.title, "Loja Teste")
        XCTAssertNotEqual(plan.rows[1].categorySuggestion?.category, .creditCard)
    }

    func testAFaturaBillPaymentKeepsTheUsersOwnCategory() {
        let history = CategorySuggestion(category: .miscellaneous, source: .history, confidence: 0.95)
        XCTAssertEqual(PDFImportEngine.faturaPaymentCategory(history), history)
        let fallback = CategorySuggestion(category: .miscellaneous, source: .fallback, confidence: 0.1)
        XCTAssertEqual(PDFImportEngine.faturaPaymentCategory(fallback)?.category, .creditCard)
        XCTAssertEqual(PDFImportEngine.faturaPaymentCategory(nil)?.category, .creditCard)
    }

    func testTheBannerNamesTheFigureItChecked() {
        XCTAssertFalse(ImportReviewViewModel.checkName(.closingBalance).hasPrefix("import."))
        XCTAssertNotEqual(ImportReviewViewModel.checkName(.closingBalance), ImportReviewViewModel.checkName(.totalDue))
    }

    // MARK: - Running balance

    func testABreakMarksOnlyTheRowWhereTheBalanceStopsFollowing() {
        let rows = [
            row(3, -1_000, balance: 9_000),
            row(4, -2_000, balance: 7_000),
            row(5, -500, balance: 6_000),   // a 500 row is missing before this one
            row(6, -1_000, balance: 5_000),
        ]
        XCTAssertEqual(StatementReconciler.balanceBreaks(rows, opening: 10_000), [2])
    }

    func testNewestFirstListsAreReadInTheirOwnOrder() {
        let rows = [
            row(6, -1_000, balance: 5_000),
            row(5, -1_000, balance: 6_000),
            row(4, -2_000, balance: 7_000),
            row(3, -1_000, balance: 9_000),
        ]
        XCTAssertEqual(StatementReconciler.balanceBreaks(rows, opening: nil), [])
    }

    func testALayoutThatNeverFollowsMarksNothing() {
        let rows = [
            row(3, -1_000, balance: 1),
            row(4, -2_000, balance: 2),
            row(5, -500, balance: 3),
        ]
        XCTAssertEqual(StatementReconciler.balanceBreaks(rows, opening: 10_000), [])
    }

    // MARK: - Engine and review

    func testTheEngineImportsInterestAndMarksTheBreakRow() throws {
        let texts: [PDFText] = [
            PDFText(x: 40, y: 40, text: "BANCO TESTE S.A."),
            PDFText(x: 40, y: 60, text: "Extrato - Conta: 12345-6"),
            PDFText(x: 40, y: 80, text: "Período: 01/07/2026 a 31/07/2026"),
            PDFText(x: 40, y: 96, text: "Saldo inicial"), PDFText(x: 460, y: 96, text: "123,45"),
            PDFText(x: 40, y: 108, text: "Rendimento"), PDFText(x: 460, y: 108, text: "+0,03"),
            PDFText(x: 40, y: 120, text: "Saldo final do período"), PDFText(x: 460, y: 120, text: "88,98"),
            PDFText(x: 40, y: 140, text: "15/07/2026"), PDFText(x: 110, y: 140, text: "MERCADO TESTE"),
            PDFText(x: 400, y: 140, text: "-21,37"), PDFText(x: 480, y: 140, text: "102,08"),
            PDFText(x: 40, y: 156, text: "16/07/2026"), PDFText(x: 110, y: 156, text: "POSTO TESTE"),
            PDFText(x: 400, y: 156, text: "-13,13"), PDFText(x: 480, y: 156, text: "87,96"),
        ]
        let data = SyntheticPDF.make(pages: [texts])
        let plan = try PDFImportEngine.makePlan(CSVImportEngine.Input(
            filename: "extrato.pdf", data: data, alreadyImported: [], existing: []))

        XCTAssertEqual(plan.document?.interestCents, 3)
        XCTAssertEqual(plan.rows.count, 3)
        let interest = plan.rows[2]
        XCTAssertEqual(interest.parsed?.signedCents, 3)
        XCTAssertEqual(interest.disposition, .insert, "ticked by default")
        // "Rendimento" is a Brazil rule: those load only on a phone in the Brazil region.
        let brazil = Locale.current.region?.identifier == "BR"
        XCTAssertEqual(interest.categorySuggestion?.category, brazil ? .investments : .miscellaneous)

        let result = try XCTUnwrap(plan.reconciliation)
        XCTAssertEqual(result.status, .match, "123,45 − 34,50 + 0,03 = 88,98")
        // The second row's printed balance should be 88,95: it breaks.
        XCTAssertEqual(result.balanceBreaks, [1])
        XCTAssertFalse(plan.rows[0].warnings.contains(.balanceBreak))
        XCTAssertTrue(plan.rows[1].warnings.contains(.balanceBreak))
    }

    func testCategoryRefinementKeepsTheStatementInfoAndItsReconciliation() {
        var plan = ImportPlan(
            source: ImportSource(filename: "f.pdf", byteCount: 1, sha256: "x", encoding: "pdf-text",
                                 dialect: CSVDialect(delimiter: "\t"), wasLossy: false),
            schema: PDFImportEngine.schema(for: .fatura), confidence: PDFImportEngine.confidence,
            rows: [ImportRow(id: 1, rawCells: [], fingerprint: "fp", parsed: nil, disposition: .insert,
                             categorySuggestion: CategorySuggestion(category: .miscellaneous, source: .fallback, confidence: 0.1),
                             warnings: [])])
        var info = StatementDocumentInfo()
        info.kind = .fatura
        plan.document = info
        plan.reconciliation = StatementReconciler.reconcile([], info: info)

        let refined = ModelCategoryRefinement.apply([1: .groceries], to: plan, overrides: ImportOverrides())
        XCTAssertEqual(refined.rows.first?.categorySuggestion?.source, .model)
        XCTAssertEqual(refined.document, info, "a fatura keeps its card link and installments")
        XCTAssertEqual(refined.reconciliation, plan.reconciliation)
    }
}
