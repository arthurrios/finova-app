//
//  SettingsViewModelDelegate.swift
//  Finova
//
//  Created by Arthur Rios on 17/07/25.
//

protocol SettingsViewModelDelegate: AnyObject {
  func didUpdateBiometricUI(isEnabled: Bool, biometricType: String)
  func didRequestOpenSettings(title: String, message: String)
  func didUpdateAppVersion(version: String)
  func didUpdateCurrency(displayText: String)
  func didUpdateTagTranslation(isEnabled: Bool, isSupported: Bool)
  func didEncounterBiometricError(title: String, message: String)
  func didRequestReAuthentication()
  func didCompleteAccountDeletion()
  func didFailAccountDeletion(title: String, message: String)
  /// The account is deleted, but its cloud copy is not (yet). Offer "Try again" and the steps to
  /// delete it by hand (`manualSteps`).
  func didFailCloudErase(title: String, message: String, manualSteps: String)
  func shouldShowLoading(_ show: Bool, message: String?)
}
