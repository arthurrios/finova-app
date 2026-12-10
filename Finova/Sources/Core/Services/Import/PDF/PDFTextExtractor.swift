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
    /// `characterBounds(at:)` does NOT: it skips line breaks, so a box read per character after
    /// the first line break belongs to another character.
    private static func words(on page: PDFPage, pageBounds: CGRect) -> [PDFWord] {
        guard let string = page.string, !string.isEmpty else { return [] }
        let ns = string as NSString
        let whitespace = CharacterSet.whitespacesAndNewlines

        var words: [PDFWord] = []
        var start: Int?
        func emit(_ end: Int) {
            guard let s = start else { return }
            start = nil
            let range = NSRange(location: s, length: end - s)
            let text = ns.substring(with: range)
            guard !text.isEmpty, let selection = page.selection(for: range) else { return }
            let bounds = selection.bounds(for: page)
            guard !bounds.isEmpty else { return }
            words.append(PDFWord(
                text: text,
                x: Double(bounds.minX - pageBounds.minX),
                // Flip to a top-left origin so y grows down the page, as a reader sees it.
                y: Double(pageBounds.maxY - bounds.maxY),
                width: Double(bounds.width), height: Double(bounds.height)))
        }
        for index in 0..<ns.length {
            let unit = ns.character(at: index)
            let isSpace = UnicodeScalar(unit).map { whitespace.contains($0) } ?? false
            if isSpace { emit(index) } else if start == nil { start = index }
        }
        emit(ns.length)

        return words.sorted { a, b in
            abs(a.midY - b.midY) > 0.5 * max(a.height, b.height, 1) ? a.midY < b.midY : a.x < b.x
        }
    }
}
