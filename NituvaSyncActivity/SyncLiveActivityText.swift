//
//  SyncLiveActivityText.swift
//  NituvaSyncActivity
//
//  The words and numbers the sync Live Activity shows (en + pt-BR in Localizable.xcstrings).
//

import Foundation

extension SyncLiveActivityAttributes.ContentState {
    private static func text(_ key: String.LocalizationValue) -> String { String(localized: key) }

    /// "iCloud", "iCloud and Google Drive".
    var placesText: String {
        switch places.count {
        case 0: return ""
        case 1: return places[0]
        default:
            let format = Self.text("liveSync.places.two")
            return String(format: format, places[places.count - 2], places[places.count - 1])
        }
    }

    var title: String {
        switch step {
        case .done: return Self.text("liveSync.title.done")
        case .failed: return Self.text("liveSync.title.failed")
        default:
            switch kind {
            case .first: return Self.text("liveSync.title.first")
            case .move: return Self.text("liveSync.title.move")
            case .catchUp: return Self.text("liveSync.title.catchUp")
            }
        }
    }

    var detail: String {
        let count = self.count.formatted()
        let total = self.total.formatted()
        switch step {
        case .connecting: return Self.text("liveSync.step.connecting")
        case .receiving: return String(format: Self.text("liveSync.step.receiving"), count)
        case .saving: return String(format: Self.text("liveSync.step.saving"), count, total)
        case .sending: return String(format: Self.text("liveSync.step.sending"), count, total)
        case .done: return String(format: Self.text("liveSync.step.done"), placesText)
        case .failed: return Self.text("liveSync.step.failed")
        }
    }

    /// "42%", or nil while the total is not known.
    var percentText: String? {
        guard let fraction else { return nil }
        return fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// The SF Symbol for the current place.
    var symbol: String {
        switch step {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.icloud.fill"
        default: return places.last == "Google Drive" ? "externaldrive.fill.badge.icloud" : "arrow.triangle.2.circlepath.icloud.fill"
        }
    }
}
