//
//  PDFTextExtractor.swift
//  Finova
//
//  PDF import, step 1: open a statement PDF (with a password when it has one) and read every word
//  with its position. No rows yet — see `StatementLineBuilder` and `StatementLineParser`.
//
//  The password is only a parameter. It is never stored, logged, or put in a plan or a batch.
//  After this returns, the PDF is not opened again for the rest of the import (plan §7).
//

import Foundation
import PDFKit

/// One word on a page. Points, origin at the TOP-LEFT of the page, y grows down.
struct PDFWord: Equatable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var midY: Double { y + height / 2 }
    var maxX: Double { x + width }
}

struct PDFPageText: Equatable {
    let index: Int
    let width: Double
    let height: Double
    /// Sorted by (y, x).
    let words: [PDFWord]

    /// False for a scanned page. OCR (step 6) will fill these.
    var hasText: Bool { !words.isEmpty }
}

struct PDFTextDocument: Equatable {
    let pages: [PDFPageText]
}

enum PDFTextExtractor {

    static func extract(data: Data, password: String? = nil) throws -> PDFTextDocument {
        guard let document = PDFDocument(data: data) else { throw ImportError.cannotReadFile }
        if document.isLocked {
            guard let password, !password.isEmpty else { throw ImportError.pdfPasswordRequired }
            guard document.unlock(withPassword: password) else { throw ImportError.pdfPasswordWrong }
        }

        var pages: [PDFPageText] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            pages.append(PDFPageText(
                index: index, width: Double(bounds.width), height: Double(bounds.height),
                words: words(on: page, pageBounds: bounds)))
        }
        return PDFTextDocument(pages: pages)
    }

    /// One line per word: `p<page> y<int> x<int> w<int> h<int> <text>`. For local checks only.
    /// It holds the statement's own text, so it must never be written into the repository.
    static func debugDump(_ document: PDFTextDocument) -> String {
        document.pages.flatMap { page in
            page.words.map { w in
                "p\(page.index) y\(Int(w.y)) x\(Int(w.x)) w\(Int(w.width)) h\(Int(w.height)) \(w.text)"
            }
        }.joined(separator: "\n")
    }

    // MARK: - Words

    /// Splits `page.string` at whitespace and asks PDFKit for the box of each word through a
    /// selection over the word's range. Selections and `page.string` share one index.
    /// `characterBounds(at:)` does NOT: it skips line breaks, so its index is the string index
    /// minus the line breaks before it.
    ///
    /// When text lines sit closer than their font's height (a tight monospace print), PDFKit merges
    /// several rows into one "line": every word on it gets that line's tall box, and `page.string`
    /// mixes the rows. Those words are rebuilt from their glyph boxes; see `rebuildMergedLines`.
    private static func words(on page: PDFPage, pageBounds: CGRect) -> [PDFWord] {
        guard let string = page.string, !string.isEmpty else { return [] }
        let ns = string as NSString
        let whitespace = CharacterSet.whitespacesAndNewlines

        var words: [(word: PDFWord, range: NSRange)] = []
        var start: Int?
        func emit(_ end: Int) {
            guard let s = start else { return }
            start = nil
            let range = NSRange(location: s, length: end - s)
            let text = ns.substring(with: range)
            guard !text.isEmpty, let selection = page.selection(for: range) else { return }
            let bounds = selection.bounds(for: page)
            guard !bounds.isEmpty else { return }
            words.append((PDFWord(
                text: text,
                x: Double(bounds.minX - pageBounds.minX),
                // Flip to a top-left origin so y grows down the page, as a reader sees it.
                y: Double(pageBounds.maxY - bounds.maxY),
                width: Double(bounds.width), height: Double(bounds.height)), range))
        }
        for index in 0..<ns.length {
            let unit = ns.character(at: index)
            let isSpace = UnicodeScalar(unit).map { whitespace.contains($0) } ?? false
            if isSpace { emit(index) } else if start == nil { start = index }
        }
        emit(ns.length)

        return rebuildMergedLines(words, string: ns, page: page, pageBounds: pageBounds).sorted { a, b in
            abs(a.midY - b.midY) > 0.5 * max(a.height, b.height, 1) ? a.midY < b.midY : a.x < b.x
        }
    }

    // MARK: - Merged lines

    /// A word box this many times the page's short line height is a candidate merged line.
    private static let tallFactor = 1.8
    /// …and only when its tallest glyph fills less than this share of the box.
    private static let glyphShare = 0.45

    /// Rebuilds the words of each merged line from per-character glyph boxes, so each text row
    /// becomes its own line again. A tall box counts as merged only when its glyphs sit on more
    /// than one row, so a big heading or a lone symbol in a big font keeps its PDFKit box.
    private static func rebuildMergedLines(
        _ words: [(word: PDFWord, range: NSRange)], string ns: NSString, page: PDFPage, pageBounds: CGRect
    ) -> [PDFWord] {
        let heights = words.map(\.word.height).sorted()
        guard let tallest = heights.last else { return [] }
        // The short line height: a low quantile, since a merged line can hold most of the words.
        let lineHeight = heights[heights.count / 10]
        guard lineHeight > 0, tallest > tallFactor * lineHeight else { return words.map(\.word) }

        var breaksBefore = [Int](repeating: 0, count: ns.length + 1)
        for index in 0..<ns.length {
            let unit = ns.character(at: index)
            breaksBefore[index + 1] = breaksBefore[index] + (unit == 10 || unit == 13 ? 1 : 0)
        }
        let glyphCount = page.numberOfCharacters
        let glyphWidths = (0..<glyphCount).map { page.characterBounds(at: $0) }
            .filter { !$0.isEmpty && $0.width > 0 }.map { Double($0.width) }.sorted()
        guard !glyphWidths.isEmpty else { return words.map(\.word) }
        let glyphWidth = glyphWidths[glyphWidths.count / 2]

        var rebuilt: [Int: [PDFWord]] = [:]
        for (index, item) in words.enumerated() where item.word.height > tallFactor * lineHeight {
            let glyphs = (item.range.location..<NSMaxRange(item.range)).map { position -> Glyph in
                let char = ns.substring(with: NSRange(location: position, length: 1))
                let glyph = position - breaksBefore[position]
                guard glyph >= 0, glyph < glyphCount else { return Glyph(text: char, box: nil, hasX: false) }
                let box = page.characterBounds(at: glyph)
                guard !box.isEmpty, box.width > 0, box.height > 0 else { return Glyph(text: char, box: nil, hasX: false) }
                // A box far wider than a glyph is PDFKit joining two runs: its row (y) is right,
                // its x is not.
                return Glyph(text: char, box: box, hasX: Double(box.width) <= 2.5 * glyphWidth)
            }
            guard let tallestGlyph = glyphs.compactMap({ $0.xBox.map { Double($0.height) } }).max(),
                  tallestGlyph < glyphShare * item.word.height else { continue }
            let pieces = rowPieces(glyphs, lineHeight: lineHeight, glyphWidth: glyphWidth, pageBounds: pageBounds)
            if !pieces.isEmpty { rebuilt[index] = pieces }
        }

        // Words of one merged line share the same PDFKit box.
        var boxes: [String: [Int]] = [:]
        for index in rebuilt.keys {
            let word = words[index].word
            boxes["\(Int(word.y.rounded()))/\(Int(word.height.rounded()))", default: []].append(index)
        }
        var merged: Set<Int> = []
        for indices in boxes.values {
            let mids = indices.flatMap { rebuilt[$0]?.map(\.midY) ?? [] }
            if let low = mids.min(), let high = mids.max(), high - low > 0.5 * lineHeight {
                merged.formUnion(indices)
            }
        }

        return words.enumerated().flatMap { index, item in
            merged.contains(index) ? rebuilt[index] ?? [item.word] : [item.word]
        }
    }

    /// One character of a word and its glyph box. `hasX` is false when PDFKit's box is far too
    /// wide to place the character across the row; the box still tells which row it is on.
    private struct Glyph {
        let text: String
        let box: CGRect?
        let hasX: Bool

        var xBox: CGRect? { hasX ? box : nil }
    }

    /// One word's characters → one word per text row they sit on. A character with no box joins
    /// the run it is in; a word's ends are stretched by one advance for each character at either
    /// end whose x is unknown.
    private static func rowPieces(
        _ glyphs: [Glyph], lineHeight: Double, glyphWidth: Double, pageBounds: CGRect
    ) -> [PDFWord] {
        var runs: [[Glyph]] = []
        var lastMid: Double?
        for glyph in glyphs {
            if let box = glyph.box {
                let mid = Double(box.midY)
                if let previous = lastMid, abs(mid - previous) > 0.5 * lineHeight { runs.append([]) }
                lastMid = mid
            }
            if runs.isEmpty { runs.append([]) }
            runs[runs.count - 1].append(glyph)
        }

        return runs.compactMap { run in
            let known = run.enumerated().compactMap { offset, glyph in glyph.xBox.map { (offset, $0) } }
            guard let first = known.first, let last = known.last else { return nil }
            let advance = last.0 > first.0
                ? Double(last.1.minX - first.1.minX) / Double(last.0 - first.0) : glyphWidth
            let minX = Double(first.1.minX) - Double(first.0) * advance
            let maxX = Double(last.1.maxX) + Double(run.count - 1 - last.0) * advance
            let mids = run.compactMap { $0.box.map { Double($0.midY) } }.sorted()
            let mid = mids[mids.count / 2]
            return PDFWord(
                text: run.map(\.text).joined(),
                x: minX - Double(pageBounds.minX),
                y: Double(pageBounds.maxY) - mid - lineHeight / 2,
                width: maxX - minX, height: lineHeight)
        }
    }
}
