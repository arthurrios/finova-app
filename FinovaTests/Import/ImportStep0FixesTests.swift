//
//  ImportStep0FixesTests.swift
//  FinovaTests
//
//  Step 0 of the PDF import plan: CSV/inference/planner bugs B2, B3, B4, B5, B6, B7, B9, B10, B11,
//  B12, B20. Pure: no database. All values are made up.
//

import XCTest

@testable import Finova

final class ImportStep0FixesTests: XCTestCase {

    private func input(
        _ text: String, filename: String = "extrato.csv", existing: [Transaction] = []
    ) -> CSVImportEngine.Input {
        CSVImportEngine.Input(filename: filename, data: Data(text.utf8),
                              alreadyImported: [], existing: existing)
    }

    private func plan(_ text: String, existing: [Transaction] = []) throws -> ImportPlan {
        try CSVImportEngine.makePlan(input(text, existing: existing))
    }

    private func dateOf(_ text: String) -> Date {
        DateFieldParser.parse(text, spec: DateFormatSpec(pattern: "dd/MM/yyyy")) ?? Date()
    }

    private func transaction(_ title: String, cents: Int, type: TransactionType, on day: String) -> Transaction {
        let date = dateOf(day)
        return Transaction(data: UITransactionData(
            id: Int.random(in: 1...1_000_000), title: title, amount: cents,
            dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor,
            isRecurring: nil, hasInstallments: nil, parentTransactionId: nil, installmentNumber: nil,
            totalInstallments: nil, originalAmount: nil, category: .miscellaneous, type: type))
    }

    // MARK: - B2: a CSV row of the wrong width is shown as failed

