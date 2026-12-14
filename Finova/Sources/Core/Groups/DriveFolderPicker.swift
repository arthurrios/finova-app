//
//  DriveFolderPicker.swift
//  Finova
//
//  The member's one-time "pick the group's folder" step. With the drive.file scope a member's
//  Nituva can only see files the app made or files the member picked with the Google Picker.
//  The owner shared the folder, but that alone does not let the member's app open it. Google's
//  "one pick" sign-in page (trigger_onepick) shows a Picker inside the sign-in flow: the member
//  taps the group's folder once and Google records that this app may open it.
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

enum DriveFolderPickError: Error, Equatable, CustomStringConvertible {
    /// The member closed the sheet or said no.
    case cancelled
    /// The reply did not carry our state: not our request. Nothing is used.
    case stateMismatch
    /// The member picked something, but not the group's folder.
    case wrongPick
    /// Google answered with an error or an unreadable reply.
    case failed(String)
    /// No Google login or client id on this phone.
    case notSignedIn

    var description: String {
        switch self {
        case .cancelled: return "Picker closed"
        case .stateMismatch: return "Picker reply did not match the request"
        case .wrongPick: return "The group's folder was not picked"
        case .failed(let reason): return "Picker failed: \(reason)"
        case .notSignedIn: return "Google is not connected"
        }
    }
}

/// The pure parts: the request URL and the reply check. No network, no UI: tests use these.
struct DrivePickerRequest: Equatable {
    static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenURL = "https://oauth2.googleapis.com/token"
    static let folderMime = "application/vnd.google-apps.folder"

    let clientId: String
    let folderId: String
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
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.file"), // the Picker takes only this
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true"),
            URLQueryItem(name: "allow_folder_selection", value: "true"),
            URLQueryItem(name: "mimetypes", value: Self.folderMime),
            URLQueryItem(name: "file_ids", value: folderId),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if let loginHint, !loginHint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        parts.queryItems = items
        return parts.url!
    }

    /// Reads Google's reply. Success needs our state, a code, and the group's folder among the
    /// picked ids. If Google leaves picked_file_ids out, the code still proves the consent: the
    /// caller checks the folder by reading it afterwards.
    func code(from callback: URL) -> Result<String, DriveFolderPickError> {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { return .failure(.stateMismatch) }
        if let error = value("error") {
            return .failure(error == "access_denied" ? .cancelled : .failed(error))
        }
        guard let code = value("code"), !code.isEmpty else { return .failure(.failed("no code")) }
        if let picked = value("picked_file_ids") {
            let ids = picked.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard ids.contains(folderId) else { return .failure(.wrongPick) }
        }
        return .success(code)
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
final class DriveFolderPicker: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DriveFolderPicker()

    private var session: ASWebAuthenticationSession?
    private weak var anchor: UIWindow?
    private let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    /// Shows the Picker for one folder. Main thread. The completion runs on the main thread.
    func pick(folderId: String, presenting: UIViewController,
              completion: @escaping (Result<Void, DriveFolderPickError>) -> Void) {
        guard let clientId = GIDSignIn.sharedInstance.configuration?.clientID,
              GIDSignIn.sharedInstance.currentUser != nil else {
            completion(.failure(.notSignedIn))
            return
        }
        let request = DrivePickerRequest(
            clientId: clientId, folderId: folderId,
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
                switch request.code(from: callback) {
                case .failure(let reason): completion(.failure(reason))
                case .success(let code): self?.redeem(code, request: request, completion: completion)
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
    private func redeem(_ code: String, request: DrivePickerRequest,
                        completion: @escaping (Result<Void, DriveFolderPickError>) -> Void) {
        var http = URLRequest(url: URL(string: DrivePickerRequest.tokenURL)!)
        http.httpMethod = "POST"
        http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        http.httpBody = request.tokenBody(code: code)
        urlSession.dataTask(with: http) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                if (200..<300).contains(status) {
                    completion(.success(()))
                } else {
                    completion(.failure(.failed(error.map { "\($0)" } ?? "token status \(status)")))
                }
            }
        }.resume()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    /// For the join's work queue: shows the Picker on the main thread over the top screen and
    /// waits for the member. Never call on the main thread.
    static func pickAndWait(folderId: String) -> Result<Void, DriveFolderPickError> {
        precondition(!Thread.isMainThread, "pickAndWait blocks: call it off the main thread")
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<Void, DriveFolderPickError> = .failure(.cancelled)
        DispatchQueue.main.async {
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            guard var top = window?.rootViewController else {
                outcome = .failure(.failed("no screen"))
                done.signal()
                return
            }
            while let next = top.presentedViewController { top = next }
            shared.pick(folderId: folderId, presenting: top) { result in
                outcome = result
                done.signal()
            }
        }
        done.wait()
        return outcome
    }
}
