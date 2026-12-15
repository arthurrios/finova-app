//
//  AccountDeletionOrderTests.swift
//  FinovaTests
//
//  Deleting the account cleared this device's data BEFORE asking Firebase to delete the account. When
//  Firebase refused (it often wants a recent sign-in, or there is no network), the account stayed and
//  its data was already gone.
//

import FirebaseAuth
import Foundation
import XCTest

@testable import Finova

final class AccountDeletionOrderTests: XCTestCase {
    private final class Spy: SettingsViewModelDelegate {
        var onFailure: (() -> Void)?
        var onReAuthentication: (() -> Void)?

        func didRequestReAuthentication() { onReAuthentication?() }
        func didFailAccountDeletion(title: String, message: String) { onFailure?() }
        func didFailCloudErase(title: String, message: String, manualSteps: String) {}
        func didUpdateBiometricUI(isEnabled: Bool, biometricType: String) {}
        func didRequestOpenSettings(title: String, message: String) {}
        func didUpdateAppVersion(version: String) {}
        func didUpdateCurrency(displayText: String) {}
        func didUpdateTagTranslation(isEnabled: Bool, isSupported: Bool) {}
        func didEncounterBiometricError(title: String, message: String) {}
        func didCompleteAccountDeletion() {}
        func shouldShowLoading(_ show: Bool, message: String?) {}
    }

    private var transactionRepo: TransactionRepository!

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "test_account_deletion_\(UUID().uuidString)"
        transactionRepo = TransactionRepository()
        transactionRepo.clearAllTransactionsForTesting()
        _ = try? transactionRepo.insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: "Groceries", amount: 5000))
    }

    override func tearDown() {
        transactionRepo.clearAllTransactionsForTesting()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func storedTransactions() -> [Transaction] {
        TransactionRepository.invalidateCache()
        return transactionRepo.fetchAllTransactions()
    }

    /// The cloud delete job around the Firebase delete: "arm", "confirm", "disarm".
    private var jobSteps: [String] = []

    private func watchJob(_ viewModel: SettingsViewModel) {
        viewModel.prepareGroupsForDeletion = { _ in }
        viewModel.armCloudErase = { [unowned self] _ in jobSteps.append("arm") }
        viewModel.confirmCloudErase = { [unowned self] _ in jobSteps.append("confirm") }
        viewModel.disarmCloudErase = { [unowned self] _ in jobSteps.append("disarm") }
    }

    private func deleteAccount(failingWith code: Int) {
        let viewModel = SettingsViewModel()
        let spy = Spy()
        viewModel.delegate = spy
        watchJob(viewModel)
        viewModel.deleteAuthAccount = { completion in
            completion(NSError(domain: "FIRAuthErrorDomain", code: code))
        }
        let answered = expectation(description: "the refusal is reported")
        spy.onFailure = { answered.fulfill() }
        spy.onReAuthentication = { answered.fulfill() }

        viewModel.deleteAccount()
        wait(for: [answered], timeout: 5)
    }

    func testARefusedDeleteKeepsTheLocalData() {
        XCTAssertFalse(
            storedTransactions().isEmpty, "Precondition: there is data")

        deleteAccount(failingWith: AuthErrorCode.networkError.rawValue)

        XCTAssertFalse(
            storedTransactions().isEmpty,
            "The account still exists, so its data must too")
    }

    func testARefusedDeleteRemovesTheWaitingCloudJob() {
        deleteAccount(failingWith: AuthErrorCode.networkError.rawValue)
        XCTAssertEqual(jobSteps, ["arm", "disarm"], "stored before the delete, gone when Firebase refuses")
    }

    func testTheCloudJobIsStoredBeforeTheDeleteAndConfirmedAtOnce() {
        let viewModel = SettingsViewModel()
        watchJob(viewModel)
        var stepsWhenFirebaseWasAsked: [String] = []
        let asked = expectation(description: "Firebase asked")
        viewModel.deleteAuthAccount = { [unowned self] completion in
            stepsWhenFirebaseWasAsked = jobSteps
            completion(nil)
            asked.fulfill()
        }
        viewModel.eraseCloudCopy = { _, _ in }
        viewModel.deleteAccount()
        wait(for: [asked], timeout: 5)
        XCTAssertEqual(stepsWhenFirebaseWasAsked, ["arm"], "a crash right after the delete still leaves the job")
        XCTAssertEqual(jobSteps, ["arm", "confirm"], "confirmed in Firebase's answer, before anything else")
    }

    func testAskingToSignInAgainKeepsTheLocalData() {
        deleteAccount(failingWith: AuthErrorCode.requiresRecentLogin.rawValue)

        XCTAssertFalse(
            storedTransactions().isEmpty,
            "The user may cancel the sign-in prompt; nothing was deleted yet")
    }
}
