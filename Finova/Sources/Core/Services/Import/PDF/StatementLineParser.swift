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
    /// Fatura only: the last 4 digits of the card section this row is in (main, adicional or
    /// virtual card). Nil when the fatura names no section.
    var cardLast4: String? = nil
}

/// Fatura only: one card's part of the bill (plan §6.1b). All sections pay ONE bank bill.
struct StatementCardSection: Equatable {
    let last4: String
    /// The header line as printed ("Cartão virtual final 9876"), for the review screen.
    let label: String
    /// The section's own printed subtotal ("Total do cartão final 9876"), when there is one.
    var subtotalCents: Int?
}

enum StatementLineParser {

    struct Result: Equatable {
        var rows: [StatementRow] = []
        var unreadLines: [String] = []
        /// Fatura only: the card sections, in the order the fatura lists them.
        var sections: [StatementCardSection] = []
    }

    /// A card named by its last 4 digits: "final 1234", "•••• 1234", "**** 1234". Folded text.
    private static let cardNumber = try! NSRegularExpression(
        pattern: #"(?:\bfinal|(?:•|\*){2,})\s*(\d{4})\b"#)
    /// A subtotal line for one card section. Folded text.
    private static let sectionTotalWords = ["subtotal", "total do cartao", "total cartao", "total final", "total parcial"]
    /// Words that make a line a section header even before the first dated row.
    private static let sectionHeaderWords = ["final", "virtual", "adicional", "cartao"]

    static func cardLast4(in folded: String) -> String? {
        let range = NSRange(folded.startIndex..., in: folded)
        guard let match = cardNumber.firstMatch(in: folded, range: range),
              let digits = Range(match.range(at: 1), in: folded) else { return nil }
        return String(folded[digits])
    }

    private static let sectionIn = ["total de entradas", "entradas", "creditos"]
    private static let sectionOut = ["total de saidas", "saidas", "debitos"]
    private static let skipPrefixes = ["saldo", "total", "subtotal", "continua", "pagamento minimo", "limite"]
    private static let faturaCreditWords = ["estorno", "credito", "pagamento recebido"]

    /// The movement table's column header ("Data … Histórico … Valor"), when the statement prints
    /// one. Its columns say where a row's date and description start.
    struct TableHeader: Equatable {
        let dateX: Double
        let descriptionX: Double
    }

    private static let dateHeaderWords: Set<String> = ["data", "dia"]
    private static let descriptionHeaderWords = ["historico", "descricao", "lancamento"]

    /// A column-header line: a date word, a description word and "valor", and no amount.
    static func tableHeader(_ line: StatementLine) -> TableHeader? {
        let folded = line.words.map { StatementTokens.fold($0.text) }
        guard folded.count <= 14, folded.contains("valor"),
              let dateIndex = folded.firstIndex(where: dateHeaderWords.contains),
              let descriptionIndex = folded.firstIndex(where: { word in
                  descriptionHeaderWords.contains { word.hasPrefix($0) } }),
              dateIndex < descriptionIndex,
              StatementTokens.trailingAmounts(line.words).isEmpty else { return nil }
        return TableHeader(dateX: line.words[dateIndex].x, descriptionX: line.words[descriptionIndex].x)
    }

    /// The column header that starts at `lines[index]`, and how many lines it uses. C6 prints it on
    /// two lines ("Data Data" over "da transação … Descrição Valor").
    static func tableHeader(_ lines: [StatementLine], at index: Int) -> (TableHeader, used: Int)? {
        if let header = tableHeader(lines[index]) { return (header, 1) }
        guard index + 1 < lines.count else { return nil }
        let line = lines[index], next = lines[index + 1]
        guard next.page == line.page, next.y - (line.y + line.height) <= max(line.height, next.height),
              StatementTokens.trailingAmounts(line.words).isEmpty else { return nil }
        let joined = StatementLine(page: line.page, words: (line.words + next.words).sorted { $0.x < $1.x })
        return tableHeader(joined).map { ($0, 2) }
    }

    /// How far a word may sit left of its column header and still be in that column.
    private static let columnSlack = 8.0

    static func parse(_ lines: [StatementLine], info: StatementDocumentInfo) -> Result {
        var result = Result()
        // With a column header, nothing before the first one is a row (a period line such as
        // "09/11/2026 a 09/12/2026 R$ …" is not), and the header's columns place each row.
        let firstHeader = lines.indices.first { tableHeader(lines, at: $0) != nil }
        var table: TableHeader?
        var skipThrough = -1
        var currentDate: StatementTokens.DayMonth?
        var section: Int?
        var seenFirstDate = false
        /// Where the last row's description starts, for continuation lines.
        var lastRow: (index: Int, page: Int, descriptionX: Double, bottom: Double, height: Double, mid: Double)?
        /// Table only: description lines printed ABOVE their row's date line (Banco do Brasil
        /// "Pagamento de Boleto" over "11/05/2023 … FULANO LTDA 146,40 (-)").
        var pendingPrefix: (text: String, raw: String)?
        /// Fatura: the card section the next rows belong to.
        var currentCard: String?

        for (lineIndex, line) in lines.enumerated() {
            if let firstHeader, lineIndex < firstHeader { continue }
            if lineIndex <= skipThrough { continue }
            if let (header, used) = tableHeader(lines, at: lineIndex) {
                table = header
                skipThrough = lineIndex + used - 1
                lastRow = nil
                continue
            }
            let heldPrefix = pendingPrefix
            pendingPrefix = nil
            var words = line.words
            var texts = words.map(\.text)

            var dated = StatementTokens.leadingDate(texts)
            // A date that is not in the date column is part of a description ("02/05 14:51 Fulano"
            // under a Banco do Brasil Pix).
            if let table, dated != nil, let first = words.first,
               abs(first.x - table.dateX) > 3 * columnSlack, first.x > table.descriptionX - columnSlack {
                dated = nil
            }
            if info.kind == .fatura, dated == nil,
               let section = sectionLine(line, seenFirstDate: seenFirstDate, current: currentCard, into: &result) {
                currentCard = section
                lastRow = nil
                continue
            }
            if let dated {
                currentDate = dated.0
                seenFirstDate = true
                words.removeFirst(dated.used)
                texts.removeFirst(dated.used)
            }
            // Before the first dated line it is the header part: never a row, never unread.
            guard seenFirstDate else { continue }

            let remainder = StatementTokens.fold(texts.joined(separator: " "))
            // In a table, what the description column says ("137180 SALDO DIA" is a balance line).
            // Spaces out: Banco do Brasil spaces the letters of its last line ("S A L D O").
            if let table {
                let columnText = StatementTokens.fold(words.filter { $0.x >= table.descriptionX - columnSlack }
                    .map(\.text).joined())
                if skipPrefixes.contains(where: { columnText.hasPrefix($0.replacingOccurrences(of: " ", with: "")) }) {
                    lastRow = nil
                    continue
                }
            }
            if sectionIn.contains(where: { remainder.hasPrefix($0) }) { section = 1; lastRow = nil; continue }
            if sectionOut.contains(where: { remainder.hasPrefix($0) }) { section = -1; lastRow = nil; continue }
            if skipPrefixes.contains(where: { remainder.hasPrefix($0) }) { lastRow = nil; continue }

            let amounts = StatementTokens.trailingAmounts(words)

            guard let amount = amounts.first else {
                // In a table, a description line closer to the NEXT row's date line than to the
                // last row's is the first line of the next row.
                if let table, dated == nil, !texts.isEmpty,
                   abs(line.x - table.descriptionX) <= columnSlack,
                   lineIndex + 1 < lines.count, isTableRow(lines[lineIndex + 1], table: table),
                   lines[lineIndex + 1].page == line.page {
                    let mid = line.y + line.height / 2
                    let next = lines[lineIndex + 1]
                    let toNext = next.y + next.height / 2 - mid
                    let toLast = lastRow.flatMap { $0.page == line.page ? mid - $0.mid : nil } ?? .infinity
                    if toNext < toLast {
                        let text = texts.joined(separator: " ")
                        pendingPrefix = (
                            [heldPrefix?.text, text].compactMap { $0 }.joined(separator: " "),
                            [heldPrefix?.raw, line.text].compactMap { $0 }.joined(separator: " "))
                        continue
                    }
                }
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

            // In a table, a line with no date in the date column is a row only when its text starts
            // in the description column. A month heading ("Novembro 2026 … Entradas: R$ …") or a
            // box after the table starts at the left edge.
            if let table, dated == nil, (words.first?.x ?? 0) < table.descriptionX - columnSlack {
                lastRow = nil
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
            // In a table, only the description column: no document number, no second date, no
            // "type" column.
            // The title may be only the line above (Banco do Brasil "Pix - Enviado").
            if let table {
                let inColumn = descriptionWords.indices.filter { descriptionWords[$0].x >= table.descriptionX - columnSlack }
                descriptionWords = inColumn.map { descriptionWords[$0] }
                descriptionTexts = inColumn.map { descriptionTexts[$0] }
            }
            // A fatura line names the card first ("•••• 1234"); that is not the description.
            var rowCard = currentCard
            if let first = descriptionTexts.first, isCardMask(first) {
                let inWord = String(first.drop { $0 == "•" || $0 == "*" })
                descriptionWords.removeFirst()
                descriptionTexts.removeFirst()
                if inWord.count == 4 { rowCard = inWord }
                if let next = descriptionTexts.first, next.count == 4, next.allSatisfy(\.isNumber) {
                    rowCard = next
                    descriptionWords.removeFirst()
                    descriptionTexts.removeFirst()
                }
            }
            let description = ([heldPrefix?.text].compactMap { $0 } + descriptionTexts).joined(separator: " ")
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
                balanceCents: balance, raw: [heldPrefix?.raw, line.text].compactMap { $0 }.joined(separator: " "),
                page: line.page,
                cardLast4: info.kind == .fatura ? rowCard : nil))
            lastRow = (result.rows.count - 1, line.page, descriptionWords.first?.x ?? table?.descriptionX ?? line.x,
                       line.y + line.height, line.height, line.y + line.height / 2)
        }
        return result
    }

    /// A line that is a row of this table: a date in the date column and an amount.
    private static func isTableRow(_ line: StatementLine, table: TableHeader) -> Bool {
        guard let first = line.words.first, abs(first.x - table.dateX) <= 3 * columnSlack,
              StatementTokens.leadingDate(line.words.map(\.text)) != nil else { return false }
        return !StatementTokens.trailingAmounts(line.words).isEmpty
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

    /// A fatura line with no date that opens a card section ("Cartão virtual final 9876", "MARIA
    /// •••• 1234") or prints a section's subtotal ("Total do cartão final 9876 1.234,56"). Returns
    /// the section the next rows belong to, or nil when the line is neither.
    private static func sectionLine(
        _ line: StatementLine, seenFirstDate: Bool, current: String?, into result: inout Result
    ) -> String? {
        let folded = StatementTokens.fold(line.text)
        let amounts = StatementTokens.trailingAmounts(line.words)
        let named = cardLast4(in: folded)

        if amounts.count == 1, let cents = amounts.first?.cents,
           sectionTotalWords.contains(where: folded.hasPrefix) {
            guard let last4 = named ?? current,
                  let index = result.sections.firstIndex(where: { $0.last4 == last4 }) else { return nil }
            result.sections[index].subtotalCents = abs(cents)
            return current
        }
        guard amounts.isEmpty, let last4 = named else { return nil }
        // Before the first row only a line that says what it is opens a section; the summary part
        // prints the main card's number too.
        if !seenFirstDate, !sectionHeaderWords.contains(where: folded.contains) { return nil }
        if !result.sections.contains(where: { $0.last4 == last4 }) {
            let label = line.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            result.sections.append(StatementCardSection(last4: last4, label: label))
        }
        return last4
    }

    private static func isCardMask(_ word: String) -> Bool {
        let marks = word.prefix { $0 == "•" || $0 == "*" }
        guard marks.count >= 2 else { return false }
        let rest = word.dropFirst(marks.count)
        return rest.isEmpty || (rest.count == 4 && rest.allSatisfy(\.isNumber))
    }
}
