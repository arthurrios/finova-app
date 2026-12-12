//
//  SettingsFlowDelegate.swift
//  Finova
//
//  Created by Arthur Rios on 17/07/25.
//

public protocol SettingsFlowDelegate: AnyObject {
    func dismissSettings()
    func logout()
    func navigateToNotificationSettings()
    func navigateToImportData()
    func navigateToGuides()
    /// Settings → Sync (iCloud and Google Drive). Debug builds only for now, like the sync.
    func navigateToCloudSyncSettings()
    /// Settings → Family groups.
    func navigateToFamilyGroups()
}

public extension SettingsFlowDelegate {
    func navigateToFamilyGroups() {}
}
