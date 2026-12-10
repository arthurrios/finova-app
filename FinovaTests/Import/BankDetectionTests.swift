//
//  BankDetectionTests.swift
//  FinovaTests
//
//  Bank detection and the C6, Caixa and Banco do Brasil extrato layouts (2026-12-09). The PDFs are
//  built in code with the banks' public layout (column headers, sign columns, customer-service
//  numbers) and made-up names and values. No bank PDF is in the repository.
//

import XCTest
@testable import Finova

final class BankDetectionTests: XCTestCase {

    private func plan(_ data: Data, bankChoice: String? = nil) throws -> ImportPlan {
        var input = CSVImportEngine.Input(filename: "statement.pdf", data: data, alreadyImported: [], existing: [])
        input.bankChoice = bankChoice
        return try PDFImportEngine.makePlan(input)
    }

    private func rows(_ plan: ImportPlan) -> [StatementRow] { plan.pdfParse?.statementRows ?? [] }

    private func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    // MARK: - C6

    /// A period line with amounts, a month heading, a two-line column header, two date columns and
    /// a type column.
    private func c6() -> Data {
        SyntheticPDF.make(pages: [[
            PDFText(x: 400, y: 50, text: "Extrato da conta"),
            PDFText(x: 400, y: 62, text: "Agência: 1 • Conta: 12345678"),
            PDFText(x: 42, y: 116, text: "Período do extrato"),
            PDFText(x: 42, y: 128, text: "09/11/2026 a 09/12/2026"), PDFText(x: 300, y: 128, text: "R$ 1.000,00"),
            PDFText(x: 450, y: 128, text: "R$ 500,00"),
            PDFText(x: 36, y: 158, text: "Novembro 2026 ( 09/11/2026 - 30/11/2026 ) Entradas: R$ 150,00 • Saídas: R$ 21,11"),
            PDFText(x: 36, y: 182, text: "Data"), PDFText(x: 110, y: 182, text: "Data"),
            PDFText(x: 36, y: 192, text: "da transação"), PDFText(x: 110, y: 192, text: "contábil"),
            PDFText(x: 190, y: 192, text: "Tipo"), PDFText(x: 280, y: 192, text: "Descrição"),
            PDFText(x: 520, y: 192, text: "Valor"),
            PDFText(x: 36, y: 212, text: "22/11"), PDFText(x: 110, y: 212, text: "23/11"),
            PDFText(x: 190, y: 212, text: "Outros gastos"), PDFText(x: 280, y: 212, text: "SEGURO FAKE"),
            PDFText(x: 500, y: 212, text: "-R$ 13,22"),
            PDFText(x: 36, y: 230, text: "Saldo do dia 23/11/26"), PDFText(x: 500, y: 230, text: "R$ 486,78"),
            PDFText(x: 36, y: 250, text: "26/11"), PDFText(x: 110, y: 250, text: "26/11"),
            PDFText(x: 190, y: 250, text: "Entrada PIX"), PDFText(x: 280, y: 250, text: "Pix recebido de FULANO FAKE"),
            PDFText(x: 500, y: 250, text: "R$ 150,00"),
            PDFText(x: 36, y: 270, text: "02/12"), PDFText(x: 110, y: 270, text: "01/12"),
            PDFText(x: 190, y: 270, text: "Outros gastos"), PDFText(x: 280, y: 270, text: "IOF FAKE"),
            PDFText(x: 500, y: 270, text: "-R$ 7,89"),
            PDFText(x: 30, y: 740, text: "No app do C6 Bank"), PDFText(x: 200, y: 740, text: "0800 660 6060"),
        ]])
    }

    func testC6IsDetectedAndOnlyItsRowsAreRead() throws {
        let plan = try plan(c6())
        XCTAssertEqual(plan.document?.bank, "c6")
        XCTAssertEqual(plan.schema.bankPresetId, "c6")
        let read = rows(plan)
        XCTAssertEqual(read.map(\.description), ["SEGURO FAKE", "Pix recebido de FULANO FAKE", "IOF FAKE"])
        XCTAssertEqual(read.map(\.signedCents), [-1322, 15000, -789])
        XCTAssertEqual(read.map { day($0.date) }, ["2026-11-22", "2026-11-26", "2026-12-02"])
    }

