//
//  StatementLineBuilder.swift
//  Finova
//
//  PDF import, step 2: words → lines. Groups words by height on the page, sorts them left to
//  right, and drops the header and footer each page repeats.
//

import Foundation

struct StatementLine: Equatable {
    let page: Int
    let words: [PDFWord]

    var text: String { words.map(\.text).joined(separator: " ") }
    var x: Double { words.first?.x ?? 0 }
    var y: Double { words.map(\.y).min() ?? 0 }
    var height: Double { words.map(\.height).max() ?? 0 }
}

enum StatementLineBuilder {

    /// Share of the page height, top and bottom, where a repeated line counts as header/footer.
    static let marginBand = 0.12

    static func build(_ document: PDFTextDocument) -> [StatementLine] {
        let perPage = document.pages.map { lines(on: $0) }
        let repeated = repeatedKeys(perPage, pages: document.pages)

        var out: [StatementLine] = []
        for (pageIndex, lines) in perPage.enumerated() {
            let page = document.pages[pageIndex]
            for line in lines {
                if isPageNumber(line.text) { continue }
                if inMargin(line, page: page), repeated.contains(key(line.text)) { continue }
                out.append(line)
            }
        }
        return out
    }

    // MARK: - One page

    static func lines(on page: PDFPageText) -> [StatementLine] {
        guard !page.words.isEmpty else { return [] }
        let heights = page.words.map(\.height).sorted()
        let median = heights[heights.count / 2]
        let tolerance = max(2.0, 0.4 * median)

        var lines: [[PDFWord]] = []
        var centre = 0.0
        for word in page.words.sorted(by: { $0.midY < $1.midY }) {
            if var last = lines.last, abs(word.midY - centre) <= tolerance {
                last.append(word)
                lines[lines.count - 1] = last
                centre = last.map(\.midY).reduce(0, +) / Double(last.count)
            } else {
                lines.append([word])
                centre = word.midY
            }
        }
        return lines.map { StatementLine(page: page.index, words: $0.sorted { $0.x < $1.x }) }
    }

    // MARK: - Header and footer

    static func key(_ text: String) -> String {
        let lowered = text.lowercased().map { $0.isNumber ? "#" : $0 }
        return String(lowered).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func repeatedKeys(_ perPage: [[StatementLine]], pages: [PDFPageText]) -> Set<String> {
        guard pages.count >= 2 else { return [] }
        var count: [String: Int] = [:]
        for (index, lines) in perPage.enumerated() {
            let keys = Set(lines.filter { inMargin($0, page: pages[index]) }.map { key($0.text) })
            for k in keys { count[k, default: 0] += 1 }
        }
        let needed = max(2, (pages.count + 1) / 2)
        return Set(count.filter { $0.value >= needed }.map(\.key))
    }

    private static func inMargin(_ line: StatementLine, page: PDFPageText) -> Bool {
        guard page.height > 0 else { return false }
        let top = line.y / page.height
        let bottom = (line.y + line.height) / page.height
        return top <= marginBand || bottom >= 1 - marginBand
    }

    private static let pageNumberPatterns = [
        #"^\d+\s+de\s+\d+$"#,
        #"^p[aá]gina\s+\d+(\s+de\s+\d+)?$"#,
    ]

    static func isPageNumber(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return pageNumberPatterns.contains {
            trimmed.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
