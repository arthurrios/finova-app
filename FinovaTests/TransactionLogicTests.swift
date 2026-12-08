//
//  TransactionLogicTests.swift
//  FinanceAppTests
//
//  Created by Arthur Rios on 13/06/25.
//

import Foundation
import XCTest

@testable import Finova

class TransactionLogicTests: XCTestCase {
    var transactionRepo: TransactionRepository!
    var recurringManager: RecurringTransactionManager!
    var viewModel: AddTransactionModalViewModel!
    var dashboardViewModel: DashboardViewModel!
    
    override func setUp() {
        super.setUp()
        
        // Set up a test user UID for data access
        let testUID = "test_user_transaction_logic_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = testUID
        print("🧪 Set test user UID: \(testUID)")
        
        transactionRepo = TransactionRepository()
        recurringManager = RecurringTransactionManager(transactionRepo: transactionRepo)
        viewModel = AddTransactionModalViewModel(transactionRepo: transactionRepo)
        dashboardViewModel = DashboardViewModel(transactionRepo: transactionRepo)
        
        // Check initial state before cleanup
        let initialTransactions = transactionRepo.fetchAllTransactions()
        let initialParentTransactions = transactionRepo.fetchParentInstallmentTransactions()
        print(
            "🧪 setUp - Before cleanup: \(initialTransactions.count) total, \(initialParentTransactions.count) parent transactions"
        )
        
        clearTestData()
        
        // Verify cleanup worked
        let remainingTransactions = transactionRepo.fetchAllTransactions()
        let remainingParentTransactions = transactionRepo.fetchParentInstallmentTransactions()
        print(
            "🧪 setUp - After cleanup: \(remainingTransactions.count) total, \(remainingParentTransactions.count) parent transactions"
        )
        
        if remainingTransactions.count > 0 {
            print("⚠️ Warning: \(remainingTransactions.count) transactions still exist after cleanup")
            for transaction in remainingTransactions {
                print(
                    "   - Transaction: \(transaction.title) (ID: \(transaction.id ?? -1), hasInstallments: \(transaction.hasInstallments ?? false))"
                )
            }
        }
    }
    
    override func tearDown() {
        clearTestData()
        
        // Clear test user UID
        UIDUserDefaultsManager.shared.signOut()
        print("🧪 Cleared test user UID")
        
        super.tearDown()
    }
    
    // MARK: - Test Helper Methods
    
    private func authenticateUniqueTestUser(testName: String = #function) {
        let testUID = "test_\(testName)_\(UUID().uuidString.prefix(8))"
        UIDUserDefaultsManager.shared.currentUserUID = testUID
        print("🧪 \(testName): Set unique test user UID: \(testUID)")
    }

    /// Waits until every block already on the recurring manager's shared serial queue has run.
    ///
    /// All `RecurringTransactionManager` instances share one static serial queue. In a full-suite
    /// run, earlier tests can still have work on it (lazy generation, series linking), and a delete
    /// queued behind that work can miss a short test wait. `materializeOccurrences(for: [])` does no
    /// work: it only answers from that queue, so its answer means the queue ahead of it is empty.
    private func waitForRecurringQueueToDrain(file: StaticString = #filePath, line: UInt = #line) {
        let drained = XCTestExpectation(description: "Recurring queue drained")
        recurringManager.materializeOccurrences(for: []) { _ in drained.fulfill() }
        let outcome = XCTWaiter().wait(for: [drained], timeout: 30.0)
        XCTAssertEqual(outcome, .completed, "Recurring queue did not drain", file: file, line: line)
    }

    private func clearTestData() {
        // Clear SQLite data using the dedicated test cleanup method
        transactionRepo.clearAllTransactionsForTesting()
        
        print("🧪 Cleared SQLite test data")
        
        // Verify SQLite cleanup worked
        let remainingTransactions = transactionRepo.fetchAllTransactions()
        if !remainingTransactions.isEmpty {
            print("⚠️ Still have \(remainingTransactions.count) transactions after cleanup")
            // Try one more time with deleteTransactionAndRelated for complex transactions
            for transaction in remainingTransactions {
                if let id = transaction.id {
                    try? transactionRepo.deleteTransactionAndRelated(id: id)
                }
            }
        }
        
    }
    
