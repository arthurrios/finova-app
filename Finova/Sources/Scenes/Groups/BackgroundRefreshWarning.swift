//
//  BackgroundRefreshWarning.swift
//  Finova
//
//  One quiet line in the group screens when Background App Refresh is off for Nituva (or off for
//  the whole phone, or blocked by Low Power Mode or a profile). Then iOS does not wake the app for
//  a group push, so changes show only as the generic alert and come in when the app opens.
//  No popup: a row with "Open Settings", which opens Nituva's page in Settings.
//

import UIKit

enum BackgroundRefreshWarning {
    /// The line shows for every status but `.available`.
    static func shows(_ status: UIBackgroundRefreshStatus) -> Bool { status != .available }

    static var showsNow: Bool { shows(UIApplication.shared.backgroundRefreshStatus) }

    /// Posted when the status changes (Settings, Low Power Mode). Screens reload on it.
    static let didChange = UIApplication.backgroundRefreshStatusDidChangeNotification

    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// The row: a small warning icon, the line, and "Open Settings" under it in the accent color.
    static func configure(_ cell: UITableViewCell) {
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: "exclamationmark.triangle.fill")
        content.imageProperties.tintColor = .systemOrange
        content.text = "groups.backgroundRefresh.warning".localized
        content.textProperties.font = Fonts.textXS.font
        content.textProperties.color = Colors.gray600
        content.textProperties.numberOfLines = 0
        content.secondaryText = "groups.backgroundRefresh.openSettings".localized
        content.secondaryTextProperties.font = Fonts.textSMBold.font
        content.secondaryTextProperties.color = Colors.mainMagenta
        cell.contentConfiguration = content
        cell.accessoryType = .none
        cell.selectionStyle = .default
        cell.accessibilityTraits = .button
    }
}
