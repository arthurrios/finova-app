//
//  BalancesTotalCardTests.swift
//  FinovaTests
//
//  The Balances total card (Arthur's pick, 2026-12-10): ONE control (13 month bars), the month
//  label over the number, the Today pill only away from today, a short note with an (i) for the
//  rest, and the mask when values are hidden. Made-up totals only.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs (run once per -testLanguage).
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class BalancesTotalCardTests: XCTestCase {

    static let totals = [4_832_000, 4_910_000, 4_790_000, 5_040_000, 5_180_000, 5_260_000, 5_390_000,
                         5_510_000, 5_470_000, 5_690_000, 5_830_000, 5_980_000, 6_190_000]
    static let notes = ["US$ 1 = R$ 5,42 · Banco Central, 10/12", "wallet.balances.estimateNote".localized]

    private func makeCard() -> BalancesTotalCard {
        BalancesTotalCard(
            caption: "wallet.balances.totalTitle".localized, noRateText: "wallet.balances.noRate".localized,
            shortNote: "wallet.balances.estimateShort".localized, maxMonths: 12,
            monthTitle: { BalancesViewController.aheadTitle(months: $0) },
            barTitle: { BalancesViewController.barTitle(months: $0) })
    }

    // MARK: - Behaviour

    func testTodayHasNoPillAndSaysToday() {
        let card = makeCard()
        card.update(totals: Self.totals, months: 0, notes: Self.notes, isValuesHidden: false)
        XCTAssertEqual(card.monthText, "wallet.balances.asOfToday".localized)
        XCTAssertFalse(card.isTodayButtonVisible)
        XCTAssertEqual(card.bars.selected, 0)
    }

    func testMonthAheadShowsPillAndMonth() {
        let card = makeCard()
        card.update(totals: Self.totals, months: 3, notes: Self.notes, isValuesHidden: false)
        XCTAssertEqual(card.monthText, BalancesViewController.aheadTitle(months: 3))
        XCTAssertTrue(card.isTodayButtonVisible)
        XCTAssertEqual(card.bars.selected, 3)
    }

    func testHiddenValuesMaskTheNumberButKeepTheBars() {
        let card = makeCard()
        card.update(totals: Self.totals, months: 2, notes: Self.notes, isValuesHidden: true)
        XCTAssertTrue(card.isNumberMasked)
        XCTAssertFalse(card.bars.isHidden)
        XCTAssertEqual(card.bars.values, Self.totals)
        XCTAssertFalse(card.bars.accessibilityValue?.contains("48") ?? true, "VoiceOver must not read the amount")
    }

    func testMissingRateHidesTheBars() {
        let card = makeCard()
        card.update(totals: nil, months: 0, notes: Self.notes, isValuesHidden: false)
        XCTAssertTrue(card.bars.isHidden)
    }

    func testInfoOpensAndClosesTheNotes() {
        let card = makeCard()
        card.update(totals: Self.totals, months: 0, notes: Self.notes, isValuesHidden: false)
        XCTAssertFalse(card.areNotesOpen)
        card.infoTapped()
        XCTAssertTrue(card.areNotesOpen)
        card.infoTapped()
        XCTAssertFalse(card.areNotesOpen)
    }

    func testVoiceOverSwipeMovesOneMonthAndReports() {
        let card = makeCard()
        card.update(totals: Self.totals, months: 0, notes: Self.notes, isValuesHidden: false)
        var picked: [Int] = []
        card.onSelect = { picked.append($0) }
        card.bars.accessibilityIncrement()
        card.bars.accessibilityIncrement()
        card.bars.accessibilityDecrement()
        XCTAssertEqual(picked, [1, 2, 1])
        card.bars.accessibilityDecrement()
        card.bars.accessibilityDecrement()  // already at today: nothing
        XCTAssertEqual(picked, [1, 2, 1, 0])
    }

    func testTouchPositionPicksTheBarUnderIt() {
        let bars = MonthBarsView(frame: CGRect(x: 0, y: 0, width: 130, height: 128))
        bars.configure(values: Self.totals, labels: Self.totals.map { _ in "" }, selected: 0)
        XCTAssertEqual(bars.index(atX: -4), 0)
        XCTAssertEqual(bars.index(atX: 5), 0)
        XCTAssertEqual(bars.index(atX: 35), 3)
        XCTAssertEqual(bars.index(atX: 129), 12)
        XCTAssertEqual(bars.index(atX: 999), 12)
    }

    func testBarHeights() {
        XCTAssertEqual(MonthBarsView.heightFractions([5, 5, 5]), [0.6, 0.6, 0.6])
        let f = MonthBarsView.heightFractions([100, 300, 200])
        XCTAssertEqual(f[0], 0.15, accuracy: 0.0001)
        XCTAssertEqual(f[1], 1, accuracy: 0.0001)
        XCTAssertEqual(f[2], 0.575, accuracy: 0.0001)
        XCTAssertEqual(MonthBarsView.heightFractions([-300, -100]).first ?? 0, 0.15, accuracy: 0.0001)
    }

    func testBarTitleIsOneLetter() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        XCTAssertEqual(BalancesViewController.barTitle(months: 0, now: now, calendar: calendar).count, 1)
        // Three months after December is March.
        let march = BalancesViewController.barTitle(months: 3, now: now, calendar: calendar)
        XCTAssertEqual(march.count, 1)
        XCTAssertEqual(march, "M")
    }

    // MARK: - Screenshots (demo data)

    private func render(_ name: String, width: CGFloat, months: Int, hidden: Bool = false, notesOpen: Bool = false) {
        let card = makeCard()
        card.update(totals: Self.totals, months: months, notes: Self.notes, isValuesHidden: hidden)
        if notesOpen { card.infoTapped() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width + 40, height: 900))
        let vc = UIViewController()
        vc.view.backgroundColor = Colors.gray200
        window.rootViewController = vc
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        vc.view.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 20),
            card.widthAnchor.constraint(equalToConstant: width),
            card.topAnchor.constraint(equalTo: vc.view.topAnchor, constant: 20),
        ])
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        vc.view.layoutIfNeeded()
        let rect = CGRect(x: 0, y: 0, width: width + 40, height: card.frame.maxY + 20)
        let image = UIGraphicsImageRenderer(bounds: rect).image { _ in
            vc.view.drawHierarchy(in: vc.view.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        guard let data = image.pngData() else { return XCTFail("no PNG") }
        let lang = Bundle.main.preferredLocalizations.first ?? "x"
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "\(name)-\(lang)"
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] else { return }
        XCTAssertNoThrow(try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("after-\(name)-\(lang).png")))
    }

    func testRenderScreenshots() {
        for (width, device) in [(CGFloat(353), "iphone"), (CGFloat(794), "ipad")] {
            render("\(device)-today", width: width, months: 0)
            render("\(device)-m3", width: width, months: 3)
        }
        render("iphone-m3-hidden", width: 353, months: 3, hidden: true)
        render("iphone-m3-notes", width: 353, months: 3, notesOpen: true)
    }
}