    func testB2CSVRowWithAnUnquotedSeparatorFailsAsShortRow() throws {
        let text = """
        Data;Descrição;Valor;Saldo
        01/07/2026;LOJA A;-10,00;990,00
        02/07/2026;LOJA B; FILIAL 2;-20,00;970,00
        03/07/2026;LOJA C;-30,00;940,00
        04/07/2026;LOJA D;100,00;1.040,00
        """
        let result = try plan(text)
        XCTAssertEqual(result.rows.count, 4, "the broken row is listed, not dropped")
        let broken = try XCTUnwrap(result.rows.first { $0.id == 3 })
        XCTAssertEqual(broken.disposition, .failed(.shortRow(expected: 4, got: 5)))
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-1000, -3000, 10000])
    }

    // MARK: - B3: debit first when no header decides

    func testB3UnlabeledPairTakesTheLeftColumnAsDebitAndAsks() throws {
        let text = """
        01/07/2026;LOJA A;50,00;
        02/07/2026;EMPRESA B;;3.000,00
        03/07/2026;LOJA C;12,30;
        04/07/2026;LOJA D;150,00;
        05/07/2026;AMIGO E;;80,00
        """
        let result = try plan(text)
        XCTAssertEqual(result.schema.signConvention, .separateDebitCredit)
        XCTAssertEqual(result.schema.roles[2], .debit)
        XCTAssertEqual(result.schema.roles[3], .credit)
        XCTAssertLessThan(result.confidence.signConvention.score, 0.6, "nothing proves the direction")
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-5000, 300000, -1230, -15000, 8000])
    }

    func testB3HeadersDecideTheDirectionEitherWay() throws {
        let paidInFirst = """
        Date,Description,Paid in,Paid out
        2026-07-01,Shop A,,50.00
        2026-07-02,Employer,3000.00,
        2026-07-03,Shop B,,12.30
        2026-07-04,Shop C,,150.00
        """
        let result = try plan(paidInFirst)
        XCTAssertEqual(result.schema.roles[2], .credit)
        XCTAssertEqual(result.schema.roles[3], .debit)
        XCTAssertEqual(result.confidence.signConvention.score, 1.0)
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-5000, 300000, -1230, -15000])
    }

    // MARK: - B4: a balance column filled on some rows is not a credit column

    func testB4ValorAndSaldoWithDailyBalanceRows() throws {
        let text = """
        Data;Descrição;Valor;Saldo
        01/07/2026;LOJA A;-50,00;
        01/07/2026;SALDO DO DIA;;950,00
        02/07/2026;EMPRESA B;1.000,00;
        02/07/2026;SALDO DO DIA;;1.950,00
        03/07/2026;LOJA C;-10,00;
        03/07/2026;SALDO DO DIA;;1.940,00
        """
        let result = try plan(text)
        XCTAssertNotEqual(result.schema.signConvention, .separateDebitCredit)
        XCTAssertEqual(result.schema.roles[2], .amount)
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-5000, 100000, -1000])
        let balanceRows = result.rows.filter { $0.disposition == .failed(.balanceLine) }
        XCTAssertEqual(balanceRows.count, 3)
    }

    // MARK: - B5: twins already in the ledger

    private let twinsHeader = "Data;Descrição;Débito;Crédito\n"
    /// Days above 12 prove dd/MM; ten rows keep the debit/credit pair test above 90 % even with
    /// one odd row.
    private let filler = """
    20/07/2026;LOJA A;10,00;
    21/07/2026;EMPRESA B;;500,00
    22/07/2026;LOJA C;20,00;
    23/07/2026;LOJA E;11,00;
    24/07/2026;LOJA F;12,00;
    25/07/2026;LOJA G;13,00;
    26/07/2026;AMIGO H;;14,00
    27/07/2026;LOJA I;15,00;
    28/07/2026;LOJA J;16,00;
    """

    func testB5TwoLedgerTwinsAbsorbTwoFileTwins() throws {
        let ledger = [transaction("Cafe Teste", cents: 800, type: .expense, on: "01/07/2026"),
                      transaction("Cafe Teste", cents: 800, type: .expense, on: "01/07/2026")]
        let text = twinsHeader + "01/07/2026;CAFE TESTE;8,00;\n01/07/2026;CAFE TESTE;8,00;\n" + filler
        let coffees = try plan(text, existing: ledger).rows.filter { $0.parsed?.signedCents == -800 }
        XCTAssertEqual(coffees.count, 2)
        XCTAssertTrue(coffees.allSatisfy { if case .duplicateExact = $0.disposition { return true }; return false },
                      "both are already in the ledger")
        XCTAssertEqual(Set(coffees.compactMap { if case .duplicateExact(let id) = $0.disposition { return id }; return nil }).count, 2,
                       "each file row uses up a different ledger row")
    }

    func testB5ThreeFileTwinsAgainstTwoInTheLedgerAddOne() throws {
        let ledger = [transaction("Cafe Teste", cents: 800, type: .expense, on: "01/07/2026"),
                      transaction("Cafe Teste", cents: 800, type: .expense, on: "01/07/2026")]
        let text = twinsHeader
            + "01/07/2026;CAFE TESTE;8,00;\n01/07/2026;CAFE TESTE;8,00;\n01/07/2026;CAFE TESTE;8,00;\n" + filler
        let coffees = try plan(text, existing: ledger).rows.filter { $0.parsed?.signedCents == -800 }
        XCTAssertEqual(coffees.count, 3)
        XCTAssertEqual(coffees.filter { $0.disposition.isIncludedByDefault }.count, 1)
    }

    // MARK: - B6: the next installment is not an exact duplicate

    func testB6NextInstallmentOfTheSamePurchaseIsNotExcluded() throws {
        let ledger = [transaction("Magalu", cents: 10000, type: .expense, on: "05/07/2026")]
        let text = twinsHeader + "05/07/2026;MAGALU 2/10;100,00;\n" + filler
        let row = try XCTUnwrap(try plan(text, existing: ledger).rows.first { $0.parsed?.signedCents == -10000 })
        if case .duplicateExact = row.disposition { XCTFail("2/10 is not last month's 1/10") }
        XCTAssertTrue(row.disposition.isIncludedByDefault)
    }

    func testB6TwoInstallmentsInOneFileAreNotTwins() throws {
        let text = twinsHeader + "05/07/2026;MAGALU 1/10;100,00;\n05/07/2026;MAGALU 2/10;100,00;\n" + filler
        let rows = try plan(text).rows.filter { $0.parsed?.signedCents == -10000 }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.disposition == .insert })
    }

    func testB6TheSameInstallmentFromANewExportIsAnExactDuplicate() throws {
        // The first import wrote "MAGALU 1/10" with its marker, so the ledger holds the marker.
        let first = try plan(twinsHeader + "05/07/2026;MAGALU 1/10;100,00;\n" + filler)
        let written = first.resolve(with: ImportOverrides()).rows
            .first { $0.model.data.amount == 10000 }
        XCTAssertEqual(written?.model.data.title, "Magalu 1/10", "the ledger title keeps the marker")

        let ledger = [transaction("Magalu 1/10", cents: 10000, type: .expense, on: "05/07/2026")]
        let again = twinsHeader + "05/07/2026;MAGALU 1/10;100,00;\n05/07/2026;MAGALU 2/10;100,00;\n" + filler
        let rows = try plan(again, existing: ledger).rows.filter { $0.parsed?.signedCents == -10000 }
        guard case .duplicateExact = rows[0].disposition else {
            return XCTFail("1/10 is already in the ledger")
        }
        if case .duplicateExact = rows[1].disposition { XCTFail("2/10 is a new installment") }
        XCTAssertTrue(rows[1].disposition.isIncludedByDefault)
    }

    // MARK: - B7: re-plan re-uses the rows already read

    func testB7ReplanOfAWorkbookReadsTheSameRows() throws {
        let data = WorkbookBuilder.xlsx([
            [.text("Data"), .text("Descrição"), .text("Valor")],
            [.date(46218), .text("LOJA A"), .text("-120,50")],
            [.date(46219), .text("LOJA B"), .text("-10,00")],
            [.date(46220), .text("EMPRESA C"), .text("1.000,00")],
        ])
        let workbookInput = CSVImportEngine.Input(filename: "a.xlsx", data: data, alreadyImported: [], existing: [])
        let first = try CSVImportEngine.makePlan(workbookInput)
        let second = try CSVImportEngine.replan(first, schema: first.schema, alreadyImported: [], existing: [])
        XCTAssertEqual(second.rows.compactMap { $0.parsed?.signedCents }, [-12050, -1000, 100000])
        XCTAssertEqual(second.rows.map(\.fingerprint), first.rows.map(\.fingerprint))
        XCTAssertTrue(second.failedRows.isEmpty)
    }

    func testB7ReplanKeepsTheDelimiterRetry() throws {
        let text = """
        15/07/2026,LOJA A,"-120,50"
        16/07/2026,LOJA B,"-10,00"
        17/07/2026,EMPRESA C,"1.000,00"
        18/07/2026,LOJA D,"-5,00"
        """
        let first = try plan(text)
        XCTAssertEqual(first.rows.compactMap { $0.parsed?.signedCents }, [-12050, -1000, 100000, -500])
        let second = try CSVImportEngine.replan(first, schema: first.schema, alreadyImported: [], existing: [])
        XCTAssertEqual(second.rows.compactMap { $0.parsed?.signedCents }, [-12050, -1000, 100000, -500])
        XCTAssertTrue(second.failedRows.isEmpty)
    }

    func testB7SepLineKeepsLineNumbersAndFingerprints() throws {
        let text = "sep=;\nData;Descrição;Valor;Saldo\n01/07/2026;LOJA A;-10,00;990,00\n02/07/2026;LOJA B;-20,00;970,00\n03/07/2026;LOJA C;-30,00;940,00\n"
        let first = try plan(text)
        let second = try CSVImportEngine.replan(input(text), schema: first.schema)
        XCTAssertEqual(first.rows.map(\.id), second.rows.map(\.id))
        XCTAssertEqual(first.rows.map(\.fingerprint), second.rows.map(\.fingerprint))
    }

    // MARK: - B9: Excel-padded preamble

    func testB9PaddedPreambleKeepsTheHeader() throws {
        let text = """
        Extrato de conta;;;
        Período: julho;;;
        ;;;
        Data;Descrição;Valor;Saldo
        01/07/2026;LOJA A;-10,00;990,00
        02/07/2026;LOJA B;-20,00;970,00
        03/07/2026;EMPRESA C;100,00;1.070,00
        """
        let result = try plan(text)
        XCTAssertTrue(result.schema.hasHeaderRow)
        XCTAssertEqual(result.schema.preambleRows, 3)
        XCTAssertTrue(result.failedRows.isEmpty, "the header is not a failed data row")
        XCTAssertEqual(result.schema.roles[3], .balance, "header hints survive")
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-1000, -2000, 10000])
    }

    // MARK: - B10: flags fold accents; roles stay consistent

    func testB10AccentedDebitFlagIsADebit() throws {
        XCTAssertTrue(ImportPlanner.isDebitFlag("DÉBITO"))
        XCTAssertTrue(ImportPlanner.isDebitFlag(" débito "))
        XCTAssertTrue(ImportPlanner.isDebitFlag("D"))
        XCTAssertFalse(ImportPlanner.isDebitFlag("CRÉDITO"))
        XCTAssertFalse(ImportPlanner.isDebitFlag(nil))

        let text = """
        Data;Descrição;Valor;Tipo
        01/07/2026;LOJA A;10,00;DÉBITO
        02/07/2026;EMPRESA B;500,00;CRÉDITO
        03/07/2026;LOJA C;20,00;DÉBITO
        04/07/2026;LOJA D;5,00;DÉBITO
        """
        let result = try plan(text)
        XCTAssertEqual(result.schema.signConvention, .indicatorColumn)
        XCTAssertEqual(result.rows.compactMap { $0.parsed?.signedCents }, [-1000, 50000, -2000, -500])
    }

    func testB10MappingKeepsRolesAndConventionsConsistent() throws {
        let text = """
        Data;Descrição;Valor;Saldo
        01/07/2026;LOJA A;-10,00;990,00
        02/07/2026;LOJA B;-20,00;970,00
        03/07/2026;EMPRESA C;100,00;1.070,00
        """
        let base = try plan(text)
        let file = LoadedFile(displayName: "a.csv", byteCount: text.utf8.count, sha256: "x", data: Data(text.utf8))
        let viewModel = ImportMappingViewModel(file: file, plan: base)

        XCTAssertFalse(viewModel.availableSignConventions.contains(.indicatorColumn),
                       "no column holds D/C flags")
        XCTAssertTrue(viewModel.availableSignConventions.contains(.separateDebitCredit))

        viewModel.setSignConvention(.separateDebitCredit)
        XCTAssertNil(viewModel.schema.column(for: .amount))
        XCTAssertTrue(viewModel.fields.contains(.debitColumn))
        XCTAssertFalse(viewModel.fields.contains(.amountColumn))
        XCTAssertFalse(viewModel.isComplete, "a credit column is still missing")

        viewModel.setColumn(3, to: .credit)
        XCTAssertTrue(viewModel.isComplete)

        viewModel.setColumn(2, to: .amount)
        XCTAssertNil(viewModel.schema.column(for: .debit), "choosing an amount clears the pair")
        XCTAssertNil(viewModel.schema.column(for: .credit))
    }

    // MARK: - B11: the number format is only "confirmed" when shown

    func testB11ReplanOnlyProvesWhatWasConfirmed() throws {
        let text = """
        Data;Descrição;Valor
        01/07/2026;LOJA A;-1.500
        02/07/2026;LOJA B;-12.500
        03/07/2026;EMPRESA C;3.000
        """
        let base = try plan(text)
        XCTAssertLessThan(base.confidence.numberFormat.score, 0.9)

        let unseen = try CSVImportEngine.replan(
            base, schema: base.schema, confirmed: [.dateFormat, .signConvention, .columnRoles],
            alreadyImported: [], existing: [])
        XCTAssertLessThan(unseen.confidence.numberFormat.score, 0.9)
        XCTAssertTrue(unseen.rows.compactMap(\.parsed).isEmpty == false)
        XCTAssertTrue(unseen.rows.allSatisfy { $0.parsed == nil || $0.warnings.contains(.ambiguousNumberFormat) })

        let seen = try CSVImportEngine.replan(
            base, schema: base.schema, confirmed: Set(CSVImportEngine.SchemaAspect.allCases),
            alreadyImported: [], existing: [])
        XCTAssertEqual(seen.confidence.numberFormat.score, 1.0)
    }

    func testB11MappingShowsTheNumberFormatWithAPreview() throws {
        let text = """
        Data;Descrição;Valor
        01/07/2026;LOJA A;-1.500
        02/07/2026;LOJA B;-12.500
        03/07/2026;EMPRESA C;3.000
        """
        let base = try plan(text)
        let file = LoadedFile(displayName: "a.csv", byteCount: 1, sha256: "x", data: Data(text.utf8))
        let viewModel = ImportMappingViewModel(file: file, plan: base)
        XCTAssertTrue(viewModel.fields.contains(.numberFormat))
        XCTAssertTrue(viewModel.confirmedAspects.contains(.numberFormat))

        let options = viewModel.numberFormatOptions
        XCTAssertEqual(options.count, 2)
        XCTAssertTrue(options.allSatisfy { $0.label.contains("-1.500 →") }, "each option previews real amounts")

        viewModel.setNumberFormat(.enUS)
        XCTAssertEqual(viewModel.schema.numberFormat, .enUS)
    }

    // MARK: - B12: fused date+description follows the file's date format

    func testB12FusedColumnReadsMonthFirstFiles() throws {
        let text = """
        Lançamentos;Valor
        07/05/2026 LOJA A;-10,00
        07/15/2026 LOJA B;-20,00
        07/20/2026 EMPRESA C;100,00
        07/25/2026 LOJA D;-5,00
        """
        let result = try plan(text)
        XCTAssertTrue(result.schema.dateColumnCarriesDescription)
        XCTAssertEqual(result.schema.dateFormat.pattern, "MM/dd/yyyy")
        let calendar = Calendar(identifier: .gregorian)
        let months = result.rows.compactMap { $0.parsed.map { calendar.component(.month, from: $0.date) } }
        XCTAssertEqual(months, [7, 7, 7, 7], "07/05 is 5 July in an MM/dd file, not 7 May")
        let firstDay = result.rows.first?.parsed.map { calendar.component(.day, from: $0.date) }
        XCTAssertEqual(firstDay, 5)
    }

    func testB12FusedRowWithABadAmountIsNotReportedAsABadDate() throws {
        let text = """
        Lançamentos;Valor
        05/07/2026 LOJA A;-10,00
        15/07/2026 LOJA B;abc
        20/07/2026 EMPRESA C;100,00
        25/07/2026 LOJA D;-5,00
        """
        let row = try XCTUnwrap(try plan(text).rows.first { $0.id == 3 })
        XCTAssertEqual(row.disposition, .failed(.unparseableAmount("abc")))
    }

    // MARK: - B20: debit and credit both filled

    func testB20BothColumnsFilledNeedsADecision() throws {
        let text = twinsHeader + "01/07/2026;LOJA ESTRANHA;30,00;50,00\n" + filler + "\n29/07/2026;LOJA D;7,00;\n"
        let row = try XCTUnwrap(try plan(text).rows.first { $0.id == 2 })
        XCTAssertEqual(row.disposition, .needsDecision(.debitAndCreditBothSet))
        XCTAssertEqual(row.parsed?.signedCents, 2000, "the net movement is kept, nothing dropped")
    }
}
