//
//  StatementHeaderReader.swift
//  Finova
//
//  PDF import, step 2: what kind of statement this is, from which bank, for which period, and the
//  totals it prints. The totals feed the reconciler (step 3); the year feeds the line parser.
//

import Foundation

enum StatementKind: String, Equatable {
    case extrato
    case fatura
}

struct StatementDocumentInfo: Equatable {
    var kind: StatementKind = .extrato
    var bank: String = "unknown"
    /// Last 4 digits of the account (extrato) or card (fatura). Part of the content fingerprint.
    var accountLast4: String?
    var periodStart: Date?
    var periodEnd: Date?
    var dueDate: Date?
    var openingBalanceCents: Int?
    var closingBalanceCents: Int?
    var totalInCents: Int?
    var totalOutCents: Int?
    var totalDueCents: Int?
    /// Fatura: the balance carried from the previous fatura ("Fatura anterior").
    var previousDueCents: Int?
    /// Extrato: interest printed in the header summary only ("Rendimento"), with no row of its own.
    /// The engine imports it as one income row.
    var interestCents: Int?
    /// Lines with an amount that the parser could not turn into a row. Memory only, for the
    /// review screen; never logged.
    var unreadLines: [String] = []

    /// The date the line parser takes the year from.
    var yearAnchor: Date? { periodEnd ?? dueDate }
}

enum StatementHeaderReader {

    /// - Parameter pageOne: page one's lines with its repeated header kept
    ///   (`StatementLineBuilder.lines(on:)`). Used for the bank and, when `lines` print none, the period.
    static func read(_ lines: [StatementLine], pageOne: [StatementLine] = []) -> StatementDocumentInfo {
        var info = StatementDocumentInfo()
        let folded = lines.map { StatementTokens.fold($0.text) }
        let all = folded.joined(separator: "\n")

        info.kind = isFatura(lines, folded: folded) ? .fatura : .extrato
        info.bank = StatementBankDetector.detect(lines, pageOne: pageOne)

        if info.kind == .fatura, let card = firstMatch(#"(?:•|\*){2,}\s*(\d{4})"#, in: all) {
            info.accountLast4 = card
        } else if let account = firstMatch(#"conta[:\s]+([\d.\-]{4,})"#, in: all) {
            let digits = account.filter(\.isNumber)
            if digits.count >= 4 { info.accountLast4 = String(digits.suffix(4)) }
        }

        var inHeaderPart = true
        for (index, line) in lines.enumerated() {
            let text = folded[index]
            let dates = datesIn(text)
            // Printed totals are read from the header part only: the lines before the first
            // transaction (dated) line. Day totals inside the movements are not statement totals.
            if StatementTokens.leadingDate(line.words.map(\.text)) != nil { inHeaderPart = false }
            if info.periodStart == nil, dates.count >= 2,
               text.contains(" a ") || text.contains(" ate ") {
                info.periodStart = dates[0]
                info.periodEnd = dates[1]
            }
            if info.periodStart == nil, inHeaderPart, let period = shortPeriod(text) {
                info.periodStart = period.start
                info.periodEnd = period.end
            }
            if info.dueDate == nil, text.contains("vencimento"), let due = dates.first {
                info.dueDate = due
            }

            // A total line carries exactly one amount. Two amounts on one line is a table (a fatura's
            // installment offer prints "Total a pagar" once per plan), not the statement's total.
            let amounts = StatementTokens.trailingAmounts(line.words)
            guard inHeaderPart, amounts.count == 1, let amount = amounts.first?.cents else { continue }
            if info.openingBalanceCents == nil,
               text.hasPrefix("saldo inicial") || text.hasPrefix("saldo anterior") {
                info.openingBalanceCents = amount
            } else if info.closingBalanceCents == nil, text.hasPrefix("saldo final") {
                info.closingBalanceCents = amount
            } else if info.totalInCents == nil, text.hasPrefix("total de entradas") {
                info.totalInCents = abs(amount)
            } else if info.totalOutCents == nil, text.hasPrefix("total de saidas") {
                info.totalOutCents = abs(amount)
            } else if info.totalDueCents == nil, text.hasPrefix("total a pagar") {
                info.totalDueCents = abs(amount)
            } else if info.previousDueCents == nil, text.hasPrefix("fatura anterior") {
                info.previousDueCents = amount
            } else if info.interestCents == nil, text.hasPrefix("rendimento") {
                info.interestCents = amount
            }
        }
        // With no "Total a pagar" in the header, a fatura may print its total below the rows
        // ("Total desta fatura R$ 1.234,56").
        if info.kind == .fatura, info.totalDueCents == nil {
            for (index, line) in lines.enumerated() where faturaTotalPrefixes.contains(where: folded[index].hasPrefix) {
                let amounts = StatementTokens.trailingAmounts(line.words)
                if amounts.count == 1, let amount = amounts.first?.cents {
                    info.totalDueCents = abs(amount)
                    break
                }
            }
        }
        if info.periodStart == nil {
            for line in pageOne {
                if StatementTokens.leadingDate(line.words.map(\.text)) != nil { break }
                if let period = shortPeriod(StatementTokens.fold(line.text)) {
                    info.periodStart = period.start
                    info.periodEnd = period.end
                    break
                }
            }
        }
        return info
    }

