//
//  BudgetHistoryViewModelTests.swift
//  FinovaTests
//
//  The history screen's navigation and savings start: the month arrows stop at the ends of the bars
//  on screen, the start-month menu begins at the first planned month, and the chosen start is
//  remembered per ledger and only ever changed by the user. Also pins the history button on the
//  front of the month card.
//
//  The view model reads through `BudgetHistoryReading`, so a stub hands it a fixed history and
//  nothing here touches the database.
//

import Foundation
import UIKit
import XCTest

@testable import Finova

final class BudgetHistoryViewModelTests: XCTestCase {

    /// 15 October 2026, so the window is fixed whatever day the suite runs.
    private let reference = Date(timeIntervalSince1970: 1_792_065_600)

    private final class StubReader: BudgetHistoryReading {
        var history: BudgetHistory
        var expenses: [Transaction] = []
        init(_ history: BudgetHistory) { self.history = history }
        func history(in scope: LedgerScope, includeWholeMonth: Bool, asOf reference: Date) -> BudgetHistory {
            history
        }
        func expenses(in scope: LedgerScope) -> [Transaction] { expenses }
    }

    private func expense(_ amount: Int, daysFromReference days: Int) -> Transaction {
        let date = reference.addingTimeInterval(TimeInterval(days * 86_400))
        return Transaction(
            data: UITransactionData(
                id: nil, title: "t", amount: amount,
                dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor,
                isRecurring: nil, hasInstallments: nil, parentTransactionId: nil,
                installmentNumber: nil, totalInstallments: nil, originalAmount: nil,
                creditCardId: nil, isCreditCardStatement: nil,
                category: .groceries, type: .expense))
    }

    /// Thirteen months ending at `reference`, oldest first.
    private func anchors(endingAt date: Date) -> [Int] {
        (0..<BudgetHistory.minimumWindowMonths).reversed().map { date.monthAnchor(offsetByMonths: -$0) }
    }

    /// A whole-month history with a budget and some spending from `plannedFrom` on.
    private func history(anchors: [Int], plannedFrom first: Int = 0) -> BudgetHistory {
        var totals: [Int: BudgetHistory.MonthTotal] = [:]
        for (index, anchor) in anchors.enumerated() {
            totals[anchor] = index >= first
                ? .init(budget: 1_000, used: 900) : .init(budget: nil, used: 400)
        }
        return BudgetHistory(
            monthAnchors: anchors, currentAnchor: anchors.last!, allocations: [], spentByCategory: [:],
            monthTotals: totals)
    }

