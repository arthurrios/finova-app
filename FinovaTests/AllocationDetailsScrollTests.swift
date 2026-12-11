//
//  AllocationDetailsScrollTests.swift
//  FinovaTests
//
//  The allocation details page is one scroll view. Every section that shows must sit inside the
//  scrollable content, or the page cannot scroll to it. With no transactions the page used to end
//  under the (0 pt) table, so the "no transactions" row hung past the end, behind the buttons.
//

import UIKit
import XCTest

@testable import Finova

final class AllocationDetailsScrollTests: XCTestCase {

    /// Closed iPhone Duo / small phone: the page is taller than the screen.
    private let phone = CGSize(width: 375, height: 667)

    private func layOut(_ view: UIView, size: CGSize) -> UIWindow {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: window.topAnchor),
            view.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: window.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: window.bottomAnchor),
        ])
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func pageScrollView(in view: UIView) -> UIScrollView? {
        view.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
    }

    private func expenses(_ count: Int) -> [Transaction] {
        (0..<count).map { index in
            let model = TransactionModel(
                title: "Expense \(index)", category: BuiltInCategory.gifts.rawValue, amount: 1_000,
                type: "expense", dateTimestamp: 1_767_225_600 + index * 86_400,
                budgetMonthDate: 1_767_225_600)
            return Transaction(data: try! UITransactionData(from: model.data))
        }
    }

    private func assertEverySectionIsReachable(
        transactions count: Int, size: CGSize, file: StaticString = #filePath, line: UInt = #line
    ) {
        let view = BudgetAllocationDetailsView()
        let window = layOut(view, size: size)
        view.showTransactions(expenses(count))
        window.layoutIfNeeded()

        guard let scrollView = pageScrollView(in: view), let content = scrollView.subviews.first(where: {
            !($0 is UIImageView) && !$0.subviews.isEmpty
        }) else {
            return XCTFail("page scroll view not found", file: file, line: line)
        }

        XCTAssertTrue(scrollView.alwaysBounceVertical, "a short page must still bounce", file: file, line: line)
        let pageEnd = scrollView.contentSize.height
        let visible = content.subviews.filter { !$0.isHidden && $0.frame.height > 0 }
        XCTAssertFalse(visible.isEmpty, file: file, line: line)
        for section in visible {
            XCTAssertLessThanOrEqual(
                section.frame.maxY, pageEnd,
                "\(type(of: section)) ends at \(section.frame.maxY), past the page end \(pageEnd) "
                    + "with \(count) transactions", file: file, line: line)
        }
    }

    func testNoTransactionsEmptyRowIsInsideThePage() {
        assertEverySectionIsReachable(transactions: 0, size: phone)
    }

    func testOneTransactionIsInsideThePage() {
        assertEverySectionIsReachable(transactions: 1, size: phone)
    }

    func testFewTransactionsAreInsideThePage() {
        assertEverySectionIsReachable(transactions: 3, size: phone)
    }

    func testManyTransactionsAreInsideThePage() {
        assertEverySectionIsReachable(transactions: 25, size: phone)
    }

    func testNoTransactionsInLandscapeIsInsideThePage() {
        assertEverySectionIsReachable(transactions: 0, size: CGSize(width: 667, height: 375))
    }

    /// Going from some transactions to none (the last one deleted) moves the page end too.
    func testDeletingTheLastTransactionKeepsTheEmptyRowInsideThePage() {
        let view = BudgetAllocationDetailsView()
        let window = layOut(view, size: phone)
        view.showTransactions(expenses(2))
        window.layoutIfNeeded()
        view.showTransactions([])
        window.layoutIfNeeded()

        guard let scrollView = pageScrollView(in: view), let content = scrollView.subviews.first(where: {
            !$0.subviews.isEmpty
        }) else { return XCTFail("page scroll view not found") }
        let lowest = content.subviews.filter { !$0.isHidden }.map(\.frame.maxY).max() ?? 0
        XCTAssertLessThanOrEqual(lowest, scrollView.contentSize.height)
    }
}
