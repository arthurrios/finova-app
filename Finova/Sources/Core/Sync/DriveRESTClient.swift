//
//  DriveRESTClient.swift
//  Finova
//
//  Google Drive v3 web calls in the app data folder, signed with the Google account the user
//  connected for sync (scope `drive.appdata` only: it can not see the user's own Drive files).
//

import Foundation
import GoogleSignIn
import UIKit

/// Where a `DriveRESTClient` reads and writes its files.
enum DriveLocation: Equatable {
    /// The hidden app data folder (personal sync, scope `drive.appdata`).
    case appData
    /// A normal Drive folder that the app made or one shared with the user (family groups, scope `drive`).
    case folder(String)
}

final class DriveRESTClient: DriveAPI, @unchecked Sendable {
    static let scope = "https://www.googleapis.com/auth/drive.appdata"
    /// Family groups on Drive: only files and folders this app made or the user picked.
    /// Full Drive (Arthur chose A, 2026-12-14). With `drive.file` a member saw only the files its
    /// own login made in the shared folder, never the owner's, so a join never finished. Google
    /// calls this scope "restricted": a public release needs Google's yearly security review.
    static let groupScope = "https://www.googleapis.com/auth/drive"
    let location: DriveLocation
    /// The whole wait for "slow down" answers in one sync run.
    static let defaultWaitBudget: TimeInterval = 300
    /// Shorter with two clouds: a long wait is left for later and the other cloud goes on.
    var waitBudget: TimeInterval {
        get { lock.withLock { budget } }
        set { lock.withLock { budget = newValue } }
    }
    private var budget = DriveRESTClient.defaultWaitBudget

    private let session: URLSession
    private let lock = NSLock()
    private var waited: TimeInterval = 0
    /// One shared pause for "slow down": calls made at the same time (parallel downloads) wait
    /// together and count the wait once, not once per call.
    private var pausedUntil = Date.distantPast
    /// One token refresh at a time; the other calls then read the fresh token.
    private let tokenLock = NSLock()
    private var shouldKeepWaiting: () -> Bool = { true }

    init(session: URLSession = .shared, location: DriveLocation = .appData) {
        self.session = session
        self.location = location
    }

    private var neededScope: String { location == .appData ? Self.scope : Self.groupScope }

    func beginRun(shouldKeepWaiting: @escaping () -> Bool) {
        lock.withLock { waited = 0; pausedUntil = .distantPast; self.shouldKeepWaiting = shouldKeepWaiting }
    }

    // MARK: - Google account

    /// A Google account is signed in on this device and gave the Drive app folder permission.
    var isConnected: Bool {
        GIDSignIn.sharedInstance.currentUser?.grantedScopes?.contains(neededScope) == true
    }

    /// A Google account is signed in and gave the family groups permission (`drive`).
    static var groupsConnected: Bool {
        GIDSignIn.sharedInstance.currentUser?.grantedScopes?.contains(groupScope) == true
    }

    /// The Google account that gave the family groups permission (a member asks for access to a
    /// group's Drive folder with it, `GroupCloudMove`).
    static var groupsEmail: String? {
        guard groupsConnected else { return nil }
        return GIDSignIn.sharedInstance.currentUser?.profile?.email
    }

    /// The connected Google account's email, for the test panel and the sync settings.
    static var connectedEmail: String? {
        guard let user = GIDSignIn.sharedInstance.currentUser,
              user.grantedScopes?.contains(scope) == true else { return nil }
        return user.profile?.email
    }

    // MARK: - Access taken back

    /// Google refused this phone's Google login: Drive answered 401, or the token refresh said
    /// `invalid_grant` (the user removed Nituva in their Google Account). `notConnected` too: no
    /// login is left. Each of these is fixed by Google's sheet again, never by a retry.
    static func needsReconnect(_ error: Error) -> Bool {
        if let drive = error as? DriveSyncError {
            switch drive {
            case .notConnected: return true
            case .http(let code, _): return code == 401
            case .badFile: return false
            }
        }
        let nsError = error as NSError
        return nsError.domain == "org.openid.appauth.oauth_token" && nsError.code == -10  // OIDErrorCodeOAuthInvalidGrant
    }

    /// Forgets the saved Google login on this phone only (Google's grant is gone already). Then
    /// `isConnected` and `groupsConnected` say false, the Sync screen says Not connected, and the
    /// next Drive action shows Google's sheet. GIDSignIn caches the granted scopes in the
    /// Keychain and never learns that the grant was taken back (2026-12-15: a member's join failed
    /// with "check iCloud" for this reason). Tests replace it.
    static var dropRevokedLogin: () -> Void = {
        DispatchQueue.main.async {
            guard GIDSignIn.sharedInstance.currentUser != nil else { return }
            logWarning("[Sync] Google refused the saved login; it is forgotten on this phone")
            GIDSignIn.sharedInstance.signOut()
        }
    }

