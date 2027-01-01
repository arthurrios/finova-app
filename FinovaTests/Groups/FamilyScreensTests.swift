//
//  FamilyScreensTests.swift
//  FinovaTests
//
//  Draws every "what each person sees" screen from the made-up family, reads what is really on each one
//  for every preset and every option, and writes a picture of each (set FINOVA_SNAPSHOT_DIR to keep them).
//

import UIKit
import XCTest

@testable import Finova

final class FamilyScreensTests: XCTestCase {
    private let size = CGSize(width: 393, height: 852)
    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        ValueVisibilityStore.shared.setHidden(false)
        // A window with no scene draws white pictures, and drawing it can crash.
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.overrideUserInterfaceStyle = .light
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    @discardableResult
    private func draw(_ screen: UIViewController, _ name: String) -> UIView {
        window.rootViewController = screen is FamilyDashboardViewController || screen is FamilyAllocationDetailsViewController ? screen : GroupsUI.sheet(screen)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        // The amount is a SwiftUI view: it needs a frame to appear.
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        try? image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("family-\(name)-\(language).png"))
        return window
    }

    private func texts(in view: UIView) -> [String] {
        let own = [(view as? UILabel)?.text, (view as? UITextField)?.text, view.accessibilityLabel, view.accessibilityValue]
            .compactMap { $0 }
        return own + view.subviews.flatMap(texts)
    }

    private func setupStore(filled: Bool) -> FamilyStore {
        let plan = FamilyPreview.newPlan(filled: filled)
        return FamilyStore(plan: plan, ledger: FamilyLedger(balance: 0, forecast: 0, allocations: plan.allocations, entries: []))
    }

    func testOnboardingSteps() {
        for (index, step) in FamilyPlan.Step.allCases.enumerated() {
            let view = draw(FamilySetupViewController(store: setupStore(filled: true), step: step), "setup-\(index + 1)-\(step)")
            XCTAssertFalse(texts(in: view).contains { $0.hasPrefix("family.") }, "a text has no translation")
        }
        draw(FamilySetupViewController(store: setupStore(filled: false), step: .people), "setup-people-empty")
    }

    // MARK: - Reading a dashboard

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// Only what a person can see: hidden views are left out.
    private func visibleTexts(in view: UIView) -> [String] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return [(view as? UILabel)?.text, view.accessibilityLabel, view.accessibilityValue].compactMap { $0 }
            + view.subviews.flatMap(visibleTexts)
    }

    private func open(_ store: FamilyStore, _ personId: String) -> FamilyDashboardViewController {
        let screen = FamilyDashboardViewController(store: store, personId: personId)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        settle()
        return screen
    }

    private func settle() {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
    }

    private func page(file: StaticString = #filePath, line: UInt = #line) throws -> MonthCarouselCell {
        let centre = { (cell: UIView) in cell.convert(CGPoint(x: cell.bounds.midX, y: 0), to: self.window).x }
        return try XCTUnwrap(all(MonthCarouselCell.self, in: window).first { abs(centre($0) - size.width / 2) < 2 },
                             "no month page on screen", file: file, line: line)
    }

    /// Reads each row of a list, also those below the edge of the screen: a table only makes the rows it shows.
    private func eachRow<T>(of table: UITableView, _ read: (UITableViewCell) -> T) -> [T] {
        guard !table.isHidden else { return [] }
        let top = table.contentOffset
        defer { table.setContentOffset(top, animated: false); table.layoutIfNeeded() }
        return (0..<table.numberOfSections).flatMap { section in
            (0..<table.numberOfRows(inSection: section)).compactMap { row in
                let path = IndexPath(row: row, section: section)
                table.scrollToRow(at: path, at: .middle, animated: false)
                table.layoutIfNeeded()
                return table.cellForRow(at: path).map(read)
            }
        }
    }

    /// Every text of the month page: the transactions side, then the allocations side.
    private func bothFaces(_ store: FamilyStore, _ personId: String) throws -> [String] {
        let page = try page()
        let side = { self.visibleTexts(in: page)
            + [page.transactionTableView, page.allocationsTableView].flatMap { self.eachRow(of: $0, self.visibleTexts).flatMap { $0 } } }
        var found = side() + [String(page.monthCard.collapsedSummary.value)]
        if let face = page.allocationsSource?(0), !face.isEmpty {
            page.restoreBudgetViewState(allocations: face.allocations, summary: face.summary)
            settle()
            found += side()
        }
        return found
    }

    private func number(_ text: String) -> String { text.filter(\.isNumber) }
    private func titles(_ page: MonthCarouselCell) -> Set<String> { Set(page.getDisplayedTransactions().map(\.title)) }

    private func trashes(_ page: MonthCarouselCell) -> Int {
        eachRow(of: page.transactionTableView) { ($0 as? TransactionCell)?.trashIconView.isHidden == false }.filter { $0 }.count
    }

    private func title(_ store: FamilyStore, _ id: String) -> String {
        store.ledger.entries.first { $0.id == id }?.title ?? "missing"
    }

    private func name(_ key: String) -> String { TransactionCategory(key: key).displayName }

    private func isLocked() -> Bool { window.viewWithTag(0x6C6F636B) != nil }

    private let major = Int(pow(10, Double(CurrencyUtils.fractionDigits(for: AppConfig.currencyCode))))

    // MARK: - Every preset

    func testDashboards() throws {
        let store = FamilyPreview.family()
        for person in store.plan.people {
            let screen = FamilyDashboardViewController(store: store, personId: person.id)
            let view = draw(screen, "dashboard-\(person.id)")
            XCTAssertFalse(texts(in: view).contains { $0.hasPrefix("family.") })
            let page = try page()
            if let face = page.allocationsSource?(0), !face.isEmpty {
                page.restoreBudgetViewState(allocations: face.allocations, summary: face.summary)
                settle()
                draw(screen, "allocations-\(person.id)")
            }
        }
    }

    /// The big number, its caption and the list of each preset, as the screen has them.
    func testEachPresetShowsItsOwnNumbers() throws {
        let store = FamilyPreview.family()
        let balance = store.ledger.balance
        let cases: [(id: String, caption: String?, value: Int, rows: Set<String>)] = [
            (FamilyPreview.dad, nil, balance, Set(store.ledger.entries.map(\.title))),
            (FamilyPreview.mom, nil, balance, Set(store.ledger.entries.map(\.title))),
            (FamilyPreview.ana, "family.card.left", 137 * major,
             Set(["ice", "snacks", "supplies", "fruit"].map { title(store, $0) })),
            (FamilyPreview.leo, "family.card.left", 5 * major, [title(store, "toy")]),
            (FamilyPreview.nina, "family.card.spent", 0, []),
        ]
        for item in cases {
            _ = open(store, item.id)
            let page = try page(), summary = page.monthCard.collapsedSummary
            XCTAssertEqual(summary.value, item.value, item.id)
            if let caption = item.caption { XCTAssertEqual(summary.caption, caption.localized, item.id) }
            XCTAssertEqual(titles(page), item.rows, item.id)
            XCTAssertEqual(eachRow(of: page.transactionTableView) { $0 is TransactionCell && !$0.isHidden }.filter { $0 }.count,
                           item.rows.count, "rows drawn for \(item.id)")
        }
    }

    /// No limited member's page holds a balance, an allocation's whole amount or another person's expense.
    func testLimitedDashboardsShowNothingPrivate() throws {
        let store = FamilyPreview.family()
        for id in [FamilyPreview.ana, FamilyPreview.leo, FamilyPreview.nina] {
            _ = open(store, id)
            let shown = try bothFaces(store, id)
            let view = store.view(for: id)
            for secret in [store.ledger.balance] + store.ledger.allocations.map(\.amount)
            where !view.limits.contains(where: { $0.limit == secret }) {
                XCTAssertFalse(shown.contains { number($0) == String(secret) }, "\(secret) is on the screen of \(id)")
            }
            for entry in store.ledger.entries where entry.authorId != id {
                XCTAssertFalse(shown.contains { $0.contains(entry.title) }, "\(entry.title) is on the screen of \(id)")
            }
            XCTAssertFalse(shown.contains { $0.contains(name(FamilyPreview.housing)) }, id)
        }
        _ = open(store, FamilyPreview.dad)
        XCTAssertTrue(try bothFaces(store, FamilyPreview.dad).contains { $0.contains(name(FamilyPreview.housing)) })
    }

    // MARK: - Every option, while the dashboard is open

    private func change(_ store: FamilyStore, _ id: String, _ change: (inout FamilyAccess) -> Void) {
        store.update { $0.updateAccess(of: id, change) }
        settle()
    }

    /// A Partner without "Balance and forecast" still had the owner's balance.
    func testTurningTheBalanceOffTakesItOffThePartnersScreen() throws {
        let store = FamilyPreview.family()
        _ = open(store, FamilyPreview.mom)
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, store.ledger.balance)
        change(store, FamilyPreview.mom) { $0.seesBalance = false }
        let page = try page()
        XCTAssertNotEqual(page.monthCard.collapsedSummary.value, store.ledger.balance)
        XCTAssertEqual(page.monthCard.collapsedSummary.caption, "family.card.groupLeft".localized)
        XCTAssertEqual(titles(page), Set(store.ledger.entries.map(\.title)), "only the balance goes away")
        XCTAssertFalse(try bothFaces(store, FamilyPreview.mom).contains { number($0) == String(store.ledger.balance) })
    }

    func testTurningTheBalanceOnPutsItOnATeensScreen() throws {
        let store = FamilyPreview.family()
        _ = open(store, FamilyPreview.ana)
        change(store, FamilyPreview.ana) { $0.seesBalance = true }
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, store.ledger.balance)
        change(store, FamilyPreview.ana) { $0.seesBalance = false }
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, 137 * major)
    }

    func testIncomeAndOthersExpensesSwitches() throws {
        let store = FamilyPreview.family(), salary = title(store, "salary"), weekly = title(store, "weekly")
        _ = open(store, FamilyPreview.mom)
        change(store, FamilyPreview.mom) { $0.seesIncome = false }
        XCTAssertFalse(titles(try page()).contains(salary))
        XCTAssertTrue(titles(try page()).contains(title(store, "month")))
        change(store, FamilyPreview.mom) { $0.seesIncome = true; $0.seesOthersExpenses = false }
        XCTAssertEqual(titles(try page()), [salary, weekly])

        _ = open(store, FamilyPreview.ana)
        change(store, FamilyPreview.ana) { $0.seesOthersExpenses = true }
        XCTAssertTrue(titles(try page()).contains(weekly), "the market is shared with Ana")
        XCTAssertFalse(titles(try page()).contains(title(store, "rent")), "housing is hidden from Ana")
        change(store, FamilyPreview.ana) { $0.seesIncome = true }
        XCTAssertTrue(titles(try page()).contains(salary))
    }

    func testEachAllocationChoiceChangesTheAllocationsFace() throws {
        let store = FamilyPreview.family(), id = FamilyPreview.ana, housing = name(FamilyPreview.housing)
        _ = open(store, id)
        XCTAssertFalse(try bothFaces(store, id).contains(housing))
        change(store, id) { $0.setShare(.ownLimit(90 * major), for: FamilyPreview.housing) }
        XCTAssertTrue(try bothFaces(store, id).contains(housing))
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, (137 + 90) * major)
        change(store, id) { $0.setShare(.progress, for: FamilyPreview.housing) }
        let progress = try bothFaces(store, id)
        XCTAssertTrue(progress.contains(housing))
        XCTAssertTrue(progress.contains("family.progress.about".localized(100)))
        XCTAssertFalse(progress.contains { number($0) == String(1_200 * major) })
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, 137 * major)
        change(store, id) { $0.setShare(.addOnly, for: FamilyPreview.housing) }
        XCTAssertTrue(try bothFaces(store, id).contains("family.share.addOnly".localized))
        change(store, id) { $0.setShare(.hidden, for: FamilyPreview.housing) }
        XCTAssertFalse(try bothFaces(store, id).contains(housing))
    }

    func testAddAndEditOptions() throws {
        let store = FamilyPreview.family(), id = FamilyPreview.ana
        _ = open(store, id)
        XCTAssertFalse(isLocked())
        XCTAssertEqual(trashes(try page()), 4, "her own expenses")
        change(store, id) { $0.canAdd = false; $0.edits = .none }
        XCTAssertTrue(isLocked())
        XCTAssertEqual(trashes(try page()), 0)
        change(store, id) { $0.canAdd = true; $0.edits = .own; $0.seesOthersExpenses = true }
        XCTAssertFalse(isLocked())
        XCTAssertEqual(trashes(try page()), 4)
        XCTAssertGreaterThan(titles(try page()).count, 4)
        change(store, id) { $0.edits = .all }
        XCTAssertEqual(trashes(try page()), titles(try page()).count)
    }

    func testOneTransactionShownOrHidden() throws {
        let store = FamilyPreview.family()
        _ = open(store, FamilyPreview.ana)
        store.setVisibility(true, of: "rent", for: FamilyPreview.ana)
        settle()
        XCTAssertTrue(titles(try page()).contains(title(store, "rent")))
        store.setVisibility(false, of: "rent", for: FamilyPreview.ana)
        settle()
        XCTAssertFalse(titles(try page()).contains(title(store, "rent")))
    }

    func testChangingThePresetAndSeeAsChangeTheSameScreen() throws {
        let store = FamilyPreview.family()
        let screen = open(store, FamilyPreview.leo)
        store.update { $0.setPreset(.partner, for: FamilyPreview.leo) }
        settle()
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, store.ledger.balance)
        screen.show(personId: FamilyPreview.ana)
        settle()
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, 137 * major)
        XCTAssertEqual(titles(try page()).count, 4)
    }

    // MARK: - Allocation details

    private func openDetails(_ store: FamilyStore, _ id: String, _ key: String, name: String? = nil) throws -> [String] {
        let screen = try XCTUnwrap(FamilyAllocationDetailsViewController(
            store: store, personId: id, key: key, month: FamilyPreview.storyMonth()), "\(id) has no details of \(key)")
        draw(screen, name ?? "details-\(id)-\(key)")
        return visibleTexts(in: screen.view)
    }

    /// Card headers are drawn in capitals.
    private func hasSplitTitle(_ shown: [String]) -> Bool {
        shown.contains { $0.caseInsensitiveCompare("family.split.title".localized) == .orderedSame }
    }

    private func part(_ used: Int, _ limit: Int) -> String {
        "\((used * major).maskedCompactCurrencyString()) / \((limit * major).maskedCompactCurrencyString())"
    }

    func testOwnerAndPartnerSeeHowTheAllocationIsDivided() throws {
        let store = FamilyPreview.family(), edit = "allocation.details.action.edit".localized
        for id in [FamilyPreview.dad, FamilyPreview.mom] {
            let shown = try openDetails(store, id, FamilyPreview.market)
            XCTAssertTrue(hasSplitTitle(shown), id)
            XCTAssertTrue(shown.contains("Ana"), id)
            XCTAssertTrue(shown.contains(part(128, 200)), "Ana's part, for \(id)")
            XCTAssertTrue(shown.contains("family.split.rest".localized), id)
            XCTAssertTrue(shown.contains(part(482, 800)), "the rest, for \(id)")
            XCTAssertTrue(shown.contains(title(store, "weekly")), id)
            XCTAssertTrue(shown.contains { $0.contains(edit) }, id)
            XCTAssertEqual(shown.contains("family.who.title".localized), id == FamilyPreview.dad, "only the owner changes it")
        }
        XCTAssertFalse(hasSplitTitle(try openDetails(store, FamilyPreview.mom, FamilyPreview.housing)),
                       "nobody has a part of housing")
    }

    func testALimitedMemberSeesOnlyTheirPartInTheDetails() throws {
        let store = FamilyPreview.family(), id = FamilyPreview.ana
        let own = try openDetails(store, id, FamilyPreview.market)
        XCTAssertTrue(own.contains("family.card.limit".localized))
        XCTAssertTrue(own.contains((200 * major).currencyString(in: nil)))
        XCTAssertTrue(own.contains((128 * major).currencyString(in: nil)))
        XCTAssertFalse(own.contains((1_000 * major).currencyString(in: nil)), "the group's amount")
        XCTAssertFalse(hasSplitTitle(own))
        XCTAssertFalse(own.contains(title(store, "weekly")))
        XCTAssertFalse(own.contains { $0.contains("allocation.details.action.edit".localized) })

        let progress = try openDetails(store, id, FamilyPreview.savings)
        XCTAssertTrue(progress.contains("family.progress.about".localized(40)))
        for amount in [200, 300, 500] {
            XCTAssertFalse(progress.contains((amount * major).currencyString(in: nil)), "\(amount) with progress only")
        }
        XCTAssertNil(FamilyAllocationDetailsViewController(store: store, personId: id, key: FamilyPreview.housing,
                                                           month: FamilyPreview.storyMonth()), "hidden")

        let helper = try openDetails(store, FamilyPreview.nina, FamilyPreview.market)
        XCTAssertTrue(helper.contains("family.card.spent".localized))
        XCTAssertFalse(helper.contains((1_000 * major).currencyString(in: nil)))
    }

    /// A change on "Who sees this" shows at once on the open details.
    func testDetailsFollowAChangedLimit() throws {
        let store = FamilyPreview.family()
        XCTAssertTrue(try openDetails(store, FamilyPreview.dad, FamilyPreview.market).contains(part(128, 200)))
        change(store, FamilyPreview.ana) { $0.setShare(.ownLimit(300 * major), for: FamilyPreview.market) }
        XCTAssertTrue(visibleTexts(in: window).contains(part(128, 300)))
        XCTAssertTrue(visibleTexts(in: window).contains(part(482, 700)))
    }

    /// What is chosen in the setup is what the group opens with.
    func testTheGroupOpensWithTheSetupsChoices() throws {
        var plan = FamilyPreview.newPlan(filled: true)
        plan.updateAccess(of: FamilyPreview.mom) { $0.seesBalance = false }
        let store = FamilyPreview.open(plan)
        _ = open(store, FamilyPreview.mom)
        XCTAssertNotEqual(try page().monthCard.collapsedSummary.value, store.ledger.balance)
        _ = open(store, FamilyPreview.dad)
        XCTAssertEqual(try page().monthCard.collapsedSummary.value, store.ledger.balance)
    }

    func testCustomizeAndWhoSeesThis() {
        let store = FamilyPreview.family()
        draw(FamilyAccessViewController(store: store, personId: FamilyPreview.ana), "customize-ana")
        draw(FamilyWhoSeesViewController(store: store, item: .allocation(FamilyPreview.market)), "who-sees-allocation")
        draw(FamilyWhoSeesViewController(store: store, item: .transaction("weekly")), "who-sees-transaction")
        draw(FamilyPreviewMenuViewController(style: .insetGrouped), "menu")
    }
}
