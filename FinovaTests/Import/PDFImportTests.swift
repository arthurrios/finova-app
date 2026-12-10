//
//  PDFImportTests.swift
//  FinovaTests
//
//  PDF import steps 1 and 2: open, password, words with positions, lines, header, the generic
//  line parser, and the content fingerprint. Every PDF here is built in code with made-up values.
//

import XCTest

@testable import Finova

final class PDFImportTests: XCTestCase {

    private func input(_ data: Data, alreadyImported: Set<String> = [], existing: [Transaction] = []) -> CSVImportEngine.Input {
        CSVImportEngine.Input(filename: "extrato.pdf", data: data,
                              alreadyImported: alreadyImported, existing: existing)
    }

    private let rowsA: [(date: String, description: String, amount: String)] = [
        ("14/07/2026", "MERCADO TESTE", "-120,50"),
        ("15/07/2026", "SALARIO TESTE", "3.000,00"),
        ("16/07/2026", "PADARIA TESTE", "-8,00"),
        ("16/07/2026", "PADARIA TESTE", "-8,00"),
        ("20/07/2026", "POSTO TESTE", "-150,00"),
    ]

    func testStep2LockedPDFGoesToThePasswordPromptAndThePasswordIsNotKept() throws {
        let secret = "x9q7z2"
        let data = SyntheticPDF.extrato(rows: rowsA, password: secret)

        // The CSV entry point sends a locked PDF to the password prompt.
        XCTAssertThrowsError(try CSVImportEngine.makePlan(input(data))) {
            XCTAssertEqual($0 as? ImportError, .pdfPasswordRequired)
        }

        let plan = try PDFImportEngine.makePlan(input(data), password: secret)
        XCTAssertEqual(plan.rows.count, 5)
        XCTAssertFalse(String(describing: plan).contains(secret), "the password is never kept")
        XCTAssertFalse(plan.schema.asJSON().contains(secret))
    }

    // MARK: - Step 2: lines

    func testStep2LineBuilderGroupsWordsAndDropsRepeatedHeaderAndFooter() throws {
        let pages: [[PDFText]] = (1...3).map { n in [
            PDFText(x: 40, y: 30, text: "BANCO TESTE - EXTRATO"),
            PDFText(x: 40, y: 200, text: "1\(n)/07/2026"),
            PDFText(x: 120, y: 201, text: "LOJA \(n)"),
            PDFText(x: 400, y: 199, text: "-1\(n),00"),
            PDFText(x: 40, y: 790, text: "Gerado em 01/08/2026 às 10:0\(n)"),
            PDFText(x: 500, y: 810, text: "\(n) de 3"),
        ] }
        let lines = StatementLineBuilder.build(try PDFTextExtractor.extract(data: SyntheticPDF.make(pages: pages)))
        XCTAssertEqual(lines.map(\.text), [
            "11/07/2026 LOJA 1 -11,00", "12/07/2026 LOJA 2 -12,00", "13/07/2026 LOJA 3 -13,00",
        ])
    }

    func testStep2PageNumbersAreRecognised() {
        XCTAssertTrue(StatementLineBuilder.isPageNumber("2 de 13"))
        XCTAssertTrue(StatementLineBuilder.isPageNumber("Página 3"))
        XCTAssertFalse(StatementLineBuilder.isPageNumber("2 de julho"))
    }

    // MARK: - Step 2: tokens

    func testStep2DatesAndAmounts() {
        XCTAssertEqual(StatementTokens.leadingDate(["15/07/2026", "X"])?.0,
                       .init(day: 15, month: 7, year: 2026))
        XCTAssertEqual(StatementTokens.leadingDate(["05", "NOV", "2026", "X"])?.used, 3)
        XCTAssertEqual(StatementTokens.leadingDate(["05", "nov.", "X"])?.0,
                       .init(day: 5, month: 11, year: nil))
        XCTAssertNil(StatementTokens.leadingDate(["01", "DE", "NOVEMBRO"]))
        XCTAssertNil(StatementTokens.leadingDate(["05", "novidade"]))

        func amount(_ text: String) -> StatementTokens.Amount? {
            let words = text.split(separator: " ").map(String.init)
            return StatementTokens.trailingAmount(words, end: words.count)
        }
        XCTAssertEqual(amount("LOJA 1.234,56")?.cents, 123456)
        XCTAssertNil(amount("LOJA 1.234,56")?.explicitSign)
        XCTAssertEqual(amount("LOJA - 1.234,50")?.cents, -123450)
        XCTAssertEqual(amount("LOJA + 2.000,10")?.explicitSign, 1)
        XCTAssertEqual(amount("LOJA R$ 12,34")?.cents, 1234)
        XCTAssertEqual(amount("LOJA −R$ 4.321,09")?.cents, -432109)
        XCTAssertEqual(amount("LOJA 12,00 D")?.cents, -1200)
        XCTAssertEqual(amount("LOJA 12,00-")?.cents, -1200)
        XCTAssertEqual(amount("LOJA (12,00)")?.cents, -1200)
        XCTAssertNil(amount("Parcela 5/9"))

        let two = StatementTokens.trailingAmounts(["LOJA", "-10,00", "990,00"])
        XCTAssertEqual(two.map(\.cents), [-1000, 99000])
    }

