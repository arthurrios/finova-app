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

    private static let banks: [(String, String)] = [
        ("nubank", "nubank"), ("nu pagamentos", "nubank"), ("btg", "btg"),
        ("banco do brasil", "bb"), ("itau", "itau"), ("banco inter", "inter"),
        ("bradesco", "bradesco"), ("santander", "santander"), ("caixa economica", "caixa"),
    ]

    static func read(_ lines: [StatementLine]) -> StatementDocumentInfo {
        var info = StatementDocumentInfo()
        let folded = lines.map { StatementTokens.fold($0.text) }
        let all = folded.joined(separator: "\n")

        info.kind = all.contains("fatura") && all.contains("vencimento") ? .fatura : .extrato
        info.bank = banks.first { all.contains($0.0) }?.1 ?? "unknown"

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
        return info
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
