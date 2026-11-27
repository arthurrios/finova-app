//
//  AdsPolicy.swift
//  Finova
//
//  Ads (1.7.0). The rules for when an ad may show, kept pure so the tests can pin them down.
//  Mirrors android/.../ads/AdsPolicy.kt. See docs/ads-plan.md.
//

import Foundation

/// Where an ad may sit. There are only two, and each screen shows at most one ad.
enum AdPlacement: CaseIterable {
    case dashboard
    case settings
}

/// Whether ads are on when Remote Config has not said otherwise (first launch, offline, a failed
/// fetch). Arthur chose ON (2026-11-27); `ads_enabled = false` in Remote Config is the off switch.
/// Change this one line to make ads opt-in instead.
let adsEnabledByDefault = true

/// The Remote Config values that steer ads (1.7.0), with the in-app defaults.
struct AdsRemoteValues: Equatable {
    var enabled = adsEnabledByDefault
    var dashboardEnabled = true
    var settingsEnabled = true
    var graceDays = 3
    var refreshSeconds = 60
    /// Firebase Auth UIDs that never see ads, comma-separated (Arthur's own account, testers).
    var disabledUids = ""

    static let keyEnabled = "ads_enabled"
    static let keyDashboard = "ads_dashboard_enabled"
    static let keySettings = "ads_settings_enabled"
    static let keyGraceDays = "ads_grace_days"
    static let keyRefreshSeconds = "ads_refresh_seconds"
    static let keyDisabledUids = "ads_disabled_uids"

    static let defaults = AdsRemoteValues()

    /// The in-app defaults handed to Remote Config, keyed by its parameter names.
    static var defaultsDictionary: [String: NSObject] {
        [
            keyEnabled: NSNumber(value: defaults.enabled),
            keyDashboard: NSNumber(value: defaults.dashboardEnabled),
            keySettings: NSNumber(value: defaults.settingsEnabled),
            keyGraceDays: NSNumber(value: defaults.graceDays),
            keyRefreshSeconds: NSNumber(value: defaults.refreshSeconds),
            keyDisabledUids: defaults.disabledUids as NSString,
        ]
    }
}

enum AdsPolicy {
    /// The dashboard ad sits after this many transaction rows, and only if the month has that many.
    static let dashboardRowsBeforeAd = 3

    /// Whether ads may start at all. `forced` is the debug-only "force ads" switch; it skips Remote
    /// Config and the grace period, never the user's consent.
    static func adsAllowed(remote: AdsRemoteValues, forced: Bool, firstLaunch: Date, now: Date) -> Bool {
        if forced { return true }
        guard remote.enabled else { return false }
        let grace = TimeInterval(max(remote.graceDays, 0)) * 24 * 60 * 60
        return now.timeIntervalSince(firstLaunch) >= grace
    }

    static func placementAllowed(_ placement: AdPlacement, remote: AdsRemoteValues, forced: Bool) -> Bool {
        if forced { return true }
        switch placement {
        case .dashboard: return remote.dashboardEnabled
        case .settings: return remote.settingsEnabled
        }
    }

    /// True when `uid` is on the ad-free list: no ads, no SDK, no note, no prompts. Wins over
    /// everything, the debug "force ads" switch included. No signed-in user is never ad-free.
    static func isAdFree(uid: String?, disabledUids: String) -> Bool {
        guard let uid, !uid.isEmpty else { return false }
        return disabledUids.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == uid }
    }

    /// The table row the dashboard ad takes, or nil for no ad. Transaction rows at or after it move
    /// down by one.
    static func dashboardAdRow(transactionCount: Int, adLoaded: Bool) -> Int? {
        guard adLoaded, transactionCount >= dashboardRowsBeforeAd else { return nil }
        return dashboardRowsBeforeAd
    }

    /// The transaction index a table row shows, or nil for the ad row itself.
    static func transactionIndex(forRow row: Int, adRow: Int?) -> Int? {
        guard let adRow else { return row }
        if row == adRow { return nil }
        return row > adRow ? row - 1 : row
    }

    /// A loaded ad is reused until it is this old; only then does a new screen visit load another.
    static func needsReload(loadedAt: Date?, now: Date, refreshSeconds: Int) -> Bool {
        guard let loadedAt else { return true }
        return now.timeIntervalSince(loadedAt) >= TimeInterval(max(refreshSeconds, 0))
    }
}