    /// Google's sheet again after the access was taken back: forgets the refused login first (so
    /// `connectGroups` cannot answer "already connected" from the cache), then asks for `drive`.
    /// Main thread.
    /// A login whose cache does not claim `drive` is kept: `connectGroups` only adds the scope to
    /// it, so a working personal sync stays connected.
    static func reconnectGroups(presenting: UIViewController, completion: @escaping (Result<String, Error>) -> Void) {
        if groupsConnected { GIDSignIn.sharedInstance.signOut() }
        connectGroups(presenting: presenting, completion: completion)
    }

    /// `reconnectGroups` for code that runs off the main thread (the join work): waits for the
    /// user's answer on Google's sheet. Throws when there is no screen or the user cancels.
    static func reconnectGroupsAndWait(presenter: @escaping () -> UIViewController?) throws {
        if Thread.isMainThread { throw CloudKitSyncError.onMainThread }
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<String, Error> = .failure(DriveSyncError.notConnected)
        DispatchQueue.main.async {
            guard let screen = presenter() else { semaphore.signal(); return }
            reconnectGroups(presenting: screen) { result in
                outcome = result
                semaphore.signal()
            }
        }
        semaphore.wait()
        _ = try outcome.get()
    }

    /// Runs `work`. When Google refused the login, runs `reconnect` (Google's sheet) once and then
    /// `work` again. Any other error, or a second refusal, is thrown as it is.
    @discardableResult
    static func retryingAfterReconnect<T>(_ work: () throws -> T, reconnect: () throws -> Void) throws -> T {
        do {
            return try work()
        } catch where needsReconnect(error) {
            logWarning("[Groups] Google refused the Drive login; asking again")
            try reconnect()
            return try work()
        }
    }

    /// Restores the last Google sign-in after a launch. Call once, early.
    static func restore(completion: @escaping () -> Void = {}) {
        GIDSignIn.sharedInstance.restorePreviousSignIn { _, _ in completion() }
    }

    /// Asks the user for the Drive app folder permission (adds it to a Google account already signed
    /// in, or signs one in). Main thread.
    static func connect(presenting: UIViewController, completion: @escaping (Result<String, Error>) -> Void) {
        connect(scope: scope, presenting: presenting, completion: completion)
    }

    /// Asks for the family groups permission (`drive`): folders the app makes, and folders the
    /// the owner shared with this account. Main thread.
    static func connectGroups(presenting: UIViewController, completion: @escaping (Result<String, Error>) -> Void) {
        connect(scope: groupScope, presenting: presenting, completion: completion)
    }

    private static func connect(scope: String, presenting: UIViewController,
                                completion: @escaping (Result<String, Error>) -> Void) {
        let finish: (GIDSignInResult?, Error?) -> Void = { result, error in
            if let error { completion(.failure(error)); return }
            guard let user = result?.user, user.grantedScopes?.contains(scope) == true else {
                completion(.failure(DriveSyncError.notConnected)); return
            }
            completion(.success(user.profile?.email ?? "?"))
        }
        let askGoogle = {
            if let user = GIDSignIn.sharedInstance.currentUser {
                user.addScopes([scope], presenting: presenting, completion: finish)
            } else {
                GIDSignIn.sharedInstance.signIn(withPresenting: presenting, hint: nil, additionalScopes: [scope], completion: finish)
            }
        }
        if let user = GIDSignIn.sharedInstance.currentUser, user.grantedScopes?.contains(scope) == true {
            completion(.success(user.profile?.email ?? "?")); return
        }
        guard scope == groupScope else { askGoogle(); return }
        // Full Drive access: Nituva's own words first, so the user knows what Google will ask
        // for and why (Google API Services User Data Policy, limited use).
        var top = presenting
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(groupConsentAlert(onContinue: askGoogle,
                                      onCancel: { completion(.failure(googleSheetCancelled)) }), animated: true)
    }

    /// "Not now" on the consent alert counts as Cancel on Google's sheet (kGIDSignInErrorCodeCanceled):
    /// every caller already treats that as the user's choice, with no error shown.
    static let googleSheetCancelled = NSError(domain: "com.google.GIDSignIn", code: -5)