    // MARK: - Kind

    /// A line that prints the bill's total. Folded text.
    static let faturaTotalPrefixes = ["total desta fatura", "total da fatura", "total da sua fatura"]
    /// A title that names a card bill. Read in the header part only: an extrato's rows say
    /// "Pagamento Fatura de …" too.
    private static let faturaTitles = ["fatura do cartao", "fatura de cartao", "fatura do seu cartao"]

    /// Whether the statement is a card bill. Any bank: "fatura" with "vencimento" anywhere, or a
    /// strong marker (a "Total desta fatura" line, a "Fatura do cartão" title before the first row).
    /// "fatura" alone is never enough: a bill payment row in an extrato says it.
    static func isFatura(_ lines: [StatementLine], folded: [String]) -> Bool {
        let all = folded.joined(separator: "\n")
        if all.contains("fatura") && all.contains("vencimento") { return true }
        if folded.contains(where: { text in faturaTotalPrefixes.contains(where: text.hasPrefix) }) { return true }
        let headerEnd = lines.firstIndex { StatementTokens.leadingDate($0.words.map(\.text)) != nil } ?? lines.count
        return folded[..<headerEnd].contains { text in faturaTitles.contains(where: text.contains) }
    }

    // MARK: - Dates

    /// Every full date on a folded line: `dd de <mes> de yyyy`, `dd/MM/yyyy`, `dd <mes> yyyy`.
    static func datesIn(_ text: String) -> [Date] {
        let patterns = [
            #"(\d{1,2}) de ([a-z]+) de (\d{4})"#,
            #"(\d{1,2})/(\d{1,2})/(\d{4})"#,
            #"(\d{1,2}) ([a-z]{3,9})\.? (\d{4})"#,
        ]
        var found: [(Int, Date)] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                func group(_ i: Int) -> String? {
                    Range(match.range(at: i), in: text).map { String(text[$0]) }
                }
                guard let d = group(1).flatMap(Int.init), let mText = group(2),
                      let y = group(3).flatMap(Int.init) else { continue }
                let month = Int(mText) ?? StatementTokens.month(mText)
                guard let month, let date = makeDate(day: d, month: month, year: y) else { continue }
                if !found.contains(where: { $0.0 == match.range.location }) {
                    found.append((match.range.location, date))
                }
            }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// A period printed with one month: "Período: 01 a 31/05/2023" (Banco do Brasil) or
    /// "Mês: Dezembro/2025" (Caixa, the whole month). Folded text.
    static func shortPeriod(_ text: String) -> (start: Date, end: Date)? {
        if let match = groups(#"\b(\d{1,2}) a (\d{1,2})/(\d{1,2})/(\d{4})\b"#, in: text), match.count == 4,
           let d1 = Int(match[0]), let d2 = Int(match[1]), let m = Int(match[2]), let y = Int(match[3]),
           let start = makeDate(day: d1, month: m, year: y), let end = makeDate(day: d2, month: m, year: y) {
            return (start, end)
        }
        if let match = groups(#"^(?:mes|mes de referencia)\s*:\s*([a-z]+)\s*/\s*(\d{4})\b"#, in: text), match.count == 2,
           let m = StatementTokens.month(match[0]), let y = Int(match[1]),
           let start = makeDate(day: 1, month: m, year: y) {
            let calendar = Calendar(identifier: .gregorian)
            let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 28
            if let end = makeDate(day: days, month: m, year: y) { return (start, end) }
        }
        return nil
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }

    static func makeDate(day: Int, month: Int, year: Int) -> Date? {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone.current
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        guard components.isValidDate, let date = components.date else { return nil }
        return date
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
