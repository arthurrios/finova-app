//
//  Drive file test (Mac command-line tool, not part of the app)
//
//  Question: can family groups use the small `drive.file` access, so Google asks for no paid
//  security check? Picking the group FOLDER failed on 2026-12-14. This tool tries picking FILES:
//  the owner makes a fixed set of files, the member picks them all once, and after that each
//  side only rewrites its own file.
//
//  It uses the app's iOS client id (read from GoogleService-Info.plist, never printed) and two
//  Google accounts. It writes only made-up text into one new folder, and puts that folder in the
//  Drive trash at the end. Tokens stay in memory. They are not revoked, because that would also
//  disconnect the app's own Drive sync for the account.
//
//  Build: swiftc main.swift -o drive-file-test
//  Run:   ./drive-file-test <path to GoogleService-Info.plist>
//  Logic: ./drive-file-test --self-test
//

import AppKit
import AuthenticationServices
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

// MARK: - Sign-in window

final class SignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 90),
                                  styleMask: [.titled], backing: .buffered, defer: false)
    private let note = NSTextField(wrappingLabelWithString: "")
    private var session: ASWebAuthenticationSession?

    override init() {
        super.init()
        window.title = "Nituva Drive test"
        note.frame = NSRect(x: 16, y: 12, width: 388, height: 66)
        window.contentView?.addSubview(note)
        window.center()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    /// Opens Google's page and waits. Never on the main thread.
    func run(_ label: String, clientId: String, pick: [String] = [], hint: String? = nil,
             say text: String) throws -> (Account, Set<String>) {
        while true {
            do { return try open(label, clientId: clientId, pick: pick, hint: hint, say: text) } catch
                let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                print("The page closed before the sign-in ended.")
                guard askAgain(text) else { throw Failure("the page was closed") }
            }
        }
    }

    /// The page closed: open it again, or stop the test.
    private func askAgain(_ text: String) -> Bool {
        DispatchQueue.main.sync {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Google's page closed"
            alert.informativeText = text
            alert.addButton(withTitle: "Open it again")
            alert.addButton(withTitle: "Stop the test")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }

    private func open(_ label: String, clientId: String, pick: [String], hint: String?,
                      say text: String) throws -> (Account, Set<String>) {
        let request = SignInRequest(clientId: clientId, pickFiles: pick, loginHint: hint)
        let done = DispatchSemaphore(value: 0)
        var reply: Result<URL, Error> = .failure(Failure("the page did not open"))
        print("\n>> \(text)")
        DispatchQueue.main.async {
            self.note.stringValue = text
            self.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            let session = ASWebAuthenticationSession(url: request.url, callbackURLScheme: request.scheme) { url, error in
                reply = url.map { .success($0) } ?? .failure(error ?? Failure("no reply"))
                done.signal()
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true  // the two accounts never mix
            self.session = session
            if !session.start() { done.signal() }
        }
        done.wait()
        let (code, picked) = try request.read(reply.get())
        var http = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        http.httpMethod = "POST"
        http.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        http.httpBody = form(["client_id": clientId, "code": code, "code_verifier": request.verifier,
                              "grant_type": "authorization_code", "redirect_uri": request.redirectURI])
        let (status, body) = try send(http)
        let answer = object(body)
        guard status == 200, let token = answer["access_token"] as? String else { throw Failure("sign-in answered \(status)") }
        // A wider token (an old full-Drive permission) would make every check pass for the wrong reason.
        let granted = Set((answer["scope"] as? String ?? "").split(separator: " ").map(String.init))
        guard granted == [scope] else { throw Failure("Google gave other access than drive.file: \(granted.sorted())") }
        return (Account(label: label, clientId: clientId, token: token, refreshToken: answer["refresh_token"] as? String), picked)
    }
}

// MARK: - The test

var failed: [String] = []

func check(_ name: String, _ body: () throws -> (Bool, String)) {
    let (ok, detail): (Bool, String)
    do { (ok, detail) = try body() } catch { (ok, detail) = (false, "\(error)") }
    print("\(ok ? "PASS" : "FAIL")  \(name)  [\(detail)]")
    if !ok { failed.append(name) }
}

func runTest(clientId: String, signIn: SignIn) throws {
    let (owner, _) = try signIn.run("owner", clientId: clientId, say: "1 of 4: sign in with the OWNER account.")
    let ownerUser = try owner.user()
    let (member, _) = try signIn.run("member", clientId: clientId, say: "2 of 4: sign in with the MEMBER account (a different one).")
    let memberUser = try member.user()
    guard ownerUser.id != memberUser.id else { throw Failure("both sign-ins used the same account") }

    let folder = try owner.make("Nituva test (safe to delete)", folder: nil)
    defer {
        do {
            _ = try owner.must("PATCH", "drive/v3/files/\(folder)", json: ["trashed": true])
            print("\nThe test folder is in the owner's Drive trash.")
        } catch { print("\nCould not trash the folder \"Nituva test (safe to delete)\": \(error)") }
    }
    let slots = try (1...4).map { try owner.make("slot-\($0).txt", folder: folder) }
    for (i, id) in slots.enumerated() { try owner.write(id, "start \(i + 1)") }
    let share = try owner.must("POST", "drive/v3/files/\(folder)/permissions",
                               query: ["sendNotificationEmail": "false", "fields": "id"],
                               json: ["type": "user", "role": "writer", "emailAddress": memberUser.email])
    guard let permission = share["id"] as? String else { throw Failure("no permission id") }

    // If the member can already read, this account can not answer the question. Stop.
    let before = try slots.map { try member.read($0).status }
    guard before.allSatisfy({ $0 == 404 || $0 == 403 }) else {
        throw Failure("the member could read before picking (\(before)). Use a member account that never used Nituva groups")
    }
    print("OK    the member can not read the files before picking  [\(before)]")

    let (afterPick, picked) = try signIn.run("member", clientId: clientId, pick: slots, hint: memberUser.email,
                                             say: "3 of 4: sign in as the MEMBER again, then select ALL 4 files (Cmd+A) and confirm.")
    guard try afterPick.user().id == memberUser.id else { throw Failure("step 3 used another account") }
    guard picked == Set(slots) else { throw Failure("picked \(picked.intersection(slots).count) of 4 files. Run again and pick all 4") }

    check("member reads all files after one pick") {
        let got = try slots.map { try afterPick.read($0) }
        return (got.map(\.text) == ["start 1", "start 2", "start 3", "start 4"], "\(got.map(\.status))")
    }
    check("member sees the owner's LATER change") {
        try owner.write(slots[0], "owner change")
        let got = try afterPick.read(slots[0])
        return (got.text == "owner change", "\(got.status)")
    }
    check("owner sees the member's change") {
        try afterPick.write(slots[1], "member change")
        let got = try owner.read(slots[1])
        return (got.text == "member change", "\(got.status)")
    }
    check("Google names the member as the last writer") {
        let file = try owner.must("GET", "drive/v3/files/\(slots[1])", query: ["fields": "lastModifyingUser(permissionId)"])
        let id = (file["lastModifyingUser"] as? [String: Any])?["permissionId"] as? String
        return (id == memberUser.id, id == nil ? "no name given" : "name given")
    }
    check("still works with a refreshed token") {
        try afterPick.refresh()
        try owner.write(slots[0], "after refresh")
        let got = try afterPick.read(slots[0])
        return (got.text == "after refresh", "\(got.status)")
    }
    check("a new sign-in reads without picking again") {
        let (again, _) = try signIn.run("member", clientId: clientId, hint: memberUser.email,
                                        say: "4 of 4: sign in as the MEMBER one last time. There is nothing to pick.")
        guard try again.user().id == memberUser.id else { throw Failure("step 4 used another account") }
        try owner.write(slots[0], "new sign-in")
        let got = try again.read(slots[0])
        return (got.text == "new sign-in", "\(got.status)")
    }
    // Only for information: this is why the files must be made at the start.
    let late = try owner.make("late.txt", folder: folder)
    try owner.write(late, "late")
    print("INFO  a file added after the pick answers \(try afterPick.read(late).status) to the member (200 = readable)")

    check("a removed member can not read any more") {
        let (status, _) = try owner.call("DELETE", "drive/v3/files/\(folder)/permissions/\(permission)")
        guard status == 204 else { throw Failure("removing answered \(status)") }
        var seen = 200
        for _ in 0..<10 {  // Google may need a moment
            seen = try afterPick.read(slots[0]).status
            if seen == 404 || seen == 403 { break }
            Thread.sleep(forTimeInterval: 3)
        }
        return (seen == 404 || seen == 403, "\(seen)")
    }
}

func selfTest() -> Bool {
    let request = SignInRequest(clientId: "123-abc.apps.googleusercontent.com", pickFiles: ["a", "b"], loginHint: nil)
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    func reply(_ query: String) -> URL { URL(string: "\(request.redirectURI)?\(query)")! }
    let good = try? request.read(reply("state=\(request.state)&code=c&picked_file_ids=a,b"))
    let checks: [(String, Bool)] = [
        ("redirect", request.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect"),
        ("only drive.file", value("scope") == scope),
        ("picker on, many files", value("trigger_onepick") == "true" && value("allow_multiple") == "true" && value("file_ids") == "a,b"),
        ("no picker on plain sign-in", !SignInRequest(clientId: "x", pickFiles: [], loginHint: nil).url.absoluteString.contains("onepick")),
        ("reply read", good?.code == "c" && good?.picked == ["a", "b"]),
        ("wrong state refused", (try? request.read(reply("state=x&code=c"))) == nil),
        ("Google error refused", (try? request.read(reply("state=\(request.state)&error=access_denied"))) == nil),
        ("form escapes", String(decoding: form(["a": "b+c/d"]), as: UTF8.self) == "a=b%2Bc%2Fd"),
    ]
    for (name, ok) in checks { print("\(ok ? "PASS" : "FAIL")  \(name)") }
    return checks.allSatisfy(\.1)
}

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
if arguments.contains("--self-test") { exit(selfTest() ? 0 : 1) }
guard arguments.count == 2, let plist = NSDictionary(contentsOfFile: arguments[1]),
      let clientId = plist["CLIENT_ID"] as? String else {
    print("Use: drive-file-test <path to GoogleService-Info.plist>")
    exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let signIn = SignIn()
Thread.detachNewThread {
    do { try runTest(clientId: clientId, signIn: signIn) } catch {
        print("STOPPED: \(error)")
        exit(3)
    }
    print(failed.isEmpty ? "\nRESULT: PASS. Picking files works." : "\nRESULT: FAIL: \(failed.joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}
app.run()
