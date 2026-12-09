//
//  StatementBankDetector.swift
//  Finova
//
//  PDF import: which bank a statement comes from (Arthur, 2026-12-09: detect it, let the user
//  change it on the review screen).
//
//  Only the statement's FRAME is read: the lines before the first dated line and the lines after
//  the last one. The movement rows and the lines between them are never read, so a Pix to
//  "BANCO C6 S.A." inside a Banco do Brasil extrato does not make it a C6 statement.
//
//  Two kinds of signal, all public facts printed on every statement of that bank:
//  - the bank's name or its customer-service phone numbers;
//  - the movement table's own column header, when it is unique to that bank.
//

import Foundation

struct StatementBank: Equatable {
    /// Stable id. Part of every PDF row's content fingerprint: never rename one.
    let id: String
    /// What the review screen shows.
    let name: String
    /// Folded text that names this bank.
    let names: [String]
    /// A folded column-header line that only this bank prints: all of its parts on one line.
    let tableHeaders: [[String]]

    static let unknownId = "unknown"

    /// The banks the importer knows, in the order the review screen lists them.
    static let all: [StatementBank] = [
        StatementBank(id: "nubank", name: "Nubank", names: ["nu pagamentos", "nubank"], tableHeaders: []),
        StatementBank(
            id: "bb", name: "Banco do Brasil",
            names: ["banco do brasil", "bb.com.br", "0800 729 0722", "4004 0001"],
            tableHeaders: [["dia", "lote", "documento", "historico", "valor"]]),
        StatementBank(
            id: "caixa", name: "Caixa",
            names: ["caixa economica", "sac caixa", "0800 726 0101", "caixa.gov.br"],
            tableHeaders: [["data", "nr. doc", "historico", "valor", "saldo"]]),
        StatementBank(
            id: "c6", name: "C6 Bank",
            names: ["c6 bank", "banco c6", "no app do c6", "0800 660 6060", "3003 6116"],
            tableHeaders: []),
        StatementBank(id: "itau", name: "Itaú", names: ["itau unibanco", "itau"], tableHeaders: []),
        StatementBank(id: "bradesco", name: "Bradesco", names: ["bradesco"], tableHeaders: []),
        StatementBank(id: "santander", name: "Santander", names: ["santander"], tableHeaders: []),
        StatementBank(id: "inter", name: "Inter", names: ["banco inter"], tableHeaders: []),
        StatementBank(id: "btg", name: "BTG Pactual", names: ["btg"], tableHeaders: []),
    ]

    static func named(_ id: String) -> StatementBank? { all.first { $0.id == id } }
}

enum StatementBankDetector {

    /// The bank id with the most signals in the frame, or `StatementBank.unknownId`.
    /// - Parameter pageOne: the first page's lines before repeated headers and footers were
    ///   dropped. Banco do Brasil repeats its whole header on every page, so only this copy has it.
    static func detect(_ lines: [StatementLine], pageOne: [StatementLine] = []) -> String {
        let frame = frameLines(lines) + frameLines(pageOne)
        let text = frame.joined(separator: "\n")
        var best: (id: String, score: Int)?
        for bank in StatementBank.all {
            var score = bank.names.filter { contains(text, $0) }.count * 2
            for header in bank.tableHeaders where frame.contains(where: { line in
                header.allSatisfy { line.contains($0) }
            }) {
                score += 2
            }
            if score > 0, score > (best?.score ?? 0) { best = (bank.id, score) }
        }
        return best?.id ?? StatementBank.unknownId
    }

    /// The folded frame lines: before the first dated line and after the last one.
    static func frameLines(_ lines: [StatementLine]) -> [String] {
        // A row line: a leading date and an amount. A page number such as "1/1" reads as a date.
        let dated = lines.indices.filter {
            StatementTokens.leadingDate(lines[$0].words.map(\.text)) != nil
                && !StatementTokens.trailingAmounts(lines[$0].words).isEmpty
        }
        let first = dated.first ?? lines.count
        let last = dated.last ?? lines.count
        return lines.indices.filter { $0 < first || $0 > last }.map { StatementTokens.fold(lines[$0].text) }
    }

    /// A name found as whole words: "itau" in "itau unibanco", not in "itauna".
    private static func contains(_ text: String, _ name: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: name, range: searchRange) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before?.isLetter ?? false) && !(after?.isLetter ?? false) { return true }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }
}
