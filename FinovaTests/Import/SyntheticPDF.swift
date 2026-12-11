//
//  SyntheticPDF.swift
//  FinovaTests
//
//  Builds small statement PDFs in code, with made-up values, for the PDF import tests. No real
//  statement is ever stored in the repository.
//

import UIKit

@testable import Finova

struct PDFText {
    let x: Double
    let y: Double
    let text: String
}

enum SyntheticPDF {

    /// A4 portrait, one array of texts per page. `y` is the top of the text, from the page top.
    static func make(
        pages: [[PDFText]], password: String? = nil, fontSize: CGFloat = 9, fontName: String = "Helvetica"
    ) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        var info: [String: Any] = [kCGPDFContextCreator as String: "FinovaTests"]
        if let password {
            info[kCGPDFContextUserPassword as String] = password
            info[kCGPDFContextOwnerPassword as String] = password
        }
        format.documentInfo = info
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds, format: format)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: fontName, size: fontSize) ?? UIFont.systemFont(ofSize: fontSize),
        ]
        return renderer.pdfData { context in
            for page in pages {
                context.beginPage()
                for item in page {
                    (item.text as NSString).draw(at: CGPoint(x: item.x, y: item.y), withAttributes: attributes)
                }
            }
        }
    }

    /// A made-up fatura printed like a plain-text file: monospace, every line in one string, and
    /// lines closer together than the font is tall. PDFKit merges such rows into one "line".
    static func tightMonospace(_ lines: [String], fontSize: CGFloat = 12, leading: Double = 10) -> Data {
        let texts = lines.enumerated().map { index, line in
            PDFText(x: 16, y: 16 + Double(index) * leading, text: line)
        }
        return make(pages: [texts], fontSize: fontSize, fontName: "Courier")
    }

    /// A made-up extrato: a title, a period line, then one line per row, then a footer.
    static func extrato(
        rows: [(date: String, description: String, amount: String)],
        period: String = "01/07/2026 a 31/07/2026",
        footer: String = "Documento gerado em 01/08/2026 10:00",
        password: String? = nil
    ) -> Data {
        var texts: [PDFText] = [
            PDFText(x: 40, y: 40, text: "BANCO TESTE S.A."),
            PDFText(x: 40, y: 60, text: "Extrato - Conta: 12345-6"),
            PDFText(x: 40, y: 80, text: "Período: \(period)"),
            PDFText(x: 40, y: 110, text: "Data"),
            PDFText(x: 110, y: 110, text: "Descrição"),
            PDFText(x: 460, y: 110, text: "Valor"),
        ]
        for (index, row) in rows.enumerated() {
            let y = 130 + Double(index) * 16
            texts.append(PDFText(x: 40, y: y, text: row.date))
            texts.append(PDFText(x: 110, y: y, text: row.description))
            texts.append(PDFText(x: 460, y: y, text: row.amount))
        }
        texts.append(PDFText(x: 40, y: 800, text: footer))
        return make(pages: [texts], password: password)
    }
}
