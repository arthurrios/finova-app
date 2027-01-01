//
//  SyncCloudHealth.swift
//  Finova
//
//  What went wrong with one cloud, when to try it again, and what the toast says. Pure code: the
//  controller feeds it errors, the tests feed it made-up ones.
//
//  Both-at-once sync (Arthur, 2026-12-11): a failing cloud never stops the other one. It waits for
//  its own retry time; the other cloud keeps syncing.
//

import CloudKit
import Foundation

/// A cloud asked to wait longer than the run may wait.
enum SyncCloudError: Error, CustomStringConvertible {
    case rateLimited(retryAfter: TimeInterval)
    case storageFull
    case notReachable

    var description: String {
        switch self {
        case .rateLimited(let seconds): return "The cloud asked to wait \(Int(seconds)) s"
        case .storageFull: return "The cloud storage is full"
        case .notReachable: return "The cloud is not reachable (signed out or not connected)"
        }
    }
}

enum SyncCloudProblem: Equatable {
    /// "Slow down" (iCloud rate limit, Drive 429) or the service is busy (5xx).
    case rateLimited(retryAfter: TimeInterval)
    /// iCloud signed out, Google sign-in expired or Drive not connected.
    case signedOut
    case storageFull
    case offline
    case other(String)

    /// A short name for logs and the status line.
    var code: String {
        switch self {
        case .rateLimited: return "rateLimited"
        case .signedOut: return "signedOut"
        case .storageFull: return "storageFull"
        case .offline: return "offline"
        case .other: return "other"
        }
    }

    static func classify(_ error: Error) -> SyncCloudProblem {
        switch error {
        case let cloud as SyncCloudError:
            switch cloud {
            case .rateLimited(let seconds): return .rateLimited(retryAfter: seconds)
            case .storageFull: return .storageFull
            case .notReachable: return .signedOut
            }
        case let drive as DriveSyncError:
            switch drive {
            case .notConnected: return .signedOut
            case .http(let code, let body):
                if code == 401 { return .signedOut }
                if code == 403 && (body.contains("storageQuotaExceeded") || body.contains("quotaExceeded")) {
                    return .storageFull
                }
                if code == 429 || code >= 500 || body.contains("rateLimitExceeded") || body.contains("RateLimitExceeded") {
                    return .rateLimited(retryAfter: 60)
                }
                return .other("Google Drive \(code)")
            case .badFile: return .other(drive.localizedDescription)
            }
        case let ck as CKError:
            switch ck.code {
            case .requestRateLimited, .serviceUnavailable, .zoneBusy:
                return .rateLimited(retryAfter: ck.retryAfterSeconds ?? 60)
            case .quotaExceeded: return .storageFull
            case .notAuthenticated: return .signedOut
            case .networkUnavailable, .networkFailure: return .offline
            case .partialFailure:
                if let first = ck.partialErrorsByItemID?.values.first { return classify(first) }
                return .other("iCloud " + CloudKitSyncCloud.describe(ck))
            default: return .other("iCloud " + CloudKitSyncCloud.describe(ck))
            }
        case is GroupCloudWait.TimedOut: return .other("iCloud did not answer in time")
        case let url as URLError:
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                 .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff, .dnsLookupFailed:
                return .offline
            default: return .other("network \(url.code.rawValue)")
            }
        default:
            let ns = error as NSError
            // A Google token refresh with no internet (the token is older than about 1 h): the
            // sign-in library wraps the network error. That is offline, not a lost login.
            if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError, under.domain == NSURLErrorDomain,
               classify(under) == .offline {
                return .offline
            }
            // Google sign-in could not refresh the account (revoked, password changed).
            if ns.domain.hasPrefix("com.google.GIDSignIn") || ns.domain == "org.openid.appauth.oauth_token" {
                return .signedOut
            }
            if ns.domain == NSURLErrorDomain { return classify(URLError(URLError.Code(rawValue: ns.code))) }
            return .other("\(error)")
        }
    }

    /// When to try this cloud again by itself. A user's "Sync now" does not wait.
    func retryDelay(failuresInARow: Int) -> TimeInterval {
        switch self {
        case .rateLimited(let seconds): return min(max(seconds, 30), 3600)
        // Short: a dropped connection usually comes back in seconds (2026-12-11: a 60 s wait plus
        // the next check made a change take 90 s to reach the other device).
        case .offline: return 10
        case .signedOut: return 15 * 60
        case .storageFull: return 30 * 60
        case .other:
            let steps = max(0, min(failuresInARow - 1, 5))
            return min(60 * pow(2, Double(steps)), 30 * 60)
        }
    }

    /// The toast text for this problem on `place`.
    func message(place: SyncPlace) -> String {
        switch self {
        case .rateLimited(let seconds):
            let minutes = max(1, Int((seconds / 60).rounded(.up)))
            return String(format: "sync.toast.rateLimited".localized, place.displayName, minutes)
        case .signedOut:
            return place == .icloud ? "sync.toast.signedOut.icloud".localized : "sync.toast.signedOut.drive".localized
        case .storageFull:
            return String(format: "sync.toast.storageFull".localized, place.displayName)
        case .offline:
            return String(format: "sync.toast.offline".localized, place.displayName)
        case .other:
            return String(format: "sync.toast.failed".localized, place.displayName)
        }
    }
}

/// One cloud's state on this device: shown in Settings → Sync and used to skip a cloud that waits.
struct SyncCloudHealth: Equatable {
    var lastSync: Date?
    var problem: SyncCloudProblem?
    var retryAt: Date?
    var failuresInARow = 0
    var running = false

    /// An automatic run skips this cloud until its retry time.
    func isWaiting(now: Date) -> Bool {
        guard let retryAt else { return false }
        return retryAt > now
    }

    mutating func succeeded(at now: Date) {
        lastSync = now
        problem = nil
        retryAt = nil
        failuresInARow = 0
    }

    /// Records a failure. True when the toast should show: a new kind of problem for this cloud,
    /// or any problem in a run the user started. The 30 s check must not repeat the same toast.
    @discardableResult
    mutating func failed(_ newProblem: SyncCloudProblem, at now: Date, userStarted: Bool) -> Bool {
        let isNew = problem?.code != newProblem.code
        failuresInARow += 1
        problem = newProblem
        retryAt = now.addingTimeInterval(newProblem.retryDelay(failuresInARow: failuresInARow))
        return isNew || userStarted
    }
}
