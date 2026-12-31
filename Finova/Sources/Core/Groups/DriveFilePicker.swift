//
//  DriveFilePicker.swift
//  Finova
//
//  The member's one-time "choose the group's files" step. With the drive.file scope Nituva sees only
//  files it made for this person, or files the person picked. Google's "one pick" sign-in page
//  (trigger_onepick) shows a list with only the group's files. Picking a FOLDER does not open the
//  files in it, so the person picks the files. Checked on a phone with real Google, 2026-12-31:
//  Google has no "select all", and two very fast taps can lose one, so the page comes back with the
//  files that are still missing.
//
//  The page runs in ASWebAuthenticationSession (the same Safari sheet Google Sign-In uses) and
//  comes back on the iOS client's reversed-client-id scheme. PKCE (a one-time secret pair) and a
//  random state guard the reply. The code is traded for a token once, so Google completes the
//  grant; the token itself is dropped, because Google Sign-In's own token covers the same app.
//

import AuthenticationServices
import CryptoKit
import Foundation
import GoogleSignIn
import UIKit

enum DriveFilePickError: Error, Equatable, CustomStringConvertible {
    /// The member closed the sheet or said no.
    case cancelled
    /// The reply did not carry our state: not our request. Nothing is used.
    case stateMismatch
    /// Google answered with an error or an unreadable reply.
    case failed(String)
    /// No Google login or client id on this phone.
    case notSignedIn

    var description: String {
        switch self {
        case .cancelled: return "Picker closed"
        case .stateMismatch: return "Picker reply did not match the request"
        case .failed(let reason): return "Picker failed: \(reason)"
        case .notSignedIn: return "Google is not connected"
        }
    }
}

/// The pure parts: the request URL and the reply check. No network, no UI: tests use these.
struct DrivePickerRequest: Equatable {
    static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenURL = "https://oauth2.googleapis.com/token"

    let clientId: String
    let fileIds: [String]
    let loginHint: String?
    let state: String
    let verifier: String

    /// "123-abc.apps.googleusercontent.com" → "com.googleusercontent.apps.123-abc" (Info.plist has it).
    static func reversedScheme(clientId: String) -> String {
        clientId.split(separator: ".").reversed().joined(separator: ".")
    }

    var scheme: String { Self.reversedScheme(clientId: clientId) }
    var redirectURI: String { "\(scheme):/oauth2redirect" }

    /// PKCE S256: base64url(SHA-256(verifier)).
    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }

    var url: URL {
        var parts = URLComponents(string: Self.authorizeURL)!
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: DriveRESTClient.groupScope),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true"),
            URLQueryItem(name: "allow_multiple", value: "true"),
            URLQueryItem(name: "file_ids", value: fileIds.joined(separator: ",")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if let loginHint, !loginHint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        parts.queryItems = items
        return parts.url!
    }

    /// Reads Google's reply. Success needs our state, a code, and the picked ids.
    func answer(from callback: URL) -> Result<(code: String, picked: Set<String>), DriveFilePickError> {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { return .failure(.stateMismatch) }
        if let error = value("error") {
            return .failure(error == "access_denied" ? .cancelled : .failed(error))
        }
        guard let code = value("code"), !code.isEmpty else { return .failure(.failed("no code")) }
        guard let list = value("picked_file_ids") else { return .failure(.failed("no picked files")) }
        let picked = Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        return .success((code, picked))
    }

    /// The form body that trades the code for a token (iOS clients have no secret; PKCE instead).
    func tokenBody(code: String) -> Data {
        var parts = URLComponents()
        parts.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
        ]
        let encoded = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return Data(encoded.utf8)
    }
}

