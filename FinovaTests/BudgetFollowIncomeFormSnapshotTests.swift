//
//  BudgetFollowIncomeFormSnapshotTests.swift
//  FinovaTests
//
//  The Budgets screen with "budget follows income" on (amount locked, income × percent) and off
//  (amount typed), in light and dark, on demo data in a throwaway database.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs; the XCTAttachments are always produced.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class BudgetFollowIncomeFormSnapshotTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!
    private var txRepo: TransactionRepository!
    private var budgetRepo: BudgetRepository!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var service: BudgetFollowsIncomeService!

    private var current: Int { Date().monthAnchor }
    private func month(_ offset: Int) -> Int { BudgetsViewModel.monthAnchor(current, plusMonths: offset) }

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "followshot_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaFollowShot-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        TransactionRepository.invalidateCache()
        txRepo = TransactionRepository(db: db)
        budgetRepo = BudgetRepository(db: db)
        suiteName = "follow-shot-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        service = BudgetFollowsIncomeService(
            defaults: defaults, budgetRepo: budgetRepo, transactionRepo: txRepo, db: db, userKey: { "shot" })
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    /// Demo data: a salary in each of the last months and this one, and a few budgets.
    private func seed() throws {
        for (offset, amount) in [(-2, 850_000), (-1, 850_000), (0, 920_000), (1, 850_000)] {
            try txRepo.insertTransaction(TransactionModel(
                id: nil, title: "Salário", category: TransactionCategory.salary.key, amount: amount,
                type: "income",
                dateTimestamp: Int(Date.fromMonthAnchor(month(offset)).addingTimeInterval(4 * 86_400).timeIntervalSince1970),
                budgetMonthDate: month(offset), creditCardId: nil, foreign: nil))
        }
        TransactionRepository.invalidateCache()
        for (offset, amount) in [(-2, 600_000), (-1, 650_000)] {
            try budgetRepo.insert(budget: BudgetModel(monthDate: month(offset), amount: amount))
        }
    }

    private func render(_ name: String, followIncome: Bool, style: UIUserInterfaceStyle) throws {
        try seed()
        if followIncome { service.enable(percent: 80, includePastMonths: false) }
        let viewModel = BudgetsViewModel(
            budgetRepo: budgetRepo, initialDate: Date.fromMonthAnchor(month(1)), followIncome: service)
        let controller = BudgetsViewController(contentView: BudgetsView(), viewModel: viewModel)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        if !followIncome {
            controller.contentView.fillForm(
                monthYearDate: DateFormatter.monthYearFormatter.string(from: Date.fromMonthAnchor(month(1))),
                cents: 300_000)
        }
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // drawHierarchy draws nothing in the test host; render the layer tree instead.
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"], let data = image.pngData() {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        window.isHidden = true
    }

    func testFollowIncomeOnLight() throws { try render("budgets-follow-on-light", followIncome: true, style: .light) }
    func testFollowIncomeOnDark() throws { try render("budgets-follow-on-dark", followIncome: true, style: .dark) }
    func testFollowIncomeOffLight() throws { try render("budgets-follow-off-light", followIncome: false, style: .light) }
    func testFollowIncomeOffDark() throws { try render("budgets-follow-off-dark", followIncome: false, style: .dark) }
}
