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
//  Build: xcrun --sdk macosx swiftc main.swift Core.swift -o drive-file-test
//  Run:   ./drive-file-test <path to GoogleService-Info.plist>
//  Phones: ./drive-file-test <plist> --phones <out.json>
//          Makes two shared folders for the iPhone app (ios/) and the Android debug screen
//          (DrivePickTestActivity), writes their file ids to out.json, and waits.
//  Slots: ./drive-file-test <plist> --slots
//          What `SlotDriveFolder` in the app needs from Google (versions, writers, app properties).
//  Logic: ./drive-file-test --self-test
//

import AppKit
import AuthenticationServices
import Foundation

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
        return (try redeem(code, request: request, label: label), picked)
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

/// Asks for one line of text.
func ask(_ title: String, _ text: String) -> String? {
    DispatchQueue.main.sync {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Stop the test")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The owner's side of the phone test. Folder "iphone" is shared as View only, "android" as writer.
func runPhones(clientId: String, signIn: SignIn, out: String) throws {
    let (owner, _) = try signIn.run("owner", clientId: clientId, say: "Sign in with the OWNER account.")
    guard let email = ask("Member's Google e-mail", "The account you will use on the iPhone and on Android."), email.contains("@")
    else { throw Failure("no member e-mail") }
    guard email.lowercased() != (try owner.user().email.lowercased()) else { throw Failure("the member must be another account") }
    var folders: [String] = []
    defer {
        for folder in folders { _ = try? owner.must("PATCH", "drive/v3/files/\(folder)", json: ["trashed": true]) }
        print("The \(folders.count) test folders are in the owner's Drive trash.")
    }
    var ids: [String: [String]] = [:]
    for (name, role) in [("iphone", "reader"), ("android", "writer")] {
        let folder = try owner.make("Nituva test \(name) (safe to delete)", folder: nil)
        folders.append(folder)
        ids[name] = try (1...8).map { number in
            let id = try owner.make("Nituva \(name) \(number).txt", folder: folder)
            try owner.write(id, "start \(number)")
            return id
        }
        _ = try owner.must("POST", "drive/v3/files/\(folder)/permissions", query: ["sendNotificationEmail": "false"],
                           json: ["type": "user", "role": role, "emailAddress": email])
    }
    try JSONSerialization.data(withJSONObject: ids).write(to: URL(fileURLWithPath: out))
    print("READY  file ids are in \(out)")
    _ = ask("Phone test is ready", "Leave this open during the phone test. Continue = clean up.")
}

/// What the app's one-file-per-person groups need. Two sign-ins.
func runSlots(clientId: String, signIn: SignIn) throws {
    let (owner, _) = try signIn.run("owner", clientId: clientId, say: "1 of 2: sign in with the OWNER account.")
    let ownerId = try owner.user().id
    guard let email = ask("Member's Google e-mail", "Another account than the owner."), email.contains("@")
    else { throw Failure("no member e-mail") }
    let space = "test-\(UUID().uuidString)"
    let folder = try owner.make("Nituva slot test (safe to delete)", folder: nil)
    defer {
        do {
            _ = try owner.must("PATCH", "drive/v3/files/\(folder)", json: ["trashed": true])
            print("\nThe test folder is in the owner's Drive trash.")
        } catch { print("\nCould not trash \"Nituva slot test (safe to delete)\": \(error)") }
    }
    _ = try owner.must("PATCH", "drive/v3/files/\(folder)", json: ["appProperties": ["space": space, "kind": "folder"]])
    let share = try owner.must("POST", "drive/v3/files/\(folder)/permissions",
                               query: ["sendNotificationEmail": "false", "fields": "id"],
                               json: ["type": "user", "role": "writer", "emailAddress": email])
    guard let person = share["id"] as? String, person != ownerId else { throw Failure("the member must be another account") }
    let slots = try (1...3).map { number -> String in
        let id = try owner.make("Nituva slot \(number).txt", folder: folder)
        try owner.write(id, "")
        _ = try owner.must("PATCH", "drive/v3/files/\(id)",
                           json: ["appProperties": ["space": space, "kind": "slot", "person": number == 1 ? ownerId : number == 2 ? person : ""]])
        return id
    }
    let mine = slots[1]
    let (member, picked) = try signIn.run("member", clientId: clientId, pick: slots, hint: email,
                                          say: "2 of 2: sign in as the MEMBER, then select ALL 3 files (Cmd+A) and confirm.")
    guard try member.user().id == person else { throw Failure("step 2 used another account") }
    guard picked == Set(slots) else { throw Failure("picked \(picked.intersection(slots).count) of 3 files. Run again and pick all 3") }

    // By id, as the app does: Google's search did not show the slots to the member after 15 seconds (2026-12-31).
    func list(_ account: Account) throws -> [[String: Any]] {
        try slots.map { try account.must("GET", "drive/v3/files/\($0)", query: ["fields": "id,appProperties,headRevisionId"]) }
    }
    func writer(_ item: [String: Any]?) -> String? { (item?["lastModifyingUser"] as? [String: Any])?["permissionId"] as? String }
    func versions(_ account: Account, _ id: String) throws -> [[String: Any]] {
        try account.must("GET", "drive/v3/files/\(id)/revisions",
                         query: ["pageSize": "1000", "fields": "revisions(id,modifiedTime,lastModifyingUser(permissionId))"])["revisions"] as? [[String: Any]] ?? []
    }
    /// The writer of the newest VERSION. The file's own `lastModifyingUser` also changes when only the
    /// app properties change.
    func headWriter(_ account: Account, _ id: String) throws -> String? {
        let head = try list(account).first { $0["id"] as? String == id }?["headRevisionId"] as? String
        return writer(try versions(account, id).first { $0["id"] as? String == head })
    }
    func text(_ account: Account, _ id: String, _ version: String) throws -> String {
        let (status, body) = try account.call("GET", "drive/v3/files/\(id)/revisions/\(version)", query: ["alt": "media"])
        guard status == 200 else { throw Failure("a version answered \(status)") }
        return String(decoding: body, as: UTF8.self)
    }
    func save(_ account: Account, _ id: String, _ text: String) throws -> String {
        let answer = try account.must("PATCH", "upload/drive/v3/files/\(id)", query: ["uploadType": "media", "fields": "headRevisionId"], text: text)
        guard let version = answer["headRevisionId"] as? String else { throw Failure("no version id after a write") }
        return version
    }

    check("member opens the slots by id, and reads whose they are") {
        let found = try list(member)
        let owned = found.first { $0["id"] as? String == mine }?["appProperties"] as? [String: String]
        return (found.count == 3 && owned?["person"] == person, "\(found.count) of 3 found")
    }
    var written: [String] = []
    check("a write gives its version id, and 5 fast writes keep 5 versions") {
        written = try (1...5).map { try save(member, mine, "text \($0)") }
        let ids = try versions(member, mine).compactMap { $0["id"] as? String }
        return (Set(written).count == 5 && Set(written).isSubset(of: ids), "\(Set(written).intersection(ids).count) of 5 kept, \(ids.count) in all")
    }
    check("versions are listed oldest first") {
        let ids = try versions(member, mine).compactMap { $0["id"] as? String }.filter(written.contains)
        return (ids == written, "\(ids.count) checked")
    }
    check("member and owner can read an OLD version") {
        let got = [try text(member, mine, written[1]), try text(owner, mine, written[1])]
        return (got == ["text 2", "text 2"], "\(got.count) read")
    }
    check("every version names its writer") {
        let late = try save(owner, mine, "owner was here")
        let all = try versions(member, mine)
        func by(_ id: String) -> String? { writer(all.first { $0["id"] as? String == id }) }
        return (written.allSatisfy { by($0) == person } && by(late) == ownerId, "\(all.filter { writer($0) != nil }.count) of \(all.count) named")
    }
    check("the slot shows the newest version and its writer at once") {
        let last = try save(member, mine, "back to member")
        let item = try list(owner).first { $0["id"] as? String == mine }
        let named = try headWriter(owner, mine)
        return (item?["headRevisionId"] as? String == last && named == person, "read by the owner")
    }
    check("the writer stays the member after the owner changes only the app properties") {
        _ = try owner.must("PATCH", "drive/v3/files/\(mine)", json: ["appProperties": ["note": "1"]])
        let named = try headWriter(member, mine)
        return (named == person, named == ownerId ? "the owner is named now" : "same writer")
    }
    let (folderStatus, _) = try member.call("GET", "drive/v3/files/\(folder)", query: ["fields": "id,owners(permissionId)"])
    print("INFO  the member asking for the FOLDER gets \(folderStatus)")
    let ownerSeen = try member.must("GET", "drive/v3/files/\(mine)", query: ["fields": "owners(permissionId)"])["owners"] as? [[String: Any]]
    check("the member sees who owns the slots") { (ownerSeen?.first?["permissionId"] as? String == ownerId, "\(ownerSeen?.count ?? 0) owner") }

    check("View only: reads the slots and the writer, can not write") {
        _ = try owner.must("PATCH", "drive/v3/files/\(folder)/permissions/\(person)", json: ["role": "reader"])
        var status = 200
        for _ in 0..<10 {
            status = try member.call("PATCH", "upload/drive/v3/files/\(mine)", query: ["uploadType": "media"], text: "no").status
            if status == 403 { break }
            Thread.sleep(forTimeInterval: 3)
        }
        let readable = try member.read(slots[0]).status == 200
        let named = try headWriter(member, slots[0])
        return (status == 403 && readable && named == ownerId, "write answered \(status)")
    }
    let (readerVersions, _) = try member.call("GET", "drive/v3/files/\(mine)/revisions")
    print("INFO  View only asking for the version list gets \(readerVersions)")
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
guard [2, 3, 4].contains(arguments.count), let plist = NSDictionary(contentsOfFile: arguments[1]),
      let clientId = plist["CLIENT_ID"] as? String else {
    print("Use: drive-file-test <path to GoogleService-Info.plist> [--phones <out.json> | --slots]")
    exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let signIn = SignIn()
Thread.detachNewThread {
    do {
        if arguments.count == 4, arguments[2] == "--phones" {
            try runPhones(clientId: clientId, signIn: signIn, out: arguments[3])
            exit(0)
        }
        if arguments.count == 3, arguments[2] == "--slots" {
            try runSlots(clientId: clientId, signIn: signIn)
        } else {
            try runTest(clientId: clientId, signIn: signIn)
        }
    } catch {
        print("STOPPED: \(error)")
        exit(3)
    }
    print(failed.isEmpty ? "\nRESULT: PASS." : "\nRESULT: FAIL: \(failed.joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}
app.run()