    // MARK: - Caixa

    /// D/C in their own column, a document number before the title, "SALDO DIA" lines,
    /// "Mês: Dezembro/2025".
    private func caixa() -> Data {
        SyntheticPDF.make(pages: [[
            PDFText(x: 32, y: 55, text: "Extrato por período"),
            PDFText(x: 32, y: 80, text: "Cliente: FULANO FAKE"),
            PDFText(x: 32, y: 100, text: "Conta: 1234 | 5678 | 000000001111-2"),
            PDFText(x: 32, y: 140, text: "Mês: Dezembro/2025"),
            PDFText(x: 32, y: 160, text: "Período: 1 - 31"),
            PDFText(x: 30, y: 213, text: "Data Lig ."), PDFText(x: 103, y: 213, text: "Nr. Doc."),
            PDFText(x: 166, y: 213, text: "Histórico"), PDFText(x: 430, y: 213, text: "Valor"),
            PDFText(x: 505, y: 213, text: "Saldo"),
            PDFText(x: 30, y: 233, text: "01/12/2025"), PDFText(x: 103, y: 233, text: "100001"),
            PDFText(x: 166, y: 233, text: "TARIFA FAKE"), PDFText(x: 439, y: 233, text: "11,70"),
            PDFText(x: 480, y: 233, text: "D"), PDFText(x: 505, y: 233, text: "457,33"), PDFText(x: 560, y: 233, text: "D"),
            PDFText(x: 30, y: 253, text: "01/12/2025"), PDFText(x: 103, y: 253, text: "100002"),
            PDFText(x: 166, y: 253, text: "SALDO DIA"), PDFText(x: 439, y: 253, text: "4.114,41"),
            PDFText(x: 480, y: 253, text: "C"), PDFText(x: 505, y: 253, text: "457,33"), PDFText(x: 560, y: 253, text: "D"),
            PDFText(x: 30, y: 273, text: "10/12/2025"), PDFText(x: 103, y: 273, text: "100003"),
            PDFText(x: 166, y: 273, text: "PIX BANCO DO BRASIL FAKE"), PDFText(x: 439, y: 273, text: "946,90"),
            PDFText(x: 492, y: 273, text: "C"), PDFText(x: 505, y: 273, text: "489,57"), PDFText(x: 560, y: 273, text: "C"),
            PDFText(x: 32, y: 769, text: "SAC CAIXA: 0800 726 0101"),
        ]])
    }

    func testCaixaIsDetectedAndItsSignColumnRead() throws {
        let plan = try plan(caixa())
        XCTAssertEqual(plan.document?.bank, "caixa")
        XCTAssertEqual(plan.document?.periodStart.map(day), "2025-12-01")
        XCTAssertEqual(plan.document?.periodEnd.map(day), "2025-12-31")
        let read = rows(plan)
        XCTAssertEqual(read.map(\.description), ["TARIFA FAKE", "PIX BANCO DO BRASIL FAKE"])
        XCTAssertEqual(read.map(\.signedCents), [-1170, 94690])
        XCTAssertEqual(read.map(\.balanceCents), [-45733, 48957])
    }

    // MARK: - Banco do Brasil

    /// (+)/(-) signs, a title above and a detail below the date line, the header on every page.
    private func bbPage(_ rows: [PDFText]) -> [PDFText] {
        [
            PDFText(x: 30, y: 40, text: "Extrato de Conta Corrente"),
            PDFText(x: 30, y: 52, text: "Cliente: FULANO FAKE"),
            PDFText(x: 30, y: 64, text: "Período: 01 a 31/05/2023"),
            PDFText(x: 230, y: 64, text: "Agência: 0000-1   Conta: 11111-2"),
            PDFText(x: 30, y: 110, text: "Dia"), PDFText(x: 99, y: 110, text: "Lote"),
            PDFText(x: 148, y: 110, text: "Documento"), PDFText(x: 265, y: 110, text: "Histórico"),
            PDFText(x: 550, y: 110, text: "Valor"),
        ] + rows
    }

