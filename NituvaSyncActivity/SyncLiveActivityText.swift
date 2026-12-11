//
//  SyncLiveActivityText.swift
//  NituvaSyncActivity
//
//  The words and numbers the sync Live Activity shows (en + pt-BR in Localizable.xcstrings).
//

import Foundation

private func text(_ key: String.LocalizationValue) -> String { String(localized: key) }

/// "42%", or nil while the total is not known.
private func percent(_ fraction: Double?) -> String? {
    fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) }
}

extension SyncLiveActivityAttributes.ContentState {
    /// "iCloud", "iCloud and Google Drive".
    var placesText: String {
        switch places.count {
        case 0: return ""
        case 1: return places[0]
        default:
            return String(format: text("liveSync.places.two"), places[places.count - 2], places[places.count - 1])
        }
    }

    var title: String {
        switch step {
        case .done: return text("liveSync.title.done")
        case .failed: return text("liveSync.title.failed")
        default:
            switch kind {
            case .first: return text("liveSync.title.first")
            case .move: return text("liveSync.title.move")
            case .catchUp: return text("liveSync.title.catchUp")
            }
        }
    }

    /// One line under the rows when the whole pass ended.
    var detail: String? {
        switch step {
        case .done: return String(format: text("liveSync.step.done"), placesText)
        case .failed: return text("liveSync.step.failed")
        default: return nil
        }
    }

    /// The lower of the clouds' percentages (compact Dynamic Island).
    var percentText: String? { percent(fraction) }

    /// The SF Symbol for the cloud that runs now.
    var symbol: String {
        switch step {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.icloud.fill"
        default: return current?.symbol ?? "arrow.triangle.2.circlepath.icloud.fill"
        }
    }
}

extension SyncLiveActivityAttributes.Cloud {
    /// "Enviando 400 de 1.240", "Aguardando a vez", "Em dia".
    var detail: String {
        let count = self.count.formatted()
        let total = self.total.formatted()
        switch step {
        case .waiting: return text("liveSync.step.waiting")
        case .connecting: return text("liveSync.step.connecting")
        case .checking: return text("liveSync.step.checking")
        case .receiving: return String(format: text("liveSync.step.receiving"), count)
        case .saving: return String(format: text("liveSync.step.saving"), count, total)
        case .sending: return String(format: text("liveSync.step.sending"), count, total)
        case .done: return text("liveSync.step.cloudDone")
        case .failed: return text("liveSync.step.cloudFailed")
        }
    }

    var percentText: String? {
        switch step {
        case .done: return percent(1)
        case .waiting, .failed: return nil
        default: return percent(fraction)
        }
    }

    var symbol: String {
        switch step {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.icloud.fill"
        default: return place == "Google Drive" ? "externaldrive.fill.badge.icloud" : "arrow.triangle.2.circlepath.icloud.fill"
        }
    }
}
