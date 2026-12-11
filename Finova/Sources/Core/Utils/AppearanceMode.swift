//
//  AppearanceMode.swift
//  Finova
//
//  The user's theme choice in Settings. Default is `.system`: the app follows the phone.
//

import UIKit

enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    static let storageKey = "appearanceMode"

    /// The saved choice. A missing or unknown value is `.system`.
    static var current: AppearanceMode {
        get {
            UserDefaults.standard.string(forKey: storageKey).flatMap(AppearanceMode.init(rawValue:)) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
            applyToAllWindows()
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    var localizedTitle: String {
        switch self {
        case .system: return "settings.appearance.system".localized
        case .light: return "settings.appearance.light".localized
        case .dark: return "settings.appearance.dark".localized
        }
    }

    /// Sets the saved choice on every window of every scene, the update toast and sheets included.
    static func applyToAllWindows() {
        let style = current.interfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