    /// A private suite per test, so a remembered start never leaks between tests or into the app.
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "BudgetHistoryViewModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeViewModel(
        _ reader: StubReader, monthAnchor: Int? = nil,
        scope: LedgerScope = LedgerScope(groupId: nil, localUid: "test-user")
    ) -> BudgetHistoryViewModel {
        let viewModel = BudgetHistoryViewModel(
            ledgerScope: scope,
            monthAnchor: monthAnchor,
            service: reader,
            reference: { [reference] in reference },
            defaults: defaults)
        viewModel.load()
        return viewModel
    }

    // MARK: - Month arrows

    func testArrowsFromTheOpenMonthGoBackButNotForward() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)))

        XCTAssertEqual(viewModel.selectedAnchor, months.last)
        XCTAssertEqual(viewModel.neighbour(by: -1), months[months.count - 2])
        XCTAssertNil(viewModel.neighbour(by: 1))
    }

    func testArrowsStepBothWaysFromAMiddleMonth() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)), monthAnchor: months[10])

        XCTAssertEqual(viewModel.neighbour(by: -1), months[9])
        XCTAssertEqual(viewModel.neighbour(by: 1), months[11])
    }

    func testBackArrowStopsAtTheFirstBarOfSixMonths() {
        let months = anchors(endingAt: reference)
        // The sixth bar from the end is the first one on screen at 6M.
        let viewModel = makeViewModel(StubReader(history(anchors: months)), monthAnchor: months[7])

        XCTAssertEqual(viewModel.range, .sixMonths)
        XCTAssertEqual(viewModel.series.months.first?.monthAnchor, months[7])
        XCTAssertNil(viewModel.neighbour(by: -1))
        XCTAssertEqual(viewModel.neighbour(by: 1), months[8])
    }

    func testBackArrowStopsAtTheFirstBarOfTwelveMonths() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)), monthAnchor: months[1])

        // A month older than six opens the longer range, so the arrows can reach it.
        XCTAssertEqual(viewModel.range, .twelveMonths)
        XCTAssertEqual(viewModel.series.months.first?.monthAnchor, months[1])
        XCTAssertNil(viewModel.neighbour(by: -1))
        XCTAssertEqual(viewModel.neighbour(by: 1), months[2])
    }

    // MARK: - Savings start

    func testStartOptionsBeginAtTheFirstPlannedMonthAndLeaveOutTheOpenOne() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months, plannedFrom: 5)))

        XCTAssertEqual(viewModel.savingsStartOptions, Array(months[5..<(months.count - 1)]))
    }

    func testNoPlanAnywhereOffersNoStartMonths() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(
            StubReader(history(anchors: months, plannedFrom: months.count)))
        XCTAssertEqual(viewModel.savingsStartOptions, [])
    }

    func testStartMonthCountsFromItself() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)))
        let all = viewModel.savings

        viewModel.select(savingsStart: months[10])

        XCTAssertEqual(all.months, 12)
        XCTAssertEqual(viewModel.savings.months, 2)
        XCTAssertEqual(viewModel.savings.net, 200)
    }

    func testBackReturnsToWhereTheDrillStartedAndThePickerStartsOver() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)))
        XCTAssertTrue(viewModel.filterTrail.isEmpty)

        viewModel.drill(into: .category(.groceries))
        XCTAssertEqual(viewModel.filterTrail, [.wholeMonth])

        viewModel.goBack()
        XCTAssertEqual(viewModel.filter, .wholeMonth)
        XCTAssertTrue(viewModel.filterTrail.isEmpty)

        viewModel.drill(into: .category(.groceries))
        viewModel.choose(filter: .wholeMonth)
        XCTAssertTrue(viewModel.filterTrail.isEmpty)
    }

    func testSavedFollowsTheSelectedMonth() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)))

        // The open month counts up to the month before it: all 12 closed months.
        XCTAssertEqual(viewModel.savings.months, 12)
        XCTAssertEqual(viewModel.savingsEndMonth, months[11])

        viewModel.select(month: months[9])
        XCTAssertEqual(viewModel.savings.months, 10)
        XCTAssertEqual(viewModel.savingsEndMonth, months[9])
    }

    // MARK: - Up to / Only

    func testOnlyCountsTheSelectedMonthAndTheWhyCardFollows() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)), monthAnchor: months[9])
        XCTAssertEqual(viewModel.savings.months, 10)

        viewModel.select(savingsScope: .only)

        XCTAssertEqual(viewModel.savings.months, 1)
        XCTAssertEqual(viewModel.savings.net, 100)
        XCTAssertEqual(viewModel.contributors?.total, 100)
        XCTAssertEqual(viewModel.contributors?.firstMonth, months[9])
        XCTAssertEqual(viewModel.contributors?.lastMonth, months[9])
        XCTAssertFalse(viewModel.isSoFar)

        // Scrubbing the chart moves the one month counted.
        viewModel.select(month: months[11])
        XCTAssertEqual(viewModel.contributors?.firstMonth, months[11])
    }

    func testOnlyIgnoresTheChosenStartWithoutChangingIt() {
        let months = anchors(endingAt: reference)
        let viewModel = makeViewModel(StubReader(history(anchors: months)), monthAnchor: months[9])
        viewModel.select(savingsStart: months[10])
        XCTAssertEqual(viewModel.savings.months, 0)

        viewModel.select(savingsScope: .only)
        XCTAssertEqual(viewModel.savings.months, 1)
        XCTAssertEqual(viewModel.savingsStart, months[10])

        viewModel.select(savingsScope: .upTo)
        XCTAssertEqual(viewModel.savings.months, 0)
    }

    func testOnlyOnTheOpenMonthCountsItSoFar() {
        let months = anchors(endingAt: reference)
        let reader = StubReader(history(anchors: months))
        // Spent yesterday and today count; the bill scheduled for next week does not, though the
        // month's bar (900 of 1,000 here) still includes it.
        reader.expenses = [
            expense(300, daysFromReference: -1), expense(200, daysFromReference: 0),
            expense(400, daysFromReference: 7),
        ]
        let viewModel = makeViewModel(reader)
        XCTAssertFalse(viewModel.isSoFar)

        viewModel.select(savingsScope: .only)

        // What the open month has left up to today, and the Why card adds up to the same.
        XCTAssertTrue(viewModel.isSoFar)
        XCTAssertEqual(viewModel.savings.months, 1)
        XCTAssertEqual(viewModel.savings.net, 500)
        XCTAssertEqual(viewModel.contributors?.total, 500)
        XCTAssertEqual(viewModel.selectedMonth?.spent, 900)
        XCTAssertEqual(viewModel.contributors?.firstMonth, months.last)

        // The running total still leaves the open month out.
        viewModel.select(savingsScope: .upTo)
        XCTAssertFalse(viewModel.isSoFar)
        XCTAssertEqual(viewModel.savings.months, 12)
    }

    func testSavedSplitsInTwoAndAlwaysAddsUp() throws {
        let anchors = anchors(endingAt: reference)
        var totals: [Int: BudgetHistory.MonthTotal] = [:]
        for anchor in anchors { totals[anchor] = .init(budget: 1_000, used: 900) }
        totals[anchors[11]] = .init(budget: 1_500, used: 1_800, invested: 700, rescued: 500)
        totals[anchors[12]] = .init(budget: 1_000, used: 600, invested: 600)
        let reader = StubReader(BudgetHistory(
            monthAnchors: anchors, currentAnchor: anchors[12], allocations: [], spentByCategory: [:],
            monthTotals: totals))
        let viewModel = makeViewModel(reader, monthAnchor: anchors[11])

        // Eleven months left 100 each, this one is 300 over: 800 left over, 200 in investments.
        XCTAssertEqual(viewModel.savedSplit?.leftOver, 800)
        XCTAssertEqual(viewModel.savedSplit?.investments.net, 200)
        XCTAssertEqual(viewModel.savedSplit?.total, 1_000)
        XCTAssertEqual(viewModel.contributors?.total, 1_000)

        viewModel.select(savingsScope: .only)
        XCTAssertEqual(viewModel.savedSplit?.total, -100)
        viewModel.select(month: anchors[10])
        XCTAssertNil(viewModel.savedSplit, "nothing moved: Saved stays one figure")

        // The open month counts only what is dated up to today: the investment dated later is not in.
        viewModel.select(month: anchors[12])
        XCTAssertEqual(viewModel.savedSplit?.investments.net ?? 0, 0)
    }

    func testTheScreenOpensOnUpToEveryTime() {
        let months = anchors(endingAt: reference)
        makeViewModel(StubReader(history(anchors: months))).select(savingsScope: .only)

        XCTAssertEqual(makeViewModel(StubReader(history(anchors: months))).savingsScope, .upTo)
    }

    func testStartIsKeptEvenWhenTheWindowMovesPastIt() {
        // Only the user changes the start. A month later the window no longer shows it, and the total
        // still counts from it rather than quietly switching to "since the start".
        let months = anchors(endingAt: reference)
        let reader = StubReader(history(anchors: months))
        let viewModel = makeViewModel(reader)
        viewModel.select(savingsStart: months[0])

        let later = anchors(endingAt: reference.addingTimeInterval(32 * 86_400))
        reader.history = history(anchors: later)
        viewModel.load()

        XCTAssertFalse(later.contains(months[0]))
        XCTAssertEqual(viewModel.savingsStart, months[0])
    }

    func testStartIsRememberedWhenTheScreenOpensAgain() {
        let months = anchors(endingAt: reference)
        makeViewModel(StubReader(history(anchors: months))).select(savingsStart: months[4])

        let reopened = makeViewModel(StubReader(history(anchors: months)))

        XCTAssertEqual(reopened.savingsStart, months[4])
        XCTAssertEqual(reopened.savings.months, 8)
    }

    func testChoosingSinceTheStartIsRememberedToo() {
        let months = anchors(endingAt: reference)
        let first = makeViewModel(StubReader(history(anchors: months)))
        first.select(savingsStart: months[4])
        first.select(savingsStart: nil)

        XCTAssertNil(makeViewModel(StubReader(history(anchors: months))).savingsStart)
    }

    func testEachLedgerRemembersItsOwnStart() {
        let months = anchors(endingAt: reference)
        let group = LedgerScope(groupId: "house", localUid: "test-user")
        makeViewModel(StubReader(history(anchors: months))).select(savingsStart: months[4])
        makeViewModel(StubReader(history(anchors: months)), scope: group)
            .select(savingsStart: months[9])

        XCTAssertEqual(makeViewModel(StubReader(history(anchors: months))).savingsStart, months[4])
        XCTAssertEqual(
            makeViewModel(StubReader(history(anchors: months)), scope: group).savingsStart, months[9])
    }

    // MARK: - Month card front

    private func button(labelled label: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == label { return button }
        for subview in view.subviews {
            if let found = button(labelled: label, in: subview) { return found }
        }
        return nil
    }

    /// The history moved to the Budgets tab (docs/plans/all-wallets-budget-tab-2.0.md step 8): neither
    /// face of the month card has a history button any more.
    func testMonthCardFacesHaveNoHistoryButton() {
        let card = MonthBudgetCard()
        card.configure(data: MonthBudgetCardType(
            date: reference, month: "October", usedValue: 100_000, budgetLimit: 350_000,
            finalBalance: 428_000, currentBalance: 428_000, previousBalance: 0))
        XCTAssertNil(button(labelled: "budgetHistory.a11y.open".localized, in: card))
        XCTAssertNil(button(labelled: "budgetHistory.a11y.open".localized, in: BudgetCard()))
    }
}
