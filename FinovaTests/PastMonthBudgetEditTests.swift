//
//  PastMonthBudgetEditTests.swift
//  FinovaTests
//
//  A closed month's budget can be corrected (Arthur, 2026-12-26). The month wheel used to start at
//  the current month, and the amount was locked while the budget follows income. A corrected month
//  stays as typed, goes to sync, and moves the running total later months show.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class PastMonthBudgetEditTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!
    private var txRepo: TransactionRepository!
    private var budgetRepo: BudgetRepository!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var service: BudgetFollowsIncomeService!
    private var viewModel: BudgetsViewModel!
    private var controller: BudgetsViewController!
    private var form: BudgetsView!

    private var current: Int { Date().monthAnchor }
    private func month(_ offset: Int) -> Int { BudgetsViewModel.monthAnchor(current, plusMonths: offset) }
    private func monthYear(_ anchor: Int) -> String {
        DateFormatter.monthYearFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(anchor)))
    }

    override func setUp() async throws {
        UIDUserDefaultsManager.shared.currentUserUID = "pastbudget_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaPastBudget-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        TransactionRepository.invalidateCache()
        txRepo = TransactionRepository(db: db)
        budgetRepo = BudgetRepository(db: db)
        suiteName = "past-budget-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        service = BudgetFollowsIncomeService(
            defaults: defaults, budgetRepo: budgetRepo, transactionRepo: txRepo, db: db,
            userKey: { "test" })
        viewModel = BudgetsViewModel(budgetRepo: budgetRepo, followIncome: service)
        form = BudgetsView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller = BudgetsViewController(contentView: form, viewModel: viewModel)
    }

    override func tearDown() async throws {
        service.stop()
        controller = nil
        defaults.removePersistentDomain(forName: suiteName)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
    }

    private func add(_ amount: Int, type: String, month anchor: Int) throws {
        try txRepo.insertTransaction(TransactionModel(
            id: nil, title: UUID().uuidString, category: TransactionCategory.salary.key, amount: amount,
            type: type,
            dateTimestamp: Int(Date.fromMonthAnchor(anchor).addingTimeInterval(9 * 86_400).timeIntervalSince1970),
            budgetMonthDate: anchor, creditCardId: nil, foreign: nil))
        TransactionRepository.invalidateCache()
    }

    private func budget(_ anchor: Int) -> Int? {
        budgetRepo.fetchBudgets().first { $0.monthDate == anchor }?.amount
    }

    // MARK: - The month wheel

    private func monthField() throws -> (Input, UIPickerView) {
        let input = Input(type: .date(style: .monthYear), placeholder: "00/0000")
        return (input, try XCTUnwrap(input.textField.inputView as? UIPickerView))
    }

    private func pick(_ anchor: Int, on input: Input, _ wheel: UIPickerView) throws {
        let date = Date(timeIntervalSince1970: TimeInterval(anchor))
        let year = String(Calendar.current.component(.year, from: date))
        let row = try XCTUnwrap(
            (0..<input.pickerView(wheel, numberOfRowsInComponent: 1)).first {
                input.pickerView(wheel, titleForRow: $0, forComponent: 1) == year
            }, "the wheel has no \(year)")
        wheel.selectRow(row, inComponent: 1, animated: false)
        input.pickerView(wheel, didSelectRow: row, inComponent: 1)
        let name = DateFormatter().monthSymbols[Calendar.current.component(.month, from: date) - 1]
        let monthRow = try XCTUnwrap(
            (0..<input.pickerView(wheel, numberOfRowsInComponent: 0)).first {
                input.pickerView(wheel, titleForRow: $0, forComponent: 0) == name
            }, "the wheel has no \(name) in \(year)")
        wheel.selectRow(monthRow, inComponent: 0, animated: false)
        input.pickerView(wheel, didSelectRow: monthRow, inComponent: 0)
        input.textField.sendActions(for: .editingDidEnd)
    }

    func testTheWheelReachesPastMonthsOfThisYearAndOfEarlierYears() throws {
        let (input, wheel) = try monthField()
        for anchor in [month(-1), month(-13), month(3)] {
            try pick(anchor, on: input, wheel)
            XCTAssertEqual(input.textField.text, monthYear(anchor))
        }
    }

    func testOpeningAndClosingTheWheelKeepsTheFilledPastMonth() throws {
        let (input, _) = try monthField()
        input.textField.text = monthYear(month(-1))
        input.textField.sendActions(for: .editingDidBegin)
        input.textField.sendActions(for: .editingDidEnd)
        XCTAssertEqual(input.textField.text, monthYear(month(-1)))
    }

    func testAnEmptyFieldOpensOnThisMonth() throws {
        let (input, _) = try monthField()
        input.textField.sendActions(for: .editingDidBegin)
        input.textField.sendActions(for: .editingDidEnd)
        XCTAssertEqual(input.textField.text, monthYear(current))
    }

    // MARK: - With "budget follows income" on

    func testOnlyAPastMonthUnlocksTheAmount() {
        service.enable(percent: 100, includePastMonths: true)
        controller.loadViewIfNeeded()

        form.fillForm(monthYearDate: monthYear(current), cents: nil)
        XCTAssertTrue(form.followIncomeFormState.isReadOnly)
        form.fillForm(monthYearDate: monthYear(month(-1)), cents: nil)
        XCTAssertFalse(form.followIncomeFormState.isReadOnly)
        form.fillForm(monthYearDate: monthYear(month(1)), cents: nil)
        XCTAssertTrue(form.followIncomeFormState.isReadOnly)
    }

    func testATypedPastMonthIsNotWrittenOverByTheSwitch() throws {
        let past = month(-1)
        try add(500_000, type: "income", month: past)
        service.enable(percent: 100, includePastMonths: true)
        controller.loadViewIfNeeded()
        try budgetRepo.delete(monthDate: past)  // so Add saves with no "replace?" alert

        form.fillForm(monthYearDate: monthYear(past), cents: 900_000)
        form.tapAdd()
        XCTAssertEqual(budget(past), 900_000)

        try add(10_000, type: "income", month: past)
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(past), 900_000, "typed by hand: it stays")
    }

    // MARK: - "Use income" links the month to its income

    private func saveWithUseIncome(_ anchor: Int) {
        form.fillForm(monthYearDate: monthYear(anchor), cents: nil)
        form.tapSuggestion()
        form.tapAdd()
    }

    /// The controller's suggestion reads the shared database; these tests read their own.
    private func loadForm() {
        controller.loadViewIfNeeded()
        form.suggestedAmount = { [service] in
            BudgetsViewModel.monthAnchor(of: $0).flatMap { service?.availableIncomeByMonth()[$0] } ?? 0
        }
    }

    func testAMonthSavedWithUseIncomeFollowsLaterIncomeWithTheSwitchOff() throws {
        service.start()
        loadForm()
        for anchor in [month(-1), current, month(1)] {
            try add(500_000, type: "income", month: anchor)
            saveWithUseIncome(anchor)
            XCTAssertEqual(budget(anchor), 500_000)
            try add(120_000, type: "income", month: anchor)
            XCTAssertEqual(budget(anchor), 620_000, "the income grew: the budget follows")
        }
        XCTAssertFalse(service.settings.isEnabled)
        XCTAssertNil(budget(month(-2)), "only the linked months are written")
    }

    func testAPastMonthSavedWithUseIncomeKeepsFollowingWithTheSwitchOn() throws {
        let past = month(-1)
        try add(500_000, type: "income", month: past)
        service.enable(percent: 80, includePastMonths: false)
        loadForm()
        saveWithUseIncome(past)
        try add(100_000, type: "income", month: past)
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(past), 600_000)
        XCTAssertEqual(service.settings.percent(forMonth: past), 100)
    }

    func testAnAmountChangedAfterUseIncomeStaysFixed() throws {
        try add(500_000, type: "income", month: current)
        loadForm()
        form.fillForm(monthYearDate: monthYear(current), cents: nil)
        form.tapSuggestion()
        form.fillForm(monthYearDate: monthYear(current), cents: 700_000)
        form.tapAdd()
        try add(100_000, type: "income", month: current)
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(current), 700_000)
    }

    func testTypingANewAmountUnlinksTheMonth() throws {
        try add(500_000, type: "income", month: current)
        service.link(month: current)
        XCTAssertEqual(budget(current), 500_000)
        try budgetRepo.delete(monthDate: current)  // so Add saves with no "replace?" alert
        loadForm()
        try budgetRepo.delete(monthDate: current)
        form.fillForm(monthYearDate: monthYear(current), cents: 700_000)
        form.tapAdd()
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(current), 700_000)
        XCTAssertTrue(service.settings.linkedMonths.isEmpty)
    }

    func testTheSwitchTakesOverALinkedMonthItCovers() throws {
        try add(500_000, type: "income", month: current)
        service.link(month: current)
        service.enable(percent: 80, includePastMonths: false)
        XCTAssertEqual(budget(current), 400_000)
    }

    // MARK: - Months saved before links existed

    @discardableResult
    private func addIncome(_ amount: Int, month anchor: Int, title: String) throws -> Int {
        try txRepo.insertTransaction(incomeModel(amount, month: anchor, title: title))
        return try XCTUnwrap(db.fetchSingleInt("SELECT id FROM Transactions WHERE title = ?;", textBinding: title))
    }

    private func incomeModel(_ amount: Int, month anchor: Int, title: String, id: Int? = nil) -> TransactionModel {
        TransactionModel(
            id: id, title: title, category: TransactionCategory.salary.key, amount: amount, type: "income",
            dateTimestamp: Int(Date.fromMonthAnchor(anchor).addingTimeInterval(9 * 86_400).timeIntervalSince1970),
            budgetMonthDate: anchor, creditCardId: nil, foreign: nil)
    }

    func testAnOlderMonthSavedFromIncomeFollowsEditsMovesAndDeletesWithNoNewSave() throws {
        let past = month(-1)
        let id = try addIncome(500_000, month: past, title: "salary")
        try addIncome(300_000, month: month(-2), title: "older")
        try budgetRepo.insert(budget: BudgetModel(monthDate: past, amount: 500_000))
        try budgetRepo.insert(budget: BudgetModel(monthDate: month(-2), amount: 700_000))
        service.recomputeIfEnabled()  // the dashboard does this at launch
        XCTAssertEqual(service.settings.linkedMonths, [past], "only the budget that equals its income")
        XCTAssertEqual(budget(past), 500_000)
        service.start()

        try txRepo.updateTransactionDirectly(incomeModel(650_000, month: past, title: "salary", id: id))
        XCTAssertEqual(budget(past), 650_000, "edited")
        let extra = try addIncome(50_000, month: past, title: "extra")
        XCTAssertEqual(budget(past), 700_000, "added")
        try txRepo.updateTransactionDirectly(incomeModel(50_000, month: current, title: "extra", id: extra))
        XCTAssertEqual(budget(past), 650_000, "moved to another month")
        try addIncome(10_000, month: past, title: "third")
        try txRepo.deleteBatch(ids: [id])
        XCTAssertEqual(budget(past), 10_000, "deleted")
        XCTAssertEqual(budget(month(-2)), 700_000, "a typed budget is never touched")
    }

    func testAMonthTypedByHandIsNotLinkedEvenIfItEqualsItsIncome() {
        let settings = BudgetFollowsIncomeService.Settings(
            isEnabled: true, startMonth: month(-1), optedOutMonths: [current])
        XCTAssertEqual(
            BudgetFollowsIncomeService.monthsSavedFromIncome(
                existing: [month(-2): 500, current: 500], income: [month(-2): 500, current: 500],
                settings: settings),
            [month(-2)])
    }

    /// Someone who turned the switch off in an older version, then updates the app.
    func testNothingIsLinkedForAUserWhoTurnedTheSwitchOffBefore() throws {
        let past = month(-1)
        try addIncome(500_000, month: past, title: "salary")
        try budgetRepo.insert(budget: BudgetModel(monthDate: past, amount: 500_000))
        defaults.set(false, forKey: "budgetFollowsIncome.enabled.test")
        defaults.set(month(-1), forKey: "budgetFollowsIncome.startMonth.test")
        service.recomputeIfEnabled()
        try addIncome(100_000, month: past, title: "more")
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(past), 500_000)
        XCTAssertTrue(service.settings.linkedMonths.isEmpty)

        // "Use income" still links a month they ask for.
        service.link(month: past)
        XCTAssertEqual(budget(past), 600_000)
    }

    func testTurningTheSwitchOffLeavesFixedBudgets() throws {
        try addIncome(500_000, month: current, title: "salary")
        service.enable(percent: 100, includePastMonths: false)
        service.disable()
        try addIncome(100_000, month: current, title: "more")
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(current), 500_000)
    }

    func testAnAmountTypedOnAnotherDeviceIsNotWrittenOver() throws {
        let past = month(-1)
        try addIncome(500_000, month: past, title: "salary")
        service.link(month: past)
        // What an inbound sync does: the row changes, this device's settings do not.
        try budgetRepo.update(budget: BudgetModel(monthDate: past, amount: 900_000))
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(past), 900_000)
        try addIncome(100_000, month: past, title: "more")
        service.recomputeIfEnabled()
        XCTAssertEqual(budget(past), 900_000)
    }

    // MARK: - After the correction

    func testCorrectingAPastMonthMovesTheRunningTotalAndSyncs() throws {
        let past = month(-1)
        try budgetRepo.insert(budget: BudgetModel(monthDate: past, amount: 100_000))
        try add(400_000, type: "expense", month: past)
        db.executeSyncUpdate("UPDATE Budgets SET sync_status = 'synced' WHERE month_date = ?;", intBindings: [past])

        let history = BudgetHistoryService(
            allocationRepo: BudgetAllocationRepository(db: db), transactionRepo: txRepo, budgetRepo: budgetRepo)
        func savedSoFar() -> Int {
            history.history(in: .active).wholeMonth.savings(through: current).net
        }
        XCTAssertEqual(savedSoFar(), -300_000, "the overspend reaches the open month's total")

        guard case .success = viewModel.forceUpdateBudget(amount: 450_000, monthYearDate: monthYear(past)) else {
            return XCTFail("save failed")
        }
        XCTAssertEqual(savedSoFar(), 50_000)
        XCTAssertEqual(budgetRepo.fetchPendingSync().map(\.monthDate), [past])
    }
}
