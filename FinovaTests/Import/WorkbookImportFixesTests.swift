//
//  WorkbookImportFixesTests.swift
//  FinovaTests
//
//  Step 0 of the PDF import plan: workbook bugs B1, B2 (workbook part), B15, B16, B17.
//  Every workbook is built in code (`WorkbookBuilder`) with made-up values.
//

import XCTest

@testable import Finova

final class WorkbookImportFixesTests: XCTestCase {

    /// Serial 46218 is 15 July 2026 in the 1900 system.
    private let day0 = 46218.0

    private func plan(_ data: Data, filename: String = "extrato.xlsx") throws -> ImportPlan {
        try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: filename, data: data, alreadyImported: [], existing: []))
    }

    private func cents(_ plan: ImportPlan) -> [Int?] { plan.rows.map { $0.parsed?.signedCents } }

    private func statement(amounts: [WorkbookCell]) -> [[WorkbookCell]] {
        var rows: [[WorkbookCell]] = [[.text("Data"), .text("Descrição"), .text("Valor")]]
        for (index, amount) in amounts.enumerated() {
            rows.append([.date(day0 + Double(index)), .text("LOJA TESTE \(index + 1)"), amount])
        }
        return rows
    }

    // MARK: - B1: text cells keep the bank's own number format

    func testB1XLSXTextAmountsArePtBR() throws {
        let data = WorkbookBuilder.xlsx(statement(amounts: [
            .text("-120,50"), .text("1.234,56"), .text("-7,00"), .text("10,10"),
        ]))
        let result = try plan(data)
        XCTAssertEqual(cents(result), [-12050, 123456, -700, 1010])
        XCTAssertEqual(result.schema.numberFormat, .ptBR)
    }

    func testB1XLSXNumberAmountsStayEnUS() throws {
        let data = WorkbookBuilder.xlsx(statement(amounts: [
            .number(-50.5), .number(-12.5), .number(5000), .number(1234.56),
        ]))
        let result = try plan(data)
        XCTAssertEqual(cents(result), [-5050, -1250, 500000, 123456])
        XCTAssertEqual(result.schema.numberFormat, .enUS)
        XCTAssertEqual(result.confidence.numberFormat.score, 1.0,
                       "stored numbers have a known format")
    }

    func testB1XLSXMixedColumnReadsBothKinds() throws {
        let data = WorkbookBuilder.xlsx(statement(amounts: [
            .text("-120,50"), .number(-50.5), .text("1.234,56"), .number(5000),
        ]))
        XCTAssertEqual(cents(try plan(data)), [-12050, -5050, 123456, 500000])
    }

    func testB1XLSTextAmountsArePtBR() throws {
        let data = WorkbookBuilder.xls(statement(amounts: [
            .text("-120,50"), .text("1.234,56"), .text("-7,00"), .text("10,10"),
        ]))
        XCTAssertEqual(cents(try plan(data, filename: "extrato.xls")), [-12050, 123456, -700, 1010])
    }

    func testB1XLSNumberAndMixedColumns() throws {
        let numbers = WorkbookBuilder.xls(statement(amounts: [
            .number(-50.5), .number(-12.5), .number(5000), .number(1234.56),
        ]))
        XCTAssertEqual(cents(try plan(numbers, filename: "a.xls")), [-5050, -1250, 500000, 123456])

        let mixed = WorkbookBuilder.xls(statement(amounts: [
            .text("-120,50"), .number(-50.5), .text("1.234,56"), .number(5000),
        ]))
        XCTAssertEqual(cents(try plan(mixed, filename: "b.xls")), [-12050, -5050, 123456, 500000])
    }

    // MARK: - B2: narrow workbook rows are padded, not dropped

    func testB2DebitCreditSheetKeepsShortRowsAndHeader() throws {
        // Debit rows end at the Débito cell (3 cells); credit rows have 4. More debits than credits.
        let rows: [[WorkbookCell]] = [
            [.text("Data"), .text("Descrição"), .text("Débito"), .text("Crédito")],
            [.date(day0), .text("MERCADO TESTE"), .text("50,00")],
            [.date(day0 + 1), .text("SALARIO TESTE"), .empty, .text("3.000,00")],
            [.date(day0 + 2), .text("PADARIA TESTE"), .text("12,30")],
            [.date(day0 + 3), .text("POSTO TESTE"), .text("150,00")],
            [.date(day0 + 4), .text("PIX RECEBIDO TESTE"), .empty, .text("80,00")],
        ]
        let result = try plan(WorkbookBuilder.xlsx(rows))
        XCTAssertTrue(result.schema.hasHeaderRow)
        XCTAssertEqual(result.schema.signConvention, .separateDebitCredit)
        XCTAssertEqual(cents(result), [-5000, 300000, -1230, -15000, 8000])
    }

    func testB2PaddingKeepsEmptyRowsEmpty() {
        let rows = [
            CSVTokenizer.Row(line: 1, cells: ["a", "b", "c"]),
            CSVTokenizer.Row(line: 2, cells: []),
            CSVTokenizer.Row(line: 3, cells: ["a"]),
        ]
        let padded = SpreadsheetImporter.padToSheetWidth(rows)
        XCTAssertEqual(padded.map(\.cells.count), [3, 0, 3])
    }

    // MARK: - B15: XLS sheets and formula text

    func testB15XLSReadsOnlyTheFirstSheetWithData() throws {
        let cover: [[WorkbookCell]] = [[.text("Resumo")]]
        let main = statement(amounts: [.text("-1,00"), .text("-2,00"), .text("-3,00")])
        let other = statement(amounts: [.text("-9,00"), .text("-9,00"), .text("-9,00"),
                                         .text("-9,00"), .text("-9,00")])

        let rows = try XLSReader.read(WorkbookBuilder.xls(sheets: [cover, main, other]))
        XCTAssertEqual(rows.count, 4, "header plus three rows of the main sheet only")
        XCTAssertEqual(rows.map { $0.cells[safe: 2] }, ["Valor", "-1,00", "-2,00", "-3,00"])
    }

    func testB15XLSSecondSheetDoesNotOverwriteTheFirst() throws {
        let first = statement(amounts: [.text("-1,00"), .text("-2,00")])
        let second = statement(amounts: [.text("-9,00"), .text("-9,00"), .text("-9,00")])
        let rows = try XLSReader.read(WorkbookBuilder.xls(sheets: [first, second]))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.compactMap { $0.cells[safe: 2] }, ["Valor", "-1,00", "-2,00"])
    }

    func testB15XLSFormulaTextResultIsRead() throws {
        let rows: [[WorkbookCell]] = [
            [.text("Data"), .text("Descrição"), .text("Valor")],
            [.date(day0), .formulaText("LOJA FORMULA"), .text("-5,00")],
            [.date(day0 + 1), .text("LOJA TEXTO"), .text("-6,00")],
            [.date(day0 + 2), .formulaText("OUTRA FORMULA"), .text("-7,00")],
        ]
        let read = try XLSReader.read(WorkbookBuilder.xls(rows))
        XCTAssertEqual(read.map { $0.cells[safe: 1] }, ["Descrição", "LOJA FORMULA", "LOJA TEXTO", "OUTRA FORMULA"])
    }

    // MARK: - B16: midnight and non-midnight date cells read the same

    func testB16DateCellsRenderDateOnly() throws {
        let rows: [[WorkbookCell]] = [
            [.text("Data"), .text("Descrição"), .text("Valor")],
            [.date(day0), .text("LOJA A"), .text("-1,00")],
            [.date(day0 + 1.75), .text("LOJA B"), .text("-2,00")],
            [.date(day0 + 2.99999), .text("LOJA C"), .text("-3,00")],   // 23:59:59
            [.date(day0 + 3), .text("LOJA D"), .text("-4,00")],
        ]
        let read = try XLSXReader.read(WorkbookBuilder.xlsx(rows))
        XCTAssertEqual(read.dropFirst().map { $0.cells[0] },
                       ["15/07/2026", "16/07/2026", "17/07/2026", "18/07/2026"])

        let result = try plan(WorkbookBuilder.xlsx(rows))
        XCTAssertTrue(result.failedRows.isEmpty)
        XCTAssertEqual(cents(result), [-100, -200, -300, -400])
    }

    // MARK: - B17: the 1904 date system

    func testB17XLSXDate1904() throws {
        let rows: [[WorkbookCell]] = [
            [.text("Data"), .text("Descrição"), .text("Valor")],
            [.date(day0 - 1462), .text("LOJA A"), .text("-1,00")],
            [.date(day0 - 1461), .text("LOJA B"), .text("-2,00")],
        ]
        let read = try XLSXReader.read(WorkbookBuilder.xlsx(rows, date1904: true))
        XCTAssertEqual(read.dropFirst().map { $0.cells[0] }, ["15/07/2026", "16/07/2026"])
    }

    func testB17XLSDateMode1904() throws {
        let rows: [[WorkbookCell]] = [
            [.text("Data"), .text("Descrição"), .text("Valor")],
            [.date(day0 - 1462), .text("LOJA A"), .text("-1,00")],
            [.date(day0 - 1461), .text("LOJA B"), .text("-2,00")],
        ]
        let read = try XLSReader.read(WorkbookBuilder.xls(rows, date1904: true))
        XCTAssertEqual(read.dropFirst().map { $0.cells[0] }, ["15/07/2026", "16/07/2026"])

        let plain = try XLSReader.read(WorkbookBuilder.xls(rows, date1904: false))
        XCTAssertEqual(plain[1].cells[0], "14/07/2022", "1900 system: the same serial is 4 years and 1 day earlier")
    }
}