    /// Shown before Google's sheet asks for full Drive access (`drive`), for Drive groups only.
    /// Personal sync (`drive.appdata`) does not show it.
    static func groupConsentAlert(onContinue: @escaping () -> Void, onCancel: @escaping () -> Void) -> UIAlertController {
        let alert = UIAlertController(title: "groups.driveConsent.title".localized,
                                      message: "groups.driveConsent.message".localized, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "groups.driveConsent.notNow".localized, style: .cancel) { _ in onCancel() })
        let go = UIAlertAction(title: "groups.driveConsent.continue".localized, style: .default) { _ in onContinue() }
        alert.addAction(go)
        alert.preferredAction = go
        return alert
    }

    func accessToken() throws -> String {
        guard let user = GIDSignIn.sharedInstance.currentUser, isConnected else { throw DriveSyncError.notConnected }
        if Thread.isMainThread { throw CloudKitSyncError.onMainThread }
        tokenLock.lock()
        defer { tokenLock.unlock() }
        let semaphore = DispatchSemaphore(value: 0)
        var token: String?
        var failure: Error?
        user.refreshTokensIfNeeded { user, error in
            token = user?.accessToken.tokenString
            failure = error
            semaphore.signal()
        }
        semaphore.wait()
        if let failure {
            if Self.needsReconnect(failure) { Self.dropRevokedLogin() }
            throw failure
        }
        guard let token else { throw DriveSyncError.notConnected }
        return token
    }

    // MARK: - Calls

    func send(_ make: (String) throws -> URLRequest) throws -> Data {
        while true {
            try waitForSharedPause()
            let request = try make(accessToken())
            let semaphore = DispatchSemaphore(value: 0)
            var result: (Data?, URLResponse?, Error?)
            let task = session.dataTask(with: request) { data, response, error in
                result = (data, response, error)
                semaphore.signal()
            }
            task.resume()
            semaphore.wait()
            if let error = result.2 { throw error }
            let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            let data = result.0 ?? Data()
            if (200..<300).contains(code) { return data }
            let body = String(data: data, encoding: .utf8) ?? ""
            if code == 401 {
                // The saved login was refused (access taken back): forget it, do not retry.
                Self.dropRevokedLogin()
                throw DriveSyncError.http(code, body)
            }
            // "Slow down" (rate limit) and server trouble: wait and try again, within the run budget.
            let slowDown = code == 429 || code >= 500
                || (code == 403 && (body.contains("rateLimitExceeded") || body.contains("userRateLimitExceeded")))
            guard slowDown else { throw DriveSyncError.http(code, body) }
            let retryAfter = (result.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            let delay = min(max(retryAfter ?? 5, 1), 60)
            // Reserve the wait in one step. A call that asks to pause until a time another call
            // already pauses to costs nothing more: six parallel "slow down"s count as one.
            let allowed: Bool = lock.withLock {
                var pause = DriveSharedPause(waited: waited, budget: budget, pausedUntil: pausedUntil)
                let ok = pause.reserve(delay, now: Date())
                (waited, pausedUntil) = (pause.waited, pause.pausedUntil)
                return ok
            }
            guard allowed, lock.withLock({ shouldKeepWaiting }()) else { throw DriveSyncError.http(code, body) }
            logWarning("[Sync] Google Drive asked to wait \(Int(delay)) s")
        }
    }

    /// Sleeps while a "slow down" pause is on, so calls do not retry all at once.
    private func waitForSharedPause() throws {
        while true {
            let (left, keep) = lock.withLock { (pausedUntil.timeIntervalSinceNow, shouldKeepWaiting) }
            if left <= 0 { return }
            guard keep() else { throw DriveSyncError.http(429, "stopped while waiting") }
            Thread.sleep(forTimeInterval: min(1, left))
        }
    }

    private var parent: String {
        switch location {
        case .appData: return "appDataFolder"
        case .folder(let id): return id
        }
    }

    private var parentClause: String {
        switch location {
        case .appData: return ""
        case .folder(let id): return " and '\(Self.quote(id))' in parents"
        }
    }

    static func quote(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    func list(properties: [String: String]) throws -> [DriveFile] {
        let query = properties.sorted { $0.key < $1.key }
            .map { "appProperties has { key='\(Self.quote($0.key))' and value='\(Self.quote($0.value))' }" }
            .joined(separator: " and ") + " and trashed = false" + parentClause
        let ownerField = location == .appData ? "" : ",owners(permissionId)"
        var files: [DriveFile] = []
        var pageToken: String?
        repeat {
            var parts = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            parts.queryItems = [
                URLQueryItem(name: "spaces", value: location == .appData ? "appDataFolder" : "drive"),
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,appProperties,createdTime\(ownerField))"),
            ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let url = parts.url!
            let data = try send { token in
                var request = URLRequest(url: url)
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                return request
            }
            struct Page: Decodable { let nextPageToken: String?; let files: [DriveFile] }
            let page = try JSONDecoder().decode(Page.self, from: data)
            files += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return files
    }

    func download(id: String) throws -> Data {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media")!
        return try send { token in
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return request
        }
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        let ownerField = location == .appData ? "" : ",owners(permissionId)"
        let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,appProperties\(ownerField)")!
        let boundary = "nituva-\(UUID().uuidString)"
        let metadata: [String: Any] = ["name": name, "parents": [parent], "appProperties": properties]
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(try JSONSerialization.data(withJSONObject: metadata))
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let response = try send { token in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return request
        }
        return try JSONDecoder().decode(DriveFile.self, from: response)
    }

    func delete(id: String) throws {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        _ = try send { token in
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return request
        }
    }
}

/// The "slow down" wait of one run, shared by calls made at the same time.
struct DriveSharedPause: Equatable {
    var waited: TimeInterval
    var budget: TimeInterval
    var pausedUntil: Date

    /// Reserves a pause of `delay` from `now`. Only the part past the pause already on counts
    /// against the budget. False when the budget can not cover it.
    mutating func reserve(_ delay: TimeInterval, now: Date) -> Bool {
        let target = now.addingTimeInterval(delay)
        let extra = max(0, target.timeIntervalSince(max(now, pausedUntil)))
        guard waited + extra <= budget else { return false }
        waited += extra
        if target > pausedUntil { pausedUntil = target }
        return true
    }
}
