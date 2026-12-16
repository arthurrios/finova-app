//
//  SettingsViewModel.swift
//  Finova
//
//  Created by Arthur Rios on 17/07/25.
//

import FirebaseAuth
import Foundation
import LocalAuthentication
import UIKit

final class SettingsViewModel {
  weak var delegate: SettingsViewModelDelegate?

  // MARK: - Properties

  var isBiometricEnabled: Bool {
    get { UserDefaultsManager.getBiometricEnabled() }
    set { UserDefaultsManager.setBiometricEnabled(newValue) }
  }

  var biometricTypeString: String {
    return FaceIDManager.shared.biometricTypeString
  }

  var isBiometricAvailable: Bool {
    return FaceIDManager.shared.isFaceIDAvailable
  }

  var appVersionString: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    let _ = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

    return "\(version)"
  }

  /// Returns the display text for the current currency setting
  var currencyDisplayText: String {
    let savedCode = UserDefaultsManager.getCurrencyCode()
    if savedCode == UserDefaultsManager.currencyAutoValue {
      let deviceCurrency = AppConfig.deviceLocaleCurrencyCode
      return "\("settings.currency.auto".localized) (\(deviceCurrency))"
    } else {
      return savedCode
    }
  }

  /// List of common currencies for the picker
  static let availableCurrencies: [(code: String, name: String)] = [
    ("USD", "US Dollar"),
    ("EUR", "Euro"),
    ("GBP", "British Pound"),
    ("JPY", "Japanese Yen"),
    ("BRL", "Brazilian Real"),
    ("CAD", "Canadian Dollar"),
    ("AUD", "Australian Dollar"),
    ("CHF", "Swiss Franc"),
    ("CNY", "Chinese Yuan"),
    ("INR", "Indian Rupee"),
    ("MXN", "Mexican Peso"),
    ("KRW", "South Korean Won"),
    ("SGD", "Singapore Dollar"),
    ("HKD", "Hong Kong Dollar"),
    ("NOK", "Norwegian Krone"),
    ("SEK", "Swedish Krona"),
    ("DKK", "Danish Krone"),
    ("NZD", "New Zealand Dollar"),
    ("ZAR", "South African Rand"),
    ("RUB", "Russian Ruble"),
    ("TRY", "Turkish Lira"),
    ("PLN", "Polish Zloty"),
    ("THB", "Thai Baht"),
    ("IDR", "Indonesian Rupiah"),
    ("MYR", "Malaysian Ringgit"),
    ("PHP", "Philippine Peso"),
    ("CZK", "Czech Koruna"),
    ("ILS", "Israeli Shekel"),
    ("CLP", "Chilean Peso"),
    ("COP", "Colombian Peso"),
    ("ARS", "Argentine Peso"),
    ("PEN", "Peruvian Sol"),
    ("AED", "UAE Dirham"),
    ("SAR", "Saudi Riyal")
  ]

  // MARK: - Initialization

  init() {
    configureInitialSettings()
  }

  // MARK: - Configuration

  private func configureInitialSettings() {
    updateBiometricUI()
    delegate?.didUpdateAppVersion(version: appVersionString)
  }

  private func updateBiometricUI() {
    let isAvailable = isBiometricAvailable

    if !isAvailable {
      isBiometricEnabled = false
    }

    delegate?.didUpdateBiometricUI(
      isEnabled: isBiometricEnabled,
      biometricType: biometricTypeString
    )
  }

  // MARK: - Public Methods

  func refreshBiometricUI() {
    logDebug("Refreshing biometric UI, current value: \(isBiometricEnabled)")
    updateBiometricUI()
  }

  func refreshAllSettings() {
    updateBiometricUI()
    updateCurrencyUI()
    updateTagTranslationUI()
    delegate?.didUpdateAppVersion(version: appVersionString)
  }

  // MARK: - Tag Translation

  /// iOS 26, not the framework's own 18.0 floor.
  ///
  /// 18 can translate, but only through a SwiftUI view held alive for the life of the app to vend a
  /// session. 26 added `TranslationSession(installedSource:target:)`, which removes that machinery
  /// and every failure mode that came with it. Below 26 the tag simply shows the name that was typed,
  /// which is the same thing it does whenever a translation is unavailable for any other reason.
  var isTagTranslationSupported: Bool {
    if #available(iOS 26.0, *) { return true }
    return false
  }

  func updateTagTranslationUI() {
    delegate?.didUpdateTagTranslation(
      isEnabled: UserDefaultsManager.isTagNameTranslationEnabled(),
      isSupported: isTagTranslationSupported)
  }

  // MARK: - Currency Management

  private func updateCurrencyUI() {
    let displayText = currencyDisplayText
    logDebug("updateCurrencyUI - displayText: \(displayText), delegate exists: \(delegate != nil)")
    delegate?.didUpdateCurrency(displayText: displayText)
  }

  /// Sets the currency to auto (device locale)
  func setCurrencyToAuto() {
    let newCode = UserDefaultsManager.currencyAutoValue
    logDebug("setCurrencyToAuto called")
    logDebug("Before save - stored code: \(UserDefaultsManager.getCurrencyCode())")
    UserDefaultsManager.setCurrencyCode(newCode)
    logDebug("After save - stored code: \(UserDefaultsManager.getCurrencyCode())")
    // Update UI immediately on the same run loop
    updateCurrencyUI()
    notifyCurrencyChange()
  }

  /// Sets a specific currency code
  func setCurrency(code: String) {
    logDebug("setCurrency called with code: \(code)")
    logDebug("Before save - stored code: \(UserDefaultsManager.getCurrencyCode())")
    UserDefaultsManager.setCurrencyCode(code)
    logDebug("After save - stored code: \(UserDefaultsManager.getCurrencyCode())")
    // Update UI immediately on the same run loop
    updateCurrencyUI()
    notifyCurrencyChange()
  }

  private func notifyCurrencyChange() {
    // The user's pick becomes the account's currency on every device (a user edit, with a clock).
    if let uid = UIDUserDefaultsManager.shared.currentUserUID {
      SyncedSettings.recordCurrencyEdit(AppConfig.currencyCode, uid: uid)
    }
    logDebug("Posting currencyDidChange notification")
    NotificationCenter.default.post(name: .currencyDidChange, object: nil)
  }

  /// Returns the currently selected currency code (or "auto")
  func getCurrentCurrencyCode() -> String {
    return UserDefaultsManager.getCurrencyCode()
  }

  // MARK: - Biometric Management

  func toggleBiometric(_ isEnabled: Bool) {
    if isEnabled {
      enableBiometric()
    } else {
      disableBiometric()
    }
  }

  private func enableBiometric() {
    if !isBiometricAvailable {
      delegate?.didRequestOpenSettings(
        title: biometricTypeString,
        message: String(
          format: "settings.biometric.notEnrolled.message".localized,
          biometricTypeString
        )
      )
      updateBiometricUI()
      return
    }

    FaceIDManager.shared.authenticateWithBiometrics(
      reason: "settings.biometric.enable.reason".localized
    ) { [weak self] success, error in
      DispatchQueue.main.async {
        if success {
          self?.isBiometricEnabled = true
          logInfo("Biometric authentication enabled globally")
          self?.updateBiometricUI()
        } else {
          if let error = error {
            self?.delegate?.didEncounterBiometricError(
              title: "settings.biometric.error.title",
              message: FaceIDManager.shared.getFriendlyErrorMessage(for: error))
          }
          self?.updateBiometricUI()
        }
      }
    }
  }

  private func disableBiometric() {
    isBiometricEnabled = false
    logInfo("Biometric authentication disabled globally")
    updateBiometricUI()
  }

  // MARK: - Account Deletion

  /// Deletes the signed-in Firebase account. Replaceable so the order in `deleteAccount` can be
  /// tested without a live Firebase session.
  var deleteAuthAccount: (@escaping (Error?) -> Void) -> Void = { completion in
    Auth.auth().currentUser?.delete(completion: completion)
  }

  /// Family groups (plan section 8), before the account: only decides which groups are deleted
  /// (owned) and left (joined). Both happen after the account is gone, with the cloud copy, so a
  /// refused account delete changes nothing. Throws when iCloud can not be reached; the account
  /// deletion then waits. Replaceable for tests.
  var prepareGroupsForDeletion: (String) throws -> Void = { account in
    try GroupCloudKitService.shared.prepareForAccountDeletion(
      account: account, listCloud: SyncController.shared.usesICloud(account: account))
  }

  /// Deletes the account's own sync space in iCloud and Google Drive. Replaceable for tests.
  var eraseCloudCopy: (String, @escaping (CloudEraseResult) -> Void) -> Void = { account, done in
    // Every build (Debug, TestFlight, App Store): sync runs in all of them since 2.0. Never put a
    // build condition here: a Release build that skipped this would keep the cloud copy after an
    // account delete, and nobody would see it (ReleaseEraseWiringTests checks this).
    SyncController.shared.eraseCloudCopy(account: account, done: done)
  }

  /// The cloud delete job, around the Firebase delete (`SyncController.armCloudErase`): stored
  /// before, confirmed when the account is gone, removed when Firebase refuses. Replaceable for tests.
  var armCloudErase: (String) -> Void = { SyncController.shared.armCloudErase(account: $0) }
  var confirmCloudErase: (String) -> Void = { SyncController.shared.confirmCloudErase(account: $0) }
  var disarmCloudErase: (String) -> Void = { SyncController.shared.disarmCloudErase(account: $0) }

  /// Signs out after the delete. Replaceable: tests run without Firebase.
  var signOutAfterDeletion: () -> Void = { AuthenticationManager.shared.signOut() }

  /// The login whose cloud copy is being deleted (the Firebase account is already gone).
  private var accountBeingDeleted: String?

  func deleteAccount() {
    // Read before Firebase signs the user out: the cloud space is named after this uid.
    let uid = UIDUserDefaultsManager.shared.currentUserUID
    delegate?.shouldShowLoading(true, message: "settings.delete.account.processing".localized)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      do {
        if let uid {
          try self.prepareGroupsForDeletion(uid)
          self.armCloudErase(uid)
        }
      } catch {
        DispatchQueue.main.async {
          self.delegate?.shouldShowLoading(false, message: nil)
          self.delegate?.didFailAccountDeletion(
            title: "settings.delete.account.error.title".localized, message: error.localizedDescription)
        }
        return
      }
      DispatchQueue.main.async { self.deleteAuthAccountAfterGroups(uid) }
    }
  }

  private func deleteAuthAccountAfterGroups(_ uid: String?) {
    // The account goes first; this device's copy of its data only once that has worked (see
    // `handleSuccessfulAccountDeletion`). Clearing it up front meant any refusal (a
    // `requiresRecentLogin`, which is common, or no network) left the account in place with its
    // data already gone. Cancelling the re-authentication prompt did the same. The cloud copy
    // also waits for the account: a refusal leaves it whole.
    let confirmCloudErase = confirmCloudErase
    let disarmCloudErase = disarmCloudErase
    deleteAuthAccount { [weak self] error in
      // At once, before anything else can stop the app: the job may now delete, or must go.
      if let uid {
        if error == nil { confirmCloudErase(uid) } else { disarmCloudErase(uid) }
      }
      DispatchQueue.main.async {
        self?.delegate?.shouldShowLoading(false, message: nil)

        if let error = error {
          self?.handleAccountDeletionError(error)
        } else if let uid {
          self?.accountBeingDeleted = uid
          self?.eraseCloudThenFinish()
        } else {
          self?.handleSuccessfulAccountDeletion()
        }
      }
    }
  }

  /// "Try again" after the cloud copy could not be deleted.
  func retryCloudErase() {
    eraseCloudThenFinish()
  }

  /// "Delete it myself": the user was shown the steps. The app also retries at the next launch.
  func finishWithoutCloudErase() {
    handleSuccessfulAccountDeletion()
  }

  private func eraseCloudThenFinish() {
    guard let uid = accountBeingDeleted else {
      handleSuccessfulAccountDeletion()
      return
    }
    delegate?.shouldShowLoading(true, message: "settings.delete.account.cloud.processing".localized)
    eraseCloudCopy(uid) { [weak self] result in
      guard let self else { return }
      self.delegate?.shouldShowLoading(false, message: nil)
      if result.succeeded {
        self.handleSuccessfulAccountDeletion()
      } else {
        // Never pretend it worked: say which cloud still holds data and why.
        self.delegate?.didFailCloudErase(
          title: "settings.delete.account.cloud.failed.title".localized,
          message: Self.cloudFailureMessage(result),
          manualSteps: Self.manualSteps(for: result))
      }
    }
  }

  static func cloudFailureMessage(_ result: CloudEraseResult) -> String {
    let lines = SyncPlace.allCases.compactMap { place -> String? in
      guard let problem = result.failed[place] else { return nil }
      switch problem {
      case .offline:
        return String(format: "settings.delete.account.cloud.reason.offline".localized, place.displayName)
      case .signedOut:
        return place == .icloud
          ? "settings.delete.account.cloud.reason.icloudSignedOut".localized
          : "settings.delete.account.cloud.reason.driveSignedOut".localized
      case .otherAccount:
        return String(format: "settings.delete.account.cloud.reason.otherAccount".localized, place.displayName)
      case .failed:
        return String(format: "settings.delete.account.cloud.reason.failed".localized, place.displayName)
      }
    }
    return (["settings.delete.account.cloud.failed.message".localized] + lines).joined(separator: "\n\n")
  }

  static func manualSteps(for result: CloudEraseResult) -> String {
    var lines: [String] = []
    if result.failed[.icloud] != nil { lines.append("settings.delete.account.cloud.manual.icloud".localized) }
    if result.failed[.drive] != nil { lines.append("settings.delete.account.cloud.manual.drive".localized) }
    lines.append("settings.delete.account.cloud.manual.later".localized)
    return lines.joined(separator: "\n\n")
  }

  private func clearCurrentUserDataForDeletion() {
    // Clear only current user's data - preserves other users' data on device
    if let uid = UIDUserDefaultsManager.shared.currentUserUID {
      DBHelper.shared.deleteAllTransactions(forUser: uid)
      DBHelper.shared.deleteAllBudgets(forUser: uid)
      ProfileImageManager.shared.removeProfileImage()
    }

    // Clear current user's UserDefaults
    UserDefaultsManager.removeUser()
    UserDefaultsManager.clearAllSettings()

    logInfo("Current user data cleared for account deletion")
  }

  private func handleAccountDeletionError(_ error: Error) {
    // Handle re-authentication required error
    if (error as NSError).code == AuthErrorCode.requiresRecentLogin.rawValue {
      // IMPORTANT: Don't clear data here - other users might lose their data
      delegate?.didRequestReAuthentication()
    } else {
      delegate?.didFailAccountDeletion(
        title: "settings.delete.account.error.title".localized,
        message: error.localizedDescription
      )
    }
  }

  private func handleSuccessfulAccountDeletion() {
    // Clear only current user's data (preserves other users' data). Before signing out, since it
    // finds the data by the signed-in user.
    clearCurrentUserDataForDeletion()

    // Sign out from authentication systems
    signOutAfterDeletion()

    accountBeingDeleted = nil
    delegate?.didCompleteAccountDeletion()
  }

  // MARK: - Re-authentication Flow

  func handleReAuthenticationSignOut() {
    // Only clear current user's data, not all users' data
    clearCurrentUserLocalData()
    AuthenticationManager.shared.signOut()
  }

  private func clearCurrentUserLocalData() {
    // Clear only the current user's data - preserve other users' data
    if let uid = UIDUserDefaultsManager.shared.currentUserUID {
      DBHelper.shared.deleteAllTransactions(forUser: uid)
      DBHelper.shared.deleteAllBudgets(forUser: uid)
      ProfileImageManager.shared.removeProfileImage()
    }

    // Clear current user's UserDefaults
    UserDefaultsManager.removeUser()
    UserDefaultsManager.clearAllSettings()

    logInfo("Current user data cleared (preserving other users' data)")
  }
}
