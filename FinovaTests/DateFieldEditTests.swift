//
//  DateFieldEditTests.swift
//  FinovaTests
//
//  The real edit path, in the simulator's own locale: a transaction's date goes into the date
//  field as text (AddTransactionModalView fills it from `unadjustedDate` with fullDateFormatter)
//  and is read back on save (the view model parses it with the same formatter). The saved day must
//  not move, however often the transaction is edited.
//

import XCTest
@testable import Finova

final class DateFieldEditTests: XCTestCase {
    private var transactionRepo: TransactionRepository!
    private var addViewModel: AddTransactionModalViewModel!

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "test_date_field_edit_\(UUID().uuidString)"
        transactionRepo = TransactionRepository()
        addViewModel = AddTransactionModalViewModel(transactionRepo: transactionRepo)
        transactionRepo.clearAllTransactionsForTesting()
    }

    override func tearDown() {
        transactionRepo.clearAllTransactionsForTesting()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func fetch(_ title: String) throws -> Transaction {
        TransactionRepository.invalidateCache()
        return try XCTUnwrap(transactionRepo.fetchAllTransactions().first { $0.title == title })
    }

    private func dayParts(_ date: Date) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day], from: date)
    }

    func testEditingATransactionNeverMovesItsDay() throws {
        // 1 Feb: day and month differ, so a day/month swap would move it to 2 Jan.
        var parts = DateComponents()
        parts.year = 2026; parts.month = 2; parts.day = 1
        let picked = try XCTUnwrap(Calendar.current.date(from: parts))

        let added = addViewModel.addTransaction(
            title: "Locale edit", amount: 12_345,
            dateString: DateFormatter.fullDateFormatter.string(from: picked),
            categoryKey: "utilities", typeRaw: "expense")
        guard case .success = added else { return XCTFail("add failed: \(added)") }

        var tx = try fetch("Locale edit")
        XCTAssertEqual(dayParts(tx.unadjustedDate), dayParts(picked))

        for round in 1...3 {
            // What the edit screen does: the date into the field as text, then read back on save.
            let fieldText = DateFormatter.fullDateFormatter.string(from: tx.unadjustedDate)
            let updated = addViewModel.updateTransaction(
                id: try XCTUnwrap(tx.id), title: tx.title, amount: tx.amount,
                dateString: fieldText, categoryKey: "utilities", typeRaw: "expense")
            guard case .success = updated else { return XCTFail("edit \(round) failed: \(updated)") }
            tx = try fetch("Locale edit")
            XCTAssertEqual(dayParts(tx.unadjustedDate), dayParts(picked),
                           "edit \(round) moved the day (field text \(fieldText), locale \(Locale.current.identifier))")
        }
    }
}
