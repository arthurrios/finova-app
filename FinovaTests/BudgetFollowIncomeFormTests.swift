//
//  BudgetFollowIncomeFormTests.swift
//  FinovaTests
//
//  The Budgets form with "budget follows income" on and off (Arthur, 2026-12-11).
//  On: no amount is typed. The field is locked and shows income × percent for the picked month,
//  Add saves that, and a month with no income is never saved as 0.
//  Off: the form works as before (the amount is required, and the typed amount is saved).
//

import UIKit
import XCTest

@testable import Finova

final class BudgetFollowIncomeFormTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!
    private var txRepo: TransactionRepository!
    private var budgetRepo: BudgetRepository!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var service: BudgetFollowsIncomeService!
    private var viewModel: BudgetsViewModel!

    private var current: Int { Date().monthAnchor }
    private func month(_ offset: Int) -> Int { BudgetsViewModel.monthAnchor(current, plusMonths: offset) }
    private func monthYear(_ anchor: Int) -> String {
        DateFormatter.monthYearFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(anchor)))
    }

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "followform_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaFollowForm-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        TransactionRepository.invalidateCache()
        txRepo = TransactionRepository(db: db)
        budgetRepo = BudgetRepository(db: db)
        suiteName = "follow-form-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        service = BudgetFollowsIncomeService(
            defaults: defaults, budgetRepo: budgetRepo, transactionRepo: txRepo, db: db,
            userKey: { "test" })
        viewModel = BudgetsViewModel(budgetRepo: budgetRepo, followIncome: service)
    }

    override func tearDown() {
        service.stop()
        defaults.removePersistentDomain(forName: suiteName)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func addIncome(_ amount: Int, month anchor: Int) throws {
        try txRepo.insertTransaction(TransactionModel(
            id: nil, title: UUID().uuidString, category: TransactionCategory.salary.key, amount: amount,
            type: "income",
            dateTimestamp: Int(Date.fromMonthAnchor(anchor).addingTimeInterval(9 * 86_400).timeIntervalSince1970),
            budgetMonthDate: anchor, creditCardId: nil, foreign: nil))
        TransactionRepository.invalidateCache()
    }

    private func budget(_ anchor: Int) -> Int? {
        budgetRepo.fetchBudgets().first { $0.monthDate == anchor }?.amount
    }

    // MARK: - The pure rule

    func testEachMonthGetsItsIncomeTimesPercentAndMonthsWithNoIncomeAreLeftOut() {
        let plan = BudgetsViewModel.followIncomeSave(
            months: [1, 2, 3], percent: 80, income: [1: 100_000, 3: 50_000], existing: [:])
        XCTAssertEqual(plan.amounts, [1: 80_000, 3: 40_000], "month 2 has no income: never saved as 0")
        XCTAssertEqual(plan.conflicts, [])
        XCTAssertTrue(plan.firstMonthHasIncome)
    }

    func testOnlyADifferentExistingBudgetIsAConflict() {
        let plan = BudgetsViewModel.followIncomeSave(
            months: [1, 2], percent: 100, income: [1: 10_000, 2: 20_000], existing: [1: 10_000, 2: 5_000])
        XCTAssertEqual(plan.conflicts, [2], "month 1 already holds the same amount")
    }

    func testAPickedMonthWithNoIncomeSavesNothing() {
        let plan = BudgetsViewModel.followIncomeSave(
            months: [1, 2], percent: 100, income: [2: 20_000], existing: [:])
        XCTAssertFalse(plan.firstMonthHasIncome)
    }

    // MARK: - Switch on: the view model

    func testSwitchOnAddsTheComputedAmountForTheMonth() throws {
        let past = month(-2)
        try addIncome(500_000, month: past)
        service.enable(percent: 80, includePastMonths: false)  // starts this month: past is not covered

        XCTAssertEqual(viewModel.followIncomeAmount(monthYearDate: monthYear(past)), 400_000)
        let plan = try XCTUnwrap(viewModel.followIncomeSave(monthYearDate: monthYear(past), endMonth: nil))
        XCTAssertEqual(plan.amounts, [past: 400_000])
        XCTAssertEqual(plan.conflicts, [])

        guard case .success(let written) = viewModel.saveFollowingIncome(plan, replaceExisting: true) else {
            return XCTFail("save failed")
        }
        XCTAssertEqual(written, [past])
        XCTAssertEqual(budget(past), 400_000)
    }

    func testSwitchOnWithNoIncomeInTheMonthSavesNoZero() throws {
        service.enable(percent: 80, includePastMonths: false)
        let empty = month(-3)
        XCTAssertEqual(viewModel.followIncomeAmount(monthYearDate: monthYear(empty)), 0)
        let plan = try XCTUnwrap(viewModel.followIncomeSave(monthYearDate: monthYear(empty), endMonth: nil))
        XCTAssertFalse(plan.firstMonthHasIncome)
        XCTAssertTrue(plan.amounts.isEmpty)
        XCTAssertNil(budget(empty))
    }

    func testSwitchOnRangeReplacesAFixedMonthAndItFollowsIncomeAgain() throws {
        try addIncome(200_000, month: current)
        try addIncome(300_000, month: month(1))
        service.enable(percent: 50, includePastMonths: false)
        service.optOut(month: month(1))
        try budgetRepo.update(budget: BudgetModel(monthDate: month(1), amount: 1_000))

        let plan = try XCTUnwrap(viewModel.followIncomeSave(monthYearDate: monthYear(current), endMonth: month(2)))
        XCTAssertEqual(plan.amounts, [current: 100_000, month(1): 150_000], "month +2 has no income")
        XCTAssertEqual(plan.conflicts, [month(1)])

        _ = viewModel.saveFollowingIncome(plan, replaceExisting: true)
        XCTAssertEqual(budget(month(1)), 150_000)
        XCTAssertFalse(service.settings.optedOutMonths.contains(month(1)), "it follows income again")
        XCTAssertNil(budget(month(2)), "no income: no budget of 0 written")
    }

    func testSwitchOnRangeKeepLeavesTheFixedMonthAlone() throws {
        try addIncome(200_000, month: current)
        try addIncome(300_000, month: month(1))
        service.enable(percent: 50, includePastMonths: false)
        service.optOut(month: month(1))
        try budgetRepo.update(budget: BudgetModel(monthDate: month(1), amount: 1_000))

        let plan = try XCTUnwrap(viewModel.followIncomeSave(monthYearDate: monthYear(current), endMonth: month(1)))
        _ = viewModel.saveFollowingIncome(plan, replaceExisting: false)
        XCTAssertEqual(budget(month(1)), 1_000)
        XCTAssertTrue(service.settings.optedOutMonths.contains(month(1)))
    }

    // MARK: - The form, switch on and off

    private final class Spy: BudgetsViewDelegate {
        var typed: [(String, Int)] = []
        var following: [(String, Int?)] = []
        func didTapAddBudgetButton(monthYearDate: String, budgetAmount: Int) { typed.append((monthYearDate, budgetAmount)) }
        func didTapAddBudgets(monthYearDate: String, budgetAmount: Int, endMonth: Int) { typed.append((monthYearDate, budgetAmount)) }
        func didTapAddFollowingIncome(monthYearDate: String, endMonth: Int?) { following.append((monthYearDate, endMonth)) }
        func didToggleFollowIncome(isOn: Bool) {}
        func didPickFollowIncomePercent(_ percent: Int) {}
        func didTapCustomFollowIncomePercent() {}
        func didTapBackButton() {}
        func didTapManageTags() {}
    }

    private func makeForm(followIncomeCents: Int) -> (BudgetsView, Spy) {
        let view = BudgetsView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let spy = Spy()
        view.delegate = spy
        view.followIncomeAmount = { _ in followIncomeCents }
        view.suggestedAmount = { _ in 0 }
        return (view, spy)
    }

    func testSwitchOnLocksTheAmountAndAddNeedsNoTypedValue() {
        let (form, spy) = makeForm(followIncomeCents: 80_000)
        form.setFollowIncome(enabled: true, percent: 80)
        form.fillForm(monthYearDate: monthYear(current), cents: nil)

        XCTAssertTrue(form.followIncomeFormState.isReadOnly)
        XCTAssertEqual(form.followIncomeFormState.cents, 80_000)
        XCTAssertFalse(form.followIncomeFormState.showsNoIncome)

        form.tapAdd()
        XCTAssertEqual(spy.following.count, 1)
        XCTAssertEqual(spy.following.first?.0, monthYear(current))
        XCTAssertTrue(spy.typed.isEmpty)
    }

    func testSwitchOnWithNoIncomeShowsTheHintAndDoesNotSave() {
        let (form, spy) = makeForm(followIncomeCents: 0)
        form.setFollowIncome(enabled: true, percent: 80)
        form.fillForm(monthYearDate: monthYear(current), cents: nil)

        XCTAssertTrue(form.followIncomeFormState.showsNoIncome)
        form.tapAdd()
        XCTAssertTrue(spy.following.isEmpty)
        XCTAssertTrue(spy.typed.isEmpty)
    }

    func testSwitchOffStillNeedsATypedAmount() {
        let (form, spy) = makeForm(followIncomeCents: 80_000)
        form.setFollowIncome(enabled: false, percent: 80)
        form.fillForm(monthYearDate: monthYear(current), cents: nil)

        XCTAssertFalse(form.followIncomeFormState.isReadOnly)
        form.tapAdd()
        XCTAssertTrue(spy.typed.isEmpty, "no amount: blocked, as before")

        form.fillForm(monthYearDate: monthYear(current), cents: 12_345)
        form.tapAdd()
        XCTAssertEqual(spy.typed.first?.1, 12_345)
        XCTAssertTrue(spy.following.isEmpty)
    }

    func testTurningTheSwitchOffUnlocksAndClearsTheAmount() {
        let (form, _) = makeForm(followIncomeCents: 80_000)
        form.setFollowIncome(enabled: true, percent: 80)
        form.fillForm(monthYearDate: monthYear(current), cents: nil)
        form.setFollowIncome(enabled: false, percent: 80)

        XCTAssertFalse(form.followIncomeFormState.isReadOnly)
        XCTAssertFalse(form.followIncomeFormState.showsNoIncome)
    }
}
