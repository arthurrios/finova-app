//
//  StatementTokens.swift
//  Finova
//
//  PDF import, step 2: the small readers the header reader and the line parser share — a
//  leading date, a trailing amount, Portuguese month names, and folded text.
//

import Foundation

enum StatementTokens {

    /// Lowercase, accents removed, spaces collapsed.
    static func fold(_ text: String) -> String {
        text.normalizedForSearch()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let months = ["jan", "fev", "mar", "abr", "mai", "jun",
                                 "jul", "ago", "set", "out", "nov", "dez"]

    /// "nov", "NOV.", "novembro" → 11.
    static func month(_ word: String) -> Int? {
        let letters = fold(word).filter(\.isLetter)
        guard letters.count >= 3 else { return nil }
        guard let index = months.firstIndex(of: String(letters.prefix(3))) else { return nil }
        // A full name must still be a month name ("novembro"), not any word starting "nov".
        let full = ["janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto",
                    "setembro", "outubro", "novembro", "dezembro"][index]
        return letters.count == 3 || full.hasPrefix(letters) ? index + 1 : nil
    }

    struct DayMonth: Equatable {
        let day: Int
        let month: Int
        /// nil when the line printed no year.
        let year: Int?
    }

    /// A date at the start of `words`: `dd/MM`, `dd/MM/yy`, `dd/MM/yyyy`, `dd MMM`, `dd MMM yyyy`.
    /// Returns the date and how many words it used.
    static func leadingDate(_ words: [String]) -> (DayMonth, used: Int)? {
        guard let first = words.first else { return nil }
        let slash = first.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if slash.count == 2 || slash.count == 3,
           slash.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
           let day = Int(slash[0]), let month = Int(slash[1]),
           slash[0].count <= 2, slash[1].count <= 2, valid(day, month) {
            var year: Int?
            if slash.count == 3 {
                guard slash[2].count == 2 || slash[2].count == 4, let y = Int(slash[2]) else { return nil }
                year = slash[2].count == 2 ? 2000 + y : y
            }
            return (DayMonth(day: day, month: month, year: year), 1)
        }
        guard first.count <= 2, first.allSatisfy(\.isNumber), let day = Int(first),
              words.count >= 2, let month = month(words[1]), valid(day, month) else { return nil }
        if words.count >= 3, words[2].count == 4, words[2].allSatisfy(\.isNumber), let year = Int(words[2]) {
            return (DayMonth(day: day, month: month, year: year), 3)
        }
        return (DayMonth(day: day, month: month, year: nil), 2)
    }

    private static func valid(_ day: Int, _ month: Int) -> Bool {
        (1...31).contains(day) && (1...12).contains(month)
    }

    // MARK: - Amounts

    struct Amount: Equatable {
        /// Signed as printed: negative only when the text says so.
        let cents: Int
        /// -1 or +1 when the text carried a sign (`-`, `−`, `+`, `(…)`, trailing D/C), else nil.
        let explicitSign: Int?
        /// Index of the first word the amount used.
        let start: Int
    }

    private static let core = try! NSRegularExpression(
        pattern: #"^[-−+]?(?:R\$)?[-−+]?\(?(?:\d{1,3}(?:\.\d{3})+|\d+),\d{2}\)?[-−]?$"#)

    private static func isCore(_ word: String) -> Bool {
        core.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
    }

    /// The amount that ends at `words[end - 1]`, if there is one: `1.234,56`, `-1.234,56`,
    /// `1.234,56-`, `R$ 1.234,56`, `- R$ 12,00`, `−R$ 64,90`, `(12,00)`, `1.234,56 D`.
    ///
    /// A separate sign, `R$` or D/C word joins the number only when it sits right next to it (a gap
    /// of at most max(6 pt, one text height)). A hyphen that ends a description ("LTDA. -") is far
    /// to the left of the amount column, so it is not a minus sign.
    static func trailingAmount(_ words: [PDFWord], end: Int) -> Amount? {
        var index = end - 1
        guard index >= 0 else { return nil }
        func close(_ left: Int, _ right: Int) -> Bool {
            let gap = words[right].x - words[left].maxX
            return gap <= max(6, max(words[left].height, words[right].height))
        }
        var suffix: String?
        // A trailing D/C or (+)/(-) is the sign. Statements print it in its own column (Caixa
        // "946,90      C", Banco do Brasil "556,87 (-)"), so it may sit a column gap away.
        func suffixClose(_ left: Int, _ right: Int) -> Bool {
            words[right].x - words[left].maxX <= max(48, 4 * max(words[left].height, words[right].height))
        }
        if ["D", "C", "(+)", "(-)"].contains(words[index].text), index >= 1, isCore(words[index - 1].text),
           suffixClose(index - 1, index) {
            suffix = words[index].text
            index -= 1
        }
        guard isCore(words[index].text) else { return nil }
        var start = index
        if start >= 1, words[start - 1].text == "R$", close(start - 1, start) { start -= 1 }
        if start >= 1, ["-", "−", "+", "-R$", "−R$", "+R$"].contains(words[start - 1].text),
           close(start - 1, start) { start -= 1 }

        let core = words[start...index].map(\.text).joined()
        let text = core + (suffix == "D" || suffix == "C" ? suffix! : "")
        guard let parsed = try? AmountParser.parse(text, format: .ptBR) else { return nil }
        var sign: Int?
        if core.contains("-") || core.contains("−") || core.contains("(") || suffix == "D" || suffix == "(-)" { sign = -1 }
        else if core.contains("+") || suffix == "C" || suffix == "(+)" { sign = 1 }
        let cents = sign == -1 ? -abs(parsed.cents) : parsed.cents
        return Amount(cents: cents, explicitSign: sign, start: start)
    }

    /// For tests and plain text: lays the words out 3 pt apart.
    static func trailingAmount(_ texts: [String], end: Int) -> Amount? {
        trailingAmount(layout(texts), end: end)
    }

    static func layout(_ texts: [String]) -> [PDFWord] {
        var x = 0.0
        return texts.map { text in
            defer { x += Double(text.count) * 5 + 3 }
            return PDFWord(text: text, x: x, y: 0, width: Double(text.count) * 5, height: 9)
        }
    }

    /// Up to two trailing amounts, left one first: `[amount]` or `[amount, balance]`.
    static func trailingAmounts(_ words: [PDFWord]) -> [Amount] {
        guard let last = trailingAmount(words, end: words.count) else { return [] }
        if let before = trailingAmount(words, end: last.start) { return [before, last] }
        return [last]
    }

    static func trailingAmounts(_ texts: [String]) -> [Amount] {
        trailingAmounts(layout(texts))
    }

    /// The amount at the end of a header line such as "Saldo inicial 1.000,00".
    static func lastAmount(in words: [PDFWord]) -> Amount? {
        trailingAmounts(words).last
    }
}
