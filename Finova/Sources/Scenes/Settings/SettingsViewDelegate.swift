//
//  SettingsViewDelegate.swift
//  Finova
//
//  Created by Arthur Rios on 17/07/25.
//

protocol SettingsViewDelegate: AnyObject {
    func handleDidTapBackButton()
    func didToggleBiometric(_ isEnabled: Bool)
    func didTapDeleteAccount()
    func didTapNotifications()
    func didTapCurrency()
    func didTapAppearance()
    func didToggleTagTranslation(_ isEnabled: Bool)
    func didTapDownloadTranslationLanguages()
    func didTapImportData()
    func didTapGuides()
    /// Internal builds only.
    func didTapMicroInteractionsTour()
    func didTapWallets()
    func didTapFamilyGroups()
    func didTapCategories()
    func didTapBackups()
    func didTapCloudSync()
}