    // MARK: - Step 2: parser

    private func extratoInfo() -> StatementDocumentInfo {
        var info = StatementDocumentInfo()
        info.kind = .extrato
        info.periodEnd = StatementHeaderReader.makeDate(day: 31, month: 7, year: 2026)
        return info
    }

    func testStep2DatedRowsWithAmountAndBalance() {
        let lines = [
            statementLine("Saldo anterior 1.000,00", y: 90),
            statementLine("14/07/2026 MERCADO TESTE -120,50 879,50", y: 100),
            statementLine("SALDO DO DIA 879,50", y: 112),
            statementLine("15/07/2026 SALARIO TESTE 3.000,00 3.879,50", y: 124),
        ]
        let result = StatementLineParser.parse(lines, info: extratoInfo())
        XCTAssertEqual(result.rows.map(\.signedCents), [-12050, 300000])
        XCTAssertEqual(result.rows.map(\.balanceCents), [87950, 387950])
        XCTAssertEqual(result.rows.map(\.description), ["MERCADO TESTE", "SALARIO TESTE"])
        XCTAssertTrue(result.unreadLines.isEmpty)
    }

    func testStep2DayHeadersSectionsAndContinuation() {
        // The Nubank shape: a day header with the section total, then undated rows, and a second
        // description line that sits under the counterparty column (not joined).
        let lines = [
            statementLine("Saldo inicial 500,00", y: 60),
            statementLine("05 JUL 2026 Total de entradas + 100,00", y: 100),
            statementLine(columns: [(110, "Pix recebido"), (250, "FULANO TESTE"), (480, "100,00")], y: 116),
            statementLine(columns: [(250, "BANCO TESTE Agência 1 Conta 2")], y: 128),
            statementLine(columns: [(110, "Total de saídas"), (480, "- 30,00")], y: 146),
            statementLine(columns: [(110, "Compra no débito"), (250, "LOJA TESTE"), (480, "30,00")], y: 162),
            statementLine(columns: [(110, "parcelada em 2x")], y: 174),
            statementLine("06 JUL 2026 Total de saídas - 5,00", y: 200),
            statementLine(columns: [(110, "Tarifa TESTE"), (480, "5,00")], y: 216),
        ]
        let result = StatementLineParser.parse(lines, info: extratoInfo())
        XCTAssertEqual(result.rows.map(\.signedCents), [10000, -3000, -500])
        XCTAssertEqual(result.rows.map(\.description),
                       ["Pix recebido FULANO TESTE", "Compra no débito LOJA TESTE parcelada em 2x", "Tarifa TESTE"])
        let days = result.rows.map { Calendar(identifier: .gregorian).component(.day, from: $0.date) }
        XCTAssertEqual(days, [5, 5, 6])
    }

    func testStep2FaturaYearRollsBackAndCreditsAreMoneyIn() {
        var info = StatementDocumentInfo()
        info.kind = .fatura
        info.dueDate = StatementHeaderReader.makeDate(day: 10, month: 1, year: 2027)
        let lines = [
            statementLine("Total a pagar R$ 40,00", y: 60),
            statementLine("Total a pagar R$ 300,00 R$ 310,00", y: 70),
            statementLine("28 DEZ •••• 1234 LOJA TESTE - Parcela 2/3 R$ 50,00", y: 100),
            statementLine("Cartão TESTE R$ 999,00", y: 112),
            statementLine("05 JAN •••• 1234 Estorno LOJA TESTE R$ 10,00", y: 124),
        ]
        let result = StatementLineParser.parse(lines, info: info)
        XCTAssertEqual(result.rows.map(\.signedCents), [-5000, 1000])
        XCTAssertEqual(result.rows.map(\.description), ["LOJA TESTE - Parcela 2/3", "Estorno LOJA TESTE"])
        let years = result.rows.map { Calendar(identifier: .gregorian).component(.year, from: $0.date) }
        XCTAssertEqual(years, [2026, 2027])
        XCTAssertEqual(result.unreadLines.count, 1, "a fatura never carries a date to an undated line")
    }

