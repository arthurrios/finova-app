//
//  ImportAmountColorSnapshotTests.swift
//  FinovaTests
//
//  The import review list and its net total, from made-up rows (no file, no picker, no bank PDF),
//  so the amount colours can be reviewed: income green, expense red, a skipped row grey, and the net
//  total green or red by its sign.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs; the XCTAttachments are always produced.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class ImportAmountColorSnapshotTests: XCTestCase {

    private struct FakeRow {
        let title: String
        let cents: Int
        let category: TransactionCategory
        let included: Bool
    }

    private final class Source: NSObject, UITableViewDataSource {
        let rows: [FakeRow]
        init(rows: [FakeRow]) { self.rows = rows }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(
                withIdentifier: ImportRowCell.identifier, for: indexPath) as! ImportRowCell
            let fake = rows[indexPath.row]
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 3 + indexPath.row, hour: 12))!
            let row = ImportRow(
                id: indexPath.row + 1, rawCells: [], fingerprint: "fake-\(indexPath.row)",
                parsed: ParsedRow(
                    date: date, signedCents: fake.cents,
                    title: CleanedTitle(title: fake.title, raw: fake.title, railHint: nil,
                        installmentHint: nil, strippedDocId: nil),
                    bankCategory: nil),
                disposition: .insert, categorySuggestion: nil, warnings: [])
            cell.configure(row: row, title: fake.title, category: fake.category, isIncluded: fake.included)
            return cell
        }
    }

    private func render(_ name: String, rows: [FakeRow]) {
        let view = ImportReviewView(frame: CGRect(x: 0, y: 0, width: 393, height: 520))
        view.overrideUserInterfaceStyle = .light
        view.backgroundColor = Colors.gray100
        let source = Source(rows: rows)
        view.tableView.register(ImportRowCell.self, forCellReuseIdentifier: ImportRowCell.identifier)
        view.tableView.dataSource = source
        let net = rows.filter(\.included).reduce(0) { $0 + $1.cents }
        view.setState(.reviewing(
            summary: "\(rows.count) rows", net: net, canApply: true, warning: nil, needsSignDecision: false))
        view.tableView.reloadData()
        view.setNeedsLayout()
        view.layoutIfNeeded()

        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else { return XCTFail("no PNG") }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        withExtendedLifetime(source) {}

        guard let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("import-colors-\(name).png")
        XCTAssertNoThrow(try data.write(to: url))
    }

    func testRenderNegativeNet() {
        render("negative-net", rows: [
            FakeRow(title: "Freelance", cents: 150_000, category: .salary, included: true),
            FakeRow(title: "Supermarket", cents: -420_000, category: .market, included: true),
            FakeRow(title: "Coffee", cents: -1_890, category: .miscellaneous, included: false),
        ])
    }

    func testRenderPositiveNet() {
        render("positive-net", rows: [
            FakeRow(title: "Freelance", cents: 450_000, category: .salary, included: true),
            FakeRow(title: "Supermarket", cents: -120_000, category: .market, included: true),
        ])
    }
}
