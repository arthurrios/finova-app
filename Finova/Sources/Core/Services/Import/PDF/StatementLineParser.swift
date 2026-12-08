//
//  StatementLineParser.swift
//  Finova
//
//  PDF import, step 2: the generic, deterministic line parser (plan §4.3). Lines in, transaction
//  rows out. Our own parsers read every date and amount from the text; nothing is guessed.
//  Bank profiles (step 5) add rules on top; these rules run for every bank.
//

import Foundation

struct StatementRow: Equatable {
    let date: Date
    var description: String
    /// Signed as the user sees it: money out is negative, for extratos and faturas alike.
    let signedCents: Int
    let balanceCents: Int?
    var raw: String
    let page: Int
}

enum StatementLineParser {

    struct Result: Equatable {
        var rows: [StatementRow] = []
        var unreadLines: [String] = []
    }

    private static let sectionIn = ["total de entradas", "entradas", "creditos"]
    private static let sectionOut = ["total de saidas", "saidas", "debitos"]
    private static let skipPrefixes = ["saldo", "total", "subtotal", "continua", "pagamento minimo", "limite"]
    private static let faturaCreditWords = ["estorno", "credito", "pagamento recebido"]

    static func parse(_ lines: [StatementLine], info: StatementDocumentInfo) -> Result {
        var result = Result()
        var currentDate: StatementTokens.DayMonth?
        var section: Int?
        var seenFirstDate = false
        /// Where the last row's description starts, for continuation lines.
        var lastRow: (index: Int, page: Int, descriptionX: Double, bottom: Double, height: Double)?

        for line in lines {
            var words = line.words
            var texts = words.map(\.text)

            let dated = StatementTokens.leadingDate(texts)
            if let dated {
                currentDate = dated.0
                seenFirstDate = true
                words.removeFirst(dated.used)
                texts.removeFirst(dated.used)
            }
            // Before the first dated line it is the header part: never a row, never unread.
            guard seenFirstDate else { continue }

            let remainder = StatementTokens.fold(texts.joined(separator: " "))
            if sectionIn.contains(where: { remainder.hasPrefix($0) }) { section = 1; lastRow = nil; continue }
            if sectionOut.contains(where: { remainder.hasPrefix($0) }) { section = -1; lastRow = nil; continue }
            if skipPrefixes.contains(where: { remainder.hasPrefix($0) }) { lastRow = nil; continue }

            let amounts = StatementTokens.trailingAmounts(words)

            guard let amount = amounts.first else {
                // No amount: maybe the second line of the row above.
                if dated == nil, let last = lastRow, last.page == line.page,
                   line.y - last.bottom <= 2.2 * max(last.height, line.height, 1),
                   abs(line.x - last.descriptionX) <= 4, !texts.isEmpty {
                    let extra = texts.joined(separator: " ")
                    result.rows[last.index].description += " " + extra
                    result.rows[last.index].raw += " " + line.text
                    lastRow?.bottom = line.y + line.height
                }
                continue
            }

            let canCarryDate = info.kind == .extrato
            guard dated != nil || canCarryDate, let day = currentDate,
                  let date = resolve(day, info: info) else {
                result.unreadLines.append(line.text)
                lastRow = nil
                continue
            }

            var descriptionWords = Array(words[..<amount.start])
            var descriptionTexts = Array(texts[..<amount.start])
            // A fatura line names the card first ("•••• 1234"); that is not the description.
            if let first = descriptionTexts.first, isCardMask(first) {
                descriptionWords.removeFirst()
                descriptionTexts.removeFirst()
                if let next = descriptionTexts.first, next.count == 4, next.allSatisfy(\.isNumber) {
                    descriptionWords.removeFirst()
                    descriptionTexts.removeFirst()
                }
            }
            let description = descriptionTexts.joined(separator: " ")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !description.isEmpty else {
                result.unreadLines.append(line.text)
                lastRow = nil
                continue
            }

            let signed = signedCents(amount, description: description, section: section, info: info)
            let balance = amounts.count == 2 ? amounts[1].cents : nil

            result.rows.append(StatementRow(
                date: date, description: description, signedCents: signed,
                balanceCents: balance, raw: line.text, page: line.page))
            lastRow = (result.rows.count - 1, line.page, descriptionWords.first?.x ?? line.x,
                       line.y + line.height, line.height)
        }
        return result
    }

    // MARK: - Rules

    /// An explicit sign wins; then the section (Nubank "Total de entradas / saídas"); then, on a
    /// fatura, a charge is money out unless the line says it is a credit; else as printed.
    static func signedCents(
        _ amount: StatementTokens.Amount, description: String, section: Int?, info: StatementDocumentInfo
    ) -> Int {
        let magnitude = abs(amount.cents)
        if info.kind == .fatura {
            if amount.explicitSign == -1 { return magnitude }   // "−R$ 50,00" on a fatura: money in
            let folded = StatementTokens.fold(description)
            if faturaCreditWords.contains(where: { folded.contains($0) }) { return magnitude }
            return -magnitude
        }
        if let sign = amount.explicitSign { return sign * magnitude }
        if let section { return section * magnitude }
        return amount.cents
    }

    /// The row's day with a year. A line without a year takes it from the statement; a month later
    /// than the statement's end month is the year before (a December charge on a January fatura).
    static func resolve(_ day: StatementTokens.DayMonth, info: StatementDocumentInfo) -> Date? {
        if let year = day.year {
            return StatementHeaderReader.makeDate(day: day.day, month: day.month, year: year)
        }
        let anchor = info.yearAnchor ?? Date()
        let calendar = Calendar(identifier: .gregorian)
        let endYear = calendar.component(.year, from: anchor)
        let endMonth = calendar.component(.month, from: anchor)
        let year = day.month > endMonth ? endYear - 1 : endYear
        return StatementHeaderReader.makeDate(day: day.day, month: day.month, year: year)
    }

    private static func isCardMask(_ word: String) -> Bool {
        let marks = word.prefix { $0 == "•" || $0 == "*" }
        guard marks.count >= 2 else { return false }
        let rest = word.dropFirst(marks.count)
        return rest.isEmpty || (rest.count == 4 && rest.allSatisfy(\.isNumber))
    }
}