    func testStep2HeaderReader() {
        let lines = [
            statementLine("nubank", y: 10),
            statementLine("CPF •••.000.000-•• Agência 0101 Conta 1234567-8", y: 20),
            statementLine("01 DE JULHO DE 2026 a 31 DE JULHO DE 2026", y: 30),
            statementLine("Saldo inicial 1.000,00", y: 40),
            statementLine("Total de entradas +300,00", y: 50),
            statementLine("Total de saídas -200,00", y: 60),
            statementLine("Saldo final do período", y: 70),
            statementLine("Saldo final do período 1.100,00", y: 80),
        ]
        let info = StatementHeaderReader.read(lines)
        XCTAssertEqual(info.kind, .extrato)
        XCTAssertEqual(info.bank, "nubank")
        XCTAssertEqual(info.accountLast4, "5678")
        XCTAssertEqual(info.openingBalanceCents, 100000)
        XCTAssertEqual(info.closingBalanceCents, 110000)
        XCTAssertEqual(info.totalInCents, 30000)
        XCTAssertEqual(info.totalOutCents, 20000)
        XCTAssertEqual(info.periodEnd.map { Calendar(identifier: .gregorian).component(.day, from: $0) }, 31)
    }

    // MARK: - Step 2: plan and content fingerprint

    func testStep2PlanUsesTheFixedSchemaAndPDFSource() throws {
        let plan = try CSVImportEngine.makePlan(input(SyntheticPDF.extrato(rows: rowsA)))
        XCTAssertEqual(plan.source.encoding, "pdf-text")
        XCTAssertEqual(plan.schema.signConvention, .negativeIsExpense)
        XCTAssertEqual(plan.rows.map { $0.parsed?.signedCents }, [-12050, 300000, -800, -800, -15000])
        XCTAssertEqual(plan.document?.kind, .extrato)
        XCTAssertEqual(plan.document?.accountLast4, "3456")
        XCTAssertEqual(plan.confidence.band, .high)
        XCTAssertTrue(plan.rows.allSatisfy { $0.disposition.isIncludedByDefault })
    }

    func testStep2SameStatementFromTwoDownloadsHasTheSameFingerprints() throws {
        let first = SyntheticPDF.extrato(rows: rowsA, footer: "Documento gerado em 01/08/2026 10:00")
        let second = SyntheticPDF.extrato(rows: rowsA, footer: "Documento gerado em 02/08/2026 18:30")
        XCTAssertNotEqual(first, second)

        let a = try PDFImportEngine.makePlan(input(first)).rows.map(\.fingerprint)
        let b = try PDFImportEngine.makePlan(input(second)).rows.map(\.fingerprint)
        XCTAssertEqual(a, b)
        XCTAssertEqual(Set(a).count, 5, "the two equal coffees are n = 1 and n = 2")
    }

    func testStep2OverlappingExtratosShareTheirCommonRows() throws {
        let first = try PDFImportEngine.makePlan(input(SyntheticPDF.extrato(rows: rowsA)))
        let overlap: [(date: String, description: String, amount: String)] =
            Array(rowsA.suffix(3)) + [("25/07/2026", "FARMACIA TESTE", "-42,00")]
        let second = try PDFImportEngine.makePlan(input(
            SyntheticPDF.extrato(rows: overlap, period: "16/07/2026 a 31/07/2026"),
            alreadyImported: Set(first.rows.map(\.fingerprint))))

        let already = second.rows.filter { $0.disposition == .alreadyImported }
        XCTAssertEqual(already.count, 3)
        XCTAssertEqual(second.rows.last?.disposition, .insert)
    }

    // MARK: - Private fixtures: counts only

