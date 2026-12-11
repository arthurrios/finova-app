//
//  SyncPlace.swift
//  Finova
//
//  The clouds a device can sync with. Since 2026-12-11 an iPhone may sync with both at once
//  (Arthur): each cloud has its own pull position and its own "sent" marks (`SyncSent`), so a
//  change counts as sent only for the cloud that took it.
//

import Foundation

enum SyncPlace: String, CaseIterable, Codable {
    case icloud
    case drive

    /// Shown to the user: "iCloud" or "Google Drive".
    var displayName: String {
        switch self {
        case .icloud: return "iCloud"
        case .drive: return "Google Drive"
        }
    }

    init?(displayName: String) {
        guard let place = Self.allCases.first(where: { $0.displayName == displayName }) else { return nil }
        self = place
    }

    /// The one place a device used before both-at-once sync (UserDefaults `debug.cloudSync.place`).
    /// Its sent marks and pull position move to this place in `DatabaseSyncStore.migrateToPerPlace`.
    static let legacyPlaceKey = "debug.cloudSync.place"

    static var legacy: SyncPlace {
        UserDefaults.standard.string(forKey: legacyPlaceKey) == "drive" ? .drive : .icloud
    }
}