    private func bb() -> Data {
        SyntheticPDF.make(pages: [
            bbPage([
                PDFText(x: 30, y: 125, text: "28/04/2023"), PDFText(x: 265, y: 125, text: "Saldo Anterior"),
                PDFText(x: 540, y: 125, text: "428,98"), PDFText(x: 566, y: 125, text: "(+)"),
                PDFText(x: 265, y: 139, text: "Pix - Enviado"),
                PDFText(x: 30, y: 147, text: "02/05/2023"), PDFText(x: 99, y: 147, text: "09689"),
                PDFText(x: 148, y: 147, text: "98812"), PDFText(x: 531, y: 147, text: "556,87"),
                PDFText(x: 565, y: 147, text: "(-)"),
                PDFText(x: 265, y: 155, text: "02/05 14:51 Fulano Fake"),
                PDFText(x: 30, y: 175, text: "02/05/2023"), PDFText(x: 99, y: 175, text: "50766"),
                PDFText(x: 148, y: 175, text: "979926657"), PDFText(x: 265, y: 175, text: "Cobrança de Juros"),
                PDFText(x: 540, y: 175, text: "71,22"), PDFText(x: 565, y: 175, text: "(-)"),
                PDFText(x: 30, y: 195, text: "02/05/2023"), PDFText(x: 99, y: 195, text: "39523"),
                PDFText(x: 265, y: 195, text: "Saldo do dia"), PDFText(x: 531, y: 195, text: "199,11"),
                PDFText(x: 565, y: 195, text: "(-)"),
            ]),
            bbPage([
                PDFText(x: 265, y: 125, text: "Pagamento de Boleto"),
                PDFText(x: 30, y: 133, text: "16/05/2023"), PDFText(x: 99, y: 133, text: "09689"),
                PDFText(x: 148, y: 133, text: "18820"), PDFText(x: 265, y: 133, text: "BANCO C6 S.A."),
                PDFText(x: 540, y: 133, text: "21,06"), PDFText(x: 565, y: 133, text: "(-)"),
                PDFText(x: 30, y: 155, text: "17/05/2023"), PDFText(x: 99, y: 155, text: "65287"),
                PDFText(x: 148, y: 155, text: "5669521"), PDFText(x: 265, y: 155, text: "ITAU UNIBANCO FAKE"),
                PDFText(x: 531, y: 155, text: "4.660,80"), PDFText(x: 565, y: 155, text: "(+)"),
                PDFText(x: 30, y: 175, text: "31/05/2023"), PDFText(x: 265, y: 175, text: "S A L D O"),
                PDFText(x: 540, y: 175, text: "0,01"), PDFText(x: 565, y: 175, text: "(+)"),
                PDFText(x: 30, y: 210, text: "Aplicações Financeiras"),
                PDFText(x: 30, y: 222, text: "Fundo Fake"), PDFText(x: 531, y: 222, text: "71.587,71"),
            ]),
        ], fontSize: 8)
    }

    func testBancoDoBrasilIsDetectedFromItsLayoutNotFromRowText() throws {
        let plan = try plan(bb())
        // The rows name C6 and Itaú; only the frame counts.
        XCTAssertEqual(plan.document?.bank, "bb")
        XCTAssertEqual(plan.document?.periodStart.map(day), "2023-05-01")
        XCTAssertEqual(plan.document?.periodEnd.map(day), "2023-05-31")
        let read = rows(plan)
        XCTAssertEqual(read.map(\.description), [
            "Pix - Enviado 02/05 14:51 Fulano Fake", "Cobrança de Juros",
            "Pagamento de Boleto BANCO C6 S.A.", "ITAU UNIBANCO FAKE",
        ])
        XCTAssertEqual(read.map(\.signedCents), [-55687, -7122, -2106, 466080])
        XCTAssertEqual(read.first.map { day($0.date) }, "2023-05-02")
    }

    // MARK: - Rules

    func testABankNamedOnlyInTheRowsIsNotTheStatementsBank() throws {
        let data = SyntheticPDF.extrato(rows: [
            (date: "15/07", description: "PIX NUBANK FAKE", amount: "-12,50"),
            (date: "16/07", description: "BOLETO BRADESCO FAKE", amount: "-9,90"),
        ])
        let plan = try plan(data)
        XCTAssertEqual(plan.document?.bank, StatementBank.unknownId)
        XCTAssertNil(plan.schema.bankPresetId)
    }