/// Runs the one-pick page in a Safari sheet. One at a time.
final class DriveFilePicker: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DriveFilePicker()

    private var session: ASWebAuthenticationSession?
    private weak var anchor: UIWindow?
    private let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    /// Shows the page once; answers with the ids the person picked. Main thread. The completion runs on the main thread.
    func pick(_ fileIds: [String], presenting: UIViewController,
              completion: @escaping (Result<Set<String>, DriveFilePickError>) -> Void) {
        guard let clientId = GIDSignIn.sharedInstance.configuration?.clientID,
              GIDSignIn.sharedInstance.currentUser != nil else {
            completion(.failure(.notSignedIn))
            return
        }
        let request = DrivePickerRequest(
            clientId: clientId, fileIds: fileIds,
            loginHint: GIDSignIn.sharedInstance.currentUser?.profile?.email,
            state: DrivePickerRequest.random(), verifier: DrivePickerRequest.random())
        anchor = presenting.view.window
        let session = ASWebAuthenticationSession(url: request.url, callbackURLScheme: request.scheme) { [weak self] callback, error in
            DispatchQueue.main.async {
                self?.session = nil
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    completion(.failure(.cancelled))
                    return
                }
                guard let callback else {
                    completion(.failure(.failed(error.map { "\($0)" } ?? "no reply")))
                    return
                }
                switch request.answer(from: callback) {
                case .failure(let reason): completion(.failure(reason))
                case .success(let answer): self?.redeem(answer.code, picked: answer.picked, request: request, completion: completion)
                }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false  // keeps the Google login the member already has
        self.session = session
        if !session.start() {
            self.session = nil
            completion(.failure(.failed("sheet did not open")))
        }
    }

    /// Trades the code once so Google completes the grant. The token is not kept.
    private func redeem(_ code: String, picked: Set<String>, request: DrivePickerRequest,
                        completion: @escaping (Result<Set<String>, DriveFilePickError>) -> Void) {
        var http = URLRequest(url: URL(string: DrivePickerRequest.tokenURL)!)
        http.httpMethod = "POST"
        http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        http.httpBody = request.tokenBody(code: code)
        urlSession.dataTask(with: http) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let scopes = (answer?["scope"] as? String ?? "").split(separator: " ").map(String.init)
            DispatchQueue.main.async {
                if !(200..<300).contains(status) {
                    completion(.failure(.failed(error.map { "\($0)" } ?? "token status \(status)")))
                } else if !scopes.contains(DriveRESTClient.groupScope) {
                    completion(.failure(.failed("access to the files was not given")))
                } else {
                    completion(.success(picked))
                }
            }
        }.resume()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    /// For the join's work queue: explains the step, shows Google's list over the top screen, and shows
    /// it again with the missing files until all are picked. Throws when the person stops.
    /// Never call on the main thread.
    static func pickAndWait(_ fileIds: [String]) throws {
        try pickAll(fileIds) { missing in
            precondition(!Thread.isMainThread, "pickAndWait blocks: call it off the main thread")
            let done = DispatchSemaphore(value: 0)
            var outcome: Result<Set<String>, DriveFilePickError> = .failure(.cancelled)
            DispatchQueue.main.async {
                guard let top = topScreen() else {
                    outcome = .failure(.failed("no screen"))
                    done.signal()
                    return
                }
                explain(missing.count, of: fileIds.count, on: top) { go in
                    guard go else { done.signal(); return }
                    shared.pick(missing, presenting: top) { outcome = $0; done.signal() }
                }
            }
            done.wait()
            return try outcome.get()
        }
    }

    /// Asks with `ask` for the files that are missing, until none is. A pick without any new file ends it.
    static func pickAll(_ fileIds: [String], ask: ([String]) throws -> Set<String>) throws {
        var missing = fileIds
        while !missing.isEmpty {
            let picked = try ask(missing)
            let left = missing.filter { !picked.contains($0) }
            if left.count == missing.count { throw DriveSlotError.notAllPicked }
            missing = left
        }
    }

    private static func topScreen() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private static func explain(_ missing: Int, of all: Int, on screen: UIViewController, then: @escaping (Bool) -> Void) {
        let title = missing == all ? "groups.files.title".localized : "groups.files.missingTitle".localized(missing)
        let alert = UIAlertController(title: title, message: "groups.files.message".localized(missing), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel) { _ in then(false) })
        alert.addAction(UIAlertAction(title: "groups.files.continue".localized, style: .default) { _ in then(true) })
        screen.present(alert, animated: true)
    }
}