    /// Reads `~/FinovaPrivateFixtures/nubank/*.pdf` on the Mac that runs the simulator, when it is
    /// there. Prints COUNTS ONLY: never a value, a name, or a file name from these files.
    func testStep2MeasureOnPrivateFixtures() throws {
        guard let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] else {
            throw XCTSkip("not running in the simulator")
        }
        let folder = URL(fileURLWithPath: home).appendingPathComponent("FinovaPrivateFixtures/nubank")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw XCTSkip("private fixtures not present") }

        for (index, file) in files.enumerated() {
            let data = try Data(contentsOf: file)
            let doc = try PDFTextExtractor.extract(data: data)
            let lines = StatementLineBuilder.build(doc)
            let info = StatementHeaderReader.read(lines)
            let result = StatementLineParser.parse(lines, info: info)

            let inSum = result.rows.filter { $0.signedCents > 0 }.reduce(0) { $0 + $1.signedCents }
            let outSum = -result.rows.filter { $0.signedCents < 0 }.reduce(0) { $0 + $1.signedCents }
            var checks: [String] = []
            if let t = info.totalInCents { checks.append("in diff \(inSum - t)") }
            if let t = info.totalOutCents { checks.append("out diff \(outSum - t)") }
            if let open = info.openingBalanceCents, let close = info.closingBalanceCents {
                checks.append("balance diff \(open + inSum - outSum - close)")
            }
            if let due = info.totalDueCents {
                let previous = info.previousDueCents ?? 0
                checks.append("previous+charges-credits vs due diff \(previous + outSum - inSum - due)")
            }

            let plan = try PDFImportEngine.makePlan(input(data))
            print("""
                PDFMEASURE fixture \(index + 1): kind \(info.kind.rawValue), bank \(info.bank), \
                pages \(doc.pages.count), lines \(lines.count), rows \(result.rows.count) \
                (in \(result.rows.filter { $0.signedCents > 0 }.count), \
                out \(result.rows.filter { $0.signedCents < 0 }.count)), \
                unread \(result.unreadLines.count), plan rows \(plan.rows.count), \
                plan failed \(plan.failedRows.count), \
                header has period \(info.periodEnd != nil), due \(info.dueDate != nil), \
                last4 \(info.accountLast4 != nil), \(checks.joined(separator: ", "))
                """)
            // Step 3: the reconciler's verdict, counts only.
            let rec = plan.reconciliation
            print("""
                PDFRECONCILE fixture \(index + 1): status \(rec.map { "\($0.status)" } ?? "none"), \
                checks \(rec?.checks.count ?? 0) (matched \(rec?.checks.filter(\.matches).count ?? 0)), \
                interest rows \(plan.rows.filter { $0.rawCells.last?.hasPrefix("Rendimento +") == true }.count), balance breaks \(rec?.balanceBreaks.count ?? 0), \
                bill payment rows \(plan.rows.filter { $0.disposition == .statementPayment }.count)
                """)
            // Step 4: card sections, counts only (never the digits).
            print("""
                PDFCARDS fixture \(index + 1): sections \(plan.cardSections.count), \
                with subtotal \(plan.cardSections.filter { $0.subtotalCents != nil }.count), \
                section checks matched \(rec?.sectionChecks.filter(\.matches).count ?? 0)/\(rec?.sectionChecks.count ?? 0), \
                rows with a card \(plan.rowCardLast4.count) (on the header card \(plan.rowCardLast4.values.filter { $0 == plan.document?.accountLast4 }.count)), distinct cards on rows \(Set(plan.rowCardLast4.values).count), \
                header card is a section \(plan.document?.accountLast4.map { l in plan.cardSections.contains { $0.last4 == l } } ?? false)
                """)
        }
    }
}

/// Builds a `StatementLine` from text, one word per space, 5 pt per character.
func statementLine(_ text: String, x: Double = 40, y: Double, page: Int = 0, height: Double = 9) -> StatementLine {
    var words: [PDFWord] = []
    var cursor = x
    for part in text.split(separator: " ") {
        let width = Double(part.count) * 5
        words.append(PDFWord(text: String(part), x: cursor, y: y, width: width, height: height))
        cursor += width + 3
    }
    return StatementLine(page: page, words: words)
}

/// Like `statementLine`, but each column starts at its own x.
func statementLine(columns: [(Double, String)], y: Double, page: Int = 0) -> StatementLine {
    let words = columns.flatMap { statementLine($0.1, x: $0.0, y: y, page: page).words }
    return StatementLine(page: page, words: words)
}