    func testAPageNumberIsNotARow() throws {
        // "1/1" reads as a date; the footer after it still counts as the frame.
        let data = SyntheticPDF.make(pages: [[
            PDFText(x: 40, y: 40, text: "Extrato fake"),
            PDFText(x: 40, y: 60, text: "Periodo 01/07/2026 a 31/07/2026"),
            PDFText(x: 40, y: 90, text: "15/07"), PDFText(x: 110, y: 90, text: "MERCADO FAKE"),
            PDFText(x: 400, y: 90, text: "-12,50"),
            PDFText(x: 40, y: 780, text: "1/1 Banco Santander fake"),
        ]])
        XCTAssertEqual(try plan(data).document?.bank, "santander")
    }

    func testThePickedBankWinsAndMovesTheFingerprints() throws {
        let detected = try plan(c6())
        let picked = try plan(c6(), bankChoice: "caixa")
        XCTAssertEqual(picked.document?.bank, "caixa")
        XCTAssertEqual(picked.schema.bankPresetId, "caixa")
        XCTAssertEqual(picked.pdfParse?.info.bank, "c6")
        XCTAssertEqual(detected.rows.count, picked.rows.count)
        XCTAssertFalse(zip(detected.rows, picked.rows).contains { $0.fingerprint == $1.fingerprint })
        // Back to the detected bank: the same fingerprints as before.
        var input = CSVImportEngine.Input(filename: "statement.pdf", data: Data(), alreadyImported: [], existing: [])
        input.bankChoice = "c6"
        let back = PDFImportEngine.plan(try XCTUnwrap(picked.pdfParse), input: input)
        XCTAssertEqual(back.rows.map(\.fingerprint), detected.rows.map(\.fingerprint))
    }

    func testSignColumnsAreRead() {
        func words(_ texts: [(Double, String)]) -> [PDFWord] {
            texts.map { PDFWord(text: $0.1, x: $0.0, y: 0, width: Double($0.1.count) * 5, height: 9) }
        }
        XCTAssertEqual(StatementTokens.trailingAmounts(words([(0, "556,87"), (40, "(-)")])).map(\.cents), [-55687])
        XCTAssertEqual(StatementTokens.trailingAmounts(words([(0, "4.660,80"), (45, "(+)")])).map(\.cents), [466080])
        XCTAssertEqual(
            StatementTokens.trailingAmounts(words([(0, "946,90"), (50, "C"), (70, "60.587,46"), (120, "C")])).map(\.cents),
            [94690, 6058746])
    }

    func testTheReviewScreenShowsTheBankAndLetsTheUserChangeIt() throws {
        let file = LoadedFile(displayName: "extrato.pdf", byteCount: 1, sha256: "sha-bank-\(UUID())", data: Data())
        let vm = ImportReviewViewModel(file: file, plan: try plan(c6()), ledgerProvider: { [] })
        XCTAssertTrue(vm.sections.first?.kind.isBank == true)
        XCTAssertEqual(vm.bankRowText, "C6 Bank")
        XCTAssertFalse(vm.bankIsUnknown)
        XCTAssertEqual(vm.bankNote, "import.review.bank.detectedNote".localized)

        vm.chooseBank("caixa")
        XCTAssertEqual(vm.bankRowText, "Caixa")
        XCTAssertEqual(vm.plan.schema.bankPresetId, "caixa")
        XCTAssertEqual(vm.bankNote, "import.review.bank.chosenNote".localized)

        vm.chooseBank(StatementBank.unknownId)
        XCTAssertTrue(vm.bankIsUnknown)
        XCTAssertNil(vm.plan.schema.bankPresetId)

        // Back to the bank found in the PDF: no longer a pick.
        vm.chooseBank("c6")
        XCTAssertNil(vm.bankChoice)
        XCTAssertEqual(vm.bankNote, "import.review.bank.detectedNote".localized)
    }

    func testEveryBankHasAUniqueId() {
        let ids = StatementBank.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(ids.contains(StatementBank.unknownId))
    }
}
