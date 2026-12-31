//
//  Shared by the Mac tool (main.swift) and the iPhone Simulator app (ios/PickTestApp.swift).
//

import CryptoKit
import Foundation

let scope = "https://www.googleapis.com/auth/drive.file"

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Google sign-in page (pure parts)

struct SignInRequest {
    let clientId: String
    /// Empty = plain sign-in. Otherwise Google also shows its file picker with only these files.
    let pickFiles: [String]
    let loginHint: String?
    let state = SignInRequest.random()
    let verifier = SignInRequest.random()

    static func random() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    }

    var scheme: String { clientId.split(separator: ".").reversed().joined(separator: ".") }
    var redirectURI: String { "\(scheme):/oauth2redirect" }

    var url: URL {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if !pickFiles.isEmpty {
            items.append(URLQueryItem(name: "trigger_onepick", value: "true"))
            items.append(URLQueryItem(name: "allow_multiple", value: "true"))
            items.append(URLQueryItem(name: "file_ids", value: pickFiles.joined(separator: ",")))
        }
        if let loginHint { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        parts.queryItems = items
        return parts.url!
    }

    func read(_ callback: URL) throws -> (code: String, picked: Set<String>) {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw Failure("the reply is not for our request") }
        if let error = value("error") { throw Failure("Google said: \(error)") }
        guard let code = value("code"), !code.isEmpty else { throw Failure("no code in the reply") }
        let picked = (value("picked_file_ids") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return (code, Set(picked))
    }
}

// MARK: - Web calls

func form(_ fields: [String: String]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
        .joined(separator: "&").utf8)
}

/// Waits for one web call. Never on the main thread.
func send(_ request: URLRequest) throws -> (status: Int, body: Data) {
    let done = DispatchSemaphore(value: 0)
    var out: Result<(Int, Data), Error> = .failure(Failure("no answer"))
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error { out = .failure(error) } else {
            out = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data()))
        }
        done.signal()
    }.resume()
    done.wait()
    let (status, body) = try out.get()
    return (status, body)
}

func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

/// One signed-in Google account.
final class Account {
    let label: String
    private let clientId: String
    private var token: String
    private let refreshToken: String?

    init(label: String, clientId: String, token: String, refreshToken: String?) {
        self.label = label; self.clientId = clientId; self.token = token; self.refreshToken = refreshToken
    }

    /// A new token, as the app gets each hour.
    func refresh() throws {
        guard let refreshToken else { throw Failure("Google gave no refresh token") }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(["client_id": clientId, "grant_type": "refresh_token", "refresh_token": refreshToken])
        let (status, body) = try send(request)
        guard status == 200, let fresh = object(body)["access_token"] as? String else { throw Failure("refresh answered \(status)") }
        token = fresh
    }

    func call(_ method: String, _ path: String, query: [String: String] = [:], json: Any? = nil,
              text: String? = nil) throws -> (status: Int, body: Data) {
        var parts = URLComponents(string: "https://www.googleapis.com/\(path)")!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let text {
            request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(text.utf8)
        }
        return try send(request)
    }

    func must(_ method: String, _ path: String, query: [String: String] = [:], json: Any? = nil,
              text: String? = nil) throws -> [String: Any] {
        let (status, body) = try call(method, path, query: query, json: json, text: text)
        guard (200..<300).contains(status) else {
            let reason = (object(body)["error"] as? [String: Any])?["message"] as? String ?? ""
            throw Failure("\(label): \(method) answered \(status) \(reason)")
        }
        return object(body)
    }

    func user() throws -> (email: String, id: String) {
        let answer = try must("GET", "drive/v3/about", query: ["fields": "user(emailAddress,permissionId)"])
        guard let user = answer["user"] as? [String: Any], let email = user["emailAddress"] as? String,
              let id = user["permissionId"] as? String else { throw Failure("\(label): no account details") }
        return (email, id)
    }

    func make(_ name: String, folder: String?) throws -> String {
        var json: [String: Any] = ["name": name]
        if let folder { json["parents"] = [folder]; json["mimeType"] = "text/plain" } else {
            json["mimeType"] = "application/vnd.google-apps.folder"
        }
        guard let id = try must("POST", "drive/v3/files", query: ["fields": "id"], json: json)["id"] as? String
        else { throw Failure("\(label): no file id") }
        return id
    }

    func write(_ id: String, _ text: String) throws {
        _ = try must("PATCH", "upload/drive/v3/files/\(id)", query: ["uploadType": "media"], text: text)
    }

    /// The text of a file, or the error number Google gave.
    func read(_ id: String) throws -> (status: Int, text: String) {
        let (status, body) = try call("GET", "drive/v3/files/\(id)", query: ["alt": "media"])
        return (status, String(decoding: body, as: UTF8.self))
    }
}

/// Trades the code for a token, and refuses a token with more than `drive.file`.
func redeem(_ code: String, request: SignInRequest, label: String) throws -> Account {
    var http = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
    http.httpMethod = "POST"
    http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    http.httpBody = form(["client_id": request.clientId, "code": code, "code_verifier": request.verifier,
                          "grant_type": "authorization_code", "redirect_uri": request.redirectURI])
    let (status, body) = try send(http)
    let answer = object(body)
    guard status == 200, let token = answer["access_token"] as? String else { throw Failure("sign-in answered \(status)") }
    // A wider token (an old full-Drive permission) would make every check pass for the wrong reason.
    let granted = Set((answer["scope"] as? String ?? "").split(separator: " ").map(String.init))
    guard granted == [scope] else { throw Failure("Google gave other access than drive.file: \(granted.sorted())") }
    return Account(label: label, clientId: request.clientId, token: token, refreshToken: answer["refresh_token"] as? String)
}