    // MARK: - Recurring Transaction Creation Tests
    
    func testCreateRecurringTransaction() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Monthly Rent",
            amount: 150000,  // $1500.00
            dateString: dayFirst("15/03/2025"),
            categoryKey: "utilities",
            typeRaw: "expense",
            isRecurring: true
        )
        
        switch result {
        case .success():
            // Test passed - transaction was created successfully
            break
        case .failure(let error):
            XCTFail("Should successfully create recurring transaction, but failed with error: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        let parentTransaction = allTransactions.first { $0.isRecurring == true }
        
        XCTAssertNotNil(parentTransaction, "Parent recurring transaction should exist")
        XCTAssertEqual(parentTransaction?.title, "Monthly Rent")
        XCTAssertEqual(parentTransaction?.amount, 150000)
        XCTAssertEqual(parentTransaction?.category.key, "utilities")
    }
    
    func testRecurringTransactionSelfReference() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Monthly Salary",
            amount: 500000,  // $5000.00
            dateString: dayFirst("01/03/2025"),
            categoryKey: "salary",
            typeRaw: "income",
            isRecurring: true
        )
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should successfully create recurring transaction, but failed with error: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        let parentTransaction = allTransactions.first { $0.isRecurring == true }
        
        XCTAssertNotNil(parentTransaction, "Parent transaction should exist")
        XCTAssertNotNil(
            parentTransaction?.parentTransactionId, "Parent should have parentTransactionId")
        XCTAssertEqual(
            parentTransaction?.parentTransactionId, parentTransaction?.id,
            "Parent should reference itself")
    }
    
    func testRecurringInstanceGeneration() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Netflix Subscription",
            amount: 1999,  // $19.99
            dateString: dayFirst("05/01/2025"),
            categoryKey: "subscriptions",
            typeRaw: "expense",
            isRecurring: true
        )
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should successfully create recurring transaction, but failed with error: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        let parentTransaction = allTransactions.first { $0.isRecurring == true }
        let instances = allTransactions.filter { $0.parentTransactionId == parentTransaction?.id }
        
        XCTAssertNotNil(parentTransaction, "Parent transaction should exist")
        XCTAssertTrue(instances.count > 0, "Should generate recurring instances")
        
        for instance in instances {
            XCTAssertEqual(instance.title, "Netflix Subscription")
            XCTAssertEqual(instance.amount, 1999)
            XCTAssertEqual(instance.category.key, "subscriptions")
            XCTAssertEqual(instance.parentTransactionId, parentTransaction?.id)
        }
    }
    
    // MARK: - Recurring Transaction Deletion Tests
    
    func testRecurringDeleteAll() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Monthly Gym",
            amount: 5000,  // $50.00
            dateString: dayFirst("10/01/2025"),
            categoryKey: "fitness",
            typeRaw: "expense",
            isRecurring: true
        )
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should create transaction, but failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        guard let parentTransaction = allTransactions.first(where: { $0.isRecurring == true }) else {
            XCTFail("Parent recurring transaction should exist")
            return
        }
        let initialInstanceCount = allTransactions.filter {
            $0.parentTransactionId == parentTransaction.id
        }.count
        
        XCTAssertTrue(initialInstanceCount > 0, "Should have created instances")

        waitForRecurringQueueToDrain()

        let expectation = XCTestExpectation(description: "Delete all recurring")
        dashboardViewModel.deleteComplexTransaction(
            transactionId: parentTransaction.id!,
            cleanupOption: .all,
            completion: { result in
                switch result {
                case .success():
                    expectation.fulfill()
                case .failure(let error):
                    XCTFail("Should successfully delete all, but failed: \(error)")
                }
            }
        )
        
        wait(for: [expectation], timeout: 2.0)
        
        let remainingTransactions = transactionRepo.fetchTransactions()
        let remainingParent = remainingTransactions.first { $0.id == parentTransaction.id }
        let remainingInstances = remainingTransactions.filter {
            $0.parentTransactionId == parentTransaction.id
        }
        
        XCTAssertNil(remainingParent, "Parent transaction should be deleted")
        XCTAssertEqual(remainingInstances.count, 0, "All instances should be deleted")
    }
    
    func testRecurringDeleteFutureOnly() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Phone Bill",
            amount: 8000,  // $80.00
            dateString: dayFirst("15/01/2025"),
            categoryKey: "communication",
            typeRaw: "expense",
            isRecurring: true
        )
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should create transaction, but failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        guard let parentTransaction = allTransactions.first(where: { $0.isRecurring == true }) else {
            XCTFail("Parent recurring transaction should exist")
            return
        }
        let instances = allTransactions.filter { $0.parentTransactionId == parentTransaction.id }
        
        let marchDate = DateFormatter.fullDateFormatter.date(from: dayFirst("15/03/2025"))!
        let marchInstance = instances.first {
            Calendar.current.isDate($0.date, equalTo: marchDate, toGranularity: .month)
        }
        
        XCTAssertNotNil(marchInstance, "Should have March instance")
        
        let expectation = XCTestExpectation(description: "Delete future only")
        dashboardViewModel.deleteComplexTransaction(
            transactionId: marchInstance!.id!,
            cleanupOption: .futureOnly,
            completion: { result in
                switch result {
                case .success():
                    expectation.fulfill()
                case .failure(let error):
                    XCTFail("Should successfully delete future, but failed: \(error)")
                }
            }
        )
        
        wait(for: [expectation], timeout: 2.0)
        
        // Check all transactions (including parents) to verify parent still exists
        let allRemainingTransactions = transactionRepo.fetchAllTransactions()
        let remainingParent = allRemainingTransactions.first { $0.id == parentTransaction.id }
        
        // Check UI transactions for remaining instances
        let uiTransactions = transactionRepo.fetchTransactions()
        let remainingInstances = uiTransactions.filter {
            $0.parentTransactionId == parentTransaction.id
        }
        
        XCTAssertNotNil(remainingParent, "Parent should still exist")
        
        for instance in remainingInstances {
            let instanceDate = instance.date
            XCTAssertTrue(instanceDate < marchDate, "Only instances before March should remain")
        }
    }
    
    // MARK: - Recurring Transaction Editing Tests

    /// Regression test: editing "this and future occurrences" must also affect future
    /// instances that are materialized lazily *after* the edit. Previously those were
    /// regenerated from the original parent template and reverted to the old amount.
    func testRecurringEditFutureOnlyPropagatesToLaterGeneratedInstances() {
        authenticateUniqueTestUser()

        let calendar = Calendar.current
        let startDate = DateFormatter.fullDateFormatter.date(from: dayFirst("15/01/2025"))!

        // Create the parent recurring transaction at $1000.00 (deterministic — no async path).
        let parentModel = TransactionModel(
            title: "Apartment Rent",
            category: "utilities",
            amount: 100000,
            type: "expense",
            dateTimestamp: Int(startDate.timeIntervalSince1970),
            budgetMonthDate: startDate.monthAnchor,
            isRecurring: true
        )
        guard let parentId = try? transactionRepo.insertTransactionAndGetId(parentModel) else {
            XCTFail("Should insert parent recurring transaction"); return
        }
        try? transactionRepo.updateParentTransactionId(transactionId: parentId, parentId: parentId)

        // Materialize the first two years of instances (Feb 2025 … Jan 2027).
        var earlyAnchors = Set<Int>()
        for offset in 1...24 {
            if let d = calendar.date(byAdding: .month, value: offset, to: startDate) {
                earlyAnchors.insert(d.monthAnchor)
            }
        }
        let genExp = XCTestExpectation(description: "materialize early window")
        recurringManager.materializeOccurrences(for: earlyAnchors) { _ in genExp.fulfill() }
        wait(for: [genExp], timeout: 5.0)

        let marchDate = DateFormatter.fullDateFormatter.date(from: dayFirst("15/03/2025"))!
        let marchAnchor = marchDate.monthAnchor
        let created = transactionRepo.fetchAllTransactions()
        guard let marchInstance = created.first(where: {
            $0.parentTransactionId == parentId && $0.date.monthAnchor == marchAnchor
        }) else {
            XCTFail("Should have materialized a March 2025 instance"); return
        }

        // Edit "this and future occurrences" from March 2025 → new amount $1200.00.
        let newData = TransactionModel(
            id: marchInstance.id,
            title: "Apartment Rent",
            category: "utilities",
            amount: 120000,
            type: "expense",
            dateTimestamp: Int(marchDate.timeIntervalSince1970),
            budgetMonthDate: marchAnchor,
            isRecurring: true,
            hasInstallments: false,
            parentTransactionId: parentId,
            originalAmount: 120000
        )
        do {
            try recurringManager.editRecurringTransactionsFromDate(
                parentTransactionId: parentId,
                selectedTransactionDate: marchDate,
                editOption: .futureOnly,
                newData: newData
            )
        } catch {
            XCTFail("Future-only edit should succeed: \(error)"); return
        }

        // Instances from March onward reflect the edit; earlier ones don't.
        let afterEdit = transactionRepo.fetchAllTransactions()
        for inst in afterEdit where inst.parentTransactionId == parentId {
            if inst.seriesPeriod >= marchAnchor {
                XCTAssertEqual(inst.amount, 120000,
                    "Instances at/after the edit month should use the new amount")
            } else {
                XCTAssertEqual(inst.amount, 100000,
                    "Instances before the edit month should keep the original amount")
            }
        }

        // The edit materializes the WHOLE series before applying its scope, so months beyond the
        // window that was pre-materialized above exist too — and carry the edited amount.
        //
        // This used to be the reverse: a far-future month stayed unmaterialized until something
        // asked for it, and was then regenerated from the stale parent template. With nothing
        // generating on demand any more, an edit that did not materialize first would simply never
        // reach those months.
        let horizonAnchor = SeriesMonths.horizonAnchor(start: startDate.monthAnchor)
        let seriesAfterEdit = afterEdit.filter { $0.parentTransactionId == parentId }
        XCTAssertEqual(
            seriesAfterEdit.map { $0.seriesPeriod }.max(), horizonAnchor,
            "The edit should have materialized the series through its full horizon")

        let farAnchor = Date().monthAnchor(offsetByMonths: 30)
        let farInstance = seriesAfterEdit.first { $0.seriesPeriod == farAnchor }
        XCTAssertNotNil(farInstance, "Far-future month should be materialized by the edit itself")
        XCTAssertEqual(farInstance?.amount, 120000,
            "A month materialized by the edit must inherit the future-only amount, not the stale parent amount")
    }

    // MARK: - Installment Transaction Tests

    func testInstallmentCreation() {
        authenticateUniqueTestUser()
        
        let installmentData = InstallmentTransactionData(
            title: "MacBook Pro",
            totalAmount: 299999,  // $2999.99
            date: dayFirst("01/02/2025"),
            category: "miscellaneous",
            transactionType: "expense",
            installments: 6
        )
        let result = viewModel.addTransactionWithInstallments(installmentData)
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should create installment transaction, but failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchTransactions()
        let allParentTransactions = transactionRepo.fetchParentInstallmentTransactions()
        
        // Find the specific parent transaction for "MacBook Pro"
        let parentTransaction = allParentTransactions.first {
            $0.title.contains("MacBook Pro")
        }
        
        // Find installments for this specific parent
        let installments = allTransactions.filter {
            $0.parentTransactionId == parentTransaction?.id && $0.installmentNumber != nil
        }
        
        XCTAssertNotNil(parentTransaction, "Parent transaction should exist")
        XCTAssertEqual(installments.count, 6, "Should create 6 installments")
        XCTAssertEqual(parentTransaction?.totalInstallments, 6)
        XCTAssertEqual(parentTransaction?.originalAmount, 299999)
        
        // Verify installment amounts sum to total
        let totalInstallmentAmount = installments.reduce(0) { $0 + $1.amount }
        XCTAssertEqual(totalInstallmentAmount, 299999, "Installment amounts should sum to total")
        
        // Verify parent transaction is NOT in the main transaction list (UI-visible transactions)
        let parentInMainList = allTransactions.first { $0.hasInstallments == true }
        XCTAssertNil(parentInMainList, "Parent transaction should NOT be in main transaction list")
    }
    
    func testParentInstallmentTransactionsNotDisplayedInUI() {
        authenticateUniqueTestUser()
        
        // Verify we start with a clean state
        let initialParentTransactions = transactionRepo.fetchParentInstallmentTransactions()
        let initialDisplayedTransactions = transactionRepo.fetchTransactions()
        print(
            "🧪 Test start: \(initialParentTransactions.count) parent transactions, \(initialDisplayedTransactions.count) displayed transactions"
        )
        
        // Create multiple installment transactions
        let installmentData1 = InstallmentTransactionData(
            title: "iPhone Test UI",
            totalAmount: 120000,
            date: dayFirst("01/01/2025"),
            category: "miscellaneous",
            transactionType: "expense",
            installments: 3
        )
        
        let installmentData2 = InstallmentTransactionData(
            title: "Laptop Test UI",
            totalAmount: 250000,
            date: dayFirst("15/01/2025"),
            category: "miscellaneous",
            transactionType: "expense",
            installments: 5
        )
        
        let result1 = viewModel.addTransactionWithInstallments(installmentData1)
        let result2 = viewModel.addTransactionWithInstallments(installmentData2)
        
        // Verify both transactions were created successfully
        switch result1 {
        case .success(): break
        case .failure(let error): XCTFail("Failed to create first installment: \(error)")
        }
        
        switch result2 {
        case .success(): break
        case .failure(let error): XCTFail("Failed to create second installment: \(error)")
        }
        
        let displayedTransactions = transactionRepo.fetchTransactions()
        let allParentTransactions = transactionRepo.fetchParentInstallmentTransactions()
        
        // Filter to only the parent transactions we just created by checking for our specific titles
        let ourParentTransactions = allParentTransactions.filter {
            $0.title.contains("iPhone Test UI") || $0.title.contains("Laptop Test UI")
        }
        
        print(
            "🧪 After creation: \(allParentTransactions.count) total parent transactions, \(ourParentTransactions.count) our parent transactions"
        )
        
        // Should have created exactly 2 parent transactions for our test
        XCTAssertEqual(ourParentTransactions.count, 2, "Should have 2 parent transactions")
        
        // Should have 8 installment transactions displayed (3 + 5) for our specific transactions
        let ourInstallmentTransactions = displayedTransactions.filter { transaction in
            ourParentTransactions.contains { parent in
                transaction.parentTransactionId == parent.id
            }
        }
        XCTAssertEqual(ourInstallmentTransactions.count, 8, "Should display 8 installment transactions")
        
        // NO parent transactions should be in the displayed list
        let parentInDisplayed = displayedTransactions.filter { $0.hasInstallments == true }
        XCTAssertEqual(parentInDisplayed.count, 0, "No parent transactions should be displayed in UI")
        
        // All displayed transactions should have actual amounts (not zero)
        for transaction in displayedTransactions {
            XCTAssertGreaterThan(
                transaction.amount, 0, "All displayed transactions should have positive amounts")
        }
    }
    
    func testInstallmentAmountDistribution() {
        authenticateUniqueTestUser()
        
        let installmentData = InstallmentTransactionData(
            title: "iPhone",
            totalAmount: 100001,  // $1000.01 (intentionally not evenly divisible)
            date: dayFirst("01/01/2025"),
            category: "miscellaneous",
            transactionType: "expense",
            installments: 3
        )
        let result = viewModel.addTransactionWithInstallments(installmentData)
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should create installment transaction, but failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchTransactions()
        let installments =
        allTransactions
            .filter { $0.parentTransactionId != nil && $0.installmentNumber != nil }
            .sorted { ($0.installmentNumber ?? 0) < ($1.installmentNumber ?? 0) }
        
        XCTAssertEqual(installments.count, 3, "Should have 3 installments")
        
        XCTAssertEqual(installments[0].amount, 33335, "First installment: 33333 + 2 remainder")
        XCTAssertEqual(installments[1].amount, 33333, "Second installment: base amount")
        XCTAssertEqual(installments[2].amount, 33333, "Third installment: base amount")
        
        let total = installments.reduce(0) { $0 + $1.amount }
        XCTAssertEqual(total, 100001, "Total should equal original amount")
        
        XCTAssertEqual(installments[0].installmentNumber, 1)
        XCTAssertEqual(installments[1].installmentNumber, 2)
        XCTAssertEqual(installments[2].installmentNumber, 3)
        
        let calendar = Calendar.current
        let firstDate = installments[0].date
        let secondDate = installments[1].date
        let monthDiff = calendar.dateComponents([.month], from: firstDate, to: secondDate).month
        XCTAssertEqual(monthDiff, 1, "Installments should be 1 month apart")
    }
    
    func testInstallmentValidation() {
        authenticateUniqueTestUser()
        
        let installmentData = InstallmentTransactionData(
            title: "Invalid",
            totalAmount: 10000,
            date: dayFirst("01/01/2025"),
            category: "miscellaneous",
            transactionType: "expense",
            installments: 1
        )
        let result = viewModel.addTransactionWithInstallments(installmentData)
        
        switch result {
        case .success():
            XCTFail("Should fail with invalid installment count")
        case .failure(let error):
            if let transactionError = error as? TransactionError {
                XCTAssertEqual(transactionError, TransactionError.invalidInstallmentCount)
            } else {
                XCTFail("Expected TransactionError.invalidInstallmentCount, got \(error)")
            }
        }
    }
    
    // MARK: - Edge Case Tests
    
    func testDateEdgeCases() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Month End Salary",
            amount: 500000,
            dateString: dayFirst("15/01/2025"),
            categoryKey: "salary",
            typeRaw: "income",
            isRecurring: true
        )
        
        switch result {
        case .success():
            break
        case .failure(let error):
            XCTFail("Should create transaction, but failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        let parentTransaction = allTransactions.first { $0.isRecurring == true }
        let instances = allTransactions.filter { $0.parentTransactionId != nil }
        
        // Check if parent exists and has self-reference
        XCTAssertNotNil(parentTransaction, "Parent transaction should exist")
        XCTAssertEqual(
            parentTransaction?.parentTransactionId, parentTransaction?.id,
            "Parent should reference itself")
        
        // Find February instance
        let febInstance = instances.first {
            Calendar.current.component(.month, from: $0.date) == 2
        }
        
        XCTAssertNotNil(febInstance, "Should create February instance")
        
        if let febInstance = febInstance {
            let febDay = Calendar.current.component(.day, from: febInstance.date)
            XCTAssertEqual(febDay, 15, "February instance should be on the 15th")
        }
    }
    
    func testIsRecurringTransactionLogic() {
        authenticateUniqueTestUser()
        
        let regularResult = viewModel.addTransaction(
            title: "Regular Transaction",
            amount: 5000,
            dateString: dayFirst("01/01/2025"),
            categoryKey: "miscellaneous",
            typeRaw: "expense"
        )
        
        let recurringResult = viewModel.addTransaction(
            title: "Recurring Transaction",
            amount: 10000,
            dateString: dayFirst("01/01/2025"),
            categoryKey: "utilities",
            typeRaw: "expense",
            isRecurring: true
        )
        
        switch regularResult {
        case .success(): break
        case .failure(let error): XCTFail("Regular transaction failed: \(error)")
        }
        
        switch recurringResult {
        case .success(): break
        case .failure(let error): XCTFail("Recurring transaction failed: \(error)")
        }
        
        let allTransactions = transactionRepo.fetchAllTransactions()
        let uiTransactions = transactionRepo.fetchTransactions()
        
        guard
            let regularTransaction = allTransactions.first(where: { $0.title == "Regular Transaction" })
        else {
            XCTFail("Regular transaction should exist")
            return
        }
        
        // Parent recurring transactions should NOT be visible in UI transactions but should be in fetchAllTransactions
        let parentTransaction = allTransactions.first { $0.isRecurring == true }
        XCTAssertNotNil(
            parentTransaction, "Parent recurring transaction should exist in fetchAllTransactions")
        
        guard let parentTransactionUnwrapped = parentTransaction else {
            XCTFail("Parent transaction should not be nil")
            return
        }
        
        guard
            let instanceTransaction = allTransactions.first(where: {
                $0.parentTransactionId == parentTransactionUnwrapped.id
            })
        else {
            XCTFail("Instance transaction should exist")
            return
        }
        
        XCTAssertFalse(
            dashboardViewModel.isRecurringTransaction(id: regularTransaction.id!),
            "Regular transaction should not be recurring")
        XCTAssertTrue(
            dashboardViewModel.isRecurringTransaction(id: parentTransactionUnwrapped.id!),
            "Parent transaction should be recurring")
        XCTAssertTrue(
            dashboardViewModel.isRecurringTransaction(id: instanceTransaction.id!),
            "Instance transaction should be recurring")
    }
    
    // MARK: - Error Handling Tests
    
    func testInvalidDateFormat() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Test",
            amount: 10000,
            dateString: "invalid-date",
            categoryKey: "miscellaneous",
            typeRaw: "expense"
        )
        
        switch result {
        case .success():
            XCTFail("Should fail with invalid date format")
        case .failure(let error):
            if let transactionError = error as? TransactionError {
                XCTAssertEqual(transactionError, TransactionError.invalidDateFormat)
            } else {
                XCTFail("Expected TransactionError.invalidDateFormat, got \(error)")
            }
        }
    }
    
    func testInvalidCategory() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Test",
            amount: 10000,
            dateString: dayFirst("01/01/2025"),
            categoryKey: "nonexistent-category",
            typeRaw: "expense"
        )
        
        switch result {
        case .success():
            XCTFail("Should fail with invalid category")
        case .failure(let error):
            if let transactionError = error as? TransactionError {
                XCTAssertEqual(transactionError, TransactionError.invalidCategory)
            } else {
                XCTFail("Expected TransactionError.invalidCategory, got \(error)")
            }
        }
    }
    
    /// Custom categories: an edit keeps the row's own key even when the catalog does not know it yet
    /// (it arrived by sync after its rows), but a different made-up key is still refused.
    func testEditKeepsTheRowsOwnUnknownCategoryButRefusesANewOne() throws {
        authenticateUniqueTestUser()
        let added = viewModel.addTransaction(
            title: "Vet", amount: 10000, dateString: dayFirst("01/01/2025"),
            categoryKey: "market", typeRaw: "expense")
        guard case .success = added else { return XCTFail("setup failed") }
        let row = try XCTUnwrap(transactionRepo.fetchAllTransactions().first { $0.title == "Vet" })
        let id = try XCTUnwrap(row.id)
        let unknown = "custom_not_in_catalog_\(UUID().uuidString)"
        DBHelper.shared.executeSyncUpdate(
            "UPDATE Transactions SET category = ? WHERE id = ?", textBindings: [unknown], intBindings: [id])
        TransactionRepository.invalidateCache()

        let kept = viewModel.updateTransaction(
            id: id, title: "Vet visit", amount: 12000, dateString: dayFirst("01/01/2025"),
            categoryKey: unknown, typeRaw: "expense")
        if case .failure(let error) = kept { XCTFail("the row's own key must stay editable: \(error)") }
        XCTAssertEqual(transactionRepo.fetchTransaction(byId: id)?.category.key, unknown)

        let refused = viewModel.updateTransaction(
            id: id, title: "Vet visit", amount: 12000, dateString: dayFirst("01/01/2025"),
            categoryKey: "nonexistent-category", typeRaw: "expense")
        guard case .failure(let error) = refused else { return XCTFail("a made-up key must be refused") }
        XCTAssertEqual(error as? TransactionError, .invalidCategory)
    }

    func testInvalidTransactionType() {
        authenticateUniqueTestUser()
        
        let result = viewModel.addTransaction(
            title: "Test",
            amount: 10000,
            dateString: dayFirst("01/01/2025"),
            categoryKey: "miscellaneous",
            typeRaw: "invalid-type"
        )
        
        switch result {
        case .success():
            XCTFail("Should fail with invalid type")
        case .failure(let error):
            if let transactionError = error as? TransactionError {
                XCTAssertEqual(transactionError, TransactionError.invalidType)
            } else {
                XCTFail("Expected TransactionError.invalidType, got \(error)")
            }
        }
    }
}

/// The day-first literals above ("15/03/2025") turned into the date-field text of the current
/// locale, which is what views hand to the view model ("03/15/2025" in en-US).
private func dayFirst(_ text: String) -> String {
    let fixed = DateFormatter()
    fixed.locale = Locale(identifier: "en_US_POSIX")
    fixed.calendar = Calendar(identifier: .gregorian)
    fixed.timeZone = TimeZone.current
    fixed.dateFormat = "dd/MM/yyyy"
    return DateFormatter.fullDateFormatter.string(from: fixed.date(from: text)!)
}
