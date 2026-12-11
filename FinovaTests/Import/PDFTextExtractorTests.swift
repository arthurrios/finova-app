//
//  PDFTextExtractorTests.swift
//  FinovaTests
//
//  PDF import step 1: open a PDF, the password, and words with positions. Every PDF here is built
//  in code with made-up values.
//

import XCTest

@testable import Finova

final class PDFTextExtractorTests: XCTestCase {

    // MARK: - Step 1: words with positions

    func testStep1WordsComeBackWithTopLeftPositions() throws {
        let data = SyntheticPDF.make(pages: [[
            PDFText(x: 40, y: 100, text: "15/07/2026"),
            PDFText(x: 120, y: 100, text: "LOJA TESTE"),
            PDFText(x: 400, y: 300, text: "-12,34"),
        ]])
        let doc = try PDFTextExtractor.extract(data: data)
        XCTAssertEqual(doc.pages.count, 1)
        let words = doc.pages[0].words
        XCTAssertEqual(words.map(\.text), ["15/07/2026", "LOJA", "TESTE", "-12,34"])

        let date = try XCTUnwrap(words.first)
        XCTAssertEqual(date.x, 40, accuracy: 2)
        XCTAssertEqual(date.y, 100, accuracy: 6, "y is measured from the TOP of the page")
        let amount = try XCTUnwrap(words.last)
        XCTAssertEqual(amount.x, 400, accuracy: 2)
        XCTAssertEqual(amount.y, 300, accuracy: 6)

        let dump = PDFTextExtractor.debugDump(doc)
        XCTAssertTrue(dump.hasPrefix("p0 y"))
        XCTAssertEqual(dump.split(separator: "\n").count, 4)
    }

    func testStep1NotAPDFCannotBeRead() {
        XCTAssertThrowsError(try PDFTextExtractor.extract(data: Data("%PDF-not really".utf8))) {
            XCTAssertEqual($0 as? ImportError, .cannotReadFile)
        }
    }

    func testStep1PasswordRequiredWrongAndRight() throws {
        let secret = "x9q7z2"
        let data = SyntheticPDF.extrato(rows: [("15/07/2026", "LOJA TESTE", "-1,00")], password: secret)

        XCTAssertThrowsError(try PDFTextExtractor.extract(data: data)) {
            XCTAssertEqual($0 as? ImportError, .pdfPasswordRequired)
        }
        XCTAssertThrowsError(try PDFTextExtractor.extract(data: data, password: "wrong1")) {
            XCTAssertEqual($0 as? ImportError, .pdfPasswordWrong)
        }
        XCTAssertFalse(try PDFTextExtractor.extract(data: data, password: secret).pages[0].words.isEmpty)
    }

    // MARK: - Tight monospace rows

    /// A text file printed to PDF (monospace, line spacing below the font height): PDFKit merges
    /// the four rows into one line and shuffles them in `page.string`. Each row must still come
    /// back as its own line, with its own amount.
    func testTightMonospaceRowsStaySeparate() throws {
        let data = SyntheticPDF.tightMonospace([
            "Banco Exemplo S.A. - Fatura do cartao",
            "",
            "Titular: Cliente Teste",
            "Cartao final 4321",
            "Vencimento: 15/12/2026",
            "",
            "Data   Lancamento                         Valor",
            "03/11  MERCADO TESTE                      R$ 120,50",
            "05/11  LOJA FICTICIA PARCELA 2/5          R$ 80,00",
            "08/11  POSTO EXEMPLO                      R$ 210,30",
            "10/11  ESTORNO LOJA FICTICIA              R$ -15,00",
            "",
            "Total desta fatura                        R$ 395,80",
        ])
        let doc = try PDFTextExtractor.extract(data: data)
        let lines = StatementLineBuilder.build(doc).map(\.text)
        XCTAssertTrue(lines.contains("03/11 MERCADO TESTE R$ 120,50"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains("05/11 LOJA FICTICIA PARCELA 2/5 R$ 80,00"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains("08/11 POSTO EXEMPLO R$ 210,30"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains("10/11 ESTORNO LOJA FICTICIA R$ -15,00"), lines.joined(separator: "\n"))

        let plan = try CSVImportEngine.makePlan(CSVImportEngine.Input(
            filename: "fatura.pdf", data: data, alreadyImported: [], existing: []))
        XCTAssertEqual(plan.rows.count, 4)
        let resolved = plan.resolve(with: ImportOverrides())
        XCTAssertEqual(resolved.rows.count, 4)
        let total = resolved.rows.reduce(0) {
            $0 + ($1.model.data.type.lowercased() == "income" ? $1.model.data.amount : -$1.model.data.amount)
        }
        XCTAssertEqual(total, -39_580)
    }
}
